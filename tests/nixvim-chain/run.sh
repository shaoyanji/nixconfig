#!/usr/bin/env bash
# Regression fixture for `task checks:nixvim:chain` — the gate refuses a chain
# import of the nixvim input when nothing embedded configures it. Seed exactly
# the pre-collapse tree: `hmShared.nixvim` back in noDE's sharedModules, the
# shape every chain carried before 2026-11-28. The gate must name it and exit
# 1; HEAD must stay clean.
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

# The worktree is HEAD, so the script under test — possibly uncommitted in
# the repo — is installed into it rather than assumed present.
mkdir -p "$tmp/wt/scripts/task"
cp "$repo/scripts/task/nixvim-chain-check.sh" "$tmp/wt/scripts/task/"

fail=0

# Seed the old tree: the import line back in noDE, copied to the script's root.
python3 - "$tmp/wt/modules/global/noDE.nix" <<'SEED'
import sys
p = sys.argv[1]
s = open(p).read()
anchor = '        hmShared.sopsKeyCoverage\n'
assert anchor in s, 'noDE sharedModules anchor missing — the chain shape changed'
s = s.replace(anchor, anchor + '        hmShared.nixvim\n', 1)
open(p, 'w').write(s)
SEED

out=$(cd "$tmp/wt" && bash scripts/task/nixvim-chain-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && echo "$out" | grep -q 'hmShared.nixvim'; then
  echo "ok   seeded old tree refused, import named, exit 1"
else
  echo "FAIL seeded tree: rc=$rc — expected exit 1 naming hmShared.nixvim"; echo "$out" | tail -4; fail=1
fi

out=$(bash "$repo/scripts/task/nixvim-chain-check.sh" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; echo "$out" | tail -4; fail=1
fi

[ "$fail" = 0 ] && echo "nixvim-chain:test: all cases pass"
exit "$fail"
