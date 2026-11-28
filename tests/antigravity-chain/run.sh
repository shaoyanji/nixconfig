#!/usr/bin/env bash
# Regression fixture for `task checks:antigravity:chain` — seed the pre-collapse
# roles.home shape and fern's option-level disable of a leaf it still imported.
# The gate must name both dead shapes and exit 1; HEAD must stay clean.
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
mkdir -p "$tmp/wt/scripts/task" "$tmp/wt/modules/roles" "$tmp/wt/modules/user/ai" "$tmp/wt/flake" "$tmp/wt/hosts/fern"
cp "$repo/scripts/task/antigravity-chain-check.sh" "$tmp/wt/scripts/task/"
cp "$repo/modules/roles/home.nix" "$tmp/wt/modules/roles/home.nix"
cp "$repo/modules/user/ai/default.nix" "$tmp/wt/modules/user/ai/default.nix"
cp "$repo/flake/host-inventory.nix" "$tmp/wt/flake/host-inventory.nix"
cp "$repo/hosts/fern/configuration.nix" "$tmp/wt/hosts/fern/configuration.nix"

fail=0

if ! python3 - "$tmp/wt" <<'SEED'
import sys
from pathlib import Path

root = Path(sys.argv[1])

p = root / "modules/roles/home.nix"
s = p.read_text()
anchor = '    ai = [self.modules."user.selector-daemon"];\n'
assert anchor in s, 'roles.home ai feature shape changed — reseed the fixture'
s = s.replace(
    anchor,
    '    ai = [\n      self.modules."user.ai.antigravity-cli"\n      self.modules."user.selector-daemon"\n    ];\n',
    1,
)
p.write_text(s)

p = root / "flake/host-inventory.nix"
s = p.read_text()
block = '''      # The Ryzen 3 3250U's broken RDRAND makes BoringSSL abort agy. Subtract
      # the leaf here rather than disabling an option its import owns.
      hmAi = lib.remove "antigravity-cli" user.hmAiFeatures;
'''
assert block in s, 'fern hmAi subtraction shape changed — reseed the fixture'
p.write_text(s.replace(block, '', 1))

p = root / "hosts/fern/configuration.nix"
s = p.read_text()
args_anchor = '  lib,\n  ...'
assert args_anchor in s, 'fern argument shape changed — reseed the fixture'
s = s.replace(args_anchor, '  lib,\n  user,\n  ...', 1)
anchor = '  # Vega 3 iGPU — Mesa/radeonsi; amdgpu drives it (modesetting by DRI3\n'
assert anchor in s, 'fern configuration shape changed — reseed the fixture'
old = '''  # Antigravity CLI (agy) crashes on fern due to Ryzen 3 3250U broken RDRAND
  # ("RDRAND is not reliable on this platform; disabling"), which causes BoringSSL's
  # CRNGT self-test to abort. Exclude local agy from the closure; agy-remote is still
  # available to offload agent sessions to frieren.lan.
  home-manager.users.${user.name}.programs.antigravity-cli.enable = false;

'''
p.write_text(s.replace(anchor, old + anchor, 1))
SEED
then
  echo "fixture: seeding failed" >&2
  exit 2
fi

out=$(cd "$tmp/wt" && bash scripts/task/antigravity-chain-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] &&
  echo "$out" | grep -q 'user\.ai\.antigravity-cli' &&
  echo "$out" | grep -q 'hmAi' &&
  echo "$out" | grep -q 'programs\.antigravity-cli\.enable'; then
  echo "ok   seeded old tree refused, shadow and fern disable named, exit 1"
else
  echo "FAIL seeded tree: rc=$rc — expected exit 1 naming the shadow, hmAi and fern disable"; echo "$out" | tail -6; fail=1
fi

out=$(bash "$repo/scripts/task/antigravity-chain-check.sh" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; echo "$out" | tail -4; fail=1
fi

[ "$fail" = 0 ] && echo "antigravity-chain:test: all cases pass"
exit "$fail"
