#!/usr/bin/env bash
# Regression fixture for `task checks:shell:chain` — seed the pre-collapse
# chain shape, where the desktop feature map, container floor and noDE
# fallback re-imported the leaf-owned shell module. The gate must name the shadowing imports and
# exit 1; HEAD must stay clean.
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

# The worktree is HEAD, so the script and target files under test — possibly
# uncommitted in the repo — are installed into it rather than assumed present.
mkdir -p "$tmp/wt/scripts/task" "$tmp/wt/modules/roles" "$tmp/wt/modules/global" "$tmp/wt/flake"
cp "$repo/scripts/task/shell-chain-check.sh" "$tmp/wt/scripts/task/"
cp "$repo/modules/roles/home.nix" "$tmp/wt/modules/roles/home.nix"
cp "$repo/modules/global/user.nix" "$tmp/wt/modules/global/user.nix"
cp "$repo/modules/global/noDE.nix" "$tmp/wt/modules/global/noDE.nix"
cp "$repo/flake/host-inventory.nix" "$tmp/wt/flake/host-inventory.nix"

fail=0

if ! python3 - "$tmp/wt" <<'SEED'
import sys
from pathlib import Path

root = Path(sys.argv[1])

p = root / "modules/roles/home.nix"
s = p.read_text()
anchor = '    dev = [self.modules."dev"];\n'
assert anchor in s, 'roles.home dev feature shape changed — reseed the fixture'
p.write_text(s.replace(anchor, '    shell = [self.modules."shell"];\n' + anchor, 1))

p = root / "modules/global/user.nix"
s = p.read_text()
anchor = '  hmDesktopSuite = ["dev" "ai" "browser" "media"];\n'
assert anchor in s, 'hmDesktopSuite shape changed — reseed the fixture'
p.write_text(s.replace(anchor, '  hmDesktopSuite = ["shell" "dev" "ai" "browser" "media"];\n', 1))

p = root / "flake/host-inventory.nix"
s = p.read_text()
anchor = '  hmContainerFloor = ["user.base" "user.ai.skills"];\n'
assert anchor in s, 'hmContainerFloor shape changed — reseed the fixture'
p.write_text(s.replace(anchor, '  hmContainerFloor = ["user.base" "shell" "user.ai.skills"];\n', 1))

p = root / "modules/global/noDE.nix"
s = p.read_text()
anchor = 'hmModules = hostField "hmModules" ["roles.minimal"];'
assert anchor in s, 'noDE fallback shape changed — reseed the fixture'
p.write_text(s.replace(anchor, 'hmModules = hostField "hmModules" ["roles.minimal" "shell"];', 1))
SEED
then
  echo "fixture: seeding failed" >&2
  exit 2
fi

out=$(cd "$tmp/wt" && bash scripts/task/shell-chain-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] &&
  echo "$out" | grep -q 'roles/home.nix' &&
  echo "$out" | grep -q 'hmContainerFloor' &&
  echo "$out" | grep -q 'hmDesktopSuite' &&
  echo "$out" | grep -q 'noDE.nix'; then
  echo "ok   seeded old tree refused, all four shadows named, exit 1"
else
  echo "FAIL seeded tree: rc=$rc — expected exit 1 naming roles/home, hmContainerFloor, hmDesktopSuite and noDE"; echo "$out" | tail -6; fail=1
fi

out=$(bash "$repo/scripts/task/shell-chain-check.sh" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; echo "$out" | tail -4; fail=1
fi

[ "$fail" = 0 ] && echo "shell-chain:test: all cases pass"
exit "$fail"
