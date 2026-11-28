#!/usr/bin/env bash
# Regression fixture for `task checks:zed-mcp:chain` — seed the retired pilot
# back into the canonical hmAiFeatures list and user.ai leaf map without adding
# a merge consumer. The gate must name the dead import and exit 1; HEAD must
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

# The worktree is HEAD, so the script and owner files under test — possibly
# uncommitted in the repo — are installed into it rather than assumed.
mkdir -p "$tmp/wt/scripts/task" "$tmp/wt/modules/global" "$tmp/wt/modules/user/ai"
cp "$repo/scripts/task/zed-mcp-chain-check.sh" "$tmp/wt/scripts/task/"
cp "$repo/modules/global/user.nix" "$tmp/wt/modules/global/user.nix"
cp "$repo/modules/user/ai/default.nix" "$tmp/wt/modules/user/ai/default.nix"

if ! python3 - "$tmp/wt/modules/global/user.nix" "$tmp/wt/modules/user/ai/default.nix" <<'SEED'
import sys
user_path, ai_path = sys.argv[1:]

s = open(user_path).read()
old = '    "mainframe-remotes"\n'
assert old in s, 'hmAiFeatures mainframe-remotes anchor missing — reseed the fixture'
assert '"zed-mcp"' not in s, 'live hmAiFeatures unexpectedly still carries zed-mcp'
s = s.replace(old, old + '    "zed-mcp"\n', 1)
open(user_path, 'w').write(s)

s = open(ai_path).read()
old = '    mainframe-remotes = [self.modules."user.ai.mainframe-remotes"];\n'
assert old in s, 'aiFeatures mainframe-remotes anchor missing — reseed the fixture'
assert 'user.ai.zed-mcp' not in s, 'live aiFeatures unexpectedly still exposes zed-mcp'
s = s.replace(old, old + '    zed-mcp = [self.modules."user.ai.zed-mcp"];\n', 1)
open(ai_path, 'w').write(s)
SEED
then
  echo "fixture: seeding failed" >&2
  exit 2
fi

fail=0
out=$(cd "$tmp/wt" && bash scripts/task/zed-mcp-chain-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] &&
  echo "$out" | grep -q 'zed-mcp' &&
  echo "$out" | grep -q 'no live consumer'; then
  echo "ok   seeded old tree refused, dead import named, exit 1"
else
  echo "FAIL seeded tree: rc=$rc — expected exit 1 naming the consumerless zed-mcp import"; echo "$out" | tail -8; fail=1
fi

out=$(bash "$repo/scripts/task/zed-mcp-chain-check.sh" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; echo "$out" | tail -4; fail=1
fi

[ "$fail" = 0 ] && echo "zed-mcp-chain:test: all cases pass"
exit "$fail"
