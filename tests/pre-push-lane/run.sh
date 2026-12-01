#!/usr/bin/env bash
# Regression fixture for the shared-checkout guard in .githooks/pre-push.
#
# Why: this working tree is shared by several agent lanes, so a lane can commit
# and then find the remote moved under it. Git refuses that push and the lane
# rebases blind, because `! [rejected]` names no paths — and the two lanes can
# land the same fix twice. The hook reads the remote sha off stdin (git already
# probed it, so no fetch) and names the files both sides changed, while staying
# quiet on the fast-forward a lone lane sees all day.
#
# The world is three local repos under one temp dir: a bare origin, this lane's
# clone and the other lane's. Nothing leaves the host. Every other pre-push gate
# is stubbed to pass, so this fixture judges the guard alone.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
hook="$repo/.githooks/pre-push"
[ -f "$hook" ] || { echo "fixture: $hook is missing" >&2; exit 2; }
command -v git >/dev/null || { echo "fixture: no git" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
export GIT_CONFIG_NOSYSTEM=1

world() { # world <dir> — a bare origin holding one commit, plus two clones of it
  local d="$1"
  git init -q -b main "$d/seed"
  printf 'base\n' >"$d/seed/shared.txt"
  printf 'base\n' >"$d/seed/readme.txt"
  git -C "$d/seed" add shared.txt readme.txt
  git -C "$d/seed" -c core.hooksPath=/dev/null commit -qm base
  git init -q --bare --initial-branch=main "$d/origin.git"
  git -C "$d/seed" remote add origin "$d/origin.git"
  git -C "$d/seed" -c core.hooksPath=/dev/null push -q origin main
  git clone -q "$d/origin.git" "$d/mine"
  git clone -q "$d/origin.git" "$d/theirs"
}

stub_gates() { # stub_gates <clone> — the other pre-push gates pass, so this one judges
  local g
  mkdir -p "$1/scripts/task"
  for g in docs-budget repo-blobs images-check pins-refresh taskfile-graph; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$1/scripts/task/$g.sh"
  done
}

write_in() { # write_in <clone> <file>...
  local d="$1"
  shift
  while [ $# -gt 0 ]; do
    printf 'x\n' >"$d/$1"
    shift
  done
}

commit_in() { # commit_in <clone> <message>
  git -C "$1" add -A -- . && git -C "$1" -c core.hooksPath=/dev/null commit -qm "$2"
}

push_theirs() { # push_theirs <clone> — the other lane, with no hooks
  git -C "$1" -c core.hooksPath=/dev/null push -q origin main
}

fail=0

# 1. The remote moved and changed the same file this lane changed: refused, path named.
world "$tmp/c1"
stub_gates "$tmp/c1/mine"
write_in "$tmp/c1/theirs" shared.txt theirs.txt
commit_in "$tmp/c1/theirs" theirs && push_theirs "$tmp/c1/theirs"
write_in "$tmp/c1/mine" shared.txt mine.txt
commit_in "$tmp/c1/mine" mine
out=$(git -C "$tmp/c1/mine" -c core.hooksPath="$repo/.githooks" push origin main 2>&1)
rc=$?
if [ "$rc" -ne 0 ] && grep -q 'another lane landed' <<<"$out" &&
  grep -q 'both sides changed' <<<"$out" && grep -q 'shared\.txt' <<<"$out"; then
  echo "ok   a remote that moved is refused, the shared path named"
else
  echo "FAIL overlap: rc=$rc — expected a refusal naming shared.txt"
  printf '%s\n' "$out" | tail -8
  fail=1
fi

# 2. The remote moved but changed nothing this lane touched: still refused (git
#    would refuse it too), and the message must not claim an overlap it does not have.
world "$tmp/c2"
stub_gates "$tmp/c2/mine"
write_in "$tmp/c2/theirs" unrelated.txt
commit_in "$tmp/c2/theirs" theirs && push_theirs "$tmp/c2/theirs"
write_in "$tmp/c2/mine" mine.txt
commit_in "$tmp/c2/mine" mine
out=$(git -C "$tmp/c2/mine" -c core.hooksPath="$repo/.githooks" push origin main 2>&1)
rc=$?
if [ "$rc" -ne 0 ] && grep -q 'another lane landed' <<<"$out" &&
  grep -q 'no file is touched on both sides' <<<"$out" && ! grep -q 'both sides changed' <<<"$out"; then
  echo "ok   a disjoint divergence is refused without an overlap claim"
else
  echo "FAIL disjoint: rc=$rc — expected a refusal with no overlap claim"
  printf '%s\n' "$out" | tail -8
  fail=1
fi

# 3. A fast-forward — the lone lane's ordinary push — must pass untouched.
world "$tmp/c3"
stub_gates "$tmp/c3/mine"
write_in "$tmp/c3/mine" only.txt
commit_in "$tmp/c3/mine" mine
out=$(git -C "$tmp/c3/mine" -c core.hooksPath="$repo/.githooks" push origin main 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && ! grep -q 'another lane landed' <<<"$out"; then
  echo "ok   a fast-forward pushes clean"
else
  echo "FAIL fast-forward: rc=$rc — the guard refused an ordinary push"
  printf '%s\n' "$out" | tail -8
  fail=1
fi

[ "$fail" -eq 0 ] && echo "pre-push-lane: all cases pass"
exit "$fail"
