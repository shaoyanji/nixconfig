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
# Exit: 0 ok, fresh and live units parse; 1 degraded, stale, no sentinel or a
# live-unit parse failure.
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
  echo "sentinel: no health file at $health (fleet-sentinel not enabled/running?)"
  health_rc=1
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
