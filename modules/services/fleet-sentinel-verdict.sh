# The verdict steps a fixture can run without a systemd manager.
#
# fleet-sentinel-collect embeds this file (builtins.readFile), so what
# tests/fleet-sentinel-bad-units/run.sh exercises is the shipped logic rather
# than a copy of it. It expects the caller's `sctl` wrapper, `IGNORE_UNITS`,
# `BAD_UNITS`, `REASONS` and `FLEET_SENTINEL_USER_UNITS`.

# A unit whose unit file systemd rejects is `bad-setting`, not `failed`: it
# never starts, so `list-units --state=failed` cannot name it and `show -p
# Result` answers empty because nothing ran. vdirsyncer.service sat that way for
# 8 h on delphi (an ExecStart whose quoting broke across lines) under a green
# verdict, so LOAD is the column the verdict reads. `--state=` matches the load
# state as well as active/sub, which is what makes this one query.
scan_bad_setting_units() {
  local line unit
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    unit="$(printf '%s' "$line" | awk '{print $1}')"
    [ -n "$unit" ] || continue
    # The collector is allowed to be the only thing that cannot load while it is
    # being replaced; a self-transition is not a host fault.
    [ "$unit" = "fleet-sentinel.service" ] && continue
    case " $IGNORE_UNITS " in
      *" $unit "*) continue ;;
    esac
    BAD_UNITS+=("$unit")
  done < <(sctl list-units --all --state=bad-setting --no-legend --plain --no-pager 2>/dev/null || true)
}

# The same question in each logged-in user's manager, where the autonomy lives:
# a user unit cannot degrade the system manager's answer, and the 2026-11-15 and
# 2026-12-01 outages both lived there. A manager that is not running answers
# nothing and is skipped, not a fault.
scan_bad_setting_user_units() {
  [ "${FLEET_SENTINEL_USER_UNITS:-1}" = "1" ] || return 0
  local who line unit
  while IFS= read -r who; do
    [ -n "$who" ] || continue
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      unit="$(printf '%s' "$line" | awk '{print $1}')"
      [ -n "$unit" ] || continue
      # Either the bare name or the qualified one retires a unit that cannot
      # load by design, so the ignore list does not have to know the host.
      case " $IGNORE_UNITS " in
        *" $unit "*) continue ;;
        *" user@$who:$unit "*) continue ;;
      esac
      BAD_UNITS+=("user@$who:$unit")
    done < <(sctl --user -M "$who@.host" list-units --all --state=bad-setting --no-legend --plain --no-pager 2>/dev/null || true)
  done < <(loginctl list-users --no-legend 2>/dev/null | awk '{print $2}' || true)
}

# One reason per unloadable unit, named, because "the host is degraded" without
# the unit is a page nobody can act on. A count alone would also let two units
# hide behind one token.
collect_bad_setting_verdict() {
  scan_bad_setting_units
  scan_bad_setting_user_units
  [ "${#BAD_UNITS[@]}" -gt 0 ] || return 0
  local unit
  for unit in "${BAD_UNITS[@]}"; do
    REASONS+=("bad-setting:$unit")
  done
}

# The verdict for one watched unit: journal evidence first, the `Result`
# property only as fallback.
#
# `systemctl show -p Result` is not durable evidence: switch-to-configuration
# resets the failed state, so a oneshot that failed at 02:46 reads `success`
# after the 04:00 rebuild — measured 2026-12-03, when the burgernas backup
# failed 34 of 46 days while the ledger read green every morning. The journal
# is the durable record: `reset-failed` cannot rewrite it. For a unit whose
# last journal outcome is a failure the verdict is that failure; a success
# line clears it; no journal evidence at all (rotated away, no permission,
# never ran) falls back to the Result property, which is still correct for
# the fresh-install and never-reset cases.
#
# Two guards keep the evidence honest. A currently-active unit is running —
# a daemon's months-old failure line must not convict it, so active units
# keep the Result semantic. And the journal probe is system-manager only:
# user units share names with system units rarely but consequentially, so
# scope `user` skips the probe entirely and keeps the fallback.
#
# $1 unit  $2 LoadState  $3 ActiveState  $4 Result  $5 scope (system|user)
watch_unit_verdict() {
  local unit="$1" load="$2" active="$3" result="$4" scope="$5"
  if [ "$load" = "not-found" ]; then
    printf 'absent'
    return 0
  fi
  local jline=""
  if [ "$scope" = "system" ] && [ "$active" != "active" ]; then
    jline=$(journalctl -u "$unit" -o cat --no-pager -n 60 -q 2>/dev/null       | grep -E "(Failed with result '|Deactivated successfully|Finished )" | tail -1 || true)
  fi
  case "$jline" in
    *"Failed with result '"*)
      # Quotes inside a double-quoted ${} pattern open quote contexts (bash
      # quote removal), so the quote itself rides a variable.
      local q="'"
      local r=${jline##*Failed with result "$q"}
      r=${r%%"$q"*}
      printf '%s' "${r:-exit-code}"
      return 0
      ;;
    *"Deactivated successfully"*|*"Finished "*)
      printf 'success'
      return 0
      ;;
  esac
  if [ -n "$result" ]; then
    printf '%s' "$result"
  else
    printf 'unknown'
  fi
}

# Whether a watched unit's recorded `Result` convicts the host.
#
# Only a Result systemd actually recorded as something other than `success`
# does. `absent` is a positive not-found, `unobservable` is published once as
# `unit-status-unobservable`, and `unknown` is what any entry reads until the
# observer has answered for it once: a unit a rebuild just added, or a user
# manager that has not started, has no run to judge and must not page for it.
unit_result_degrades() {
  case "$1" in
    success|absent|unobservable|unknown) return 1 ;;
  esac
  return 0
}

# Whether a failed `systemctl` row names a unit of this host's configuration.
#
# A scope or a slice is a cgroup, not a unit anyone can fix here:
# `session-N.scope` is marked failed when one process in a login session exits
# nonzero, and no unit file in this repo can answer for it. Read as a failed
# unit, it kept frieren degraded 93 times (last 2026-11-24) and paged on a login
# that had already ended — the same phantom class as the `loaded` rows of
# 2026-10-29, which a column fix removed.
failed_unit_candidate() {
  case "$1" in
    *.scope|*.slice) return 1 ;;
  esac
  return 0
}

# `ok` is a claim that a scan ran and found nothing, so it is exactly the empty
# reason list; every token is one finding. health.txt mirrors the state so the
# two endpoints cannot disagree.
sentinel_state_from_reasons() {
  if [ "${#REASONS[@]}" -eq 0 ]; then
    printf 'ok'
  else
    printf 'degraded'
  fi
}
