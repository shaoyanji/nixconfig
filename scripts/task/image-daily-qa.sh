#!/usr/bin/env bash
# image-daily-qa.sh — bounded QA checklist with explicit PASS/FAIL gates.
#
# A weak model runs exactly one command:
#   bash scripts/task/image-daily-qa.sh
# and reads PASS/FAIL per gate plus the final summary. Every gate is read-only
# and spends no image allowance. Exit 0 only when every gate passes.
#
# Gates:
#   1 syntax    every scripts/task/image-daily*.sh parses (`bash -n`)
#   2 structure publish gate (dispatch, judge fallback, breakers, shrink guard)
#   3 inventory inventory schema, One Working Part, 195s pacing, 20x5, 0/0/0/10
#   4 batch     planned batches <=20 x <=5, pacing 195s, reserve held, filler last
#   5 verify    Cloudinary + bountystash-assets manifest verified end to end (dry)
#
# Env: SKIP_SERVED=1, HEAD_SAMPLE=2, IMAGES_ROOT=.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/../.." && pwd)
export IMAGE_DAILY_NO_BRIEFS=1
source "$here/image-daily-lib.sh"

fail=0
gate() {
  local name=$1
  shift
  if "$@" >/tmp/image-daily-qa.$$ 2>&1; then
    printf 'PASS %-10s — %s\n' "$name" "$(tail -1 /tmp/image-daily-qa.$$)"
  else
    local rc=$?
    printf 'FAIL %-10s — rc=%s\n' "$name" "$rc"
    sed 's/^/  /' /tmp/image-daily-qa.$$ | head -20
    fail=1
  fi
  rm -f /tmp/image-daily-qa.$$
}

syntax_check() {
  local f bad=0
  for f in "$repo"/scripts/task/image-daily*.sh; do
    bash -n "$f" || bad=1
  done
  [ "$bad" -eq 0 ] || return 1
  printf 'all image-daily shell scripts parse\n'
}

gate syntax syntax_check
gate structure bash "$repo/scripts/task/image-daily.sh" gate
gate inventory bash "$repo/scripts/task/image-daily.sh" inventory --check

batch_check() {
  local out
  out=$(timeout 60 bash "$repo/scripts/task/image-daily.sh" batch check) || { printf '%s\n' "$out"; return 1; }
  printf '%s\n' "$out"
}
gate batch batch_check

verify_check() {
  local out rc
  out=$(timeout 180 bash "$repo/scripts/task/image-daily.sh" verify) ; rc=$?
  printf '%s\n' "$out"
  return "$rc"
}
gate verify verify_check

if [ "$fail" -eq 0 ]; then
  printf 'QA PASS: all 5 gates passed (dry, nothing generated or published)\n'
  exit 0
fi
printf 'QA FAIL: one or more gates failed; do not spend or publish\n'
exit 1
