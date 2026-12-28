#!/usr/bin/env bash
# Sourced by scripts/task/hermes-check.sh. Splits the paused Hermes cron jobs
# into intentional (listed) and unexpected (everything else).
#
# A job is paused when `enabled` is false or `state` is "paused" in
# ~/.hermes/cron/jobs.json. A listed job is one whose id or name appears in
#   * the allowlist file (default ~/.config/hermes/paused-ok): one id or name per
#     line, `#` starts a comment, blank lines are ignored;
#   * HERMES_CHECK_PAUSED_OK: ids or names separated by spaces or commas.
# (jq's `.enabled // true` reads false as absent, so the test is `.enabled == false`.)
# Matching is exact on the id and on the name. Needs jq.

# hermes_paused_ok_tokens FILE: print the allowed ids and names, one per line.
hermes_paused_ok_tokens() {
  local file="${1:-}"
  if [ -n "$file" ] && [ -r "$file" ]; then
    sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$file" | grep -v '^$'
  fi
  if [ -n "${HERMES_CHECK_PAUSED_OK:-}" ]; then
    printf '%s\n' "$HERMES_CHECK_PAUSED_OK" | tr ', ' '\n\n' | grep -v '^$'
  fi
  return 0
}

# hermes_paused_classify JOBS_JSON [OK_FILE]: one line per paused job,
# `ok<TAB>id/name` when listed, `paused<TAB>id/name` when not. Prints nothing
# when no job is paused. Returns 1 when jq cannot read the file.
hermes_paused_classify() {
  local jobs="$1" okfile="${2:-}" tokens line id name
  tokens="$(hermes_paused_ok_tokens "$okfile")"
  line="$(jq -r '(.jobs // [])[]
    | select(.enabled == false or (.state // "") == "paused")
    | [((.id // "") | if . == "" then "?" else . end),
       ((.name // "") | if . == "" then "?" else . end)] | @tsv' "$jobs" 2>/dev/null)" || return 1
  [ -n "$line" ] || return 0
  while IFS=$'\t' read -r id name; do
    # "?" stands for a missing or empty field and never matches; a blank line in
    # $tokens (empty list) would otherwise match an empty pattern.
    if { [ "$id" != "?" ] && [ -n "$tokens" ] && grep -qxF -e "$id" <<<"$tokens"; } ||
      { [ "$name" != "?" ] && [ -n "$tokens" ] && grep -qxF -e "$name" <<<"$tokens"; }; then
      printf 'ok\t%s/%s\n' "$id" "$name"
    else
      printf 'paused\t%s/%s\n' "$id" "$name"
    fi
  done <<<"$line"
}
