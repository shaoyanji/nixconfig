#!/usr/bin/env bash
# Regression fixture for oom-guard's pre-flight quiet window.
#
# frieren's spindle sits at io full avg10 44-71 % from unrelated store-wide work
# for hours (2026-11-02: a 68-minute nix-collect-garbage scan plus an
# image-daily publish writing ~130 MiB), and the gate's own build leg adds ~26
# points over 220 s. Started in that ambient, `checks:host frieren` crossed the
# 60 % ceiling and was killed six times with no assertion failure. The guard now
# waits for room first — bounded by QUIET_WAIT — and the thresholds below do not
# move: this proves the wait, not a weakened protection.
#
# The pressure files are overridden through PRESSURE_DIR, so the wait runs against
# a known sequence instead of whatever the host happens to be doing.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
guard="$repo/scripts/task/oom-guard.sh"

[ -r "$guard" ] || { echo "fixture: no $guard" >&2; exit 2; }

tmp="$(mktemp -d)"
bg=""
# Invoked indirectly, through the EXIT trap below.
# shellcheck disable=SC2329
cleanup() {
  [ -n "$bg" ] && kill "$bg" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT
mkdir -p "$tmp/proc"

press() { # $1 = memory full avg10, $2 = io full avg10
  printf 'some avg10=%s avg60=0.00 avg300=0.00 total=1\nfull avg10=%s avg60=0.00 avg300=0.00 total=1\n' "$1" "$1" >"$tmp/proc/memory"
  printf 'some avg10=%s avg60=0.00 avg300=0.00 total=1\nfull avg10=%s avg60=0.00 avg300=0.00 total=1\n' "$2" "$2" >"$tmp/proc/io"
}

fail=0
check() { # label, actual, expected
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1: got '$2' want '$3'"
    fail=1
  fi
}

RUN_OUT=""
RUN_MS=0
run() { # $1 = QUIET_WAIT seconds
  local start end
  start=$(date +%s%N)
  RUN_OUT=$(PRESSURE_DIR="$tmp/proc" QUIET_HEADROOM=20 QUIET_INTERVAL=1 QUIET_WAIT="$1" \
    bash "$guard" --timeout 30 --label quiet-test -- true 2>&1)
  end=$(date +%s%N)
  RUN_MS=$(((end - start) / 1000000))
}
count() { printf '%s\n' "$RUN_OUT" | grep -c -- "$1" || true; }

# Room is already there: the wait must not cost anything, and the label prints
# `quiet window after 0s` because a wait nobody needed is still a measurement.
press 5 5
run 10
check "already quiet: no wait" "$(count 'quiet window after 0s')" "1"
check "already quiet: the command runs" "$(count 'quiet-test')" "1"
check "already quiet: the run is not slowed (${RUN_MS}ms)" \
  "$([ "$RUN_MS" -lt 1500 ] && echo fast || echo slow)" "fast"

# Busy, then it clears: the gate must wait for the window instead of starting
# into the next kill, and must still run the command afterwards.
press 55 55
(sleep 2 && press 5 5) &
bg=$!
run 15
wait "$bg" 2>/dev/null || true
bg=""
check "busy then quiet: the gate waited" "$(count 'quiet window after [1-9]')" "1"
check "busy then quiet: the wait was real (${RUN_MS}ms)" \
  "$([ "$RUN_MS" -ge 2000 ] && echo waited || echo fast)" "waited"
check "busy then quiet: the command runs" "$(count 'quiet-test')" "1"

# Never quiet: the wait is bounded and the command still runs, so a saturated
# host degrades to the old behaviour instead of hanging the gate.
press 55 55
run 3
check "never quiet: the wait is bounded" "$(count 'no quiet window after')" "1"
check "never quiet: the command still runs" "$(count 'quiet-test')" "1"
check "never quiet: it gives up promptly (${RUN_MS}ms)" \
  "$([ "$RUN_MS" -lt 8000 ] && echo bounded || echo slow)" "bounded"

[ "$fail" -eq 0 ] && echo "oom-guard-quiet:test: all cases pass"
exit "$fail"
