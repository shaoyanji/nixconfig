#!/usr/bin/env bash
# cpg-ledger.sh — the day's cpg budget, read-only from the pool and attributed
# in a local append-only ledger.
#
# The pool is the authority for what is left: this script calls `cpg usage
# --json` (one read, spends no prompt and no image) and never `cpg chat` or
# `cpg image`. The ledger answers what the pool cannot: which requester (Matt,
# Claude, Quill) spent it, on what purpose, and whether the answer was used,
# ignored or wrong.
#
#   cpg-ledger.sh read   [--json]                 pool counters + today's ledger
#   cpg-ledger.sh ledger [--json] [--day DATE]    ledger only, no network
#   cpg-ledger.sh record --requester R --purpose P [--kind prompt|image]
#                        [--units N] [--model M] [--packet ID] [--chars N]
#                        [--day D]
#   cpg-ledger.sh verdict PACKET used|ignored|wrong [--note TEXT]
#   cpg-ledger.sh reserve --kind prompt|image [--want N] [--slots N]
#                        [--requester R] [--json]
#
# Ledger: JSONL at $CPG_LEDGER_DIR/ledger.jsonl, default
# ${XDG_STATE_HOME:-$HOME/.local/state}/cpg-budget/ledger.jsonl. Rows:
#   {"kind":"spend","resource":"prompt|image","requester":..,"purpose":..,
#    "units":N,"model":..,"packet":..,"chars":N,"day":"YYYY-MM-DD","ts":..}
#   {"kind":"verdict","packet":..,"requester":..,"purpose":..,
#    "verdict":"used|ignored|wrong","note":..,"day":..,"ts":..}
#
# Reserve rule (quota must not evaporate unused and must not run dry mid-batch):
#   allow = min(remaining - held_reserve, floor(remaining / slots))
#   held_reserve is 0 inside the final window (FINAL_WINDOW_MIN minutes before
#   the pool's periodEnd/reset), else PROMPT_RESERVE_UNITS (default 7 = one
#   call) for prompts and IMAGE_RESERVE_UNITS (default 10) for images. A batch
#   larger than allow is refused (exit 6) before the first unit is spent.
#
# Exit: 0 ok · 1 ledger write failed · 2 bad input · 3 usage unreadable ·
#       4 unknown packet or duplicate verdict · 6 reserve cannot cover --want
set -uo pipefail

STATE_DIR=${CPG_LEDGER_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/cpg-budget}
LEDGER="$STATE_DIR/ledger.jsonl"
PROMPT_RESERVE_UNITS=${PROMPT_RESERVE_UNITS:-7}
IMAGE_RESERVE_UNITS=${IMAGE_RESERVE_UNITS:-10}
FINAL_WINDOW_MIN=${FINAL_WINDOW_MIN:-240}

die() {
  local code=$1
  shift
  printf 'cpg-ledger: %s\n' "$*" >&2
  exit "$code"
}

usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}

need() {
  local c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || die 2 "$c is not on PATH"
  done
}

today() { date -u +%F; }
stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }
epoch() { date -u +%s; }

norm_requester() {
  local r
  r=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
  case "$r" in
  matt | claude | quill) printf '%s\n' "$r" ;;
  *) die 2 "requester must be Matt, Claude or Quill (got '${1:-}')" ;;
  esac
}

norm_kind() {
  case "${1:-prompt}" in
  prompt | image) printf '%s\n' "${1:-prompt}" ;;
  *) die 2 "kind must be prompt or image (got '${1:-}')" ;;
  esac
}

is_uint() { case "${1:-}" in '' | *[!0-9]*) return 1 ;; esac; return 0; }

# Raw pool payload. CPG_USAGE_FILE is a hermetic seam for tests; it reads a
# saved `cpg usage --json` body and never calls the pool.
raw_usage() {
  if [ -n "${CPG_USAGE_FILE:-}" ]; then
    [ -r "$CPG_USAGE_FILE" ] || die 3 "CPG_USAGE_FILE is not readable: $CPG_USAGE_FILE"
    cat -- "$CPG_USAGE_FILE"
  else
    command -v cpg >/dev/null 2>&1 || die 3 "cpg is not on PATH"
    cpg usage --json 2>/dev/null || die 3 "cpg usage unreadable (401? run cpg refresh)"
  fi
}

