#!/usr/bin/env bash
# Gate on the fleet sentinel verdict: `ok` AND recent, or a named failure.
#
# The sentinel writes health.txt from a 15-minute timer, so the file is the
# verdict only while the timer runs. A stale `ok` is the failure this script
# exists for: after an outage, a stuck timer, or a host that lost the unit, the
# last thing written stays `ok` and every caller that reads the file alone keeps
# believing it. The age ceiling is 45 minutes — three missed passes — and can be
# moved with OPS_HEALTH_MAX_AGE_MIN for a different cadence.
#
# When the host has activated user units, the same probe runs hm-unit-gate's
# live mode over them. That state exists only on the running machine, never in
# CI; hosts without user units or systemd-analyze skip that half.
#
# A host whose only sentinel is the user-scope push shape (fleet-sentinel-push)
# can never write the machine-sentinel file, so a missing file is probed against
# the push timer's last trigger and the push service's last result under the
# same ceiling before the verdict is called missing. That probe reads
# systemctl --user, which needs a session bus: a cron or ssh shell has none, so
# every --user query fails there and a healthy push host was reported as a host
# with no sentinel at all. When the push units are installed under
# OPS_HEALTH_PUSH_UNIT_DIR and no user bus answers, the verdict is not
# applicable — exit 0, with a notice naming the shell that has to verify it.
# An installed push timer the bus reports as not active is still a failure.
# A timer that has not fired since it was armed records no trigger, so it is
# judged by its arming time: inside the ceiling the first run is not due yet,
# and only a timer armed longer than that has stopped firing.
#
# Exit: 0 ok, fresh and live units parse, the push shape is unobservable from
# this shell, or its first run is not due yet; 1 degraded, stale, no sentinel or
# a live-unit parse failure.
set -uo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

health=${OPS_HEALTH_FILE:-/var/lib/fleet-sentinel/www/health.txt}
status=${OPS_HEALTH_STATUS:-/var/lib/fleet-sentinel/www/status.json}
max_age_min=${OPS_HEALTH_MAX_AGE_MIN:-45}

case "$max_age_min" in
  '' | *[!0-9]*)
    echo "sentinel: OPS_HEALTH_MAX_AGE_MIN must be a whole number of minutes" >&2
    exit 2
    ;;
esac

