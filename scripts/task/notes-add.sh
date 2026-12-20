#!/usr/bin/env bash
# Post one agent note to the xs memory bus (topic agent.notes).
#
# The body comes from scripts/task/xs-note.jq, never from a caller: the template
# owns the field set, id/ts/source fill in, and prose arrives as environment
# variables, so a quote or a $( ) never reaches a shell.
#
# Transport is the same contract as agents:xs:post: an unreachable endpoint keeps
# the body in ~/.local/state/agent-turns/notes-queue.jsonl and the next run that
# reaches the shim replays it, oldest first (the UUID is the dedup key).
#
# Task: ops:notes:add · protocol: docs/agent-turns.md
# Exit: 0 stored (201), already stored (200), or an earlier queued entry replayed
#       on this run · 2 bad input, nothing sent · 3 no usable token · 4 transport
#       (the body is queued, not lost) · 5 the shim rejected the note
set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
TEMPLATE=${XS_NOTE_TEMPLATE:-$ROOT/scripts/task/xs-note.jq}
. "$ROOT/scripts/task/lib/paths.sh"
URL=${XS_TURNS_URL:-https://delphi.cloudforest-kardashev.ts.net:8449}
STATE_DIR=${XDG_STATE_HOME:-$HOME/.local/state}/agent-turns
LAST_NOTE=$STATE_DIR/last-note.json

fail() {
  local code=$1
  shift
  printf 'xs-note: %s\n' "$*" >&2
  case $code in
  2) exit 2 ;;
  3) exit 3 ;;
  *) exit 4 ;;
  esac
}

cap() { # cap <field> <value> <limit>
  [ "${#2}" -le "$3" ] || fail 2 "$1 is ${#2} characters; the shim allows $3"
}

# --- input -------------------------------------------------------------------
kind=${KIND:-}
note=${NOTE:-}
title=${TITLE:-}
summary=${SUMMARY:-}
body=${BODY:-}
status=${STATUS:-PROPOSED}
priority=${PRIORITY:-}
date=${DATE:-}
source_name=${SOURCE:-${AGENT_SOURCE:-$(whoami)}}
hosts=${HOSTS:-}
modules=${MODULES:-}
tasks=${TASKS:-}
docs=${DOCS:-}
links=${LINKS:-}
from=${FROM:-}
supersedes=${SUPERSEDES:-}
id=${ID:-$(cat /proc/sys/kernel/random/uuid)}
ts=${TS:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}