# Normalized usage: limit/remaining fall back to the plan numbers when the pool
# says "unlimited" (the lifetime plan calls images unlimited and still enforces
# 100/day; see .agents/skills/cpg/references/measured.md).
normalized_usage() {
  raw_usage | jq -e '
    (.usage.dailyQueries // .usage) as $q
    | (.usage.images // {}) as $i
    | (.entitlement.limits.imagesPerDay // 100) as $imgPerDay
    | ($q.limit // .entitlement.dailyQueryCap // 350) as $qLimit
    | ($q.used // 0) as $qUsed
    | ($imgPerDay | if type == "number" then . else 100 end) as $iLimit
    | ($i.used // 0) as $iUsed
    | ($q.remaining // ($qLimit - $qUsed)) as $qLeft
    | ($i.remaining | if type == "number" then . else ($iLimit - $iUsed) end) as $iLeft
    | {
        day: (now | strftime("%Y-%m-%d")),
        prompts: {
          used: $qUsed, limit: $qLimit, remaining: $qLeft,
          periodEnd: ($q.periodEnd // .plan.dailyResetAt // null)
        },
        images: {
          used: $iUsed, limit: $iLimit, remaining: $iLeft,
          periodEnd: ($i.periodEnd // $q.periodEnd // .plan.dailyResetAt // null)
        }
      }' 2>/dev/null || die 3 "cpg usage payload did not parse"
}

ensure_dir() {
  mkdir -p "$STATE_DIR" 2>/dev/null || die 1 "cannot create ledger dir $STATE_DIR"
  chmod 700 "$STATE_DIR" 2>/dev/null || true
}

# One atomic append; a second requester must not interleave a half line.
append_row() { # json
  local row=$1
  ensure_dir
  [ -f "$LEDGER" ] || : >"$LEDGER"
  if command -v flock >/dev/null 2>&1; then
    (
      flock 9
      printf '%s\n' "$row" >>"$LEDGER"
    ) 9>>"$LEDGER" || die 1 "cannot append to $LEDGER"
  else
    printf '%s\n' "$row" >>"$LEDGER" || die 1 "cannot append to $LEDGER"
  fi
}

ledger_rows() { [ -f "$LEDGER" ] && cat -- "$LEDGER" || true; }

cmd_record() {
  need jq
  local requester="" purpose="" kind="prompt" units="" model="" packet="" chars="" day=""
  while [ $# -gt 0 ]; do
    case "$1" in
    --requester) requester=${2:-}; shift 2 ;;
    --purpose) purpose=${2:-}; shift 2 ;;
    --kind) kind=${2:-}; shift 2 ;;
    --units) units=${2:-}; shift 2 ;;
    --model) model=${2:-}; shift 2 ;;
    --packet) packet=${2:-}; shift 2 ;;
    --chars) chars=${2:-}; shift 2 ;;
    --day) day=${2:-}; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    *) die 2 "record: unknown argument $1" ;;
    esac
  done
  requester=$(norm_requester "$requester") || exit $?
  kind=$(norm_kind "$kind") || exit $?
  [ -n "${purpose// /}" ] || die 2 "record: --purpose is required and cannot be empty"
  if [ -z "$units" ]; then
    case "$kind" in
    prompt) units=${PROMPT_COST:-7} ;;
    image) units=1 ;;
    esac
  fi
  is_uint "$units" && [ "$units" -gt 0 ] || die 2 "record: --units must be a positive integer"
  if [ -n "$chars" ]; then
    is_uint "$chars" || die 2 "record: --chars must be a non-negative integer"
  fi
  case "${day:-$(today)}" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
  *) die 2 "record: --day must be YYYY-MM-DD" ;;
  esac
  local row
  row=$(jq -cn \
    --arg ts "$(stamp)" --arg day "${day:-$(today)}" --arg kind "$kind" \
    --arg requester "$requester" --arg purpose "$purpose" --arg model "$model" \
    --arg packet "$packet" --argjson units "$units" \
    --argjson chars "${chars:-null}" \
    '{ts: $ts, day: $day, kind: "spend", resource: $kind, requester: $requester,
      purpose: $purpose, units: $units,
      model: (if $model == "" then null else $model end),
      packet: (if $packet == "" then null else $packet end),
      chars: $chars}') || die 2 "record: could not build the ledger row"
  append_row "$row"
  printf 'cpg-ledger: recorded %s %s unit(s) requester=%s purpose=%s\n' \
    "$kind" "$units" "$requester" "$purpose" >&2
}

