#!/usr/bin/env bash
# ==============================================================================
# PUSH GUARD — assert the remote sha before and after a push
# ==============================================================================
# The failure, measured 2026-11-29 on frieren: a steward turn fetched, ran a
# ~60 s gate, then pushed. Another pane pushed inside that window, so the send
# was rejected non-fast-forward — but the turn was already filed `done`, because
# it checked the worktree was clean and read the push's own exit status, never
# the remote's sha. Two panes filed that same false green that morning.
#
# The missing assertion is this file:
#   pre (default)  refuse unless the remote branch is an ancestor of HEAD, i.e.
#                  unless the send would fast-forward.
#   --post         after a push, assert the remote branch holds HEAD. A push
#                  that reported success without moving the remote is refused.
#
# `ls-remote` is the authority, not `refs/remotes/<remote>/<branch>`: that
# tracking ref goes stale exactly in the window this guard exists to close, and
# it is a server round trip for the same reason. Three outcomes are distinct and
# must stay so — unreachable remote (refuse), reachable with no such branch
# (first push, allow), reachable with a branch (compare ancestry). A fetch that
# failed because the branch does not exist yet is not a divergence.
#
# USAGE
#   push-guard.sh [REMOTE] [BRANCH]          # before pushing
#   push-guard.sh --post [REMOTE] [BRANCH]   # after pushing
#
# The repository judged is the one the caller stands in, not the one this file
# lives in — git-push.sh has already `cd`-ed to it, and a fixture can point the
# guard at a scratch clone. BRANCH defaults to the checked-out branch; a
# detached HEAD is refused rather than guessed.
# EXIT 0 safe to push / remote holds HEAD; 1 refused; 2 cannot judge.
# ==============================================================================
set -uo pipefail

post=0
if [ "${1:-}" = "--post" ]; then
  post=1
  shift
fi
remote="${1:-origin}"
branch="${2:-}"

top="$(git rev-parse --show-toplevel 2>/dev/null)" || {
  echo "push-guard: not inside a git work tree" >&2
  exit 2
}
cd "$top" || exit 2

if [ -z "$branch" ]; then
  branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null)"
  case $branch in
  HEAD | "")
    echo "push-guard: detached HEAD — name the branch: push-guard.sh $remote <branch>" >&2
    exit 2
    ;;
  esac
fi

ref="refs/heads/$branch"
if ! head_sha="$(git rev-parse HEAD 2>/dev/null)"; then
  echo "push-guard: cannot resolve HEAD in $top" >&2
  exit 2
fi

remote_sha() {
  git ls-remote "$remote" "$ref" 2>/dev/null | awk 'NR == 1 { print $1 }'
}

if [ "$post" -eq 1 ]; then
  now="$(remote_sha)"
  if [ -z "$now" ]; then
    echo "push-guard: REFUSED — $remote/$branch does not exist after the push; nothing was published" >&2
    exit 1
  fi
  if [ "$now" = "$head_sha" ]; then
    echo "push-guard: $remote/$branch holds HEAD ${head_sha:0:7}"
    exit 0
  fi
  echo "push-guard: REFUSED — the push did not land: $remote/$branch is ${now:0:7}, HEAD is ${head_sha:0:7}" >&2
  exit 1
fi

# Unreachable is a refusal; absent is a first push; present is a comparison.
if ! remote_out="$(git ls-remote "$remote" "$ref" 2>/dev/null)"; then
  echo "push-guard: REFUSED — cannot reach $remote; not pushing against a state this clone cannot see" >&2
  exit 1
fi
remote_head="$(awk 'NR == 1 { print $1 }' <<<"$remote_out")"
if [ -z "$remote_head" ]; then
  echo "push-guard: $remote/$branch does not exist yet — first push, nothing to compare"
  exit 0
fi

# Tracking-ref hygiene only; the assertion above is already a server round trip.
git fetch --quiet --no-recurse-submodules "$remote" "+$ref:refs/remotes/$remote/$branch" 2>/dev/null || true

if [ "$remote_head" = "$head_sha" ]; then
  echo "push-guard: $remote/$branch already at HEAD ${head_sha:0:7} — the send is a no-op"
  exit 0
fi

if ! git merge-base --is-ancestor "$remote_head" "$head_sha" 2>/dev/null; then
  behind="$(git rev-list --count "$head_sha..$remote_head" 2>/dev/null || echo '?')"
  ahead="$(git rev-list --count "$remote_head..$head_sha" 2>/dev/null || echo '?')"
  echo "push-guard: REFUSED — $remote/$branch advanced to ${remote_head:0:7} while this checkout sat at ${head_sha:0:7} (behind $behind, ahead $ahead)" >&2
  # One advice line cannot serve both shapes: with commits on both sides a
  # fast-forward does not exist, so telling the reader to fast-forward sends
  # them to a command that fails. Only a behind-only checkout can fast-forward.
  if [ "$ahead" -gt 0 ] 2>/dev/null && [ "$behind" -gt 0 ] 2>/dev/null; then
    echo "push-guard: the branch has diverged — no fast-forward exists; rebase onto $remote/$branch, re-run the gate, then push" >&2
  else
    echo "push-guard: fetch and fast-forward (or rebase), re-run the gate, then push" >&2
  fi
  exit 1
fi

echo "push-guard: $remote/$branch ${remote_head:0:7} is an ancestor of HEAD ${head_sha:0:7} — fast-forward safe"
exit 0
