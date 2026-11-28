#!/usr/bin/env bash
# Regression fixture for `task checks:starship:chain` — seed kali's old
# standalone-HM list, where `shell.starship` shadowed the copy already reached
# through roles.minimal → user.base → shell. The gate must name it and exit 1;
# HEAD must stay clean.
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
mkdir -p "$tmp/wt/scripts/task" "$tmp/wt/modules/shell" "$tmp/wt/modules/user" "$tmp/wt/modules/roles" "$tmp/wt/flake"
cp "$repo/scripts/task/starship-chain-check.sh" "$tmp/wt/scripts/task/"
cp "$repo/modules/shell/default.nix" "$tmp/wt/modules/shell/default.nix"
cp "$repo/modules/user/base.nix" "$tmp/wt/modules/user/base.nix"
cp "$repo/modules/roles/minimal.nix" "$tmp/wt/modules/roles/minimal.nix"
cp "$repo/flake/host-inventory.nix" "$tmp/wt/flake/host-inventory.nix"

fail=0

if ! python3 - "$tmp/wt" <<'SEED'
import sys
from pathlib import Path

root = Path(sys.argv[1])
p = root / "flake/host-inventory.nix"
s = p.read_text()
anchor = '      modules = [../hosts/kali.nix];\n      hmModules = ["roles.minimal"];\n'
assert anchor in s, 'kali hmModules shape changed — reseed the fixture'
p.write_text(s.replace(
    anchor,
    '      modules = [../hosts/kali.nix];\n      hmModules = ["shell.starship" "roles.minimal"];\n',
    1,
))
SEED
then
  echo "fixture: seeding failed" >&2
  exit 2
fi

out=$(cd "$tmp/wt" && bash scripts/task/starship-chain-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] &&
  echo "$out" | grep -q 'shell.starship' &&
  echo "$out" | grep -q 'roles.minimal'; then
  echo "ok   seeded shadowing standalone-HM list refused, both entries named, exit 1"
else
  echo "FAIL seeded tree: rc=$rc — expected exit 1 naming shell.starship beside roles.minimal"; echo "$out" | tail -6; fail=1
fi

out=$(bash "$repo/scripts/task/starship-chain-check.sh" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; echo "$out" | tail -4; fail=1
fi

[ "$fail" = 0 ] && echo "starship-chain:test: all cases pass"
exit "$fail"
