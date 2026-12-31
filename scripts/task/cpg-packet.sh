#!/usr/bin/env bash
# cpg-packet.sh — one question, one answer, one bounded packet, dry-run first.
#
# Enforces the packet discipline the cpg skill asks for:
#   - the packet is at most MAX characters (default 15,000); over the cap is a
#     refusal, never a silent cut
#   - material goes in the prompt argument: read from --material or
#     --material-file (a regular file), never stdin; stdin is closed on send
#   - one question one answer: the question carries exactly one '?' at its end
#   - output is bounded: the packet names MAX_LINES/MAX_CHARS and a reply over
#     the bound is reported, saved whole, and only an excerpt is printed
#   - send is opt-in: without --send nothing is called and nothing is logged
#   - every send is logged with requester (Matt, Claude, Quill), purpose, model
#     and measured query delta in cpg-ledger.sh, and earns one verdict
#     (used/ignored/wrong) when the requester reads the answer
#
#   cpg-packet.sh send --question Q --requester R --purpose P
#                     [--material TEXT | --material-file FILE]
#                     [--model M] [--max-lines N] [--max-chars N]
#                     [--out FILE] [--json] [--send]
#   cpg-packet.sh check  ... (same validation, never sends)
#   cpg-packet.sh verdict PACKET used|ignored|wrong [--note TEXT]
#
# Exit: 0 ok (dry run, sent, or verdict logged) · 1 call failed ·
#       2 bad input, empty packet, or over the cap · 3 usage unreadable ·
#       4 unknown packet or duplicate verdict · 6 budget cannot cover one call
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ledger="$here/cpg-ledger.sh"
STATE_DIR=${CPG_LEDGER_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/cpg-budget}
MAX=${MAX:-15000}
COST_PER_CALL=${COST_PER_CALL:-7}
MODEL=${MODEL:-claude-haiku-5-5}
MAX_LINES=${MAX_LINES:-12}
MAX_CHARS=${MAX_CHARS:-2000}

die() {
  local code=$1
  shift
  printf 'cpg-packet: %s\n' "$*" >&2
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

is_uint() { case "${1:-}" in '' | *[!0-9]*) return 1 ;; esac; return 0; }

strip() { sed -e $'s/\x1b\\[[0-9;?]*[a-zA-Z]//g' -e 's/\r//g'; }

usage_pair() {
  if [ -n "${CPG_USAGE_FILE:-}" ]; then
    jq -r '[.usage.dailyQueries.used, .usage.dailyQueries.remaining] | @tsv' "$CPG_USAGE_FILE" 2>/dev/null || true
  else
    cpg usage --json 2>/dev/null |
      jq -r '[.usage.dailyQueries.used, .usage.dailyQueries.remaining] | @tsv' 2>/dev/null || true
  fi
}

new_packet_id() {
  local rnd
  rnd=$(od -An -tx1 -N2 /dev/urandom 2>/dev/null | tr -d ' \n')
  printf 'pkt-%s-%s\n' "$(date -u +%Y%m%dT%H%M%SZ)" "${rnd:-$$}"
}

cmd_verdict() {
  exec bash "$ledger" verdict "$@"
}

