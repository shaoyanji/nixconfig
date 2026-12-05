#!/usr/bin/env bash
# Regression fixture for scripts/task/secrets-push.sh — the branch a rotation
# push lands on.
#
# What it pins, because the mistake is on record: the secrets repo moved its
# default line from master to main, and secrets-push.sh once defaulted its
# branch to a hardcoded master with no .gitmodules lookup. Both infra rotation
# callers pass no branch, so the next rotation would have pushed main's
# commits onto refs/heads/master — the stale line — with the guard passing,
# because the guard only judges ancestry, never whether the branch is the
# right one.
#
#   * with no branch argument the push lands on the branch .gitmodules names,
#     resolved by the submodule's realpath — master is never written;
#   * an explicit branch argument wins over .gitmodules;
#   * a directory no .gitmodules entry covers falls back to main, never master;
#   * the push is real end to end: a local bare origin receives the commit on
#     exactly one ref, and the post-guard passes.
#
# The script resolves the superproject root from its own path, so the fixture
# copies it (and push-guard.sh, its one dependency) into a mirror tree with a
# fixture .gitmodules — the lookup under test is the shipped one, not a
# transcription. Everything is local; no network, no credentials, and the real
# modules/secrets is never touched.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/secrets-push.sh"
guard="$repo/scripts/task/push-guard.sh"
for f in "$script" "$guard"; do
  [ -f "$f" ] || { echo "fixture: $f missing" >&2; exit 2; }
done

fail=0
cases=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
check() {
  cases=$((cases + 1))
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$3' want '$2'"; fi
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=f@f GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=f@f

# The mirror superproject: the script under test and its guard at the same
# relative paths, a .gitmodules that names main for modules/secrets, and a
# submodule checkout with a commit the bare origin does not have yet.
mkdir -p "$work/super/scripts/task" "$work/super/modules"
cp "$script" "$guard" "$work/super/scripts/task/"
cat >"$work/super/.gitmodules" <<'EOM'
[submodule "modules/secrets"]
	path = modules/secrets
	url = unused-in-fixture
	branch = main
EOM
git init -q --bare "$work/origin.git"
git init -q "$work/super/modules/secrets"
(cd "$work/super/modules/secrets"
  git checkout -q -b main
  echo secret-shape >f && git add f && git commit -qm one
  git branch master   # exists only so a write to it is visible
  git remote add origin "$work/origin.git"
  git push -q origin main master 2>/dev/null
  echo rotation >>f && git commit -qam rotation)
sub="$work/super/modules/secrets"
rot="$(git -C "$sub" rev-parse HEAD)"

master_tip() { git -C "$work/origin.git" rev-parse --verify -q "refs/heads/master" 2>/dev/null || echo absent; }
main_tip() { git -C "$work/origin.git" rev-parse --verify -q "refs/heads/main" 2>/dev/null || echo absent; }
before_master="$(master_tip)"
before_main="$(main_tip)"

# --- no argument: the push lands on the .gitmodules branch, master untouched --
out=$(cd "$work/super" && bash scripts/task/secrets-push.sh modules/secrets 2>&1); rc=$?
check "no argument pushes through the guard and exits 0" 0 "$rc"
check "no argument lands the commit on main" "$rot" "$(main_tip)"
check "master is never written — the branch comes from .gitmodules" "$before_master" "$(master_tip)"

# --- an explicit branch argument wins over .gitmodules ------------------------
(cd "$sub" && echo explicit >>f && git commit -qam explicit)
exp="$(git -C "$sub" rev-parse HEAD)"
out=$(cd "$work/super" && bash scripts/task/secrets-push.sh modules/secrets master 2>&1); rc=$?
check "an explicit branch argument wins over .gitmodules" 0 "$rc"
check "an explicit branch argument wins over .gitmodules" "$exp" "$(master_tip)"

# --- a directory outside every .gitmodules entry falls back to main -----------
git init -q "$work/orphan"
(cd "$work/orphan"
  git checkout -q -b main
  echo x >f && git add f && git commit -qm orphan
  git remote add origin "$work/orphan-origin.git" 2>/dev/null || true)
git init -q --bare "$work/orphan-origin.git"
(cd "$work/orphan" && git remote set-url origin "$work/orphan-origin.git" 2>/dev/null || git remote add origin "$work/orphan-origin.git")
out=$(cd "$work/super" && bash scripts/task/secrets-push.sh "$work/orphan" 2>&1); rc=$?
check "a directory outside .gitmodules still pushes, falling back to main" 0 "$rc"
check "a directory outside .gitmodules falls back to main, never master" \
  "$(git -C "$work/orphan" rev-parse HEAD)" "$(git -C "$work/orphan-origin.git" rev-parse --verify -q refs/heads/main 2>/dev/null || echo absent)"
cases=$((cases + 1))
if [ "$(git -C "$work/orphan-origin.git" rev-parse --verify -q refs/heads/master 2>/dev/null || echo absent)" = absent ]; then
  ok "no master ref appears anywhere in the fallback push"
else bad "fallback wrote a master ref"; fi

echo "secrets-push fixture: $cases cases"
[ "$fail" = 0 ] && echo "secrets-push:test: all cases pass"
exit "$fail"