health_rc=0
if [ ! -r "$health" ]; then
  # A host whose only sentinel is the user-scope push shape
  # (fleet-sentinel-push.timer) can never write the machine-sentinel file —
  # a user unit has no business in /var/lib. Its loop is the timer's last
  # trigger and the push service's last result, probed here under the same
  # freshness ceiling. A timer that has not fired since it was armed records no
  # trigger at all, and that is judged against the timer's arming time under the
  # same ceiling: the absent trigger used to be read as a trigger at the epoch
  # and print as a push 57 years ago. OPS_HEALTH_PUSH_PROBE is the fixture
  # seam: "off" forces the no-push path, otherwise
  # "<active>|<result>|<trigger epoch>|<armed epoch>".
  push_unit_dir=${OPS_HEALTH_PUSH_UNIT_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user}
  push_unit=$push_unit_dir/fleet-sentinel-push.timer
  user_bus=""
  if command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1; then
    user_bus=yes
  fi
  push_active="" push_result="" push_epoch=0 push_armed=0 push_unobservable=""
  if [ -n "${OPS_HEALTH_PUSH_PROBE:-}" ]; then
    if [ "$OPS_HEALTH_PUSH_PROBE" != off ]; then
      IFS='|' read -r push_active push_result push_epoch push_armed <<<"$OPS_HEALTH_PUSH_PROBE"
    fi
  elif [ -f "$push_unit" ] && [ -z "$user_bus" ]; then
    push_unobservable=1
  elif [ -n "$user_bus" ] && systemctl --user is-active --quiet fleet-sentinel-push.timer 2>/dev/null; then
    push_active=active
    push_result=$(systemctl --user show fleet-sentinel-push.service -p Result --value 2>/dev/null)
    push_trigger=$(systemctl --user show fleet-sentinel-push.timer -p LastTriggerUSec --value 2>/dev/null)
    push_epoch=$(date -d "$push_trigger" +%s 2>/dev/null || echo 0)
    push_armed_at=$(systemctl --user show fleet-sentinel-push.timer -p ActiveEnterTimestamp --value 2>/dev/null)
    push_armed=$(date -d "$push_armed_at" +%s 2>/dev/null || echo 0)
  elif [ -f "$push_unit" ]; then
    push_unobservable=not-active
  fi
  case "$push_epoch" in
    '' | *[!0-9]*) push_epoch=0 ;;
  esac
  case "$push_armed" in
    '' | *[!0-9]*) push_armed=0 ;;
  esac
  if [ "$push_unobservable" = 1 ]; then
    echo "sentinel: not applicable — no machine health file, and this shell has no user systemd bus (cron/ssh) to read fleet-sentinel-push.timer; a push host cannot write the machine file, so its absence is not a failure. Run from a user session to verify the timer."
  elif [ "$push_unobservable" = not-active ]; then
    echo "sentinel: push-shape installed but not active — $push_unit exists and the user bus answers, yet the timer is not active: it is not running"
    health_rc=1
  elif [ "$push_active" = active ]; then
    now=$(date +%s)
    push_age_min=$(( (now - push_epoch) / 60 ))
    if [ "$push_epoch" -eq 0 ]; then
      # No trigger since the timer was armed: a just-booted host, or a manager
      # a switch restarted. Read as a trigger at the epoch it printed as a push
      # 29938958m ago on lumi, where every home-manager switch restarts the
      # timer and reddened the gate for a loop that was fine. The arming time is
      # the fact to judge, under the same ceiling.
      if [ "$push_armed" -eq 0 ]; then
        echo "sentinel: push-shape stale — the timer is active with no run recorded and no readable arming time: nothing proves the loop"
        health_rc=1
      else
        armed_age_min=$(( (now - push_armed) / 60 ))
        if [ "$armed_age_min" -gt "$max_age_min" ]; then
          echo "sentinel: push-shape stale — the timer was armed ${armed_age_min}m ago and has never fired (ceiling ${max_age_min}m): the timer is not firing"
          health_rc=1
        else
          echo "sentinel: push-shape not due yet — the timer was armed ${armed_age_min}m ago and has not fired (ceiling ${max_age_min}m); the first run is not due"
        fi
      fi
    elif [ "$push_age_min" -gt "$max_age_min" ]; then
      echo "sentinel: push-shape stale — last push trigger ${push_age_min}m ago (ceiling ${max_age_min}m): the timer is not firing"
      health_rc=1
    elif [ -z "$push_result" ]; then
      echo "sentinel: push-shape no verdict — the last run started ${push_age_min}m ago and recorded no result (still running, or the manager died mid-run)"
      health_rc=1
    elif [ "$push_result" != success ]; then
      echo "sentinel: push-shape degraded — timer fresh (${push_age_min}m ago) but the last push run ended result=$push_result"
      health_rc=1
    else
      echo "sentinel: ok via push-shape (last push ${push_age_min}m ago, result success)"
    fi
  else
    echo "sentinel: no health file at $health (fleet-sentinel not enabled/running?)"
    health_rc=1
  fi
else
  now=$(date +%s)
  mtime=$(stat -c %Y "$health" 2>/dev/null || echo "$now")
  age_min=$(( (now - mtime) / 60 ))
  state=$(cat "$health")

  if [ "$state" = "ok" ]; then
    if [ "$age_min" -gt "$max_age_min" ]; then
      echo "sentinel: ok but stale — last verdict ${age_min}m ago (ceiling ${max_age_min}m): the timer is not running"
      health_rc=1
    else
      echo "sentinel: ok (${age_min}m ago)"
    fi
  else
    echo "sentinel: $state (${age_min}m ago)"
    jq -r '.reasons[]?' "$status" 2>/dev/null || true
    health_rc=1
  fi
fi

if [ "${OPS_HEALTH_LIVE_UNITS+x}" = x ]; then
  unit_dir=$OPS_HEALTH_LIVE_UNITS
else
  unit_dir=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
fi

if [ -n "$unit_dir" ] && [ -d "$unit_dir" ] && command -v systemd-analyze >/dev/null 2>&1; then
  shopt -s nullglob
  live_units=("$unit_dir"/*.service "$unit_dir"/*.timer)
  if [ "${#live_units[@]}" -gt 0 ]; then
    unit_out=$(bash "$script_dir/hm-unit-gate.sh" --live "$unit_dir" 2>&1)
    unit_rc=$?
    printf '%s\n' "$unit_out"
    if [ "$unit_rc" -ne 0 ]; then
      echo "ops-health: activated user units are degraded (hm-unit-gate rc $unit_rc)"
      health_rc=1
    fi
  fi
fi

exit "$health_rc"
