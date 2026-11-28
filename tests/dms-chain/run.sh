#!/usr/bin/env bash
# Regression fixture for `task checks:dms:chain` — seed the pre-collapse dwl
# fork shape: fern and scratch carry the dms feature, evaluate the HM shell
# inputs, and disable the greeter/compositor options those imports still own.
# The gate must name the dead chain, missing subtraction and disables, then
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
mkdir -p "$tmp/wt/scripts/task" "$tmp/wt/flake" "$tmp/wt/hosts/fern" "$tmp/wt/hosts/scratch"
cp "$repo/scripts/task/dms-chain-check.sh" "$tmp/wt/scripts/task/"
cp "$repo/flake/host-inventory.nix" "$tmp/wt/flake/host-inventory.nix"
cp "$repo/hosts/fern/configuration.nix" "$tmp/wt/hosts/fern/configuration.nix"
cp "$repo/hosts/scratch/configuration.nix" "$tmp/wt/hosts/scratch/configuration.nix"

fail=0

if ! python3 - "$tmp/wt" <<'SEED'
import sys
from pathlib import Path

root = Path(sys.argv[1])

p = root / "flake/host-inventory.nix"
s = p.read_text()
fern_features = '      features = ["base" "nixos" "disko"];\n'
assert fern_features in s, 'fern features shape changed — reseed the fixture'
s = s.replace(fern_features, '      features = ["base" "nixos" "dms" "disko"];\n', 1)
scratch_features = '''    scratch = {
      features = ["base" "nixos"];
'''
assert scratch_features in s, 'scratch features shape changed — reseed the fixture'
s = s.replace(scratch_features, '''    scratch = {
      features = ["base" "nixos" "dms"];
''', 1)
p.write_text(s)

p = root / "hosts/fern/configuration.nix"
s = p.read_text()
line = '  fleet.dankShell.enable = false;\n'
assert line in s, 'fern dankShell subtraction shape changed — reseed the fixture'
s = s.replace(line, '', 1)
anchor = '  profiles.dwlDesktop.enable = true;\n'
assert anchor in s, 'fern dwl shape changed — reseed the fixture'
s = s.replace(
    anchor,
    anchor + '  programs.niri.enable = lib.mkForce false;\n  programs.dms-greeter.enable = lib.mkForce false;\n',
    1,
)
p.write_text(s)

p = root / "hosts/scratch/configuration.nix"
s = p.read_text()
line = '  fleet.dankShell.enable = false;\n'
assert line in s, 'scratch dankShell subtraction shape changed — reseed the fixture'
s = s.replace(line, '', 1)
anchor = '  profiles.dwlDesktop.enable = true;\n'
assert anchor in s, 'scratch dwl shape changed — reseed the fixture'
s = s.replace(anchor, anchor + '  programs.dms-greeter.enable = false;\n', 1)
p.write_text(s)
SEED
then
  echo "fixture: seeding failed" >&2
  exit 2
fi

out=$(cd "$tmp/wt" && bash scripts/task/dms-chain-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] &&
  echo "$out" | grep -q 'dms feature' &&
  echo "$out" | grep -q 'fleet\.dankShell\.enable' &&
  echo "$out" | grep -q 'programs\.niri\.enable' &&
  echo "$out" | grep -q 'programs\.dms-greeter\.enable'; then
  echo "ok   seeded old tree refused, chain subtraction and disables named, exit 1"
else
  echo "FAIL seeded tree: rc=$rc — expected exit 1 naming dms, fleet.dankShell and the disables"; echo "$out" | tail -8; fail=1
fi

out=$(bash "$repo/scripts/task/dms-chain-check.sh" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; echo "$out" | tail -4; fail=1
fi

[ "$fail" = 0 ] && echo "dms-chain:test: all cases pass"
exit "$fail"
