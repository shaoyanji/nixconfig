# shellcheck shell=bash
set -uo pipefail

HOST="${FLEET_SENTINEL_HOST:?missing FLEET_SENTINEL_HOST}"
TOKEN_FILE="${FLEET_SENTINEL_TOKEN_FILE:?missing FLEET_SENTINEL_TOKEN_FILE}"
PUSH_URL="${FLEET_SENTINEL_PUSH_URL:?missing FLEET_SENTINEL_PUSH_URL}"
RESOLVE="${FLEET_SENTINEL_RESOLVE:-}"
USER_NAME="${FLEET_SENTINEL_USER:-$(id -un)}"
GEN_LINK="${FLEET_SENTINEL_GENERATION_LINK:?missing FLEET_SENTINEL_GENERATION_LINK}"
GEN_MAX_AGE_H="${FLEET_SENTINEL_GENERATION_MAX_AGE_HOURS:?missing FLEET_SENTINEL_GENERATION_MAX_AGE_HOURS}"
DEGRADE_DISK_PCT="${FLEET_SENTINEL_DEGRADE_ON_DISK_PCT:?missing FLEET_SENTINEL_DEGRADE_ON_DISK_PCT}"
IGNORE_UNITS="${FLEET_SENTINEL_IGNORE_UNITS:-}"
WATCH_SYSTEM="${FLEET_SENTINEL_WATCH_SYSTEM:-}"
WATCH_USER="${FLEET_SENTINEL_WATCH_USER:-}"
IGNORE_UNITS="${IGNORE_UNITS//,/ }"
WATCH_SYSTEM="${WATCH_SYSTEM//,/ }"
WATCH_USER="${WATCH_USER//,/ }"

NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
REASONS=()
FAILED_UNITS=()
BAD_UNITS=()
UNIT_OBSERVER="systemd"

sctl() { timeout 10 systemctl "$@"; }

ignored() {
  case " $IGNORE_UNITS " in
    *" $1 "*) return 0 ;;
  esac
  return 1
}

scan_units() {
  local state="$1" scope="$2" prefix="$3" target_name="$4"
  local -n target="$target_name"
  local line unit qualified
  local cmd=(systemctl)
  if [ "$scope" = "user" ]; then
    cmd=(systemctl --user)
  fi
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    unit="$(printf '%s' "$line" | awk '{print $1}')"
    [ -n "$unit" ] || continue
    qualified="$unit"
    if [ -n "$prefix" ]; then
      qualified="$prefix$unit"
    fi
    if ignored "$unit" || ignored "$qualified"; then
      continue
    fi
    target+=("$qualified")
  done < <(timeout 10 "${cmd[@]}" list-units --all --state="$state" --no-legend --plain --no-pager 2>/dev/null || true)
}

unit_result() {
  local scope="$1" unit="$2" out load result
  if [ "$UNIT_OBSERVER" != "systemd" ]; then
    printf 'unobservable'
    return 0
  fi
  if [ "$scope" = "user" ]; then
    out="$(sctl --user show "$unit" -p Result -p LoadState -p ActiveState 2>/dev/null || true)"
  else
    out="$(sctl show "$unit" -p Result -p LoadState -p ActiveState 2>/dev/null || true)"
  fi
  load="$(printf '%s\n' "$out" | awk -F= '/^LoadState=/ {print $2}')"
  active="$(printf '%s\n' "$out" | awk -F= '/^ActiveState=/ {print $2}')"
  result="$(printf '%s\n' "$out" | awk -F= '/^Result=/ {print $2}')"
  # Journal-first evidence in the shared library: push hosts run the same
  # morning switch as the hub, so a Result here is laundered the same way.
  watch_unit_verdict "$unit" "$load" "$active" "$result" "$scope"
}

if [ ! -d /run/systemd/system ]; then
  UNIT_OBSERVER="none"
  REASONS+=("unit-status-unobservable")
else
  scan_units failed system "" FAILED_UNITS
  scan_units failed user "user@$USER_NAME:" FAILED_UNITS
  scan_units bad-setting system "" BAD_UNITS
  scan_units bad-setting user "user@$USER_NAME:" BAD_UNITS
fi

if [ "${#FAILED_UNITS[@]}" -gt 0 ]; then
  REASONS+=("failed-units:${#FAILED_UNITS[@]}")
fi
if [ "${#BAD_UNITS[@]}" -gt 0 ]; then
  for unit in "${BAD_UNITS[@]}"; do
    REASONS+=("bad-setting:$unit")
  done
fi

WATCH_JSON="{}"
read -r -a WATCH_SYSTEM_UNITS <<< "$WATCH_SYSTEM"
read -r -a WATCH_USER_UNITS <<< "$WATCH_USER"
for unit in "${WATCH_SYSTEM_UNITS[@]}"; do
  [ -n "$unit" ] || continue
  result="$(unit_result system "$unit")"
  # Ask the shared rule, never a copy of the neutral set. The copy here missed
  # `unknown`, so delphi, eisen and poseidon pushed
  # `unit-failed:<unit>:unknown` for a watched unit their manager simply had not
  # answered for yet (busy dbus, a unit a rebuild had just added) - convicting a
  # host that could not report. Same phantom class as the `loaded` rows of
  # 2026-10-29.
  if unit_result_degrades "$result"; then
    REASONS+=("unit-failed:$unit:$result")
  fi
  WATCH_JSON="$(printf '%s' "$WATCH_JSON" | jq -c --arg k "$unit" --arg v "$result" '. + {($k): $v}')"
