#!/usr/bin/env bash
# Fixture for scripts/task/ops-health.sh — the gate says ok only while the
# sentinel keeps writing.
#
# Every case drives temp files through the env knobs the script documents, so
# the real verdict on this host is never read and never rewritten: a fresh `ok`
# passes, an `ok` older than the ceiling fails and says how old, a caller can
# move the ceiling, a degraded verdict prints the reasons from status.json, and
# a missing file is a failure rather than an empty pass.
#
# The push half has two shapes, and both are driven here: the
# OPS_HEALTH_PUSH_PROBE seam forces a verdict, and a stub `systemctl` on PATH
# answers the four questions the gate reads when a user bus is present, so a
# fresh trigger, an `n/a` trigger judged by its arming time, and an inactive
# timer are each proven through the branch a session shell actually takes.
#
# Coverage is asserted both ways: a case listed in EXPECTED that no longer runs
# fails, and so does a case that runs without being listed.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/ops-health.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/no-push-units"

# The gate's real push branch shells out to `systemctl`; PATH points at this
# stub for those cases. Each answer is a fact the gate turns into a verdict:
# is-active rc, the service Result, the timer's last trigger and its arming
# time, all in systemd's own timestamp format (which `date -d` must parse).
make_systemctl() { # DIR ACTIVE-RC RESULT LAST-TRIGGER ACTIVE-ENTER
  mkdir -p "$1"
  cat >"$1/systemctl" <<STUB
#!/usr/bin/env bash
case "\$*" in
  "--user show-environment") exit 0 ;;
  *is-active*) exit $2 ;;
  *"fleet-sentinel-push.service -p Result --value"*) printf '%s\n' "$3" ;;
  *"fleet-sentinel-push.timer -p LastTriggerUSec --value"*) printf '%s\n' "$4" ;;
  *"fleet-sentinel-push.timer -p ActiveEnterTimestamp --value"*) printf '%s\n' "$5" ;;
  *) exit 1 ;;
esac
STUB
  chmod +x "$1/systemctl"
}

for cmd in bash stat jq; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "fixture: $cmd is required" >&2
    exit 2
  }
done
[ -f "$gate" ] || {
  echo "fixture: $gate is missing" >&2
  exit 2
}

EXPECTED=(
  "a fresh ok passes and reports its age"
  "an ok older than the ceiling fails as stale"
  "the ceiling can be moved by the caller"
  "a degraded verdict prints its reasons"
  "a missing verdict is a failure"
  "a fresh push-shape passes without a file"
  "a stale push-shape fails"
  "a failed push run degrades a fresh timer"
  "a malformed probe epoch fails as stale, never crashes"
  "a timer armed with no run yet is not due, not stale"
  "a timer armed past the ceiling with no run is stale"
  "a trigger with no recorded result is not success"
  "a push host without a user bus is not-applicable, not red"
  "a nonsense ceiling is refused"
  "the real push branch reads a fresh trigger from systemctl"
  "an n/a trigger is judged by systemctl's arming time"
  "an inactive push timer is red though its timer file is present"
  "a failing live user unit degrades a fresh ok"
  "a clean live user unit keeps a fresh ok green"
)

ran=()
failed=0
code=0
out=""

run_gate() {
  local case=$1
  shift
  ran+=("$case")
  code=0
  probe_env=("OPS_HEALTH_PUSH_PROBE=${PUSH_PROBE:-off}")
  # "absent" leaves the seam unset, so the gate takes its real disk-and-bus
  # path instead of the forced probe.
  if [ "${PUSH_PROBE:-}" = absent ]; then
    probe_env=()
  fi
  out=$(env OPS_HEALTH_FILE="$work/health.txt" OPS_HEALTH_STATUS="$work/status.json" \
    OPS_HEALTH_LIVE_UNITS="$work/no-units" \
    OPS_HEALTH_PUSH_UNIT_DIR="${PUSH_UNIT_DIR:-$work/no-push-units}" \
    PATH="${CASE_PATH:-$PATH}" \
    ${probe_env[@]+"${probe_env[@]}"} "$@" bash "$gate" 2>&1) || code=$?
}

fail() {
  printf 'FAIL %s: %s\n' "$1" "$2" >&2
  [ -n "${out:-}" ] && printf '  output: %s\n' "$(printf '%s' "$out" | head -c 300)" >&2
  failed=1
}

printf 'ok\n' >"$work/health.txt"
printf '{"state":"ok","reasons":[]}\n' >"$work/status.json"

