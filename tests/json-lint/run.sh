#!/usr/bin/env bash
# Regression fixture for `task checks:json:lint` — the inline `git ls-files`
# + `jq` loop in taskfiles/checks.yml, replicated here so the fixture needs no
# task shim.
#
# A JSON file that stops parsing only fails when a consumer reads it. Seed a
# trailing comma in lib/agent-turns/turns.json — the xs snapshot the fleet
# projections fuse from, and the classic jsonc slip a hand edit leaves. The
# loop must refuse and name it. HEAD must stay clean.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
command -v git >/dev/null && command -v jq >/dev/null ||
  { echo "fixture: need git and jq" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'git -C "$repo" worktree remove --force "$tmp/wt" 2>/dev/null; rm -rf "$tmp"' EXIT

git -C "$repo" worktree add --detach "$tmp/wt" HEAD >/dev/null 2>&1 ||
  { echo "fixture: cannot add worktree" >&2; exit 2; }

fail=0

json_scan() {
  local dir="$1" bad=0 f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    jq empty "$dir/$f" >/dev/null 2>&1 || { echo "INVALID JSON: $f"; bad=1; }
  done < <(git -C "$dir" ls-files '*.json')
  return $bad
}

python3 - "$tmp/wt/lib/agent-turns/turns.json" <<'SEED'
import sys
p = sys.argv[1]
s = open(p).read().rstrip()
open(p, 'w').write(s[:-1] + ',}')
SEED
out=$(cd "$tmp/wt" && json_scan "$tmp/wt" 2>&1); rc=$?
if [ $rc -eq 1 ] && echo "$out" | grep -q 'turns.json'; then
  echo "ok   malformed json refused, file named"
else
  echo "FAIL seeded tree: rc=$rc — expected a parse refusal"; echo "$out" | tail -6; fail=1
fi

out=$(cd "$repo" && json_scan "$repo" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: live tree no longer parses"; echo "$out" | tail -6; fail=1
fi

[ "$fail" = 0 ] && echo "json-lint:test: all cases pass"
exit "$fail"
