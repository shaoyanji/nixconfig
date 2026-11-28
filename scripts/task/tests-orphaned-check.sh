#!/usr/bin/env bash
# checks:tests:orphaned — a fixture whose task block was deleted is a procedure
# nobody runs, and nothing else notices.
#
# Why (2026-11-28): 50e4eaab rewrote 256 lines of taskfiles/checks.yml while its
# subject was the site-orphan walk. It took nine gate task blocks with it —
# checks:tests:wired among them, which is the gate that would have said so — and
# dropped sixteen `checks:quick` deps. Their registry rows survived, so
# `check:verify` caught the rows; the five fixtures underneath did not: four
# scripts and five tests dirs stayed on disk with no task to run them, and
# nothing named them again. `checks:tests:wired` reads the task side (a `:test`
# nothing depends on); this reads the file side, so deleting a row along with its
# task cannot hide it.
#
# A fixture is wired when its path is named by a line some runner executes: a
# taskfile command, another script, or another fixture. Comment lines do not
# count, which is the same rule `checks:tests:wired` applies to task names.
#
# Usage: tests-orphaned-check.sh [ROOT]   (ROOT defaults to this checkout)
# Exit 0 = every fixture is reachable, 1 = an orphan, 2 = nothing to read.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${1:-${ROOT:-$(cd "$here/../.." && pwd)}}"
root="${root%/}"

[ -d "$root/tests" ] || {
  echo "tests-orphaned: no tests/ under $root — nothing to read" >&2
  exit 2
}
[ -d "$root/taskfiles" ] || {
  echo "tests-orphaned: no taskfiles/ under $root — no runner to check" >&2
  exit 2
}

exec python3 - "$root" <<'PY'
import glob
import os
import sys

root = sys.argv[1]
self_path = os.path.realpath(__file__) if "__file__" in dir() else ""


def live_lines(path):
    for line in open(path, errors="replace"):
        stripped = line.lstrip()
        if stripped.startswith("#"):
            continue
        yield line


def runners(skip):
    paths = sorted(glob.glob(os.path.join(root, "taskfiles", "*.yml")))
    top = os.path.join(root, "Taskfile.yml")
    if os.path.exists(top):
        paths.append(top)
    paths += sorted(glob.glob(os.path.join(root, "scripts", "**", "*.sh"), recursive=True))
    paths += sorted(glob.glob(os.path.join(root, "tests", "**", "*.sh"), recursive=True))
    text = []
    for path in paths:
        if os.path.realpath(path) in skip:
            continue
        text.extend(live_lines(path))
    return "".join(text), len(paths)


fixtures = sorted(glob.glob(os.path.join(root, "tests", "*", "run.sh")))
if not fixtures:
    print("tests-orphaned: no tests/*/run.sh under %s — cannot tell" % root, file=sys.stderr)
    sys.exit(2)

orphans = 0
for path in fixtures:
    rel = os.path.relpath(path, root).replace(os.sep, "/")
    text, count = runners({os.path.realpath(path), self_path})
    if not text.strip():
        print("tests-orphaned: no runner text under %s — cannot tell" % root, file=sys.stderr)
        sys.exit(2)
    if rel in text:
        continue
    print("OVER  %-14s %s — no task, script or fixture names it: wire it into a "
          "taskfile, or delete it" % ("tests-orphaned", rel))
    orphans += 1

if orphans:
    print("tests-orphaned: %d of %d fixture(s) run nowhere" % (orphans, len(fixtures)),
          file=sys.stderr)
    sys.exit(1)

print("ok     tests orphaned: %d fixture(s), each named by a taskfile, a script or "
      "another fixture" % len(fixtures))
sys.exit(0)
PY
