#!/usr/bin/env bash
# Report and refuse uncommitted residue in this checkout — the pending-file gate.
#
# The incident (2026-12-02): a foreign, unowned file sat untracked in the main
# checkout for hours while lane after lane ran checks:quick, and hygiene never
# said a word — because no gate in the sweep looks at the working tree at all.
# Every other check judges the git tree (a flake copies tracked files only), so
# a pending file is invisible to them; meanwhile `task` itself executes the
# working tree's scripts, so the file is very much present to the operator.
#
# The invariant this asserts: the main checkout is a fast-forward mirror of
# origin/main. A lane that edits does so in a scratch worktree or commits and
# pushes, and either way the mirror returns to clean. Residue means a lane
# leaked — and the next lane cannot tell foreign bytes from the repo's own.
#
# Untracked and modified both count, submodule drift included; git's own ignore
# rules apply, so store paths and editor noise never reach the list. Staged
# bytes are pending too: staged is not committed.
#
# EXIT 0 the checkout is clean · 1 pending files, each named · 2 not a git tree.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 2
git rev-parse --git-dir >/dev/null 2>&1 || { echo "pending-files: not a git tree" >&2; exit 2; }

pending="$(git status --porcelain=v1)"
if [ -z "$pending" ]; then
  echo "ok   pending-files: checkout is a clean mirror — no untracked, modified or staged paths"
  exit 0
fi

echo "FAIL pending-files: the checkout carries uncommitted residue — a lane edits in a worktree or commits, the mirror stays clean" >&2
printf '%s\n' "$pending" | while read -r line; do
  echo "  $line" >&2
done
exit 1
