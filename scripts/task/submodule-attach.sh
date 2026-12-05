#!/usr/bin/env bash
# submodule-attach — put a submodule checkout back on the branch .gitmodules
# names WITHOUT moving the worktree.
#
# `git submodule update` leaves the checkout detached at the pin, because the
# pin is a commit. `git switch` is wrong here: it jumps to the branch tip, and
# the tip is not the pin whenever the submodule holds commits the superproject
# has not pointed at yet. Measured the hard way — a local `master` one commit
# ahead turned the parent gitlink dirty and made the pull task the thing it
# was fixing.
#
# The branch comes from `.gitmodules` in the current directory, never a
# hardcoded default: the secrets repo moved master to main once, and a
# baked-in master anywhere in this chain re-attaches the checkout to a line
# the work no longer lives on. A missing or behind branch pointer is moved to
# the pin — a fast-forward, so no commit can be lost. A branch that diverges
# from the pin is left alone and said aloud, because it holds commits the
# superproject does not point at.
#
# Usage: submodule-attach.sh <submodule-path>   # run from the superproject root
# Exit: 0 attached, already attached, or diverged-and-warned · 2 bad input
set -uo pipefail

sub="${1:-}"
[ -n "$sub" ] || {
  echo "usage: submodule-attach.sh <submodule-path>" >&2
  exit 2
}
[ -e "$sub/.git" ] || {
  echo "submodule-attach: $sub is not a git work tree" >&2
  exit 2
}

branch="$(git config -f .gitmodules --get "submodule.$sub.branch" || echo main)"
head="$(git -C "$sub" rev-parse HEAD)"
if git -C "$sub" symbolic-ref -q HEAD >/dev/null; then
  echo "submodule-attach: $sub already on $(git -C "$sub" branch --show-current)"
  exit 0
fi

tip="$(git -C "$sub" rev-parse --verify -q "refs/heads/$branch" || true)"
if [ -z "$tip" ] || git -C "$sub" merge-base --is-ancestor "$tip" "$head" 2>/dev/null; then
  git -C "$sub" update-ref "refs/heads/$branch" "$head"
  git -C "$sub" symbolic-ref HEAD "refs/heads/$branch"
  echo "submodule-attach: $sub attached to $branch at the pin (${head:0:7}, branch was ${tip:0:7})"
  exit 0
fi

echo "submodule-attach: $sub left DETACHED — $branch ${tip:0:7} and the pin ${head:0:7} diverge," >&2
echo "            so $branch holds commits the superproject does not point at; push them and bump the pin" >&2
# Warn, never fail: the pull that detached the checkout already happened, and
# refusing here would break the pull workflow over a state the operator must
# resolve by hand either way.
exit 0
