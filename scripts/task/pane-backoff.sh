#!/usr/bin/env bash
# pane-backoff — systemd-style escalating backoff for agent panes.
#
# Each pane keeps its own backoff level. Every time the steward ACTS on a pane
# that still needs attention (nudge, brief, modal resolution), the level climbs
# one rung and the wait before the next action grows. The moment the pane goes
# BUSY, its level resets to zero. This is the systemd RestartSec pattern: a
# repeatedly-unresponsive unit is tried less often, a healthy one is immediate.
#
# Ladder (Fibonacci multipliers on the previous wait): 30s -> 60s (x2) ->
# 180s/3min (x3) -> 900s/15min (x5), capped at 900s.
#
# Usage:
#   pane-backoff.sh due PANE        # exit 0 = act now, 1 = still waiting; prints remaining
#   pane-backoff.sh act PANE        # record an action, escalate one rung
#   pane-backoff.sh reset PANE      # pane went BUSY — clear its backoff
#   pane-backoff.sh status          # all panes: level, wait, remaining
#   pane-backoff.sh reset-all       # clear everything
#
# Env: PANE_BACKOFF_STATE (default ~/.local/state/agent-panes/backoff.json)
set -euo pipefail

STATE=${PANE_BACKOFF_STATE:-$HOME/.local/state/agent-panes/backoff.json}
RINGS=(30 60 180 900)
MAX=$(( ${#RINGS[@]} - 1 ))

mkdir -p "$(dirname "$STATE")"

die() { printf 'pane-backoff: %s\n' "$*" >&2; exit 2; }
command -v jq >/dev/null || die "jq is not on PATH"

write_state() {
  local tmp
  tmp=$(mktemp "${STATE}.XXXXXX")
  cat > "$tmp"
  mv -f "$tmp" "$STATE"
}

state_locked=0
lock_state() {
  [ "$state_locked" = 0 ] || return 0
  command -v flock >/dev/null || die "flock is not on PATH"
  exec 8>"${STATE}.lock"
  flock -w 30 8 || die "another backoff update holds ${STATE}.lock"
  state_locked=1
}

if [ ! -f "$STATE" ]; then
  lock_state
  [ -f "$STATE" ] || printf '{}\n' | write_state
fi

migration_needed() {
  jq -e '(keys | map(select(contains("."))) | length) > 0' "$STATE" >/dev/null
}

# One-time migration: fold any `session:window.pane` keys into `session:window`,
# keeping the HIGHER level so a pane cannot evade its backoff by the rename. A
# read-only operation must not rewrite a state file that needs no migration.
if migration_needed; then
  lock_state
  if migration_needed; then
    jq 'reduce keys[] as $k (.;
      if ($k | contains(".")) then
        ($k | split(".")[0]) as $base |
        (.[$k].level // 0) as $lvl |
        (.[$base].level // 0) as $blvl |
        (if $blvl >= $lvl then .[$base] else .[$k] end) as $keep |
        .[$base] = $keep | del(.[$k])
      else . end
    )' "$STATE" | write_state
  fi
fi

level_of() { jq -r --arg p "$1" '.[$p].level // 0' "$STATE"; }
last_of()  { jq -r --arg p "$1" '.[$p].last // 0' "$STATE"; }
wait_for() { printf '%s' "${RINGS[$1]}"; }

now=$(date +%s)
op=${1:-status}
pane=${2:-}

# Normalize: pane-watch emits `session:window.pane`, tmux targets use
# `session:window`. Both name the same pane and must share ONE backoff state.
normalize() { printf '%s' "${1%%.*}"; }
pane=$(normalize "$pane")

case "$op" in
  due)
    [ -n "$pane" ] || die "usage: due PANE"
    lvl=$(level_of "$pane")
    last=$(last_of "$pane")
    wait=$(wait_for "$lvl")
    elapsed=$(( now - last ))
    if [ "$elapsed" -ge "$wait" ]; then
      printf 'due\n'
      exit 0
    fi
    printf 'wait %ss\n' "$(( wait - elapsed ))"
    exit 1
    ;;
  act)
    [ -n "$pane" ] || die "usage: act PANE"
    lock_state
    lvl=$(level_of "$pane")
    next=$(( lvl + 1 ))
    [ "$next" -le "$MAX" ] || next=$MAX
    jq --arg p "$pane" --argjson l "$next" --argjson t "$now" \
      '.[$p] = {level: $l, last: $t}' "$STATE" | write_state
    printf '%s level=%s wait=%ss\n' "$pane" "$next" "$(wait_for "$next")"
    ;;
  reset)
    [ -n "$pane" ] || die "usage: reset PANE"
    lock_state
    jq --arg p "$pane" 'del(.[$p])' "$STATE" | write_state
    printf '%s reset\n' "$pane"
    ;;
  reset-all)
    lock_state
    printf '{}\n' | write_state
    printf 'all reset\n'
    ;;
  status)
    jq -r --argjson n "$now" '
      to_entries[] |
      [ .key, (.value.level|tostring),
        ([30,60,180,900][.value.level] | tostring),
        (([30,60,180,900][.value.level]) - ($n - .value.last) | tostring)
      ] | @tsv' "$STATE" |
      while IFS=$'\t' read -r p lvl wait rem; do
        [ "$rem" -le 0 ] && rem=0
        printf '%-18s level=%s wait=%ss remaining=%ss\n' "$p" "$lvl" "$wait" "$rem"
      done
    ;;
  *) die "usage: pane-backoff.sh due|act|reset|reset-all|status [PANE]" ;;
esac