cmd_packet() { # mode=check|send
  local mode=$1
  shift
  need jq
  local question="" requester="" purpose="" material="" material_file=""
  local material_seen=0 model="$MODEL" max_lines="$MAX_LINES" max_chars="$MAX_CHARS"
  local out_path="" json=0 do_send=0
  [ "$mode" = send ] || do_send=0

  while [ $# -gt 0 ]; do
    case "$1" in
    --question) question=${2:-}; shift 2 ;;
    --requester) requester=${2:-}; shift 2 ;;
    --purpose) purpose=${2:-}; shift 2 ;;
    --material) material=${2:-}; material_seen=1; shift 2 ;;
    --material-file) material_file=${2:-}; material_seen=1; shift 2 ;;
    --model) model=${2:-}; shift 2 ;;
    --max-lines) max_lines=${2:-}; shift 2 ;;
    --max-chars) max_chars=${2:-}; shift 2 ;;
    --out) out_path=${2:-}; shift 2 ;;
    --json) json=1; shift ;;
    --send)
      [ "$mode" = send ] || die 2 "--send is not valid with check; use 'cpg-packet.sh send'"
      do_send=1
      shift
      ;;
    -h | --help) usage; exit 0 ;;
    *) die 2 "unknown argument: $1" ;;
    esac
  done

  case "$(printf '%s' "$requester" | tr '[:upper:]' '[:lower:]')" in
  matt | claude | quill) requester=$(printf '%s' "$requester" | tr '[:upper:]' '[:lower:]') ;;
  *) die 2 "--requester must be Matt, Claude or Quill (got '${requester:-}')" ;;
  esac
  [ -n "${purpose// /}" ] || die 2 "--purpose is required and cannot be empty"
  is_uint "$max_lines" && [ "$max_lines" -gt 0 ] || die 2 "--max-lines must be a positive integer"
  is_uint "$max_chars" && [ "$max_chars" -gt 0 ] || die 2 "--max-chars must be a positive integer"

  # One question, one answer: exactly one '?' and it closes the question.
  question=$(printf '%s' "$question" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
  [ -n "$question" ] || die 2 "--question is required"
  local qmark
  qmark=$(printf '%s' "$question" | tr -cd '?' | wc -c | tr -d ' ')
  [ "$qmark" -eq 1 ] || die 2 "one question, one answer: the question must contain exactly one '?' (found $qmark)"
  case "$question" in
  *\?) ;;
  *) die 2 "one question, one answer: the question must end with '?'" ;;
  esac

  # Material in the argument, never stdin. A regular file only: '-' and
  # /dev/stdin are refused so a pipe cannot become the material by accident.
  if [ "$material_seen" -eq 1 ] && [ -n "$material_file" ]; then
    case "$material_file" in
    - | /dev/stdin | /dev/fd/* | /proc/self/fd/*)
      die 2 "material goes in the argument, never stdin: pass --material TEXT or a regular file to --material-file"
      ;;
    esac
    [ -f "$material_file" ] && [ -r "$material_file" ] ||
      die 2 "--material-file must be a readable regular file: $material_file"
    material=$(cat -- "$material_file")
  elif [ "$material_seen" -eq 0 ]; then
    material=""
  fi

  local packet
  packet="You are answering ONE question. You have no tools, no files, no web and no clock. Answer from the question and the material only.

QUESTION:
$question

MATERIAL:
${material:-(none)}

BOUND: Answer in at most $max_lines lines and at most $max_chars characters. No preamble, no follow-up question, one answer only. If the material cannot settle the question, say what is missing in one line."

  local chars
  chars=$(printf '%s' "$packet" | wc -c | tr -d ' ')
  [ "$chars" -gt 0 ] || die 2 "empty packet"
  if [ "$chars" -gt "$MAX" ]; then
    die 2 "packet is $chars characters, $((chars - MAX)) over the $MAX cap — cut the material down, do not truncate here"
  fi

  local id
  id=$(new_packet_id)

  if [ "$do_send" -ne 1 ]; then
    if [ -n "$out_path" ]; then
      printf '%s\n' "$packet" >"$out_path" || die 2 "cannot write $out_path"
    elif [ "$json" -eq 0 ]; then
      printf '%s\n' "$packet"
    fi
    if [ "$json" -eq 1 ]; then
      jq -cn --arg id "$id" --arg requester "$requester" --arg purpose "$purpose" \
        --arg model "$model" --argjson chars "$chars" --argjson max_lines "$max_lines" \
        --argjson max_chars "$max_chars" --arg packet "$packet" \
        '{packet_id: $id, dry_run: true, sent: false, requester: $requester,
          purpose: $purpose, model: $model, prompt_chars: $chars,
          max_lines: $max_lines, max_chars: $max_chars, reserve: "unchecked", packet: $packet}'
    else
      printf 'cpg-packet: dry run id=%s chars=%s requester=%s purpose=%s — nothing sent, nothing logged (pass --send)\n' \
        "$id" "$chars" "$requester" "$purpose" >&2
    fi
    return 0
  fi

  # Reserve gate before the call: a batch larger than allow never starts, and
  # the final window releases the held reserve so quota does not evaporate.
  local gate rc=0
  gate=$(bash "$ledger" reserve --kind prompt --want "$COST_PER_CALL" \
    --requester "$requester" --json 2>/dev/null) || rc=$?
  case "$rc" in
  0) ;;
  6) die 6 "reserve refused: $(jq -r '.reason // "cannot cover one call"' <<<"$gate" 2>/dev/null)" ;;
  3) die 3 "usage unreadable — cannot pay for a call safely (run cpg refresh)" ;;
  *) die "$rc" "reserve gate failed: $(jq -r '.reason // empty' <<<"$gate" 2>/dev/null)" ;;
  esac

  local used_before="" used_after="" spent="" left_now=""
  used_before=$(usage_pair || true)

  local raw="" reply="" call_rc=0
  raw=$(cpg chat -m "$model" -s "$id" "$packet" </dev/null 2>&1) || call_rc=$?
  reply=$(printf '%s' "$raw" | strip)

  used_after=$(usage_pair || true)
  if [ -n "$used_before" ] && [ -n "$used_after" ]; then
    spent=$(( ${used_after%%$'\t'*} - ${used_before%%$'\t'*} ))
    [ "$spent" -ge 0 ] || spent=0
    left_now="${used_after##*$'\t'}"
  else
    spent=$COST_PER_CALL
  fi

  if [ "$call_rc" -ne 0 ] || [ -z "$(printf '%s' "$reply" | tr -d '[:space:]')" ]; then
    # Account honestly: a failed call that still moved the counter is logged.
    if [ "${spent:-0}" -gt 0 ]; then
      bash "$ledger" record --requester "$requester" --purpose "$purpose" \
        --kind prompt --units "$spent" --model "$model" --packet "$id" --chars "$chars" >/dev/null 2>&1 || true
    fi
    printf 'cpg-packet: no answer from %s (exit %s)\n' "$model" "$call_rc" >&2
    printf '%s\n' "$reply" | tail -5 >&2
    exit 1
  fi

  bash "$ledger" record --requester "$requester" --purpose "$purpose" \
    --kind prompt --units "${spent:-$COST_PER_CALL}" --model "$model" \
    --packet "$id" --chars "$chars" >/dev/null || exit 1

  # Keep the packet and the whole reply for the verdict review.
  mkdir -p "$STATE_DIR/packets" 2>/dev/null && chmod 700 "$STATE_DIR" 2>/dev/null || true
  printf '%s\n' "$packet" >"$STATE_DIR/packets/$id.packet.txt" 2>/dev/null || true
  printf '%s\n' "$reply" >"$STATE_DIR/packets/$id.reply.txt" 2>/dev/null || true

  local lines bounded=1 excerpt
  lines=$(printf '%s\n' "$reply" | grep -c '' || true)
  if [ "$lines" -gt "$max_lines" ] || [ "$(printf '%s' "$reply" | wc -c | tr -d ' ')" -gt "$max_chars" ]; then
    bounded=0
    excerpt=$(printf '%s\n' "$reply" | head -n "$max_lines" | cut -c "1-$max_chars")
    printf 'cpg-packet: reply over the bound (%s lines, %s chars; limit %s/%s) — full text at %s\n' \
      "$lines" "$(printf '%s' "$reply" | wc -c | tr -d ' ')" "$max_lines" "$max_chars" \
      "$STATE_DIR/packets/$id.reply.txt" >&2
  else
    excerpt=$reply
  fi

  if [ "$json" -eq 1 ]; then
    jq -cn --arg id "$id" --arg requester "$requester" --arg purpose "$purpose" \
      --arg model "$model" --argjson chars "$chars" --argjson spent "${spent:-null}" \
      --argjson left "${left_now:-null}" --argjson bounded "$bounded" --arg reply "$excerpt" \
      '{packet_id: $id, dry_run: false, sent: true, requester: $requester,
        purpose: $purpose, model: $model, prompt_chars: $chars,
        queries_spent: $spent, queries_left: $left, bounded: ($bounded == 1),
        reply: $reply, verdict: "pending"}'
  else
    printf '%s\n' "$excerpt"
    printf 'cpg-packet: sent id=%s spent=%s queries left=%s bounded=%s — verdict pending (run: cpg-packet.sh verdict %s used|ignored|wrong)\n' \
      "$id" "${spent:-unknown}" "${left_now:-unknown}" "$bounded" "$id" >&2
  fi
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
send) cmd_packet send "$@" ;;
check) cmd_packet check "$@" ;;
verdict) cmd_verdict "$@" ;;
*) die 2 "unknown command: $cmd (send | check | verdict)" ;;
esac
