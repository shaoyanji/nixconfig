#!/usr/bin/env bash
# fleetpane — the fleet's agent panes on one screen: each pane's host, its
# state, the live xs claim its agent holds and that agent's newest turn.
#
# The three answers already exist and none of them is a view:
#
#   * .#inventory.panes — the compiled [panes] roster: window, name, agent and
#     host per pane. It is the declaration, so a window the roster does not
#     name is not a fleet pane and is never printed.
#   * scripts/task/pane-watch.sh — the only script that knows whether a
#     composer is actually BUSY. It reads THIS host's tmux server, so a pane on
#     another fleet host is UNREAD: its witness is its own tmux server, and a
#     capture from here is the ssh this script does not make. A window the
#     roster marks `absent` is ABSENT with its recorded reason, and a local
#     window the tmux server does not carry is MISSING — declared, not open,
#     which is not the same as idle.
#   * the xs log — the live claim a pane's AGENT holds and the newest turn it
#     posted. A pane is an agent: the turn carries SOURCE=<agent>, so the join
#     is the agent name, never the window name. Liveness is the template's rule
#     (scripts/task/xs-turn-query.jq): the NEWEST entry per subject decides,
#     and only in_progress, blocked or failed is unresolved. An agent with no
#     live claim reads `-`: silence is not a closed claim and not a verdict.
#
# Output is TOON by default because the reader is an agent; FORMAT=text is for
# a person and FORMAT=json is the whole model. One block per fleet host, in
# roster window order, and each host block carries its own state counts.
#
# Usage: fleetpane.sh
# Env: FORMAT=toon|json|text (default toon)
#      LIMIT= the xs page, 1-200 (default 200; the shim's scan cap is 2000)
#      XS_TURNS_URL= the shim (default the tailnet name; loopback is refused)
#      AGENT_TURNS_TOKEN= overrides the sops token
#
# Exit: 0 the whole report was read · 3 the roster is unreadable, so there is
#       no pane to report · 4 the ledger is unreadable, so the report prints
#       without claims · 2 bad input. A pane that is UNKNOWN, UNREAD, ABSENT or
#       MISSING is a reported state, never a failure.
set -uo pipefail

root=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
format=${FORMAT:-toon}
limit=${LIMIT:-200}
turns_url=${XS_TURNS_URL:-https://delphi.cloudforest-kardashev.ts.net:8449}

die() {
  printf 'fleetpane: %s\n' "$*" >&2
  exit 2
}

case $format in
toon | json | text) ;;
*) die "FORMAT must be toon, json or text: $format" ;;
esac
case $limit in
'' | *[!0-9]*) die "LIMIT must be a number 1-200: $limit" ;;
esac
[ "$limit" -ge 1 ] && [ "$limit" -le 200 ] || die "LIMIT must be between 1 and 200: $limit"

command -v jq >/dev/null || die "jq is not on PATH"
[ "$format" != toon ] || command -v toon >/dev/null ||
  die "toon is not on PATH; use FORMAT=json or FORMAT=text"

roster=$(cd "$root" && nix eval --json .#inventory.panes 2>/dev/null)
case $roster in
'{'*) ;;
*)
  printf 'fleetpane: cannot read .#inventory.panes (the flake eval failed; run `nix eval --json .#inventory.panes` to see why)\n' >&2
  exit 3
  ;;
esac

# pane-watch is the state witness and it never fails: its own UNKNOWN line is
# what an absent server reads like, and every local window then has no row.
watched=$(bash "$root/scripts/task/pane-watch.sh" 2>/dev/null) || watched=""

# `STATE: session:window.pane` → {"session:window": {state, note}}. A line
# whose target is not a pane (`UNKNOWN: no tmux server …`) names no window and
# is dropped here; a local window with no row is MISSING below.
states=$(printf '%s\n' "$watched" | awk '
  /^[A-Z]+: / {
    i = index($0, ": ")
    state = substr($0, 1, i - 1)
    rest = substr($0, i + 2)
    split(rest, word, " ")
    target = word[1]
    if (target !~ /:/ || target !~ /\./) next
    session = target; sub(/:.*/, "", session)
    window = target; sub(/^[^:]*:/, "", window); sub(/\..*$/, "", window)
    note = ""
    if (match(rest, /\([^)]*\)/)) note = substr(rest, RSTART + 1, RLENGTH - 2)
    printf "%s:%s\t%s\t%s\n", session, window, state, note
  }')

