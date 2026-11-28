#!/usr/bin/env bash
# Regression fixture for `task checks:nix:comments`
# (scripts/task/nix-comments.sh).
#
# Two breaks, one seeded and one replayed. The gate resolves every `task <name>`
# a Nix comment cites against the recipe table, so a cite to a recipe that does
# not exist is a pointer to nothing; no such break is on record, so that one is
# seeded. The other is history: 2ca9a316 spent 18 prose lines past the recorded
# ceiling while the gate printed `6513/6495` and exited 0, and only a git hook —
# skippable with `--no-verify`, absent in a clone that never installed it —
# refused it. The gate must refuse both, and HEAD must stay clean.
#
# Both seeds edit a tracked file in a scratch worktree so the flake source
# carries them; the worktree is reset between cases.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
for tool in git jq; do
  command -v "$tool" >/dev/null || { echo "fixture: no $tool" >&2; exit 2; }
done

tmp="$(mktemp -d)"
trap 'git -C "$repo" worktree remove --force "$tmp/wt" 2>/dev/null; rm -rf "$tmp"' EXIT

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

# 2. The replayed drift: 18 prose lines past the ceiling, the shape 2ca9a316
#    landed. The gate must refuse it and say so on the ceiling line.
# Reset only the seeded file: a whole-tree checkout would also restore HEAD's
# copy of the gate script over the working tree's.
git -C "$tmp/wt" checkout -- flake/check-inventory.nix >/dev/null 2>&1
for i in $(seq 1 18); do
  printf '# a prose line that restates the code, %s\n' "$i" >>"$tmp/wt/flake/check-inventory.nix"
done
out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && echo "$out" | grep -q 'prose over the ceiling'; then
  echo "ok   past drift refused on the ceiling"
else
  echo "FAIL drift tree: rc=$rc — expected a ceiling breach"; echo "$out" | tail -8; fail=1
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
