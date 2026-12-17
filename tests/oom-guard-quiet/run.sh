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
RUN_RC=0
RUN_INTERVAL=1
run() { # $1 = QUIET_WAIT seconds, remaining = guarded command
  local start end wait_s=$1
  shift
  start=$(date +%s%N)
  RUN_OUT=$(PRESSURE_DIR="$tmp/proc" QUIET_HEADROOM=20 QUIET_INTERVAL=1 QUIET_WAIT="$wait_s" \
    bash "$guard" --timeout 30 --interval "$RUN_INTERVAL" --label quiet-test -- "$@" 2>&1)
  RUN_RC=$?
  end=$(date +%s%N)
  RUN_MS=$(((end - start) / 1000000))
}
count() { printf '%s\n' "$RUN_OUT" | grep -c -- "$1" || true; }

# Room is already there: the wait must not cost anything, and the label prints
# `quiet window after 0s` because a wait nobody needed is still a measurement.
press 5 5
run 10 true
check "already quiet: no wait" "$(count 'quiet window after 0s')" "1"
check "already quiet: the command runs" "$(count 'quiet-test')" "1"
# Load-independent: a wait nobody needed is proved by the guard's own report, not
# by the process's wall clock. `checks:quick` runs its legs in parallel and
# stretched this same case from 291 ms alone to 10.6 s on 2 vCPU while the guard
# still logged `quiet window after 0s`, so any millisecond bound here measures the
# scheduler instead of the guard. No nonzero wait in the log is the rule: the
# guard broke out of its pre-flight on the first sample.
check "already quiet: it waited no interval (${RUN_MS}ms total)" \
  "$(count 'quiet window after [1-9]')" "0"

# Busy, then it clears: the gate must wait for the window instead of starting
# into the next kill, and must still run the command afterwards.
press 55 55
(sleep 2 && press 5 5) &
bg=$!
run 15 true
wait "$bg" 2>/dev/null || true
bg=""
check "busy then quiet: the gate waited" "$(count 'quiet window after [1-9]')" "1"
check "busy then quiet: the wait was real (${RUN_MS}ms)" \
  "$([ "$RUN_MS" -ge 2000 ] && echo waited || echo fast)" "waited"
check "busy then quiet: the command runs" "$(count 'quiet-test')" "1"

# Never quiet: the wait is bounded and the command still runs, so a saturated
# host degrades to the old behaviour instead of hanging the gate.
press 55 55
run 3 true
check "never quiet: the wait is bounded" "$(count 'no quiet window after')" "1"
check "never quiet: the command still runs" "$(count 'quiet-test')" "1"
# Same rule, the strict side: "gave up promptly" is the guard stopping at its own
# QUIET_WAIT (3 s), which it reports — the wall clock under a loaded host was
# 11.6 s for the same 3 s of waiting, so the clock cannot be the assertion.
check "never quiet: it gave up at its own bound" \
  "$(count 'no quiet window after 3s')" "1"

# A single sample above the limit is not a verdict: the 2026-12-02 sweep killed
# the gate at io 60.71/60.19 (baseline 55.19), 64.69/60.00 and 61.84/60.00, and
# the next poll read io 9.83 %. A graze that answers itself must not kill; one
# that is still there at the next sample must.
# The spike is shorter than one sampling interval, so no two samples can both
# land inside it: the case tests the rule (one sample is not a verdict) rather
# than a sampler racing a writer, and its verdict does not depend on the load.
RUN_INTERVAL=2
press 10 10
(sleep 2.2 && press 10 65 && sleep 1 && press 10 5) &
bg=$!
run 0 sleep 6
wait "$bg" 2>/dev/null || true
bg=""
RUN_INTERVAL=1
check "transient graze: the command survives (rc=$RUN_RC)" "$RUN_RC" "0"
check "transient graze: it was not killed" "$(count 'ABORTED')" "0"
check "transient graze: it did not trip the held rule" "$(count 'held for a full sample')" "0"

RUN_INTERVAL=2
press 10 10
: >"$tmp/out"
( PRESSURE_DIR="$tmp/proc" QUIET_HEADROOM=20 QUIET_INTERVAL=1 QUIET_WAIT=5 \
  bash "$guard" --timeout 90 --interval "$RUN_INTERVAL" --label quiet-test -- bash -c "touch $tmp/started; sleep 60" >"$tmp/out" 2>&1; echo $? >"$tmp/grc" ) &
gp=$!
# Ordering, not timing: pressure raised on a fixed offset races the guard's own
# startup under parallel load — the baseline is sampled once at startup, and a
# guard that reaches it after the raise reads the high pressure INTO its
# baseline, lifting the limit out of reach (rc=0, no verdict, the 2026-12-17
# parallel-gate failure). Neither the quiet-window line nor the process table is
# a tight enough barrier: the baseline capture trails the line by several
# command substitutions, and the guard's own argv carries whatever marker the
# command does. The command touching its sentinel file is the exact barrier —
# it runs only after the baseline is locked in — so the raise waits on the file.
while [ ! -e "$tmp/started" ]; do
  [ ! -s "$tmp/grc" ] || break
  sleep 0.1
done
press 10 65
# Wait on the guard itself, not on the marker under a fixed deadline: the 20 s
# poll flaked under parallel load (3 s of guard waiting cost 11.6 s of wall
# here), and the verdict is the process exit, so the rc file is what the
# deadline watches. The same inflation eats the guard's own sampling budget —
# the verdict needs two samples a full interval apart, and at the observed
# inflation --timeout 30 expired before the second sample (rc=124, no marker),
# so the guard gets --timeout 90 and the wait is generous over that. In the
# common case the kill lands in seconds; the timeouts only bound the
# pathological run.
deadline=$((SECONDS + 120))
while [ ! -s "$tmp/grc" ]; do
  [ "$SECONDS" -lt "$deadline" ] || { echo "FAIL: guard did not exit within 120s" >&2; kill "$gp" 2>/dev/null || true; exit 1; }
  sleep 0.1
done
RUN_RC=0
wait "$gp" 2>/dev/null || true
RUN_RC=$(cat "$tmp/grc")
RUN_OUT="$(cat "$tmp/out")"
check "sustained graze: it still kills (rc=$RUN_RC)" "$RUN_RC" "2"
check "sustained graze: it held for a full sample" "$(count 'held for a full sample')" "1"
RUN_INTERVAL=1

[ "$fail" -eq 0 ] && echo "oom-guard-quiet:test: all cases pass"
exit "$fail"