cmd_verdict() {
  need jq
  [ $# -ge 2 ] || die 2 "verdict: usage: verdict PACKET used|ignored|wrong [--note TEXT]"
  local packet=$1 verdict=$2
  shift 2
  local note="" requester=""
  while [ $# -gt 0 ]; do
    case "$1" in
    --note) note=${2:-}; shift 2 ;;
    --requester) requester=${2:-}; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    *) die 2 "verdict: unknown argument $1" ;;
    esac
  done
  [ -n "$packet" ] || die 2 "verdict: packet id required"
  case "$verdict" in
  used | ignored | wrong) ;;
  *) die 2 "verdict: must be used, ignored or wrong (got '$verdict')" ;;
  esac
  local spend dup
  spend=$(ledger_rows | jq -c --arg p "$packet" \
    'select(.kind == "spend" and .packet == $p) | {requester, purpose}' | head -1)
  [ -n "$spend" ] || die 4 "verdict: no spend row names packet '$packet' — send it through cpg-packet.sh first"
  dup=$(ledger_rows | jq -r --arg p "$packet" \
    'select(.kind == "verdict" and .packet == $p) | .verdict' | head -1)
  [ -z "$dup" ] || die 4 "verdict: packet '$packet' already has verdict '$dup' (append-only; one answer one verdict)"
  if [ -n "$requester" ]; then
    local want got
    want=$(norm_requester "$requester") || exit $?
    got=$(jq -r '.requester' <<<"$spend")
    [ "$want" = "$got" ] || die 2 "verdict: requester $want does not own packet $packet (owner $got)"
  fi
  local row
  row=$(jq -cn \
    --arg ts "$(stamp)" --arg day "$(today)" --arg packet "$packet" \
    --arg verdict "$verdict" --arg note "$note" \
    --argjson spend "$spend" \
    '{ts: $ts, day: $day, kind: "verdict", packet: $packet,
      requester: $spend.requester, purpose: $spend.purpose, verdict: $verdict,
      note: (if $note == "" then null else $note end)}') || die 2 "verdict: could not build the ledger row"
  append_row "$row"
  printf 'cpg-ledger: verdict %s packet=%s\n' "$verdict" "$packet" >&2
}

ledger_summary_json() { # day
  local day=$1
  ledger_rows | jq -s --arg day "$day" '
    def spend($d): map(select(.kind == "spend" and .day == $d));
    def by_req($rows; $res):
      ($rows | map(select(.resource == $res))
        | group_by(.requester)
        | map({key: .[0].requester, value: (map(.units) | add)})
        | from_entries);
    def by_purpose($rows; $res):
      ($rows | map(select(.resource == $res))
        | group_by(.purpose)
        | map({purpose: .[0].purpose, units: (map(.units) | add), calls: length})
        | sort_by(-.units));
    spend($day) as $rows
    | map(select(.kind == "verdict")) as $verdicts
    | {
        day: $day,
        prompts_by_requester: by_req($rows; "prompt"),
        images_by_requester: by_req($rows; "image"),
        prompts_by_purpose: by_purpose($rows; "prompt"),
        images_by_purpose: by_purpose($rows; "image"),
        verdicts: {
          used: ($verdicts | map(select(.verdict == "used")) | length),
          ignored: ($verdicts | map(select(.verdict == "ignored")) | length),
          wrong: ($verdicts | map(select(.verdict == "wrong")) | length),
          pending: ($rows | map(select(.packet != null))
            | map(.packet)
            | map(select(. as $p | ($verdicts | map(.packet) | index($p)) == null))
            | length)
        }
      }' 2>/dev/null || die 2 "ledger does not parse as JSONL: $LEDGER"
}

