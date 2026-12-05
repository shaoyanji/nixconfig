#!/usr/bin/env bash
# ==============================================================================
# SECRETS PUSH — the submodule's branch, asserted before and after the send
# ==============================================================================
# The secrets repo is a submodule with its own branch line, and the task recipes
# that rotate or edit it pushed from inside `{{.SECRETS}}` with a raw `git push`.
# A rejected send there is especially quiet: the edit is already committed, the
# task exits 0 on the send's status, and the mirror in the superproject looks
# updated. This wraps push-guard.sh around the send so the remote sha decides.
#
# USAGE  secrets-push.sh <dir> [branch]   # the submodule checkout; branch defaults to the one .gitmodules names
# EXIT 0 the remote holds HEAD; 1 refused (guard or send); 2 cannot tell.
# ==============================================================================
set -euo pipefail

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
  echo "usage: $0 <dir> [branch]" >&2
  exit 2
fi

dir="$1"
# The branch is the one `.gitmodules` names for this submodule — never a
# hardcoded default: the repo moved master to main once, and a baked-in
# master here would have pushed the rotation commits onto the stale line.
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
rel="$(realpath --relative-to="$root" "$(cd "$dir" 2>/dev/null && pwd -P)" 2>/dev/null || echo "")"
branch="${2:-$(git config -f "$root/.gitmodules" --get "submodule.$rel.branch" 2>/dev/null || echo main)}"
guard="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/push-guard.sh"

if [ ! -e "$dir/.git" ]; then
  echo "secrets-push: $dir is not a git work tree" >&2
  exit 2
fi

cd "$dir" || exit 2
bash "$guard" origin "$branch"
git push origin "HEAD:refs/heads/$branch"
bash "$guard" --post origin "$branch"