done
for unit in "${WATCH_USER_UNITS[@]}"; do
  [ -n "$unit" ] || continue
  key="user@$USER_NAME:$unit"
  result="$(unit_result user "$unit")"
  if unit_result_degrades "$result"; then
    REASONS+=("unit-failed:$key:$result")
  fi
  WATCH_JSON="$(printf '%s' "$WATCH_JSON" | jq -c --arg k "$key" --arg v "$result" '. + {($k): $v}')"
done

GEN_EPOCH=0
GEN_AGE_H="0.0"
if [ -L "$GEN_LINK" ]; then
  GEN_EPOCH="$(stat -c %Y "$GEN_LINK" 2>/dev/null || echo 0)"
  if [ "$GEN_EPOCH" -gt 0 ]; then
    GEN_AGE_H="$(awk -v now="$(date +%s)" -v then="$GEN_EPOCH" 'BEGIN { printf "%.1f", (now - then) / 3600 }')"
    if awk -v age="$GEN_AGE_H" -v max="$GEN_MAX_AGE_H" 'BEGIN { exit !(age > max) }'; then
      REASONS+=("generation-stale:${GEN_AGE_H}h")
    fi
  fi
else
  REASONS+=("generation-unobservable")
fi

disk_pct() {
  local p="$1" pct=""
  if [ -e "$p" ]; then
    pct="$(df -P "$p" 2>/dev/null | awk 'NR==2 { gsub("%", "", $5); print $5 }')"
  fi
  if [ -n "$pct" ]; then
    printf '%s' "$pct"
  else
    printf 'null'
  fi
}
DISK_JSON="$(jq -n \
  --argjson root "$(disk_pct /)" \
  --argjson nix "$(disk_pct /nix/store)" \
  --argjson data "$(disk_pct /srv/data)" \
  '{root: $root, nix: $nix, data: $data}')"
for p in / /nix/store /srv/data; do
  pct="$(disk_pct "$p")"
  [ "$pct" = "null" ] && continue
  if [ "$pct" -ge "$DEGRADE_DISK_PCT" ]; then
    REASONS+=("disk-high:$p:$pct%")
  fi
done

psi() {
  local f="/proc/pressure/$1"
  if [ -r "$f" ]; then
    awk '{ for (i=1; i<=NF; i++) if ($i ~ /^avg10=/) { sub("avg10=", "", $i); print $i } }' "$f" | head -1
  else
    printf '0.00'
  fi
}
IO_PSI="$(psi io)"
MEM_PSI="$(psi memory)"
[ -n "$IO_PSI" ] || IO_PSI="0.00"
[ -n "$MEM_PSI" ] || MEM_PSI="0.00"

if [ "${#REASONS[@]}" -eq 0 ]; then
  STATE="ok"
else
  STATE="degraded"
fi
REASONS_JSON="$(printf '%s\n' "${REASONS[@]:-}" | jq -R . | jq -s 'map(select(length > 0))')"
if [ "$UNIT_OBSERVER" = "systemd" ]; then
  FAILED_JSON="$(printf '%s\n' "${FAILED_UNITS[@]:-}" | jq -R . | jq -s 'map(select(length > 0))')"
  BAD_JSON="$(printf '%s\n' "${BAD_UNITS[@]:-}" | jq -R . | jq -s 'map(select(length > 0))')"
else
  FAILED_JSON="null"
  BAD_JSON="null"
fi

EVENT="$(jq -cn \
  --arg ts "$NOW" \
  --arg host "$HOST" \
  --arg state "$STATE" \
  --argjson reasons "$REASONS_JSON" \
  --argjson failed_units "$FAILED_JSON" \
  --argjson bad_setting_units "$BAD_JSON" \
  --argjson jobs "$WATCH_JSON" \
  --argjson gen_age_h "$GEN_AGE_H" \
  --argjson disk "$DISK_JSON" \
  --argjson io_psi "$IO_PSI" \
  --argjson mem_psi "$MEM_PSI" \
  --arg unit_observer "$UNIT_OBSERVER" \
  '{schema: 1, ts: $ts, host: $host, state: $state, reasons: $reasons,
    unit_observer: $unit_observer,
    failed_units: $failed_units, bad_setting_units: $bad_setting_units,
    jobs: $jobs, generation_age_h: $gen_age_h,
    disk_pct: $disk, psi: {io: $io_psi, memory: $mem_psi},
    prefill: null, audit: null, peers: {}, queue: null}')"

if [ ! -r "$TOKEN_FILE" ]; then
  echo "fleet-sentinel-push: no readable token file; nothing sent" >&2
  exit 0
fi
TOKEN="$(cat "$TOKEN_FILE")"
CURL_ARGS=(
  -sS
  -o /dev/null
  -w '%{http_code}'
  --max-time 10
  -H "Authorization: Bearer $TOKEN"
  -H 'Content-Type: application/json'
)
if [ -n "$RESOLVE" ]; then
  CURL_ARGS+=(--resolve "$RESOLVE")
fi
PUSH_CODE="$(curl "${CURL_ARGS[@]}" --data "$EVENT" "$PUSH_URL" || true)"
case "$PUSH_CODE" in
  2??) ;;
  *) echo "fleet-sentinel-push: $PUSH_URL answered ${PUSH_CODE:-nothing}" >&2 ;;
esac