print_summary_text() { # summary-json
  local summary=$1
  printf '%s\n' "$summary" | jq -r '
    "  prompts by requester  " + (if (.prompts_by_requester | length) == 0 then "(none)"
      else (.prompts_by_requester | to_entries | map("\(.key)=\(.value)") | join(" ")) end),
    "  images by requester   " + (if (.images_by_requester | length) == 0 then "(none)"
      else (.images_by_requester | to_entries | map("\(.key)=\(.value)") | join(" ")) end),
    "  prompts by purpose    " + (if (.prompts_by_purpose | length) == 0 then "(none)"
      else (.prompts_by_purpose | map("\(.purpose)=\(.units)") | join("; ")) end),
    "  images by purpose     " + (if (.images_by_purpose | length) == 0 then "(none)"
      else (.images_by_purpose | map("\(.purpose)=\(.units)") | join("; ")) end),
    "  verdicts              used=\(.verdicts.used) ignored=\(.verdicts.ignored) wrong=\(.verdicts.wrong) pending=\(.verdicts.pending)"'
}

cmd_ledger() {
  need jq
  local day="" json=0
  while [ $# -gt 0 ]; do
    case "$1" in
    --day) day=${2:-}; shift 2 ;;
    --json) json=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) die 2 "ledger: unknown argument $1" ;;
    esac
  done
  day=${day:-$(today)}
  case "$day" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
  *) die 2 "ledger: --day must be YYYY-MM-DD" ;;
  esac
  local summary
  summary=$(ledger_summary_json "$day") || exit $?
  if [ "$json" -eq 1 ]; then
    printf '%s\n' "$summary"
  else
    printf 'ledger %s (%s)\n' "$day" "$LEDGER"
    print_summary_text "$summary"
  fi
}

cmd_read() {
  need jq
  local json=0
  while [ $# -gt 0 ]; do
    case "$1" in
    --json) json=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) die 2 "read: unknown argument $1" ;;
    esac
  done
  local usage_json day summary out
  usage_json=$(normalized_usage) || exit $?
  day=$(jq -r '.day' <<<"$usage_json")
  summary=$(ledger_summary_json "$day") || exit $?
  out=$(jq -cn --argjson u "$usage_json" --argjson l "$summary" \
    '{day: $u.day, prompts: $u.prompts, images: $u.images, ledger: $l}') || die 2 "could not build read output"
  if [ "$json" -eq 1 ]; then
    printf '%s\n' "$out"
  else
    printf '%s (read-only; nothing spent)\n' "$(jq -r '.day' <<<"$out")"
    printf '  prompts   %s used / %s left of %s (about %s call(s) at %s each), resets %s\n' \
      "$(jq -r '.prompts.used' <<<"$out")" \
      "$(jq -r '.prompts.remaining' <<<"$out")" \
      "$(jq -r '.prompts.limit' <<<"$out")" \
      "$(jq -r --argjson c "${PROMPT_COST:-7}" '.prompts.remaining / $c | floor' <<<"$out")" \
      "${PROMPT_COST:-7}" \
      "$(jq -r '.prompts.periodEnd // "unknown"' <<<"$out")"
    printf '  images    %s used / %s left of %s, resets %s\n' \
      "$(jq -r '.images.used' <<<"$out")" \
      "$(jq -r '.images.remaining' <<<"$out")" \
      "$(jq -r '.images.limit' <<<"$out")" \
      "$(jq -r '.images.periodEnd // "unknown"' <<<"$out")"
    printf 'ledger %s (%s)\n' "$day" "$LEDGER"
    print_summary_text "$summary"
  fi
}