case="a fresh ok passes and reports its age"
run_gate "$case"
if [ "$code" != 0 ] || ! grep -q "sentinel: ok (0m ago)" <<<"$out" ; then
  fail "$case" "exit $code"
fi

case="an ok older than the ceiling fails as stale"
printf 'ok\n' >"$work/health.txt"
touch -d "2 hours ago" "$work/health.txt"
run_gate "$case"
if [ "$code" != 1 ] || ! grep -q "stale" <<<"$out" ; then
  fail "$case" "exit $code, expected 1 with stale"
fi

case="the ceiling can be moved by the caller"
run_gate "$case" OPS_HEALTH_MAX_AGE_MIN=180
if [ "$code" != 0 ] || ! grep -q "sentinel: ok (120m ago)" <<<"$out" ; then
  fail "$case" "exit $code, expected 0 at a 180m ceiling"
fi

case="a degraded verdict prints its reasons"
printf 'degraded\n' >"$work/health.txt"
printf '{"state":"degraded","reasons":["disk 94%% on /","psi full 12%%"]}\n' >"$work/status.json"
run_gate "$case"
if [ "$code" != 1 ]; then
  fail "$case" "exit $code, expected 1"
elif ! grep -q "disk 94% on /" <<<"$out" ; then
  fail "$case" "reasons are missing from the output"
elif ! grep -q "psi full 12%" <<<"$out" ; then
  fail "$case" "the second reason is missing from the output"
fi

case="a missing verdict is a failure"
rm -f "$work/health.txt"
run_gate "$case"
if [ "$code" != 1 ] || ! grep -q "no health file" <<<"$out" ; then
  fail "$case" "exit $code, expected 1 naming the missing file"
fi

case="a fresh push-shape passes without a file"
rm -f "$work/health.txt"
PUSH_PROBE="active|success|$(date +%s)" run_gate "$case"
unset PUSH_PROBE
if [ "$code" != 0 ] || ! grep -q "ok via push-shape" <<<"$out" ; then
  fail "$case" "exit $code, expected 0 with push-shape ok"
fi

case="a stale push-shape fails"
PUSH_PROBE="active|success|$(date -d '2 hours ago' +%s)" run_gate "$case"
unset PUSH_PROBE
if [ "$code" != 1 ] || ! grep -q "push-shape stale" <<<"$out" ; then
  fail "$case" "exit $code, expected 1 with push-shape stale"
fi

case="a failed push run degrades a fresh timer"
PUSH_PROBE="active|failed|$(date +%s)" run_gate "$case"
unset PUSH_PROBE
if [ "$code" != 1 ] || ! grep -q "push-shape degraded" <<<"$out" ; then
  fail "$case" "exit $code, expected 1 with push-shape degraded"
fi

case="a malformed probe epoch fails as stale, never crashes"
PUSH_PROBE="active|success" run_gate "$case"
unset PUSH_PROBE
if [ "$code" != 1 ] || ! grep -q "push-shape stale" <<<"$out" || grep -q "unbound variable" <<<"$out" ; then
  fail "$case" "exit $code, expected 1 stale without a crash"
fi

case="a timer armed with no run yet is not due, not stale"
rm -f "$work/health.txt"
PUSH_PROBE="active|||$(date +%s)" run_gate "$case"
unset PUSH_PROBE
if [ "$code" != 0 ] || ! grep -q "not due yet" <<<"$out" ; then
  fail "$case" "exit $code, expected 0 with a not-due notice"
fi

case="a timer armed past the ceiling with no run is stale"
rm -f "$work/health.txt"
PUSH_PROBE="active|||$(date -d '2 hours ago' +%s)" run_gate "$case"
unset PUSH_PROBE
if [ "$code" != 1 ] || ! grep -q "has never fired" <<<"$out" ; then
  fail "$case" "exit $code, expected 1 naming the timer that never fired"
fi

case="a trigger with no recorded result is not success"
rm -f "$work/health.txt"
PUSH_PROBE="active||$(date +%s)" run_gate "$case"
unset PUSH_PROBE
if [ "$code" != 1 ] || ! grep -q "no verdict" <<<"$out" ; then
  fail "$case" "exit $code, expected 1 naming the missing result"
fi

case="a push host without a user bus is not-applicable, not red"
mkdir -p "$work/push-units"
: >"$work/push-units/fleet-sentinel-push.timer"
rm -f "$work/health.txt"
PUSH_PROBE=absent run_gate "$case" OPS_HEALTH_PUSH_UNIT_DIR="$work/push-units" \
  DBUS_SESSION_BUS_ADDRESS="unix:path=$work/no-such-bus" XDG_RUNTIME_DIR="$work/no-runtime"
