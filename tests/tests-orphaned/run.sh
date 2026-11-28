#!/usr/bin/env bash
# Regression fixture for `task checks:tests:orphaned`.
#
# The real failure is 50e4eaab: nine task blocks left taskfiles/checks.yml while
# their scripts and fixtures stayed on disk, and nothing named them again. Each
# case seeds that shape into a temp tree, because a rule no case deletes is a
# rule nobody knows works.
#
# Cases: a fixture named by a taskfile command exits 0; the same tree with the
# command deleted exits 1 naming the path; a fixture named only by another
# fixture exits 0 (a suite calling a suite is a runner); a fixture named only in
# a comment exits 1 (a comment runs nothing); a tree with no tests/ and a tree
# with no taskfiles/ each exit 2, never 0. The live tree exits 0.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/tests-orphaned-check.sh"

[ -f "$gate" ] || {
  echo "fixture: no gate at $gate" >&2
  exit 2
}

fail=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

seed() {
  mkdir -p "$1/tests/one" "$1/tests/two" "$1/taskfiles" "$1/scripts/task"
  printf '#!/usr/bin/env bash\ntrue\n' >"$1/tests/one/run.sh"
  printf '#!/usr/bin/env bash\ntrue\n' >"$1/tests/two/run.sh"
  cat >"$1/taskfiles/checks.yml" <<'YAML'
version: "3"
tasks:
  checks:one:test:
    desc: one
    cmds:
      - bash tests/one/run.sh
YAML
}

report() {
  echo "FAIL $1"
  printf '%s\n' "$2" | tail -6
  fail=1
}

# Case 1 — the seeded tree, where the taskfile names tests/one and not tests/two.
seed "$tmp/basic"
out="$(bash "$gate" "$tmp/basic" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'tests/two/run.sh'; then
  echo "ok   a fixture no task names refused, path named, exit 1"
else
  report "unwired fixture: rc=$rc — expected exit 1 naming tests/two/run.sh" "$out"
fi

# Case 2 — the taskfile names both: nothing is orphaned.
seed "$tmp/wired"
printf '      - bash tests/two/run.sh\n' >>"$tmp/wired/taskfiles/checks.yml"
out="$(bash "$gate" "$tmp/wired" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   two fixtures, both named, exit 0"
else
  report "wired tree: rc=$rc — expected exit 0" "$out"
fi

# Case 3 — 50e4eaab's shape: the task block is gone, the fixture is not.
seed "$tmp/blocks-gone"
cat >"$tmp/blocks-gone/taskfiles/checks.yml" <<'YAML'
version: "3"
tasks:
  checks:unrelated:
    desc: a sweep with no fixture
    cmds:
      - bash scripts/task/nothing.sh
YAML
out="$(bash "$gate" "$tmp/blocks-gone" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'tests/one/run.sh' &&
  printf '%s' "$out" | grep -q 'tests/two/run.sh'; then
  echo "ok   a deleted task block leaves both fixtures named, exit 1"
else
  report "block deleted: rc=$rc — expected exit 1 naming both fixtures" "$out"
fi

# Case 4 — a fixture calling a fixture is a runner.
seed "$tmp/nested"
printf '      - bash tests/two/run.sh\n' >>"$tmp/nested/tests/one/run.sh"
if ! grep -q 'tests/two/run.sh' "$tmp/nested/tests/one/run.sh"; then
  echo "fixture: the nested call was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/nested" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   a fixture named by another fixture accepted, exit 0"
else
  report "nested runner: rc=$rc — expected exit 0" "$out"
fi

# Case 5 — a comment naming the path is not a runner.
seed "$tmp/commented"
printf '# TODO: bash tests/two/run.sh was dropped with its task\n' >>"$tmp/commented/taskfiles/checks.yml"
out="$(bash "$gate" "$tmp/commented" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'tests/two/run.sh'; then
  echo "ok   a comment is not a runner, exit 1"
else
  report "comment only: rc=$rc — expected exit 1 naming the fixture" "$out"
fi

# Case 6 — nothing to read is not a pass.
mkdir -p "$tmp/notests"
out="$(bash "$gate" "$tmp/notests" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'no tests/'; then
  echo "ok   a tree with no tests dir cannot tell, exit 2"
else
  report "no tests dir: rc=$rc — expected exit 2" "$out"
fi

mkdir -p "$tmp/notaskfiles/tests/one"
printf '#!/usr/bin/env bash\ntrue\n' >"$tmp/notaskfiles/tests/one/run.sh"
out="$(bash "$gate" "$tmp/notaskfiles" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'no taskfiles/'; then
  echo "ok   a tree with no taskfiles cannot tell, exit 2"
else
  report "no taskfiles: rc=$rc — expected exit 2" "$out"
fi

# Case 7 — the live tree.
out="$(bash "$gate" "$repo" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   live tree accepted, exit 0"
else
  report "live tree: rc=$rc — expected exit 0" "$out"
fi

exit "$fail"
