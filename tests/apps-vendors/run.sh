#!/usr/bin/env bash
# Fixture for scripts/task/apps-vendors-check.sh — the gate on `task apps:vendors`.
#
# The gate reads a printed table, so drift is seeded by mutating the live one
# through its ROWS seam: a downgraded http row, a mailto address standing in for a
# careers page, a copy-paste duplicate, a dropped vendor, a doubled name and a
# deleted fetcher rule. Each of those is the failure the 2026-11-24 gap named —
# a table claiming coverage the lane does not have — and the live table must pass
# unchanged, so a gate that simply failed everything is not green here.
#
# Coverage is asserted both ways, as in tests/apps-scout: a case in EXPECTED that
# no longer runs fails, and so does a case that runs without being listed.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
check="$repo/scripts/task/apps-vendors-check.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

[ -x "$check" ] || [ -f "$check" ] || {
  echo "fixture: $check is missing" >&2
  exit 2
}
command -v task >/dev/null 2>&1 || {
  echo "fixture: task is not installed" >&2
  exit 2
}

live="$work/live.tsv"
if ! ( cd "$repo" && task apps:vendors ) >"$live" 2>"$work/task.err"; then
  echo "fixture: task apps:vendors failed" >&2
  sed -n '1,3p' "$work/task.err" >&2
  exit 2
fi

EXPECTED=(
  "the live table passes"
  "an http entry point is refused"
  "a mailto careers address is refused"
  "a duplicated entry point is refused"
  "a dropped vendor is refused"
  "a doubled vendor name is refused"
  "a deleted fetcher rule is refused"
  "an unreadable table is cannot-tell"
)

ran=()
failed=0
code=0

# run <case> <table>
run() {
  ran+=("$1")
  code=0
  ROWS="$2" bash "$check" >"$work/out" 2>"$work/err" || code=$?
}

fail() {
  printf 'FAIL %s: %s\n' "$1" "$2" >&2
  [ -s "$work/err" ] && printf '  stderr: %s\n' "$(head -c 300 "$work/err")" >&2
  failed=1
}

# expect <case> <table> <code> <stderr-needle>
expect() {
  run "$1" "$2"
  if [ "$code" != "$3" ]; then
    fail "$1" "exit $code, expected $3"
  elif ! grep -qF -- "$4" "$work/err"; then
    fail "$1" "stderr does not name \"$4\""
  fi
}

case="the live table passes"
run "$case" "$live"
if [ "$code" != 0 ]; then
  fail "$case" "exit $code, expected 0"
elif ! grep -qF 'five distinct https entry points' "$work/out"; then
  fail "$case" "stdout: $(head -c 200 "$work/out")"
fi

sed 's#https://www.proxmox.com#http://www.proxmox.com#' "$live" >"$work/http.tsv"
expect "an http entry point is refused" "$work/http.tsv" 1 "Proxmox is not an https page"

awk -F'\t' 'BEGIN{OFS="\t"} NF==4 && $1=="LINBIT" {$4="mailto:jobs@linbit.com"} {print}' \
  "$live" >"$work/mailto.tsv"
expect "a mailto careers address is refused" "$work/mailto.tsv" 1 "LINBIT is not an https page"

awk -F'\t' 'BEGIN{OFS="\t"} {print} NF==4 && $1=="Proxmox" {print}' "$live" >"$work/dupe.tsv"
expect "a duplicated entry point is refused" "$work/dupe.tsv" 1 "expected 5 entry points, the table prints 6"

sed '/^B1 Systems\t/d' "$live" >"$work/dropped.tsv"
expect "a dropped vendor is refused" "$work/dropped.tsv" 1 "expected 5 entry points, the table prints 4"

awk -F'\t' 'BEGIN{OFS="\t"} NF==4 && $1=="Proxmox" {$1="LINBIT"} {print}' \
  "$live" >"$work/doubled.tsv"
expect "a doubled vendor name is refused" "$work/doubled.tsv" 1 "LINBIT is listed twice"

grep -v 'unfetched, not empty' "$live" >"$work/rule.tsv"
expect "a deleted fetcher rule is refused" "$work/rule.tsv" 1 "unfetched, not empty\" is gone"

expect "an unreadable table is cannot-tell" "$work/no-such-file" 2 "cannot read"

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
  echo "apps-vendors: fixture failed" >&2
  exit 1
fi
printf 'ok   apps-vendors: %d cases\n' "${#EXPECTED[@]}"
