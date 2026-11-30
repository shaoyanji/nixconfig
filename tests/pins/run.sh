#!/usr/bin/env bash
# Regression fixture for `agents:pins:refresh` (scripts/task/pins-refresh.sh).
#
# The pre-commit hook refreshes `lib/pins.toml` on every commit, and the refresh
# used to `git add` whatever it changed — so a pin that drifted upstream rode into
# whichever commit was in flight. `lib/matt/resume.json` arrived in 8b85195a, a
# commit about a calendar unit, exactly that way. Staging is named-path only now:
# a refresh writes the worktree file and names it, and moves the index only when
# the author already staged that path, or asked for `--commit`.
#
# The fixture materialises HEAD as a scratch clone, points PINS at a registry
# whose `cmd` rewrites one generated file, and proves three states:
#   1. unstaged — the file is rewritten, the index is untouched, the next commit
#                 carries only the path its author named, and the committed pin
#                 bytes stay the old ones;
#   2. named    — staging the path first makes the refreshed bytes travel with it;
#   3. --commit — stages the pin path and commits that alone, leaving the
#                 author's other staged work where it was.
#
# Offline: the refresh command writes a literal, never the network. No eval.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
. "$repo/tests/lib/fixture-tree.sh"
for tool in git yq jq; do
  command -v "$tool" >/dev/null || { echo "fixture: no $tool" >&2; exit 2; }
done

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fixture_tree "$tmp/wt" HEAD || { echo "fixture: cannot materialise the tree" >&2; exit 2; }
wt="$tmp/wt"
# The clone carries HEAD's script; judge the copy the author is editing instead.
cp "$repo/scripts/task/pins-refresh.sh" "$wt/scripts/task/pins-refresh.sh"

g() { git -C "$wt" "$@"; }
pin=lib/fixture/generated.txt
registry="$tmp/pins.toml"

registry_cmd() { # body
  cat >"$registry" <<EOF
[[pin]]
name = "generated"
path = "lib/fixture/generated.txt"
cmd = "$1"
max_bytes = 4096
EOF
}

g config user.name fixture
g config user.email fixture@example.invalid
g config commit.gpgsign false

mkdir -p "$wt/lib/fixture"
printf 'v1\n' >"$wt/$pin"
printf 'other\n' >"$wt/lib/fixture/other.txt"
g add -- "$pin" lib/fixture/other.txt
g commit -q -m "fixture: seed"

fail=0
check() { # label expected actual
  if [ "$2" = "$3" ]; then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$2" "$3"
    fail=1
  fi
}
refresh() { # args...
  (cd "$wt" && PINS="$registry" bash scripts/task/pins-refresh.sh "$@" 2>&1)
}

# 1. A drifted pin the author did not name: rewritten, named, never staged.
registry_cmd "echo v2 > lib/fixture/generated.txt"
out=$(refresh --refresh); rc=$?
check "unstaged refresh exits 0" 0 "$rc"
check "the generated file is rewritten in the worktree" "v2" "$(cat "$wt/$pin")"
check "the index is untouched by that refresh" "" "$(g diff --cached --name-only)"
case "$out" in
*"left unstaged: git add -- $pin"*) printf 'ok   the refresh names the path and the missing git add\n' ;;
*)
  printf 'FAIL the refresh does not name the unstaged pin\n  %s\n' "$out"
  fail=1
  ;;
esac

printf 'committed\n' >>"$wt/lib/fixture/other.txt"
g add -- lib/fixture/other.txt
g commit -q -m "fixture: unrelated change"
check "the commit carries only its named path" "lib/fixture/other.txt" "$(g show --pretty=format: --name-only HEAD | sed '/^$/d')"
check "the committed pin bytes are still the old ones" "v1" "$(g show "HEAD:$pin")"

# 2. The author names the path: the refreshed bytes travel with the commit.
g add -- "$pin"
registry_cmd "echo v3 > lib/fixture/generated.txt"
out=$(refresh --refresh); rc=$?
check "named refresh exits 0" 0 "$rc"
check "an already-staged pin is refreshed in the index" "v3" "$(g show ":$pin")"
check "the staged path is still the pin" "$pin" "$(g diff --cached --name-only)"
g commit -q -m "fixture: carry the pin"
check "the commit carries the refreshed pin bytes" "v3" "$(g show "HEAD:$pin")"

# 3. --commit names the pin paths and leaves other staged work alone.
printf 'later\n' >>"$wt/lib/fixture/other.txt"
g add -- lib/fixture/other.txt
registry_cmd "echo v4 > lib/fixture/generated.txt"
out=$(refresh --commit); rc=$?
check "--commit exits 0" 0 "$rc"
check "--commit commits the pin alone" "$pin" "$(g show --pretty=format: --name-only HEAD | sed '/^$/d')"
check "--commit lands the refreshed bytes" "v4" "$(g show "HEAD:$pin")"
check "the author's other staged file stays staged" "lib/fixture/other.txt" "$(g diff --cached --name-only)"

if [ "$fail" -eq 0 ]; then
  printf 'pins:test: all cases pass\n'
else
  printf 'pins:test: FAILED\n' >&2
fi
exit "$fail"
