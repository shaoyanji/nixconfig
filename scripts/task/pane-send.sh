#!/usr/bin/env bash
# pane-send — a state-gated pane nudge: look first, send only into an IDLE pane,
# then prove the pane started a turn.
#
# pane-nudge.sh types blind: C-u, paste, Enter, no state check. This wrapper puts
# the classifier in front (pane-watch.sh, read-only, so classification is not
# duplicated) and a confirmation behind. Skill: .agents/skills/tmux-panes.
#
# Usage: pane-send.sh TARGET=<session>:<window>[.<pane>] SUBJECT=<repo>:<id> \
#          [CLAIM=<path>] ACTION=<one line>
#   PANE_SEND_CONFIRM_SECS  seconds to wait for a working line (default 20)
# Exit: 0 sent and confirmed · 1 tmux/target problem · 2 bad input
#       3 refused, pane not IDLE · 4 wrong host (roster guard) · 5 session detached
#       6 sent but no working line appeared (not confirmed).
# Side effects: keystrokes into the target pane only. The detached check exists
# because a paste into a detached session is dropped without an error.
set -uo pipefail

die() { printf 'pane-send: %s\n' "$*" >&2; exit "${2:-2}"; }
command -v tmux >/dev/null || die "tmux is not on PATH" 1

here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
target=${TARGET:-}
[ -n "$target" ] || die "TARGET=<session>:<window> is required"
[ -n "${SUBJECT:-}" ] || die "SUBJECT=<repo>:<id> is required"
[ -n "${ACTION:-}" ] || die "ACTION=<one line> is required"
case "$target" in *:*) ;; *) die "TARGET must look like session:window" ;; esac

session=${target%%:*}
window=${target#*:}
window=${window%%.*}

confirm_secs=${PANE_SEND_CONFIRM_SECS:-20}
case "$confirm_secs" in '' | *[!0-9]*) die "PANE_SEND_CONFIRM_SECS must be a whole number" ;; esac

# One classifier line for the target, e.g. `IDLE: agents:1.0`. STRICT=1 makes
# pane-watch stop (exit 4) when this is not the roster host.
classify() {
  local out rc
  out=$(PANE_WATCH_READONLY=1 STRICT=1 bash "$here/pane-watch.sh" 2>/dev/null) && rc=0 || rc=$?
  [ "$rc" = 0 ] || return "$rc"
  awk -v t="$session:$window" '
    { split($0, a, ": "); tg = a[2]; sub(/ .*/, "", tg) }
    tg == t || index(tg, t ".") == 1 { print a[1]; exit }' <<<"$out"
}

state=$(classify) && rc=0 || rc=$?
[ "$rc" != 4 ] || die "this host is not the roster host in inventory.toml [panes]; run it there" 4
[ "$rc" = 0 ] || die "classifier failed (exit $rc)" 1
[ -n "$state" ] || die "no pane at $session:$window (task agents:tmux to list them)" 1
[ "$state" = IDLE ] || die "refused: $session:$window is $state, only IDLE takes a nudge (BUSY: wait; MODAL: operator answers; RELEASED/DEAD/SKIP: not drivable)" 3

attached=$(tmux display-message -p -t "$session:" '#{session_attached}' 2>/dev/null || true)
[ -n "$attached" ] || die "cannot read session_attached for $session" 1
[ "$attached" != 0 ] || die "refused: session $session is detached and a detached session silently drops pastes; attach it first" 5

TARGET="$session:$window" SUBJECT="$SUBJECT" CLAIM="${CLAIM:-}" ACTION="$ACTION" \
  bash "$here/pane-nudge.sh" || exit $?

waited=0
while [ "$waited" -lt "$confirm_secs" ]; do
  sleep 2
  waited=$((waited + 2))
  [ "$(classify || true)" = BUSY ] && {
    printf 'pane-send: confirmed, %s:%s is working\n' "$session" "$window"
    exit 0
  }
done
die "not confirmed: no working line at $session:$window after ${confirm_secs}s; a fresh working line is the only proof of submission, read the pane (task agents:tmux:show) before resending" 6