if [ "$code" != 0 ] || ! grep -q "not applicable" <<<"$out" ; then
  fail "$case" "exit $code, expected 0 with not-applicable"
fi

# The real branch: a user bus answers, so the gate asks systemctl instead of
# reading the probe seam. A healthy loop must stay green from a fresh trigger
# alone, and the two ways a push loop stops must each stay red.
push_units="$work/push-units"
mkdir -p "$push_units"
: >"$push_units/fleet-sentinel-push.timer"
fresh=$(date -d '1 min ago' '+%a %Y-%m-%d %H:%M:%S %Z')
armed=$(date -d '2 days ago' '+%a %Y-%m-%d %H:%M:%S %Z')

case="the real push branch reads a fresh trigger from systemctl"
make_systemctl "$work/bin-fresh" 0 success "$fresh" "$armed"
rm -f "$work/health.txt"
PUSH_PROBE=absent PUSH_UNIT_DIR="$push_units" CASE_PATH="$work/bin-fresh:$PATH" run_gate "$case"
if [ "$code" != 0 ] || ! grep -q "ok via push-shape (last push 1m ago, result success)" <<<"$out" ; then
  fail "$case" "exit $code, expected 0 from a 1m trigger"
fi

case="an n/a trigger is judged by systemctl's arming time"
make_systemctl "$work/bin-na" 0 success n/a "$armed"
rm -f "$work/health.txt"
PUSH_PROBE=absent PUSH_UNIT_DIR="$push_units" CASE_PATH="$work/bin-na:$PATH" run_gate "$case"
if [ "$code" != 1 ] || ! grep -q "has never fired" <<<"$out" ; then
  fail "$case" "exit $code, expected 1 naming the timer that never fired"
fi

case="an inactive push timer is red though its timer file is present"
make_systemctl "$work/bin-idle" 1 success "$fresh" "$armed"
rm -f "$work/health.txt"
PUSH_PROBE=absent PUSH_UNIT_DIR="$push_units" CASE_PATH="$work/bin-idle:$PATH" run_gate "$case"
if [ "$code" != 1 ] || ! grep -q "installed but not active" <<<"$out" ; then
  fail "$case" "exit $code, expected 1 naming the inactive timer"
fi

case="a nonsense ceiling is refused"
printf 'ok\n' >"$work/health.txt"
run_gate "$case" OPS_HEALTH_MAX_AGE_MIN=soon
if [ "$code" != 2 ] || ! grep -q "whole number" <<<"$out" ; then
  fail "$case" "exit $code, expected 2"
fi

live_units="$work/live-units"
mkdir -p "$live_units"
shell_path=$(command -v bash)
cat >"$live_units/vdirsyncer.service" <<SERVICE
[Unit]
Description=vdirsyncer synchronization

[Service]
Type=oneshot
ExecStart=$shell_path -c '
  exit 0
'
SERVICE

printf 'ok\n' >"$work/health.txt"
case="a failing live user unit degrades a fresh ok"
run_gate "$case" OPS_HEALTH_LIVE_UNITS="$live_units"
if [ "$code" != 1 ] || ! grep -q 'FAIL vdirsyncer.service' <<<"$out" || ! grep -q 'activated user units are degraded' <<<"$out"; then
  fail "$case" "exit $code, expected live parse failure"
fi

cat >"$live_units/vdirsyncer.service" <<SERVICE
[Unit]
Description=vdirsyncer synchronization

[Service]
Type=oneshot
ExecStart=$shell_path -c 'exit 0'
SERVICE
case="a clean live user unit keeps a fresh ok green"
run_gate "$case" OPS_HEALTH_LIVE_UNITS="$live_units"
if [ "$code" != 0 ] || ! grep -q 'hm-unit-gate\[live\]' <<<"$out"; then
  fail "$case" "exit $code, expected live units to pass"
fi

for case in "${EXPECTED[@]}"; do
  seen=0
  for ran_case in "${ran[@]}"; do
    [ "$ran_case" = "$case" ] && seen=1
  done
  [ "$seen" = 1 ] || fail "$case" "listed in EXPECTED but never ran"
done
for ran_case in "${ran[@]}"; do
  seen=0
  for case in "${EXPECTED[@]}"; do
    [ "$ran_case" = "$case" ] && seen=1
  done
  [ "$seen" = 1 ] || fail "$ran_case" "ran but is not in EXPECTED"
done

if [ "$failed" != 0 ]; then
  echo "ops-health: fixture failed" >&2
  exit 1
fi
printf 'ok   ops-health: %d cases\n' "${#EXPECTED[@]}"
