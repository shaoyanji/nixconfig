#!/usr/bin/env bash
# Regression fixture for `task checks:niri-flake:chain` — seed the pre-collapse
# sharedModules entry (`inputs.niri.homeModules.niri`). The gate must name the
# dead enable wrapper and exit 1; HEAD must stay clean.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
command -v git >/dev/null ||
  { echo "fixture: need git" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'git -C "$repo" worktree remove --force "$tmp/wt" 2>/dev/null; rm -rf "$tmp"' EXIT

git -C "$repo" worktree add --detach "$tmp/wt" HEAD >/dev/null 2>&1 ||
  { echo "fixture: cannot add worktree" >&2; exit 2; }

# The worktree is HEAD, so the script and shared module list under test —
# possibly uncommitted in the repo — are installed into it rather than assumed.
mkdir -p "$tmp/wt/scripts/task" "$tmp/wt/lib"
cp "$repo/scripts/task/niri-flake-chain-check.sh" "$tmp/wt/scripts/task/"
cp "$repo/lib/hm-shared.nix" "$tmp/wt/lib/hm-shared.nix"

fail=0

if ! python3 - "$tmp/wt/lib/hm-shared.nix" <<'SEED'
import sys
p = sys.argv[1]
s = open(p).read()
old = '    inputs.niri.homeModules.config\n'
assert old in s, 'hm-shared niri config anchor missing — reseed the fixture'
s = s.replace(old, '    inputs.niri.homeModules.niri\n', 1)
open(p, 'w').write(s)
SEED
then
  echo "fixture: seeding failed" >&2
  exit 2
fi

out=$(cd "$tmp/wt" && bash scripts/task/niri-flake-chain-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] &&
  echo "$out" | grep -q 'inputs\.niri\.homeModules\.niri' &&
  echo "$out" | grep -q 'enable wrapper'; then
  echo "ok   seeded old tree refused, dead enable wrapper named, exit 1"
else
  echo "FAIL seeded tree: rc=$rc — expected exit 1 naming the niri enable wrapper"; echo "$out" | tail -8; fail=1
fi

out=$(bash "$repo/scripts/task/niri-flake-chain-check.sh" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; echo "$out" | tail -4; fail=1
fi

[ "$fail" = 0 ] && echo "niri-flake-chain:test: all cases pass"
exit "$fail"
