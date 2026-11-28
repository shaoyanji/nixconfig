#!/usr/bin/env bash
# checks:tests:wired — a fixture no suite runs proves nothing.
#
# Why (2026-11-28): `checks:*:test` tasks existed that nothing depended on — not
# `checks:quick`, not another suite, not a chain check. Eighteen of them, found by
# asking the taskfile for every `:test` and every `- task:` edge. Automation that
# no sweep invokes is worse than absent: the gate it was written for reads as
# fixtured, and the fixture rots. Two of the eighteen were red the day this gate
# was written (`checks:kernel:collision:test` cannot resolve its pinned rev here,
# `checks:sops:key-coverage:test` fails on this host), and nothing had said so
# since they stopped being wired.
#
# A `:test` is wired when some other task depends on it. When it cannot be a
# sweep case — it reads a live deployment, costs an eval the sweep cannot afford,
# or needs a host that is not this one — it is declared in
# `scripts/task/tests-manual.tsv` with the reason, and that file is the record.
# The declaration is checked both ways: a name that is not a task, a reason left
# empty, and a name both manual and wired are all drift, because a manual list
# that drifts is how a fixture disappears quietly a second time.
#
# Usage: tests-wired-check.sh [ROOT]   (ROOT defaults to this checkout)
# Exit 0 = every fixture runs somewhere or is declared, 1 = one is not,
#      2 = no taskfiles to read.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${1:-${ROOT:-$(cd "$here/../.." && pwd)}}"
root="${root%/}"

[ -d "$root/taskfiles" ] || {
  echo "tests-wired: no taskfiles/ under $root — nothing to read" >&2
  exit 2
}

exec python3 - "$root" <<'PY'
import glob
import os
import re
import sys

root = sys.argv[1]
manual_path = os.path.join(root, "scripts/task/tests-manual.tsv")

shards = sorted(glob.glob(os.path.join(root, "taskfiles", "*.yml")))
top = os.path.join(root, "Taskfile.yml")
if os.path.exists(top):
    shards.append(top)
if not shards:
    print("tests-wired: no taskfile shards under %s" % root, file=sys.stderr)
    sys.exit(2)

DEF = re.compile(r"^  ([A-Za-z0-9][A-Za-z0-9:_-]*):\s*$")
DEP = re.compile(r"^\s*-\s+task:\s+([A-Za-z0-9:_*-]+)\s*$")

defined = set()
deps = set()
for path in shards:
    for line in open(path, errors="replace"):
        if line.lstrip().startswith("#"):
            continue
        m = DEF.match(line)
        if m:
            defined.add(m.group(1))
            continue
        m = DEP.match(line)
        if m:
            deps.add(m.group(1))

if not defined:
    print("tests-wired: %d shard(s) declare no task — cannot tell" % len(shards), file=sys.stderr)
    sys.exit(2)

manual = {}
if os.path.exists(manual_path):
    for n, line in enumerate(open(manual_path, errors="replace"), 1):
        text = line.rstrip("\n")
        if not text.strip() or text.lstrip().startswith("#"):
            continue
        parts = text.split("\t")
        if len(parts) < 2:
            print("tests-wired: %s:%d is not `name<TAB>why`" % (
                os.path.relpath(manual_path, root), n), file=sys.stderr)
            sys.exit(1)
        manual[parts[0].strip()] = parts[1].strip()

bad = 0
for name, why in sorted(manual.items()):
    if name not in defined:
        print("OVER  %-12s %s names no task" % ("tests-wired", name))
        bad += 1
    elif not why:
        print("OVER  %-12s %s is declared with no reason" % ("tests-wired", name))
        bad += 1
    elif name in deps:
        print("OVER  %-12s %s is declared manual and also wired — drop the stale row" % (
            "tests-wired", name))
        bad += 1

for name in sorted(defined):
    if not name.endswith(":test") or name in deps or name in manual:
        continue
    print("OVER  %-12s %s — no task depends on it: wire it into checks:quick, "
          "or declare it in scripts/task/tests-manual.tsv with the reason" % (
              "tests-wired", name))
    bad += 1

if bad:
    print("tests-wired: %d unwired or misdeclared fixture(s) across %d task(s)" % (
        bad, len(defined)), file=sys.stderr)
    sys.exit(1)

print("ok     tests wired: every :test runs from a suite or is declared manual "
      "(%d task(s), %d declared)" % (len(defined), len(manual)))
sys.exit(0)
PY
