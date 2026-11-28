#!/usr/bin/env bash
# Regression fixture for `task checks:antigravity:chain` — seed the pre-collapse
# roles.home shape, where the `ai` feature re-imported the leaf-owned
# antigravity-cli module. The gate must name the import and exit 1; HEAD must
# stay clean.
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
mkdir -p "$tmp/wt/scripts/task" "$tmp/wt/modules/roles"
cp "$repo/scripts/task/antigravity-chain-check.sh" "$tmp/wt/scripts/task/"
cp "$repo/modules/roles/home.nix" "$tmp/wt/modules/roles/home.nix"

fail=0

if ! python3 - "$tmp/wt/modules/roles/home.nix" <<'SEED'
import sys
p = sys.argv[1]
s = open(p).read()
anchor = '    ai = [self.modules."user.selector-daemon"];\n'
assert anchor in s, 'roles.home ai feature shape changed — reseed the fixture'
s = s.replace(
    anchor,
    '    ai = [\n      self.modules."user.ai.antigravity-cli"\n      self.modules."user.selector-daemon"\n    ];\n',
    1,
)
open(p, 'w').write(s)
SEED
then
  echo "fixture: seeding failed" >&2
  exit 2
fi

out=$(cd "$tmp/wt" && bash scripts/task/antigravity-chain-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && echo "$out" | grep -q 'user\.ai\.antigravity-cli'; then
  echo "ok   seeded old tree refused, import named, exit 1"
else
  echo "FAIL seeded tree: rc=$rc — expected exit 1 naming user.ai.antigravity-cli"; echo "$out" | tail -4; fail=1
fi

out=$(bash "$repo/scripts/task/antigravity-chain-check.sh" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; echo "$out" | tail -4; fail=1
fi

[ "$fail" = 0 ] && echo "antigravity-chain:test: all cases pass"
exit "$fail"
