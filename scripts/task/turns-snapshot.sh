#!/usr/bin/env bash
# turns-snapshot.sh — refresh the committed view of the agent-turn ledger.
#
# Why a file and not a fetch in Nix: the shim authenticates with a bearer header,
# which `builtins.fetchurl` cannot send, and a build sandbox has no network at
# all. The public mount answers 404 for the JSON. So the one thing Nix can read is
# a file in the tree, and the pin is what keeps it honest: `pin` is the sha256 of
# the sorted frame ids, recomputed at eval by `lib/agent-turns.nix`, so editing an
# id by hand fails `.#agentTurns` instead of quietly changing the graph.
#
# Appending is the only allowed edit: a frame that is still inside the read
# window and comes back missing is refused, because the ledger is append-only and
# a view that loses history mid-window is a different claim. A frame older than
# the window may fall out — the file is the newest `LIMIT` frames, not the log.
#
# Env
#   OUT=      destination (default lib/agent-turns/turns.json)
#   LIMIT=    newest frames to read, 1-200 (default 200)
#   XS_CLI=   turn-log command (default `os xs`; `xs` when installed)
#   XS_TURNS_URL=  endpoint override, read by the client
#
# The bearer is the client's job: AGENT_TURNS_TOKEN, AGENT_TURNS_TOKEN_FILE,
# ~/.config/agent-turns/token or ~/.config/fleet/env. This script never reads or
# forwards a credential.
#
# Task: agents:turns:snapshot
# Exit: 0 written · 1 the shim would lose a frame · 2 no token or a bad response
set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
OUT=${OUT:-$ROOT/lib/agent-turns/turns.json}
LIMIT=${LIMIT:-200}
XS_CLI=${XS_CLI:-os xs}

case $LIMIT in
'' | *[!0-9]*) printf 'turns-snapshot: LIMIT must be a number 1-200: %s\n' "$LIMIT" >&2; exit 2 ;;
esac
[ "$LIMIT" -ge 1 ] && [ "$LIMIT" -le 200 ] || { printf 'turns-snapshot: LIMIT must be 1-200\n' >&2; exit 2; }

read -r -a xs_cli <<<"$XS_CLI"
if ! resp=$("${xs_cli[@]}" list --limit "$LIMIT" --format json); then
  printf 'turns-snapshot: could not read the turn log with %s\n' "$XS_CLI" >&2
  exit 2
fi
case $resp in
'{'*) ;;
*) printf 'turns-snapshot: the client did not answer with a JSON object: %s\n' \
     "$(printf '%s' "$resp" | head -c 120)" >&2; exit 2 ;;
esac

turns=$(printf '%s\n' "$resp" | jq -c '
  [.events[] | {id, ts, source, subject, action, outcome,
                claims: (.claims // []), files_changed: (.files_changed // []),
                base_commit, branch, frame: ._frame}]') || {
  printf 'turns-snapshot: could not normalise the response\n' >&2
  exit 2
}

export LC_ALL=C
new_ids=$(printf '%s' "$turns" | jq -r '.[].id' | sort)
# The window is finite, so the oldest frames fall out of it as new ones land. A
# dropped frame is only innocent when it is older than the oldest frame the new
# read returned: anything newer that disappeared is a read that lost history, and
# that is the case worth refusing.
if [ -f "$OUT" ]; then
  oldest=$(printf '%s' "$turns" | jq -r '.[-1].ts // empty')
  gone=$(comm -23 \
    <(jq -r '.turns[] | "\(.ts)\t\(.id)"' "$OUT" | sort) \
    <(printf '%s' "$turns" | jq -r '.[] | "\(.ts)\t\(.id)"' | sort) |
    awk -F'\t' -v cut="${oldest:-9999}" '$1 > cut {print $2}' | head -3 | tr '\n' ' ')
  if [ -n "${gone// /}" ]; then
    printf 'turns-snapshot: refusing: these frames are inside the window but came back missing: %s\n' "$gone" >&2
    exit 1
  fi
fi

count=$(printf '%s' "$turns" | jq 'length')
pin=$(printf '%s\n' "$new_ids" | sha256sum | cut -d' ' -f1)

mkdir -p "$(dirname "$OUT")"
doc=$(jq -n --argjson turns "$turns" --argjson count "$count" --arg pin "$pin" \
  --arg generated "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{generated: $generated, count: $count, pin: $pin, turns: $turns}')
if [ -f "$OUT" ] &&
  [ "$(jq -S 'del(.generated)' "$OUT")" = "$(printf '%s' "$doc" | jq -S 'del(.generated)')" ]; then
  printf 'turns-snapshot: unchanged, %s turns, pin %s → %s\n' "$count" "${pin:0:12}" "${OUT#"$ROOT"/}"
  exit 0
fi
printf '%s\n' "$doc" >"$OUT.tmp"
mv "$OUT.tmp" "$OUT"
printf 'turns-snapshot: %s turns, pin %s → %s\n' "$count" "${pin:0:12}" "${OUT#"$ROOT"/}"
