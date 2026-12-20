#!/usr/bin/env bash
# notes-snapshot.sh — refresh the committed view of the xs agent notes.
#
# Why a file and not a fetch in Nix: the shim authenticates with a bearer header,
# which `builtins.fetchurl` cannot send, and a build sandbox has no network at
# all. So Nix reads a file in the tree, and the pin keeps it honest: `pin` is the
# sha256 of the sorted frame ids of the newest version of each note, recomputed
# at eval by `lib/agents-notes.nix`, so editing a frame id by hand fails
# `.#agentsNotes` instead of quietly changing the graph.
#
# Notes are append-only version frames: a note id that was in the old snapshot
# must still be in the new read. A note missing from the fold is refused, because
# a view that loses a record is a different claim.
#
# Env
#   OUT=            destination (default lib/agent-notes/notes.json)
#   XS_TURNS_URL=   agent-turns shim endpoint
#   AGENT_TURNS_TOKEN=  bearer (or sops agent-turns-token)
#   XS_TURNS_RESOLVE=   optional host:port:ip override
#
# Task: ops:notes:snapshot
# Exit: 0 written or unchanged · 1 the read lost a note · 2 no token or a bad response
set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
OUT=${OUT:-$ROOT/lib/agent-notes/notes.json}
URL=${XS_TURNS_URL:-https://delphi.cloudforest-kardashev.ts.net:8449}

. "$ROOT/scripts/task/lib/paths.sh"

token=${AGENT_TURNS_TOKEN:-}
if [ -z "$token" ]; then
  command -v sops >/dev/null || { printf 'notes-snapshot: no AGENT_TURNS_TOKEN and sops is not on PATH\n' >&2; exit 2; }
  token=$(secret_get '["agent-turns-token"]') ||
    { printf 'notes-snapshot: could not read agent-turns-token from sops\n' >&2; exit 2; }
fi
[ "${#token}" -ge 32 ] || { printf 'notes-snapshot: the agent-turns token is missing or too short\n' >&2; exit 2; }

resolve_args=()
[ -z "${XS_TURNS_RESOLVE:-}" ] || resolve_args=(--resolve "$XS_TURNS_RESOLVE")
resp=$(mktemp)
trap 'rm -f "$resp"' EXIT
if ! curl -sS --max-time 15 "${resolve_args[@]}" -H "Authorization: Bearer $token" \
  "$URL/v1/notes" -o "$resp"; then
  printf 'notes-snapshot: no answer from %s\n' "$URL" >&2
  exit 2
fi
if ! jq -e '.events | type == "array"' "$resp" >/dev/null 2>&1; then
  printf 'notes-snapshot: the endpoint refused the read: %s\n' \
    "$(jq -r '.error // "no events array"' "$resp" 2>/dev/null || head -c 120 "$resp")" >&2
  exit 2
fi

notes=$(jq -c '
  [.events[] | {
    note, frame: ._frame, kind, status, priority, date, title, summary, body,
    refs: (.refs // {hosts: [], modules: [], tasks: [], docs: []}),
    links: (.links // []), from: (.from // []), supersedes: (.supersedes // [])
  }] | sort_by(.note)' "$resp") || {
  printf 'notes-snapshot: could not normalise the response\n' >&2
  exit 2
}

export LC_ALL=C
# A note id in the old snapshot that is missing from the new read means the
# snapshot lost a record; refuse instead of committing a smaller view.
if [ -f "$OUT" ]; then
  gone=$(comm -23 \
    <(jq -r '.notes[].note' "$OUT" | sort) \
    <(printf '%s' "$notes" | jq -r '.[].note' | sort) | head -3 | tr '\n' ' ')
  if [ -n "${gone// /}" ]; then
    printf 'notes-snapshot: refusing: these notes came back missing: %s\n' "$gone" >&2
    exit 1
  fi
fi

count=$(printf '%s' "$notes" | jq 'length')
pin=$(printf '%s' "$notes" | jq -r '.[].frame' | sort | sha256sum | cut -d' ' -f1)

# The snapshot is hundreds of KB: pass it to jq through a file (--slurpfile),
# never as a command-line argument (ARG_MAX fails around 128 KiB per arg).
notes_file=$(mktemp)
trap 'rm -f "$resp" "$notes_file"' EXIT
printf '%s' "$notes" >"$notes_file"
mkdir -p "$(dirname "$OUT")"
# Compact on purpose: the note corpus is ~500 KB, and the repo's blob ceiling is
# 512 KiB (scripts/task/repo-blobs.sh); indented JSON does not fit.
doc=$(jq -c -n --slurpfile notes "$notes_file" --argjson count "$count" --arg pin "$pin" \
  --arg generated "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{generated: $generated, count: $count, pin: $pin, notes: $notes[0]}')
if [ -f "$OUT" ] &&
  [ "$(jq -S 'del(.generated)' "$OUT")" = "$(printf '%s' "$doc" | jq -S 'del(.generated)')" ]; then
  printf 'notes-snapshot: unchanged, %s notes, pin %s → %s\n' "$count" "${pin:0:12}" "${OUT#"$ROOT"/}"
  exit 0
fi
printf '%s\n' "$doc" >"$OUT.tmp"
mv "$OUT.tmp" "$OUT"
printf 'notes-snapshot: %s notes, pin %s → %s\n' "$count" "${pin:0:12}" "${OUT#"$ROOT"/}"
