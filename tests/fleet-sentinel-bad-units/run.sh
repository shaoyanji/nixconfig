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
# A push host whose manager answers nothing still has to answer for one watched
# unit, so the result probe is served before the blanket `STUB_CLEAN` silence.
if [ -n "${STUB_SHOW_RESULT+set}" ]; then
  case "$*" in
    # The system query starts with `show`, the user one carries `--user`
    # first, so the match cannot require a leading space.
    *show*) printf 'LoadState=loaded\nResult=%s\n' "$STUB_SHOW_RESULT" ;;
    *) ;;
  esac
  exit 0
fi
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
# The journal the verdict reads first. One file per unit under
# STUB_JOURNAL_DIR carries the canned tail; no file is the empty journal a
# rotated-away or permissionless read answers, which is the fallback path.
cat >"$tmp/bin/journalctl" <<'STUB'
#!/usr/bin/env bash
unit=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -u) unit="$2"; shift 2 ;;
    *) shift ;;
  esac
done
f="${STUB_JOURNAL_DIR:-/nonexistent}/$unit"
[ -f "$f" ] && cat "$f"
exit 0
STUB
chmod +x "$tmp/bin/systemctl" "$tmp/bin/loginctl" "$tmp/bin/journalctl"
mkdir -p "$tmp/journal"
export STUB_JOURNAL_DIR="$tmp/journal"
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

# --- watch_unit_verdict: journal evidence survives the morning switch -------
#
# The defect the fixture exists for: switch-to-configuration resets the failed
# state, so `show -p Result` on a unit that failed at 02:46 reads `success`
# after the 04:00 rebuild. Measured on frieren 2026-12-03 — the burgernas
# backup failed 34 of 46 days while the ledger read green by morning.

printf '%s\n' \
  "restic-backups-frieren-burgernas.service: Failed with result 'exit-code'." \
  >"$tmp/journal/restic-backups-frieren-burgernas.service"

# THE regression: Result laundered to success by the reset, journal convicts.
check "reset-laundered Result: journal failure wins" \
  "$(watch_unit_verdict restic-backups-frieren-burgernas.service loaded inactive success system)" \
  "exit-code"

# A success since the failure clears it: the journal tail is the newer truth.
printf '%s\n' \
  "restic-backups-frieren-local.service: Failed with result 'exit-code'." \
  "restic-backups-frieren-local.service: Deactivated successfully." \
  >"$tmp/journal/restic-backups-frieren-local.service"
check "journal success after failure clears a stale bad Result" \
  "$(watch_unit_verdict restic-backups-frieren-local.service loaded inactive exit-code system)" \
  "success"

# No journal evidence at all: the Result property fallback still convicts, so
# the fix cannot go blind where the journal rotated away or is unreadable.
check "empty journal: Result fallback still convicts" \
  "$(watch_unit_verdict never-journaled.service loaded inactive exit-code system)" \
  "exit-code"
check "empty journal: empty Result stays unknown" \
  "$(watch_unit_verdict never-journaled.service loaded inactive '' system)" \
  "unknown"

# A running daemon's years-old failure line must not convict it: active wins.
check "active unit keeps the Result semantic despite journal failure" \
  "$(watch_unit_verdict restic-backups-frieren-burgernas.service loaded active success system)" \
  "success"

# User units never probe the system journal — a shared name cannot leak a
# verdict across managers.
check "user scope never reads the system journal" \
  "$(watch_unit_verdict restic-backups-frieren-burgernas.service loaded inactive success user)" \
  "success"
check "user scope fallback still convicts" \
  "$(watch_unit_verdict whatever.service loaded inactive timeout user)" \
  "timeout"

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

# --- a push-variant host's verdict (delphi, eisen, poseidon) ------------------
#
# Those hosts report through modules/user/fleet-sentinel-push.sh, not the local
# collector. That script kept its own copy of the neutral set, which never learned
# `unknown`: a watched unit the manager had not answered for was pushed as
# `unit-failed:<unit>:unknown`, so a host that could not report was convicted of
# a failure systemd never recorded. The local collector had already been taught
# the rule; the copy had not heard of it.
push="$repo/modules/user/fleet-sentinel-push.sh"
[ -r "$push" ] || { echo "fixture: no $push" >&2; exit 2; }
verdict_lib="$repo/modules/services/fleet-sentinel-verdict.sh"
[ -r "$verdict_lib" ] || { echo "fixture: no $verdict_lib" >&2; exit 2; }
# Run the text the module actually ships: the shared verdict file, then the push
# script, the same concatenation writeShellApplication builds. Running the raw
# script alone would grep a rule it never loads.
shipped="$tmp/push-shipped.sh"
cat "$verdict_lib" "$push" >"$shipped"

