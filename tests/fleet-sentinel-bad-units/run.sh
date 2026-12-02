#!/usr/bin/env bash
# Regression fixture for the fleet-sentinel bad-setting verdict.
#
# A unit whose unit file systemd rejects is `bad-setting`, not `failed`: it never
# starts, so `list-units --state=failed` cannot name it and `show -p Result`
# answers empty. One sat that way for 8 h on delphi (vdirsyncer.service, an
# ExecStart that broke its quoting across lines) while status.json said `ok`.
#
# The shipped scan and state rule are sourced from the module, not re-implemented
# here, so this proves the code the collector embeds. Against a stubbed systemd:
# the reason must fire, an ignore list must retire a unit that cannot load by
# design, a clean host must stay `ok`, and the collector must actually call it.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
lib="$repo/modules/services/fleet-sentinel-verdict.sh"
mod="$repo/modules/services/fleet-sentinel.nix"

[ -r "$lib" ] || { echo "fixture: no $lib" >&2; exit 2; }
[ -r "$mod" ] || { echo "fixture: no $mod" >&2; exit 2; }
command -v timeout >/dev/null || { echo "fixture: no timeout" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"

# The collector's only unit queries are these two list-units calls, so anything
# else is a fixture bug rather than a silently empty answer.
cat >"$tmp/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
[ "${STUB_CLEAN:-0}" = "1" ] && exit 0
case "$*" in
  *" -M devji@.host list-units"*)
    printf '%s\n' \
      'vdirsyncer.service    bad-setting inactive dead vdirsyncer calendar&contacts synchronization' \
      'noisy.service         bad-setting inactive dead a unit that cannot load by design'
    ;;
  *"list-units"*)
    printf '%s\n' \
      'stale-thing.service   bad-setting inactive dead a unit that cannot load by design' \
      'broken-thing.service  bad-setting inactive dead unit file systemd cannot load'
    ;;
  *)
    echo "stub systemctl: unexpected query: $*" >&2
    exit 1
    ;;
esac
STUB
cat >"$tmp/bin/loginctl" <<'STUB'
#!/usr/bin/env bash
printf ' 1000 devji devji seat0\n'
STUB
chmod +x "$tmp/bin/systemctl" "$tmp/bin/loginctl"
PATH="$tmp/bin:$PATH"
export PATH

# shellcheck source=/dev/null
. "$lib"

# The collector's own wrapper, so the fixture goes through the same call path.
sctl() { timeout 10 systemctl "$@"; }

fail=0
check() { # label, actual, expected
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1: got '$2' want '$3'"
    fail=1
  fi
}

# Not a command substitution: the scan appends to the caller's arrays, and a
# subshell would take them with it.
run_verdict() { # $1 = user-units flag, $2 = ignore list
  BAD_UNITS=()
  REASONS=()
  IGNORE_UNITS="$2"
  FLEET_SENTINEL_USER_UNITS="$1"
  collect_bad_setting_verdict
  BAD_OUT="${BAD_UNITS[*]:-}"
  REASONS_OUT="${REASONS[*]:-}"
}

run_verdict 0 'stale-thing.service'
check "system manager: unloadable unit named, ignore list honoured" \
  "$BAD_OUT" "broken-thing.service"
check "system manager: the verdict degrades" \
  "$(sentinel_state_from_reasons)" "degraded"
check "system manager: reason names the unit" \
  "$REASONS_OUT" "bad-setting:broken-thing.service"

run_verdict 1 'stale-thing.service noisy.service'
check "user managers: a bad-setting user unit is named" \
  "$BAD_OUT" "broken-thing.service user@devji:vdirsyncer.service"
check "user managers: reasons carry the user@host qualification" \
  "$REASONS_OUT" \
  "bad-setting:broken-thing.service bad-setting:user@devji:vdirsyncer.service"

run_verdict 0 'stale-thing.service'
check "user scan is off when the host did not ask for it" \
  "$BAD_OUT" "broken-thing.service"

export STUB_CLEAN=1
run_verdict 1 ''
check "clean host: no unit named" "$BAD_OUT" ""
check "clean host: the verdict stays ok" "$(sentinel_state_from_reasons)" "ok"
unset STUB_CLEAN

# A watchUnits entry a rebuild just added — or a user manager that has not
# started yet — reads `unknown` until the observer answers for it once. That is
# not a run, so it must not convict the unit before its first chance to run;
# only a Result systemd actually recorded can.
for result in success absent unobservable unknown; do
  if unit_result_degrades "$result"; then got=degrades; else got=neutral; fi
  check "unit result '$result' is neutral" "$got" "neutral"
done
for result in exit-code start-limit-hit timeout oom-kill; do
  if unit_result_degrades "$result"; then got=degrades; else got=neutral; fi
  check "unit result '$result' degrades" "$got" "degrades"
done

# `session-N.scope` is a login session's cgroup, not a unit of this host's
# configuration: systemd marks it failed when one of the session's processes
# exits nonzero, and nothing in this repo can answer for it. 93 ledger rows
# named `session-2.scope` as a failed unit (last 2026-11-24), which kept the
# host degraded over a login that had already ended. A slice is a cgroup too;
# a real unit, a mount included, must still be counted.
for unit in session-2.scope session-9.scope system.slice -.slice; do
  if failed_unit_candidate "$unit"; then got=candidate; else got=pseudo; fi
  check "pseudo-unit '$unit' is not a failed-unit candidate" "$got" "pseudo"
done
for unit in downloads-sort.service restic-backups-frieren-burgernas.service mnt-burgernas-peachcable.mount; do
  if failed_unit_candidate "$unit"; then got=candidate; else got=pseudo; fi
  check "real unit '$unit' is a failed-unit candidate" "$got" "candidate"
done

# The fixture would pass on a library nothing calls: hold the wiring too.
grep -q 'collect_bad_setting_verdict' "$mod" ||
  { echo "FAIL the collector does not call collect_bad_setting_verdict"; fail=1; }
grep -q 'sentinel_state_from_reasons' "$mod" ||
  { echo "FAIL the collector does not derive its state from the shared rule"; fail=1; }
grep -q 'bad_setting_units' "$mod" ||
  { echo "FAIL the event does not publish bad_setting_units"; fail=1; }
grep -q 'unit_result_degrades' "$mod" ||
  { echo "FAIL the collector does not use the shared unit-result rule"; fail=1; }
# Both loops: the system manager and each logged-in user's manager.
if [ "$(grep -c 'failed_unit_candidate "' "$mod")" -eq 2 ]; then
  echo "ok   both the system and user loops filter pseudo-units"
else
  echo "FAIL the collector does not filter pseudo-units in both loops"
  fail=1
fi
[ "$fail" -eq 0 ] && echo "ok   the collector embeds the scan and publishes the names"

[ "$fail" -eq 0 ] && echo "fleet-sentinel-bad-units:test: all cases pass"
exit "$fail"
