#!/usr/bin/env bash
# Regression fixture for `task checks:nix:comments`
# (scripts/task/nix-comments.sh).
#
# Two breaks, one seeded and one replayed. The gate resolves every `task <name>`
# a Nix comment cites against the recipe table, so a cite to a recipe that does
# not exist is a pointer to nothing; no such break is on record, so that one is
# seeded. The other is history, checked out rather than retold: 2ca9a316 carried
# `6513/6495` header lines and shipped no gate that could refuse them — the
# comparison lived in `.githooks/pre-commit`, per-clone and skippable — so the
# tree went green. The gate must refuse that tree and the pointer, and HEAD must
# stay clean.
#
# The seeded case edits a tracked file in a scratch worktree so the flake source
# carries it; the worktree is reset between cases. The replay checks the past
# commit out as its own worktree and runs today's gate there.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
for tool in git jq; do
  command -v "$tool" >/dev/null || { echo "fixture: no $tool" >&2; exit 2; }
done

tmp="$(mktemp -d)"
trap 'git -C "$repo" worktree remove --force "$tmp/wt" 2>/dev/null; git -C "$repo" worktree remove --force "$tmp/past" 2>/dev/null; rm -rf "$tmp"' EXIT

git -C "$repo" worktree add --detach "$tmp/wt" HEAD >/dev/null 2>&1 ||
  { echo "fixture: cannot add worktree" >&2; exit 2; }
# The worktree is HEAD's tree plus the gate the author is editing: judging a
# ceiling with the script HEAD records would pass a change to the script itself.
# Committed, the two are the same file.
cp "$repo/scripts/task/nix-comments.sh" "$tmp/wt/scripts/task/nix-comments.sh"

fail=0

# 1. A seeded dangling task pointer must fail, named.
echo '# see task nope:zzz' >>"$tmp/wt/flake/check-inventory.nix"
out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && echo "$out" | grep -q 'nope:zzz'; then
  echo "ok   seeded cite refused, pointer named"
else
  echo "FAIL seeded tree: rc=$rc — expected unresolved pointer"; echo "$out" | tail -6; fail=1
fi

# 2. The real past tree, not a retelling of it: 2ca9a316 carried `6513/6495`
#    header lines, and its own copy of this gate printed that pair and exited 0,
#    which is how the drift landed. Same tree, today's gate: the breach must be
#    named and refused. Both numbers are that commit's own.
# Reset only the seeded file: a whole-tree checkout would also restore HEAD's
# copy of the gate script over the working tree's.
git -C "$tmp/wt" checkout -- flake/check-inventory.nix >/dev/null 2>&1
git -C "$repo" worktree add --detach "$tmp/past" 2ca9a316 >/dev/null 2>&1 ||
  { echo "fixture: cannot add the past worktree" >&2; exit 2; }
out=$(cd "$tmp/past" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
if [ $rc -eq 0 ] && echo "$out" | grep -q '6513/6495'; then
  echo "ok   2ca9a316's own gate waved 6513/6495 through — the hole reproduced"
else
  echo "FAIL past tree: rc=$rc — that commit's gate no longer passes the drift"; echo "$out" | tail -8; fail=1
fi
cp "$repo/scripts/task/nix-comments.sh" "$tmp/past/scripts/task/nix-comments.sh"
out=$(cd "$tmp/past" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && echo "$out" | grep -q 'prose over the ceiling: 6513 > 6495'; then
  echo "ok   2ca9a316 refused by today's gate on the header ceiling"
else
  echo "FAIL past tree: rc=$rc — expected the header breach 6513 > 6495"; echo "$out" | tail -8; fail=1
fi

# 3. A ceiling left ABOVE the count: the ratchet's other direction. The policy
#    says a cleanup lowers the number in the same commit, so a ceiling three over
#    the measurement silently re-grants the lines this tree gave up.
git -C "$tmp/wt" checkout -- flake/check-inventory.nix flake/nix-comments.nix >/dev/null 2>&1
measured=$(cd "$tmp/wt" && nix eval --json .#nixComments 2>/dev/null | jq -r '.header')
dated=$(cd "$tmp/wt" && nix eval --json .#nixComments 2>/dev/null | jq -r '.dated')
if [ -z "$measured" ] || [ "$measured" = null ]; then
  echo "FAIL stale seed: could not read the census"; fail=1
else
  # Exact first, so only the header number under test is stale.
  sed -i "s/ceiling = [0-9]*;/ceiling = $measured;/; s/datedCeiling = [0-9]*;/datedCeiling = $dated;/" \
    "$tmp/wt/flake/nix-comments.nix"
  sed -i "s/ceiling = [0-9]*;/ceiling = $((measured + 3));/" "$tmp/wt/flake/nix-comments.nix"
  out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
  if [ $rc -eq 1 ] && echo "$out" | grep -q 'the ceiling is stale'; then
    echo "ok   a ceiling above the count is refused as stale"
  else
    echo "FAIL stale tree: rc=$rc — expected a stale ceiling"; echo "$out" | tail -6; fail=1
  fi
fi

# 4. The dated half answers to the same rule.
if [ -z "$dated" ] || [ "$dated" = null ]; then
  echo "FAIL dated seed: could not read the census"; fail=1
else
  git -C "$tmp/wt" checkout -- flake/nix-comments.nix >/dev/null 2>&1
  sed -i "s/ceiling = [0-9]*;/ceiling = $measured;/; s/datedCeiling = [0-9]*;/datedCeiling = $((dated + 2));/" \
    "$tmp/wt/flake/nix-comments.nix"
  out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
  if [ $rc -eq 1 ] && echo "$out" | grep -q 'the dated ceiling is stale'; then
    echo "ok   a dated ceiling above the count is refused as stale"
  else
    echo "FAIL dated tree: rc=$rc — expected a stale dated ceiling"; echo "$out" | tail -6; fail=1
  fi
fi
git -C "$tmp/wt" checkout -- flake/nix-comments.nix >/dev/null 2>&1

# 5. The current tree passes — which it can only do with the ceiling equal to
#    the measurement, so this case is also the ratchet's exactness.
if bash "$repo/scripts/task/nix-comments.sh" >/dev/null 2>&1; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; fail=1
fi

[ $fail -eq 0 ] && echo "nix-comments:test: all cases pass"
exit $fail
