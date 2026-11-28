#!/usr/bin/env bash
# Regression fixture for `task checks:tests:wired` — the wiring gate must fire on
# a fixture nothing depends on, and must refuse a manual list that drifts.
#
# The drift it exists for: eighteen `checks:*:test` tasks were referenced by no
# suite on 2026-11-28, two of them red, and nothing said so — a gate whose
# fixture no sweep runs reads as fixtured while its cases rot.
#
# Cases: an unwired `:test` exits 1 naming it; the same tree with that name in
# tests-manual.tsv exits 0; a manual row naming no task, a row with no reason,
# and a row for a task that is also wired each exit 1; a tree with no taskfiles
# exits 2. Text only, no eval, no git.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/tests-wired-check.sh"

[ -f "$gate" ] || {
  echo "fixture: no gate at $gate" >&2
  exit 2
}

fail=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

seed() { # seed DIR — a shard with one wired and one orphaned :test
  mkdir -p "$1/taskfiles" "$1/scripts/task"
  cat >"$1/taskfiles/checks.yml" <<'YAML'
version: '3'

tasks:
  checks:quick:
    desc: suite
    deps:
      - task: checks:wired:test

  checks:wired:
    desc: a gate
    cmds:
      - echo wired

  checks:wired:test:
    desc: its fixture
    cmds:
      - echo fixture

  checks:orphan:
    desc: a gate nothing runs
    cmds:
      - echo orphan

  checks:orphan:test:
    desc: its fixture, referenced nowhere
    cmds:
      - echo fixture
YAML
}

report() {
  echo "FAIL $1"
  printf '%s\n' "$2" | tail -6
  fail=1
}

# Case 1 — the orphan is named.
seed "$tmp/orphan"
out="$(bash "$gate" "$tmp/orphan" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'checks:orphan:test'; then
  echo "ok   an unwired :test refused, named, exit 1"
else
  report "orphan: rc=$rc — expected exit 1 naming checks:orphan:test" "$out"
fi

# Case 2 — declaring it manual with a reason is enough.
printf 'checks:orphan:test\treads the live site: network, not a sweep case\n' \
  >"$tmp/orphan/scripts/task/tests-manual.tsv"
out="$(bash "$gate" "$tmp/orphan" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   a declared reason clears it, exit 0"
else
  report "declared: rc=$rc — expected exit 0" "$out"
fi

# Case 3 — a manual row naming no task.
seed "$tmp/ghost"
printf 'checks:ghost:test\tlong gone\n' >"$tmp/ghost/scripts/task/tests-manual.tsv"
printf 'checks:orphan:test\tnot a sweep case\n' >>"$tmp/ghost/scripts/task/tests-manual.tsv"
out="$(bash "$gate" "$tmp/ghost" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'checks:ghost:test names no task'; then
  echo "ok   a manual row naming no task refused, exit 1"
else
  report "ghost row: rc=$rc — expected exit 1 naming checks:ghost:test" "$out"
fi

# Case 4 — a manual row with no reason.
seed "$tmp/noreason"
printf 'checks:orphan:test\t\n' >"$tmp/noreason/scripts/task/tests-manual.tsv"
out="$(bash "$gate" "$tmp/noreason" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'with no reason'; then
  echo "ok   a row with an empty reason refused, exit 1"
else
  report "no reason: rc=$rc — expected exit 1" "$out"
fi

# Case 5 — a row for a task that is also wired: the list would hide a dead row.
seed "$tmp/stale"
printf 'checks:wired:test\tsuperseded\nchecks:orphan:test\tnot a sweep case\n' \
  >"$tmp/stale/scripts/task/tests-manual.tsv"
out="$(bash "$gate" "$tmp/stale" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'also wired'; then
  echo "ok   a stale manual row refused, exit 1"
else
  report "stale row: rc=$rc — expected exit 1 naming the wired row" "$out"
fi

# Case 6 — nothing to read.
mkdir -p "$tmp/empty"
out="$(bash "$gate" "$tmp/empty" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'no taskfiles'; then
  echo "ok   a tree with no taskfiles cannot tell, exit 2"
else
  report "empty tree: rc=$rc — expected exit 2" "$out"
fi

# Case 7 — the live tree.
out="$(bash "$gate" "$repo" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   the live tree is wired, exit 0"
else
  report "live tree: rc=$rc — expected exit 0" "$out"
fi

exit "$fail"