case $kind in
decision | proposal | open | experiment | handoff | reference) ;;
*) fail 2 "KIND is required: decision, proposal, open, experiment, handoff or reference" ;;
esac
[[ $note =~ ^[a-z0-9][a-z0-9-]*$ ]] || fail 2 "NOTE must match [a-z0-9][a-z0-9-]*: $note"
cap note "$note" 100
case $status in
PROPOSED | ACCEPTED | "IN FLIGHT" | DELIVERED | CLOSED | SUPERSEDED | REJECTED | BLOCKED | OPEN) ;;
*) fail 2 "STATUS must be PROPOSED, ACCEPTED, IN FLIGHT, DELIVERED, CLOSED, SUPERSEDED, REJECTED, BLOCKED or OPEN: $status" ;;
esac
[ -n "${title// /}" ] || fail 2 'TITLE is required'
[ -n "${summary// /}" ] || fail 2 'SUMMARY is required'
cap title "$title" 300
cap summary "$summary" 400
[ -z "$priority" ] || [[ $priority =~ ^P[0-6]$ ]] || fail 2 "PRIORITY must be P0-P6: $priority"
[ -z "$date" ] || [[ $date =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || fail 2 "DATE must be YYYY-MM-DD: $date"
cap source "$source_name" 64
[[ $source_name =~ ^[A-Za-z0-9._-]+$ ]] || fail 2 "SOURCE must be letters, digits, dot, dash or underscore: $source_name"
[[ $id =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] ||
  fail 2 "ID must be a client-generated UUID: $id"
[[ $ts =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] ||
  fail 2 "TS must look like 2026-12-20T09:00:00Z: $ts"

# --- body --------------------------------------------------------------------
mkdir -p "$STATE_DIR"
BODY_FILE=$(mktemp "$STATE_DIR/note-body.XXXXXX")
resp=
pending=
cleanup() {
  rm -f "$BODY_FILE"
  [ -z "${resp:-}" ] || rm -f "$resp"
  [ -z "${pending:-}" ] || rm -f "$pending"
}
trap cleanup EXIT
body_json=$(jq -n -c -f "$TEMPLATE" \
  --arg id "$id" \
  --arg ts "$ts" \
  --arg source "$source_name" \
  --arg kind "$kind" \
  --arg note "$note" \
  --arg title "$title" \
  --arg status "$status" \
  --arg priority "$priority" \
  --arg date "$date" \
  --arg summary "$summary" \
  --arg body "$body" \
  --arg hosts "$hosts" \
  --arg modules "$modules" \
  --arg tasks "$tasks" \
  --arg docs "$docs" \
  --arg links "$links" \
  --arg from "$from" \
  --arg supersedes "$supersedes") || fail 2 "the template could not render: $TEMPLATE"
printf '%s\n' "$body_json" >"$BODY_FILE"
bytes=$(printf '%s' "$body_json" | wc -c | tr -d ' ')
[ "$bytes" -le 16384 ] || fail 2 "body is $bytes bytes, the shim's limit is 16384"

# --- token -------------------------------------------------------------------
token=${AGENT_TURNS_TOKEN:-}
if [ -z "$token" ]; then
  command -v sops >/dev/null || fail 3 'no AGENT_TURNS_TOKEN and sops is not on PATH'
  token=$(secret_get '["agent-turns-token"]') ||
    fail 3 'could not read agent-turns-token from sops (submodule checked out? age key?)'
fi
[ "${#token}" -ge 32 ] || fail 3 'the agent-turns token is missing or too short'

# --- post, with the queue in the same path -----------------------------------
QUEUE=$STATE_DIR/notes-queue.jsonl
REJECTED=$STATE_DIR/notes-queue.rejected.jsonl
resp=$(mktemp "${TMPDIR:-/tmp}/xs-note-resp.XXXXXX")
pending=$(mktemp "${TMPDIR:-/tmp}/xs-note-pending.XXXXXX")

if command -v flock >/dev/null; then
  exec 9>"$STATE_DIR/.notes-post.lock"
  flock -w 30 9 || fail 4 "another post holds $STATE_DIR/.notes-post.lock"
fi

record_last() {
  local tmp
  tmp=$(mktemp "$STATE_DIR/last-note.XXXXXX")
  cat "$BODY_FILE" >"$tmp"
  mv -f "$tmp" "$LAST_NOTE"
}

post() { # post <body-file>: prints the http code; non-zero means no answer
  resolve_args=()
  [ -z "${XS_TURNS_RESOLVE:-}" ] || resolve_args=(--resolve "$XS_TURNS_RESOLVE")
  out=$(curl -sS --max-time 15 "${resolve_args[@]}" \
    -H "Authorization: Bearer $token" \
    -H 'Content-Type: application/json' \
    -X POST --data-binary "@$1" \
    -o "$resp" -w '%{http_code}' "$URL/v1/notes") && { printf '%s' "$out"; return 0; }
  rc=$?
  [ "$rc" -eq 6 ] && [ -z "${XS_TURNS_RESOLVE:-}" ] || return "$rc"
  host=$(printf '%s' "$URL" | sed -n 's|^https\?://\([^/:?]*\).*|\1|p')
  port=$(printf '%s' "$URL" | sed -n 's|^https\?://[^/:?]*:\([0-9]*\).*|\1|p')
  [ -n "$host" ] || return "$rc"
  ip=$(nslookup "$host" 100.100.100.100 2>/dev/null |
    awk '/^Address: / && $2 !~ /#/ {print $2; exit}')
  [ -n "$ip" ] || return "$rc"
  out=$(curl -sS --max-time 15 --resolve "$host:${port:-443}:$ip" \
    -H "Authorization: Bearer $token" \
    -H 'Content-Type: application/json' \
    -X POST --data-binary "@$1" \
    -o "$resp" -w '%{http_code}' "$URL/v1/notes") && printf '%s' "$out"
}

queue_depth() {
  [ -s "$QUEUE" ] || { printf '0'; return 0; }
  grep -c . "$QUEUE" || true
}

replay_queue() {
  replayed=0
  [ -s "$QUEUE" ] || return 0
  mapfile -t lines <"$QUEUE"
  leftover=$STATE_DIR/.notes-queue.$$
  : >"$leftover"
  i=0
  while [ "$i" -lt "${#lines[@]}" ]; do
    line=${lines[$i]}
    i=$((i + 1))
    [ -n "$line" ] || continue
    printf '%s\n' "$line" >"$pending"
    if ! code=$(post "$pending"); then
      printf '%s\n' "$line" >>"$leftover"
      if [ "$i" -lt "${#lines[@]}" ]; then
        printf '%s\n' "${lines[@]:$i}" >>"$leftover"
      fi
      mv "$leftover" "$QUEUE"
      return 1
    fi
    case $code in
    201 | 200) replayed=$((replayed + 1)) ;;
    400) printf '%s\n' "$line" >>"$REJECTED" ;;
    *) printf '%s\n' "$line" >>"$leftover" ;;
    esac
  done
  mv "$leftover" "$QUEUE"
  return 0
}

if ! replay_queue; then
  printf 'xs-note: the endpoint still does not answer; %s queued note(s) kept\n' "$(queue_depth)" >&2
fi

if ! code=$(post "$BODY_FILE"); then
  record_last
  printf '%s\n' "$body_json" >>"$QUEUE"
  printf 'xs-note: no answer from %s — queued (%s pending)\n' "$URL" "$(queue_depth)" >&2
  exit 4
fi
record_last

case $code in
201 | 200) ;;
400 | 401 | 405)
  { jq -r '.error // .message // .' "$resp" 2>/dev/null || cat "$resp"; } >&2
  printf 'xs-note: rejected (http %s); the last-note record is at %s\n' "$code" "$LAST_NOTE" >&2
  exit 5
  ;;
*)
  printf '%s\n' "$body_json" >>"$QUEUE"
  printf 'xs-note: unexpected http %s — queued (%s pending)\n' "$code" "$(queue_depth)" >&2
  exit 4
  ;;
esac

printf 'http      %s%s\n' "$code" "$([ "$code" = 200 ] && printf ' (already stored)' || true)"
jq -r '"frame     \(.id)", "client    \(.client_uuid)"' "$resp" 2>/dev/null || true
printf 'note      %s\nkind      %s\nstatus    %s\n' "$note" "$kind" "$status"
if [ "${replayed:-0}" -gt 0 ]; then printf 'replayed  %s queued note(s)\n' "$replayed"; fi