states_json=$(printf '%s\n' "$states" | jq -R -s '
  split("\n") | map(select(length > 0) | split("\t"))
  | map({key: .[0], value: {state: .[1], note: (.[2] // "")}})
  | from_entries') || die "the pane states did not parse; is jq intact?"

# The token comes from the environment when a caller already holds one, else
# from the sops plane through the one file allowed to spell its path.
token=${AGENT_TURNS_TOKEN:-}
if [ -z "$token" ]; then
  . "$root/scripts/task/lib/paths.sh"
  token=$(secret_get '["agent-turns-token"]') || token=""
fi
events='{"events":[]}'
note_exit=0
if [ -z "$token" ] || [ "${#token}" -lt 32 ]; then
  printf 'fleetpane: no agent-turns token (AGENT_TURNS_TOKEN, or the sops agent-turns-token) — the report prints without claims\n' >&2
  note_exit=4
else
  resp=$(curl -sS --max-time 15 -H "Authorization: Bearer $token" \
    "$turns_url/v1/events?limit=$limit" 2>/dev/null) || resp=""
  case $resp in
  '{'*) events=$resp ;;
  *)
    printf 'fleetpane: no answer from %s — check the MagicDNS name and that the shim is up\n' "$turns_url" >&2
    note_exit=4
    ;;
  esac
fi

# The three blobs can each outgrow a single argv entry: beyond 128 KiB one
# --argjson argument is E2BIG no matter how wide ARG_MAX is, and a 200-turn
# ledger page crosses that line on a busy day. They go to jq as files.
model_dir=$(mktemp -d)
trap 'rm -rf "$model_dir"' EXIT
printf '%s' "$roster" >"$model_dir/roster.json"
printf '%s' "$states_json" >"$model_dir/states.json"
printf '%s' "$events" >"$model_dir/events.json"

model=$(jq -nc \
  --slurpfile roster "$model_dir/roster.json" \
  --slurpfile states "$model_dir/states.json" \
  --slurpfile events "$model_dir/events.json" '
  def clip($n): if length > $n then .[0:$n] + "…" else . end;
  def kind: ((.outcome // "") | split(" ")[0] | split(":")[0]);
  ($roster[0]) as $roster | ($states[0]) as $states | ($events[0]) as $events |
  ($roster.session // "") as $session
  | ($events.events // []) as $ev
  | ($ev
     | reduce .[] as $e ({}; if has($e.subject // "") then . else . + {($e.subject // ""): $e} end)
     | [.[]]) as $newest
  | ($newest | map(select(kind as $k | $k == "in_progress" or $k == "blocked" or $k == "failed"))) as $open
  | ($open | sort_by(.ts // "") | reverse
     | reduce .[] as $e ({}; if has($e.source // "") then . else . + {($e.source // ""): $e} end)) as $claim
  | ($ev | sort_by(.ts // "") | reverse
     | reduce .[] as $e ({}; if has($e.source // "") then . else . + {($e.source // ""): $e} end)) as $last
  | [ ($roster.windows // [])[] as $w
      | ($w.agent // "") as $agent
      | ($session + ":" + (($w.window // 0) | tostring)) as $key
      | (if ($w.absent // false) then "ABSENT"
         elif ($w.local // false) then ($states[$key].state // "MISSING")
         else "UNREAD" end) as $state
      | {host: ($w.host // ""),
         window: ($w.window // 0),
         name: ($w.name // ""),
         agent: $agent,
         state: $state,
         claim: (if $state == "ABSENT" then "-"
                 else (($claim[$agent].subject // "-") | clip(70)) end),
         turn: (if $state == "ABSENT" then "-"
                else (($last[$agent]) as $t
                      | if $t == null then "-"
                        else (($t.ts // "")[11:16] + " " + ($t | kind)) end) end),
         note: (if $state == "ABSENT" then (($w.absent_reason // "") | clip(90))
                elif $state == "UNREAD" then "witness on \($w.host), not read from here"
                elif $state == "MISSING" then "declared in the roster, not open here"
                else ($states[$key].note // "") end)} ] as $panes
  | ([ $panes[].host ] | reduce .[] as $h ([]; if any(.[]; . == $h) then . else . + [$h] end)) as $hosts
  | {roster: ($roster.host // ""),
     hosts: [ $hosts[] as $h
       | ($panes | map(select(.host == $h))) as $p
       | {host: $h,
          here: (($roster.host // "") == $h),
          busy: ([$p[] | select(.state == "BUSY")] | length),
          idle: ([$p[] | select(.state == "IDLE")] | length),
          unknown: ([$p[] | select(.state == "UNKNOWN")] | length),
          missing: ([$p[] | select(.state == "MISSING")] | length),
          unread: ([$p[] | select(.state == "UNREAD")] | length),
          absent: ([$p[] | select(.state == "ABSENT")] | length),
          panes: ($p | map({window, name, agent, state, claim, turn, note}))}]}
') || die "the roster or the ledger did not render; is jq intact?"

case $format in
json) printf '%s\n' "$model" | jq -S . ;;
toon) printf '%s\n' "$model" | toon -e ;;
text)
  printf '%s\n' "$model" | jq -r '
    "roster \(.roster) · \(.hosts | length) hosts · \(([.hosts[].panes | length] | add) // 0) panes",
    (.hosts[]
      | "\(.host)\(if .here then " (here)" else "" end) — \(.panes | length) panes: \(.busy) busy, \(.idle) idle, \(.unknown) unknown, \(.missing) missing, \(.unread) unread, \(.absent) absent"),
    (.hosts[] as $h
      | $h.panes[]
      | "  \($h.host):\(.window) \(.state) \(.name) [\(.agent)] claim=\(.claim) turn=\(.turn)\(if .note != "" then " — \(.note)" else "" end)")'
  ;;
esac

[ "$note_exit" = 4 ] && exit 4
exit 0
