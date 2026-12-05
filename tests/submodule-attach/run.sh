#!/usr/bin/env bash
# Regression fixture for scripts/task/submodule-attach.sh — the re-attach half
# of dev:git:quick-pull, extracted so this fixture tests the shipped rule.
#
# What it pins, because each is a mistake on record or one keystroke away:
#   * the branch comes from .gitmodules, never a hardcoded default — the
#     secrets repo moved master to main once, and the fixture builds both
#     branches so a resolution that picked master is caught by name;
#   * a detached HEAD at the pin is attached to the branch WITHOUT moving the
#     worktree — `git switch` would jump to the branch tip, and the tip is not
#     the pin whenever the submodule holds commits the superproject does not
#     point at yet (measured the hard way: a local master one commit ahead
#     turned the parent gitlink dirty);
#   * a missing or behind branch pointer moves to the pin — a fast-forward,
#     so no commit can be lost;
#   * a diverged branch is left detached with a warning that names both shas,
#     and the exit stays 0 — the pull workflow must not fail over a state the
#     operator resolves by hand;
#   * a checkout already on a branch is a no-op.
#
# Everything runs against local repos in a temp dir — no network, no
# credentials, and the real modules/secrets is never touched.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/submodule-attach.sh"
[ -f "$script" ] || { echo "fixture: $script missing" >&2; exit 2; }

fail=0
cases=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
check() { # label want got
  cases=$((cases + 1))
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$3' want '$2'"; fi
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=f@f GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=f@f

# A submodule source with two branches: main carries the pin, master exists
# only so a resolution that picked it is caught.
git init -q --bare "$work/origin.git"
git init -q "$work/seed"
(cd "$work/seed"
  echo one >f && git add f && git commit -qm one
  git branch -M main
  git branch master   # master stays here — the stale line, one behind the pin
  echo two >>f && git commit -qam two
  git push -q "$work/origin.git" main master 2>/dev/null)
pin="$(git -C "$work/seed" rev-parse main)"
stale="$(git -C "$work/seed" rev-parse master)"
[ "$stale" != "$pin" ] || { echo "fixture: master must be behind the pin" >&2; exit 2; }

# The superproject: .gitmodules names main for modules/secrets, the submodule
# checkout is a clone left detached at the pin — what `git submodule update`
# always produces.
git init -q "$work/super"
(cd "$work/super"
  mkdir -p modules
  cat >.gitmodules <<'EOM'
[submodule "modules/secrets"]
	path = modules/secrets
	url = unused-in-fixture
	branch = main
EOM
  git clone -q "$work/origin.git" modules/secrets 2>/dev/null
  git -C modules/secrets checkout -q "$pin" 2>/dev/null
  git -C modules/secrets branch -q -D main 2>/dev/null || true)

run() { (cd "$work/super" && bash "$script" modules/secrets) ; }

# --- detached at the pin, local main missing: created at the pin, attached ---
out=$(run 2>&1); rc=$?
check "a detached checkout at the pin is attached to the .gitmodules branch" 0 "$rc"
check "a detached checkout at the pin is attached to the .gitmodules branch" \
  main "$(git -C "$work/super/modules/secrets" branch --show-current)"
check "a detached checkout at the pin is attached to the .gitmodules branch" \
  "$pin" "$(git -C "$work/super/modules/secrets" rev-parse HEAD)"
cases=$((cases + 1))
case $out in *"attached to main"*) ok "the attach line names the branch from .gitmodules" ;; *) bad "attach line: $out" ;; esac
cases=$((cases + 1))
master_now="$(git -C "$work/super/modules/secrets" rev-parse --verify -q refs/heads/master 2>/dev/null || echo absent)"
if [ "$master_now" = "$stale" ] || [ "$master_now" = absent ]; then
  ok "master is never moved — the branch is main, never a hardcoded default"
else bad "master was moved to $master_now — the resolution picked the wrong branch"; fi

# --- already on a branch: a no-op --------------------------------------------
out=$(run 2>&1); rc=$?
check "a checkout already on a branch is a no-op" 0 "$rc"
cases=$((cases + 1))
case $out in *"already on main"*) ok "a checkout already on a branch is a no-op" ;; *) bad "no-op line: $out" ;; esac

# --- branch behind the pin: fast-forwarded, never backwards ------------------
git -C "$work/super/modules/secrets" update-ref refs/heads/main "$pin"
git -C "$work/super/modules/secrets" update-ref refs/heads/main "$(git -C "$work/seed" rev-parse main~1)"
git -C "$work/super/modules/secrets" symbolic-ref -q HEAD >/dev/null && git -C "$work/super/modules/secrets" checkout -q --detach "$pin"
behind="$(git -C "$work/seed" rev-parse main~1)"
git -C "$work/super/modules/secrets" update-ref refs/heads/main "$behind"
out=$(run 2>&1); rc=$?
check "a branch behind the pin is fast-forwarded to it" 0 "$rc"
check "a branch behind the pin is fast-forwarded to it" \
  "$pin" "$(git -C "$work/super/modules/secrets" rev-parse refs/heads/main)"

# --- diverged branch: left detached, warning names both, exit stays 0 ---------
git -C "$work/super/modules/secrets" checkout -q --detach "$pin"
# a commit the pin does not carry, on the local main only
sed="$(git -C "$work/super/modules/secrets" rev-parse HEAD)"
echo extra >"$work/super/modules/secrets/extra"
(cd "$work/super/modules/secrets" && git add extra && git commit -qm local-only -o extra 2>/dev/null || git commit -qm local-only extra)
ahead="$(git -C "$work/super/modules/secrets" rev-parse HEAD)"
git -C "$work/super/modules/secrets" update-ref refs/heads/main "$ahead"
git -C "$work/super/modules/secrets" checkout -q --detach "$pin" 2>/dev/null || git -C "$work/super/modules/secrets" checkout -q --detach "$sed"
git -C "$work/super/modules/secrets" reset -q --hard "$pin" 2>/dev/null
git -C "$work/super/modules/secrets" checkout -q --detach 2>/dev/null || true
out=$(run 2>&1); rc=$?
check "a diverged branch warns but never fails the pull" 0 "$rc"
cases=$((cases + 1))
case $out in *"left DETACHED"*) ok "a diverged branch is left detached with the warning" ;; *) bad "diverged line: $out" ;; esac
check "a diverged branch is left detached with the warning" \
  "" "$(git -C "$work/super/modules/secrets" branch --show-current)"
check "the diverged branch pointer is never moved" \
  "$ahead" "$(git -C "$work/super/modules/secrets" rev-parse refs/heads/main)"

# --- bad input ----------------------------------------------------------------
out=$(cd "$work/super" && bash "$script" 2>&1); rc=$?
check "no argument exits 2" 2 "$rc"

echo "submodule-attach fixture: $cases cases"
[ "$fail" = 0 ] && echo "submodule-attach:test: all cases pass"
exit "$fail"
