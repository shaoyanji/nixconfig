#!/usr/bin/env bash
# Regression fixture for `task checks:clanker:browser:hygiene` — seed the
# measured regressions separately: canonical browser TMPDIR leaves the tmpfs,
# the legacy adapter does not clean its runtime on close, and the janitor no
# longer preserves unfetched output. Each seeded tree must exit 1 and name the
# missing containment; HEAD must pass.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
. "$repo/tests/lib/fixture-tree.sh"
command -v git >/dev/null ||
  { echo "fixture: need git" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fixture_tree "$tmp/wt" HEAD ||
  { echo "fixture: cannot materialise the tree" >&2; exit 2; }

mkdir -p "$tmp/wt/scripts/task"
cp "$repo/scripts/task/clanker-browser-hygiene-check.sh" "$tmp/wt/scripts/task/"
cp "$repo/scripts/task/clanker.sh" "$tmp/wt/scripts/task/"
cp "$repo/scripts/task/clanker-container.sh" "$tmp/wt/scripts/task/"
cp "$repo/scripts/task/clanker-janitor.sh" "$tmp/wt/scripts/task/"
cp "$repo/scripts/task/clanker-browser.sh" "$tmp/wt/scripts/task/"

if ! python3 - "$tmp/wt/scripts/task/clanker.sh" <<'SEED'
import sys
path = sys.argv[1]
s = open(path).read()
s = s.replace('mkdir -p /job/out /browser/home /browser/xdg-cache /browser/tmp', 'mkdir -p /job/out /browser/home /browser/xdg-cache', 1)
s = s.replace('export HOME=/browser/home XDG_CACHE_HOME=/browser/xdg-cache TMPDIR=/browser/tmp CLANKER_OUT=/job/out', 'export HOME=/browser/home XDG_CACHE_HOME=/browser/xdg-cache CLANKER_OUT=/job/out', 1)
assert 'TMPDIR=/browser/tmp' not in s, 'tmpfs TMPDIR seed did not apply — reseed the fixture'
open(path, 'w').write(s)
SEED
then
  echo "fixture: seeding canonical case failed" >&2
  exit 2
fi

fail=0
out=$(cd "$tmp/wt" && bash scripts/task/clanker-browser-hygiene-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'ephemeral browser tmpfs' <<<"$out" ; then
  echo "ok   seeded canonical tmpfs regression refused, exit 1"
else
  echo "FAIL canonical seed: rc=$rc — expected exit 1 naming the missing browser tmpfs containment"; echo "$out" | tail -8; fail=1
fi

cp "$repo/scripts/task/clanker.sh" "$tmp/wt/scripts/task/clanker.sh"
if ! python3 - "$tmp/wt/scripts/task/clanker-browser.sh" <<'SEED'
import sys
path = sys.argv[1]
s = open(path).read()
needle = 'cmd="$cmd; rc=\\$?; rm -rf $runtimeq; exit \\$rc"'
assert needle in s, 'close cleanup anchor missing — reseed the fixture'
s = s.replace(needle, 'cmd="$cmd; rc=\\$?; exit \\$rc"', 1)
open(path, 'w').write(s)
SEED
then
  echo "fixture: seeding adapter case failed" >&2
  exit 2
fi

out=$(cd "$tmp/wt" && bash scripts/task/clanker-browser-hygiene-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'close does not remove' <<<"$out" ; then
  echo "ok   seeded missing close cleanup refused, exit 1"
else
  echo "FAIL adapter seed: rc=$rc — expected exit 1 naming the missing close cleanup"; echo "$out" | tail -8; fail=1
fi

cp "$repo/scripts/task/clanker-browser.sh" "$tmp/wt/scripts/task/clanker-browser.sh"
if ! python3 - "$tmp/wt/scripts/task/clanker-janitor.sh" <<'SEED'
import sys
path = sys.argv[1]
s = open(path).read()
needle = 'if [ -f "$sdir/out.fetched" ]; then'
assert needle in s, 'out.fetched anchor missing — reseed the fixture'
s = s.replace(needle, 'if true; then', 1)
open(path, 'w').write(s)
SEED
then
  echo "fixture: seeding janitor case failed" >&2
  exit 2
fi

out=$(cd "$tmp/wt" && bash scripts/task/clanker-browser-hygiene-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'preserves unfetched' <<<"$out" ; then
  echo "ok   seeded unfetched-output cleanup regression refused, exit 1"
else
  echo "FAIL janitor seed: rc=$rc — expected exit 1 naming the unfetched-output invariant"; echo "$out" | tail -8; fail=1
fi

cp "$repo/scripts/task/clanker-janitor.sh" "$tmp/wt/scripts/task/clanker-janitor.sh"
if ! python3 - "$tmp/wt/scripts/task/clanker-janitor.sh" <<'SEED'
import sys
path = sys.argv[1]
s = open(path).read()
needle = '"$jobs"/*|"$srcroot"/*|"$status"/*'
assert needle in s, 'status boundary anchor missing — reseed the fixture'
s = s.replace(needle, '"$jobs"/*|"$srcroot"/*', 1)
open(path, 'w').write(s)
SEED
then
  echo "fixture: seeding status-boundary case failed" >&2
  exit 2
fi

out=$(cd "$tmp/wt" && bash scripts/task/clanker-browser-hygiene-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'status boundary' <<<"$out" ; then
  echo "ok   seeded status-boundary regression refused, exit 1"
else
  echo "FAIL status-boundary seed: rc=$rc — expected exit 1 naming the status boundary"; echo "$out" | tail -8; fail=1
fi

cp "$repo/scripts/task/clanker-janitor.sh" "$tmp/wt/scripts/task/clanker-janitor.sh"
out=$(bash "$repo/scripts/task/clanker-browser-hygiene-check.sh" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; echo "$out" | tail -6; fail=1
fi

[ "$fail" = 0 ] && echo "clanker-browser-hygiene:test: all cases pass"
exit "$fail"