cat >"$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
while [ "$#" -gt 0 ]; do
  case "$1" in
    --data) printf '%s' "$2" >"${PUSH_CAPTURE:?}"; shift 2 ;;
    *) shift ;;
  esac
done
printf '201'
STUB
chmod +x "$tmp/bin/curl"
printf 'fixture-token' >"$tmp/token"
ln -sfn / "$tmp/generation"

push_verdict() { # $1 = the Result the stub manager records, "" for none
  rm -f "$tmp/event.json"
  PUSH_CAPTURE="$tmp/event.json" \
  STUB_SHOW_RESULT="$1" \
  FLEET_SENTINEL_HOST=delphi \
  FLEET_SENTINEL_TOKEN_FILE="$tmp/token" \
  FLEET_SENTINEL_PUSH_URL="http://127.0.0.1:1/sentinel/ingest" \
  FLEET_SENTINEL_GENERATION_LINK="$tmp/generation" \
  FLEET_SENTINEL_GENERATION_MAX_AGE_HOURS=72 \
  FLEET_SENTINEL_DEGRADE_ON_DISK_PCT=99 \
  FLEET_SENTINEL_IGNORE_UNITS="" \
  FLEET_SENTINEL_WATCH_SYSTEM="tailscaled.service" \
  FLEET_SENTINEL_WATCH_USER="lumi-home-manager-update.service" \
    bash "$shipped" >/dev/null 2>&1 || true
  PUSH_OUT="$(cat "$tmp/event.json" 2>/dev/null || true)"
}

# The manager answers nothing, so the watched unit is `unknown` - the state any
# entry reads until the observer has answered for it once. It must not convict.
push_verdict ""
check "push host: an unanswered unit is not a failed unit" \
  "$(printf '%s' "$PUSH_OUT" | jq -r '[.reasons[] | select(startswith("unit-failed:"))] | length')" "0"
check "push host: the job records unknown, not a failure" \
  "$(printf '%s' "$PUSH_OUT" | jq -r '.jobs["tailscaled.service"]')" "unknown"
check "push host: a manager that cannot answer stays ok" \
  "$(printf '%s' "$PUSH_OUT" | jq -r '.state')" "ok"

# A Result systemd really recorded still degrades; the fix must not go blind.
push_verdict exit-code
check "push host: a recorded Result still degrades" \
  "$(printf '%s' "$PUSH_OUT" | jq -r '.reasons | index("unit-failed:tailscaled.service:exit-code") != null')" "true"

# The fixture would pass on a library nothing calls: hold the wiring too.
grep -q 'unit_result_degrades' "$push" ||
  { echo "FAIL the push host keeps its own copy of the neutral set"; fail=1; }
grep -q 'fleet-sentinel-verdict.sh' "$repo/modules/user/fleet-sentinel-push.nix" ||
  { echo "FAIL the push module does not embed the shared verdict file"; fail=1; }
grep -q 'collect_bad_setting_verdict' "$mod" ||
  { echo "FAIL the collector does not call collect_bad_setting_verdict"; fail=1; }
grep -q 'sentinel_state_from_reasons' "$mod" ||
  { echo "FAIL the collector does not derive its state from the shared rule"; fail=1; }
grep -q 'bad_setting_units' "$mod" ||
  { echo "FAIL the event does not publish bad_setting_units"; fail=1; }
grep -q 'unit_result_degrades' "$mod" ||
  { echo "FAIL the collector does not use the shared unit-result rule"; fail=1; }
grep -q 'watch_unit_verdict' "$mod" ||
  { echo "FAIL the collector does not use the journal-first verdict"; fail=1; }
grep -q 'watch_unit_verdict' "$push" ||
  { echo "FAIL the push host does not use the journal-first verdict"; fail=1; }
# Both loops: the system manager and each logged-in user's manager.
if [ "$(grep -c 'failed_unit_candidate "' "$mod")" -eq 2 ]; then
  echo "ok   both the system and user loops filter pseudo-units"
else
  echo "FAIL the collector does not filter pseudo-units in both loops"
  fail=1
fi
[ "$fail" -eq 0 ] && echo "ok   the collector embeds the scan and publishes the names"

grep -q 'check_timer_elapse' "$mod" ||
  { echo "FAIL the collector does not check watched timers for dead elapse"; fail=1; }
grep -q 'timer-dead:' "$mod" ||
  { echo "FAIL the collector does not emit timer-dead:<timer> reason"; fail=1; }
grep -q 'tsub.*running' "$mod" ||
  { echo "FAIL check_timer_elapse does not skip SubState=running (mid-elapse)"; fail=1; }
[ "$fail" -eq 0 ] && echo "ok   the collector flags timers with no future elapse (skipping mid-elapse)"

[ "$fail" -eq 0 ] && echo "fleet-sentinel-bad-units:test: all cases pass"
exit "$fail"
