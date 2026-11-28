#!/usr/bin/env bash
# Regression fixture for `task checks:appimage-menu:chain` — seed the retired
# HM import, then the retired wrapper file, then remove the system owner. The
# first two must exit 1 as dead weight; the third must exit 2 because the gate
# can no longer judge ownership. HEAD must pass.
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

mkdir -p "$tmp/wt/scripts/task" "$tmp/wt/hosts/scratch" "$tmp/wt/modules/profiles" "$tmp/wt/modules/user/desktop"
cp "$repo/scripts/task/appimage-menu-chain-check.sh" "$tmp/wt/scripts/task/"
cp "$repo/hosts/scratch/configuration.nix" "$tmp/wt/hosts/scratch/configuration.nix"
cp "$repo/modules/profiles/dwl-desktop.nix" "$tmp/wt/modules/profiles/dwl-desktop.nix"
rm -f "$tmp/wt/modules/user/desktop/appimage-menu.nix"

restore_scratch() {
  cp "$repo/hosts/scratch/configuration.nix" "$tmp/wt/hosts/scratch/configuration.nix"
}
restore_dwl() {
  cp "$repo/modules/profiles/dwl-desktop.nix" "$tmp/wt/modules/profiles/dwl-desktop.nix"
}

fail=0

python3 - "$tmp/wt/hosts/scratch/configuration.nix" <<'SEED'
import sys
path = sys.argv[1]
s = open(path).read()
old = '    self.modules."user.base"\n'
assert old in s, 'scratch user.base anchor missing — reseed the fixture'
assert 'user.desktop.appimage-menu' not in s, 'live scratch unexpectedly still imports the retired wrapper'
s = s.replace(old, old + '    self.modules."user.desktop.appimage-menu"\n', 1)
open(path, 'w').write(s)
SEED

out=$(cd "$tmp/wt" && bash scripts/task/appimage-menu-chain-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && echo "$out" | grep -q 're-imports user.desktop.appimage-menu'; then
  echo "ok   seeded HM import refused, exit 1"
else
  echo "FAIL import seed: rc=$rc — expected exit 1 naming the re-imported wrapper"; echo "$out" | tail -8; fail=1
fi

restore_scratch
cat > "$tmp/wt/modules/user/desktop/appimage-menu.nix" <<'SEED'
{self, pkgs, ...}: {
  home.packages = [(import self.modules."scripts.appimage-menu" {inherit pkgs;})];
}
SEED

out=$(cd "$tmp/wt" && bash scripts/task/appimage-menu-chain-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && echo "$out" | grep -q 'appimage-menu.nix returned'; then
  echo "ok   seeded wrapper file refused, exit 1"
else
  echo "FAIL wrapper seed: rc=$rc — expected exit 1 naming the returned wrapper"; echo "$out" | tail -8; fail=1
fi

rm -f "$tmp/wt/modules/user/desktop/appimage-menu.nix"
python3 - "$tmp/wt/modules/profiles/dwl-desktop.nix" <<'SEED'
import sys
path = sys.argv[1]
s = open(path).read()
old = '        appimageMenu\n'
assert old in s, 'dwl systemPackages appimageMenu anchor missing — reseed the fixture'
s = s.replace(old, '', 1)
assert 'appimageMenu = import' in s, 'fixture must prove the unused binding cannot masquerade as ownership'
open(path, 'w').write(s)
SEED

out=$(cd "$tmp/wt" && bash scripts/task/appimage-menu-chain-check.sh 2>&1); rc=$?
if [ $rc -eq 2 ] && echo "$out" | grep -q 'no longer owns'; then
  echo "ok   moved system owner cannot be judged, exit 2"
else
  echo "FAIL owner seed: rc=$rc — expected exit 2 naming the moved system owner"; echo "$out" | tail -8; fail=1
fi

restore_scratch
restore_dwl
out=$(bash "$repo/scripts/task/appimage-menu-chain-check.sh" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; echo "$out" | tail -6; fail=1
fi

[ "$fail" = 0 ] && echo "appimage-menu-chain:test: all cases pass"
exit "$fail"
