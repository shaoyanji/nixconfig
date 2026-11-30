#!/usr/bin/env bash
# ==============================================================================
# PUSH GUARD FIXTURE — the three outcomes, kept distinct
# ==============================================================================
# `scripts/task/push-guard.sh` exists because a steward turn gated, another pane
# landed inside the window, the push was rejected, and the turn still filed
# `done` (measured 2026-11-29). Its three outcomes are the thing worth pinning:
#   - unreachable or unjudgeable refuses (exit 1 / 2) rather than guessing;
#   - a reachable remote with no such branch is a first push (exit 0);
#   - a reachable remote with a branch must be an ancestor of HEAD (0), and a
#     branch that moved under this checkout is refused by name (1) — told to
#     fast-forward when only it has commits, and told it has diverged (no
#     fast-forward exists) when both sides do, because the wrong advice sends
#     the reader to a command that cannot work.
# `--post` is the mirror: after a push the remote must hold HEAD.
#
# Everything runs against a local bare repo, so no network and no credentials:
# a bare origin, a clone that pushes, and a second clone that lands first.
# git-push.sh is exercised too, because the guard is only useful if the caller
# that ships it passes the refusal through and publishes nothing.
# ==============================================================================
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
guard="$root/scripts/task/push-guard.sh"
push="$root/scripts/task/git-push.sh"

for f in "$guard" "$push"; do
  [ -f "$f" ] || {
    echo "push-guard fixture: cannot tell — $f is missing" >&2
    exit 2
  }
done

tmp="$(mktemp -d "${TMPDIR:-/tmp}/push-guard-XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT

pass=0
fail=0
ck() { # ck <label> <want> <got>
  if [ "$2" = "$3" ]; then
    echo "ok   $1 (rc=$3)"
    pass=$((pass + 1))
  else
    echo "FAIL $1: want $2 got $3"
    fail=$((fail + 1))
  fi
}
says() { # says <label> <file> <regex>
  if grep -qE "$3" "$2"; then
    echo "ok   $1"
    pass=$((pass + 1))
  else
    echo "FAIL $1: no match for /$3/ in $2"
    fail=$((fail + 1))
  fi
}

git init -q --bare "$tmp/r.git"
git -C "$tmp/r.git" symbolic-ref HEAD refs/heads/main
git -c init.defaultBranch=main init -q "$tmp/a"
cd "$tmp/a" || exit 2
git config user.email t@t
git config user.name t
echo one >f
git add f
git commit -qm one
git branch -M main
git remote add origin "$tmp/r.git"
git push -q origin main

bash "$guard" origin main >/dev/null 2>&1
ck "up to date is safe" 0 $?

git checkout -q --detach
bash "$guard" >"$tmp/o" 2>&1
ck "detached HEAD is cannot-judge" 2 $?
says "detached HEAD is named, not guessed" "$tmp/o" 'detached HEAD'
git checkout -q main

echo two >>f
git commit -qam two
bash "$guard" origin main >"$tmp/o" 2>&1
ck "local ahead is fast-forward safe" 0 $?
says "the safe verdict says so" "$tmp/o" 'fast-forward safe'

git push -q origin main
bash "$guard" --post origin main >/dev/null 2>&1
ck "post: remote holds HEAD" 0 $?

echo four >>f
git commit -qam four
bash "$guard" --post origin main >"$tmp/o" 2>&1
ck "post: an unlanded HEAD is refused" 1 $?

git clone -q "$tmp/r.git" "$tmp/b"
cd "$tmp/b" || exit 2
git checkout -q -B main origin/main
git config user.email t@t
git config user.name t
echo three >g
git add g
git commit -qm three
git push -q origin main

cd "$tmp/a" || exit 2
bash "$guard" origin main >"$tmp/o" 2>&1
ck "a remote that advanced is refused" 1 $?
says "the refusal is named" "$tmp/o" 'REFUSED'
says "a diverged branch is named as diverged" "$tmp/o" 'has diverged'
says "a diverged branch is told no fast-forward exists" "$tmp/o" 'no fast-forward exists'
if grep -q 'fetch and fast-forward' "$tmp/o"; then
  echo "FAIL a diverged branch was told to fast-forward, which cannot work"
  fail=$((fail + 1))
else
  echo "ok   a diverged branch is not told to fast-forward"
  pass=$((pass + 1))
fi

# Behind and nothing else: the one shape where fast-forwarding is the answer.
git clone -q "$tmp/r.git" "$tmp/c"
cd "$tmp/c" || exit 2
parent="$(git rev-parse HEAD~1)"
git reset -q --hard "$parent"
bash "$guard" origin main >"$tmp/o" 2>&1
ck "a behind-only checkout is refused" 1 $?
says "a behind-only checkout is told to fast-forward" "$tmp/o" 'fetch and fast-forward'
if grep -q 'has diverged' "$tmp/o"; then
  echo "FAIL a behind-only checkout was called diverged"
  fail=$((fail + 1))
else
  echo "ok   a behind-only checkout is not called diverged"
  pass=$((pass + 1))
fi

cd "$tmp/a" || exit 2

# The caller that ships the guard, at the layout it expects.
mkdir -p "$tmp/x/scripts/task"
cd "$tmp/x" || exit 2
git -c init.defaultBranch=main init -q .
cp "$push" "$guard" scripts/task/
git config user.email t@t
git config user.name t
echo a >f
git add f
git commit -qm a
git branch -M main
git init -q --bare "$tmp/xr.git"
git -C "$tmp/xr.git" symbolic-ref HEAD refs/heads/main
git remote add origin "$tmp/xr.git"

bash scripts/task/git-push.sh origin main >"$tmp/o" 2>&1
ck "git-push: a first push is allowed" 0 $?

bash scripts/task/git-push.sh origin main >"$tmp/o" 2>&1
ck "git-push: a repeat push is a no-op" 0 $?

git clone -q "$tmp/xr.git" "$tmp/y"
cd "$tmp/y" || exit 2
git checkout -q -B main origin/main
git config user.email t@t
git config user.name t
echo b >g
git add g
git commit -qm b
git push -q origin main

cd "$tmp/x" || exit 2
echo c >h
git add h
git commit -qm c
bash scripts/task/git-push.sh origin main >"$tmp/o" 2>&1
rc=$?
ck "git-push refuses on divergence" 1 "$rc"
says "the refusal surfaces through git-push" "$tmp/o" 'push-guard: REFUSED'
says "git-push passes the divergence verdict through" "$tmp/o" 'no fast-forward exists'
before="$(git rev-parse HEAD)"
if git ls-remote origin refs/heads/main | grep -q "$before"; then
  echo "FAIL a refused push still moved the remote"
  fail=$((fail + 1))
else
  echo "ok   a refused push published nothing"
  pass=$((pass + 1))
fi

echo "push-guard fixture: pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
