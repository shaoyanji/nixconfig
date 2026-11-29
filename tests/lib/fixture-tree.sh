#!/usr/bin/env bash
# fixture_tree PATH [REV] — check REV out at PATH as a standalone clone.
#
# `git worktree add` registers the tree under the live repo's `.git/worktrees`
# and `git worktree remove` deletes that directory again. Nix's git fetcher
# walks `.git/worktrees` while it copies a flake, so a fixture adding or
# removing one there kills a *concurrent* `builtins.getFlake <checkout>` with
# `path .../.git/worktrees/<id> does not exist` — which is how a sibling's
# `checks:quick` died mid-eval (2026-11-29). A clone keeps its own `.git`:
# there is nothing to prune, and no other eval can see it appear or vanish.
# `--shared` copies no objects; the live object store is only read.
fixture_repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"

fixture_tree() {
  local path="$1" rev="${2:-HEAD}"
  rm -rf "$path"
  git clone -q --shared --no-checkout "$fixture_repo" "$path" 2>/dev/null || return 1
  # A clone, never a worktree: the registration is what races, so assert the
  # tree cannot quietly be one again.
  [ -d "$path/.git" ] || return 1
  git -C "$path" checkout -q --detach "$rev" 2>/dev/null || return 1
}
