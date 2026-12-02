#!/usr/bin/env bash
# pane-backoff — the telescoping poll cadence for agent panes.
#
# A pane that is WORKING is polled less and less often; the moment it is IDLE its
# cadence snaps back to the bottom rung. The ladder is the Fibonacci sequence in
# units of 30 s and it telescopes indefinitely, no cap:
#
#   level  1   2   3   4    5    6     7     8      9      10
#   wait   30  60  90  150  240  390   630   1020   1650   2670  (seconds)
#
# 30 s, 60 s, 90 s, 150 s, 240 s, then 13x30 (the sequence's 13, not 11), 21x30 ...
#
# Each pane keeps its own level in one shared state file, so two stewards cannot
# drift apart. Reading is lock-free when no migration is needed; every write takes
# the file lock.
#
# Usage:
#   pane-backoff.sh tick PANE busy|idle   # record state: idle resets to 30 s, busy climbs
#   pane-backoff.sh wait PANE             # sleep this pane's current cadence, then print it
#   pane-backoff.sh due PANE              # exit 0 = act now, 1 = still waiting
#   pane-backoff.sh act PANE              # climb one rung after acting on a busy pane
#   pane-backoff.sh reset PANE            # pane is IDLE — back to 30 s
#   pane-backoff.sh status                # all panes: level, wait, remaining
#   pane-backoff.sh reset-all
#
# Env: PANE_BACKOFF_STATE (default ~/.local/state/agent-panes/backoff.json)
set -euo pipefail

STATE=${PANE_BACKOFF_STATE:-$HOME/.local/state/agent-panes/backoff.json}
BASE=30

mkdir -p "$(dirname "$STATE")"

die() { printf 'pane-backoff: %s\n' "$*" >&2; exit 2; }
command -v jq >/dev/null || die "jq is not on PATH"

# fib_at n -> 1,2,3,5,8,13,21,34,... (the sequence without its duplicate 1)
fib_at() {
  local n=$1 a=1 b=2 i
  [ "$n" -le 1 ] && { printf '1'; return 0; }
  for ((i = 1; i < n; i++)); do
    local c=$((a + b)); a=$b; b=$c
  done
  printf '%s' "$a"
}

wait_for() { printf '%s' $((BASE * $(fib_at "$1"))); }

write_state() {
  local tmp
  tmp=$(mktemp "${STATE}.XXXXXX")
  cat >"$tmp"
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
# keeping the HIGHER level so a pane cannot evade its cadence by the rename. A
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
last_of() { jq -r --arg p "$1" '.[$p].last // 0' "$STATE"; }

now=$(date +%s)
op=${1:-status}
pane=${2:-}

# Normalize: pane-watch emits `session:window.pane`, tmux targets use
# `session:window`. Both name the same pane and must share ONE cadence state.
normalize() { printf '%s' "${1%%.*}"; }
pane=$(normalize "$pane")

case "$op" in
  tick)
    [ -n "$pane" ] || die "usage: tick PANE busy|idle"
    state=${3:-}
    case "$state" in
      busy) op=act ;;
      idle) op=reset ;;
      *) die "tick: state must be busy or idle, got '${state}'" ;;
    esac
    ;;
esac

case "$op" in
  due)
    [ -n "$pane" ] || die "usage: due PANE"
    lvl=$(level_of "$pane")
    last=$(last_of "$pane")
    wait=$(wait_for "$lvl")
    elapsed=$((now - last))
    if [ "$elapsed" -ge "$wait" ]; then
      printf 'due\n'
      exit 0
    fi
    printf 'wait %ss\n' "$((wait - elapsed))"
    exit 1
    ;;
  wait)
    [ -n "$pane" ] || die "usage: wait PANE"
    lvl=$(level_of "$pane")
    wait=$(wait_for "$lvl")
    sleep "$wait"
    printf '%s level=%s slept=%ss\n' "$pane" "$lvl" "$wait"
    exit 0
    ;;
  act)
    [ -n "$pane" ] || die "usage: act PANE"
    lock_state
    lvl=$(level_of "$pane")
    next=$((lvl + 1))
    jq --arg p "$pane" --argjson l "$next" --argjson t "$now" \
      '.[$p] = {level: $l, last: $t}' "$STATE" | write_state
    printf '%s level=%s wait=%ss\n' "$pane" "$next" "$(wait_for "$next")"
    ;;
  reset)
    [ -n "$pane" ] || die "usage: reset PANE"
    lock_state
    jq --arg p "$pane" 'del(.[$p])' "$STATE" | write_state
    printf '%s reset wait=%ss\n' "$pane" "$(wait_for 0)"
    ;;
  reset-all)
    lock_state
    printf '{}\n' | write_state
    printf 'all reset\n'
    ;;
  status)
    jq -r 'to_entries[] | [.key, (.value.level|tostring), (.value.last|tostring)] | @tsv' "$STATE" |
      while IFS=$'\t' read -r p lvl last; do
        wait=$(wait_for "$lvl")
        rem=$((wait - (now - last)))
        [ "$rem" -le 0 ] && rem=0
        printf '%-18s level=%s wait=%ss remaining=%ss\n' "$p" "$lvl" "$wait" "$rem"
      done
    ;;
  *) die "usage: pane-backoff.sh tick|wait|due|act|reset|reset-all|status [PANE] [busy|idle]" ;;
esac