cmd_reserve() {
  need jq
  local kind="" want=0 slots=1 requester="" json=0
  while [ $# -gt 0 ]; do
    case "$1" in
    --kind) kind=${2:-}; shift 2 ;;
    --want) want=${2:-}; shift 2 ;;
    --slots) slots=${2:-}; shift 2 ;;
    --requester) requester=${2:-}; shift 2 ;;
    --json) json=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) die 2 "reserve: unknown argument $1" ;;
    esac
  done
  kind=$(norm_kind "$kind") || exit $?
  is_uint "$want" || die 2 "reserve: --want must be a non-negative integer (quota units)"
  is_uint "$slots" && [ "$slots" -gt 0 ] || die 2 "reserve: --slots must be a positive integer"
  if [ -n "$requester" ]; then requester=$(norm_requester "$requester") || exit $?; fi
  local usage_json now period_end left reserve_units held final share allow verdict reason out
  usage_json=$(normalized_usage) || exit $?
  now=${CPG_NOW_EPOCH:-$(epoch)}
  if [ "$kind" = prompt ]; then
    left=$(jq -r '.prompts.remaining' <<<"$usage_json")
    period_end=$(jq -r '.prompts.periodEnd // empty' <<<"$usage_json")
    reserve_units=$PROMPT_RESERVE_UNITS
  else
    left=$(jq -r '.images.remaining' <<<"$usage_json")
    period_end=$(jq -r '.images.periodEnd // empty' <<<"$usage_json")
    reserve_units=$IMAGE_RESERVE_UNITS
  fi
  is_uint "$left" || left=0
  is_uint "$reserve_units" || reserve_units=0
  final=0
  if [ -n "$period_end" ]; then
    local pe
    pe=$(jq -rn --arg t "$period_end" '$t | fromdateiso8601? // empty' 2>/dev/null || true)
    if is_uint "$pe" && [ $((pe - now)) -le $((FINAL_WINDOW_MIN * 60)) ]; then
      final=1
    fi
  fi
  held=$reserve_units
  [ "$final" -eq 1 ] && held=0
  share=$((left / slots))
  allow=$((left - held))
  [ "$share" -lt "$allow" ] && allow=$share
  [ "$allow" -lt 0 ] && allow=0
  if [ "$want" -gt "$allow" ]; then
    verdict=deny
    reason="want $want exceeds allow $allow (remaining $left, held_reserve $held, slots $slots)"
  else
    verdict=allow
    reason="want $want within allow $allow"
  fi
  out=$(jq -cn \
    --arg kind "$kind" --arg requester "$requester" \
    --argjson remaining "$left" --argjson reserve "$reserve_units" \
    --argjson held "$held" --argjson final "$final" \
    --argjson slots "$slots" --argjson allow "$allow" --argjson want "$want" \
    --arg verdict "$verdict" --arg reason "$reason" \
    --argjson usage "$usage_json" '
    {kind: $kind, requester: (if $requester == "" then null else $requester end),
     remaining: $remaining, reserve: $reserve, reserve_held: $held,
     final_window: ($final == 1), slots: $slots, allow: $allow, want: $want,
     verdict: $verdict, reason: $reason,
     period_end: ($usage[$kind + "s"].periodEnd)}') || die 2 "reserve: could not build output"
  if [ "$json" -eq 1 ]; then
    printf '%s\n' "$out"
  else
    printf 'cpg-ledger: reserve kind=%s requester=%s remaining=%s reserve_held=%s final_window=%s slots=%s allow=%s want=%s verdict=%s\n' \
      "$kind" "${requester:-any}" "$left" "$held" "$final" "$slots" "$allow" "$want" "$verdict"
  fi
  [ "$verdict" = allow ] || exit 6
}

cmd=${1:-}
case "$cmd" in
-h | --help | help | '')
  usage
  exit 0
  ;;
esac
shift || true
case "$cmd" in
read) cmd_read "$@" ;;
ledger) cmd_ledger "$@" ;;
record) cmd_record "$@" ;;
verdict) cmd_verdict "$@" ;;
reserve) cmd_reserve "$@" ;;
*) die 2 "unknown command: $cmd (read | ledger | record | verdict | reserve)" ;;
esac
