#!/usr/bin/env bash
# ==============================================================================
# LUMI VAULT SYNC FIXTURE — fast-forward or refuse, never rebase
# ==============================================================================
# `scripts/task/lumi-control.sh vault-sync` runs from a systemd timer and from
# `task lumi:vault:sync`, so both of its failures are silent: a local commit gets
# rebased onto origin (the checkout's pull.rebase is true by design elsewhere in
# the fleet), or a refusal is skipped and the checkout drifts further. The rule
# the lane claims is narrower than `git pull`: fast-forward, or exit non-zero with
# the checkout untouched.
#
# Everything runs against a local bare repo with a stub `gh`, so no network and no
# credentials. Each case works on its own copy of the checkout, so one refusal
# cannot hide behind another:
#   - a missing directory is cloned, and lands on origin/main;
#   - a checkout behind origin is fast-forwarded, with no merge commit;
#   - a local commit, a diverged main, a dirty tree, a non-main branch, a foreign
#     origin and a non-git directory each exit 1 with HEAD unmoved.
# ==============================================================================
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ctl="$root/scripts/task/lumi-control.sh"

[ -f "$ctl" ] || {
  echo "lumi-vault-sync fixture: cannot tell — $ctl is missing" >&2
  exit 2
}

tmp="$(mktemp -d "${TMPDIR:-/tmp}/lumi-vault-XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT

export GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
export GIT_CONFIG_NOSYSTEM=1
export GIT_TERMINAL_PROMPT=0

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
says() { # says <label> <log> <substring>
  if grep -qF -- "$3" "$2" 2>/dev/null; then
    echo "ok   $1"
    pass=$((pass + 1))
  else
    echo "FAIL $1: no '$3' in $2"
    sed 's/^/    /' "$2" 2>/dev/null
    fail=$((fail + 1))
  fi
}

# A bare origin with one commit, and a seed clone to push later ones from.
origin="$tmp/Obsidian-Git-Sync.git"
git init -q --bare "$origin"
git -C "$origin" symbolic-ref HEAD refs/heads/main
git -c init.defaultBranch=main init -q "$tmp/seed"
(
  cd "$tmp/seed" || exit 1
  echo one >a.md
  git add a.md
  git commit -qm c1
  git remote add origin "$origin"
  git push -q origin main
) || {
  echo "lumi-vault-sync fixture: cannot tell — seeding the local origin failed" >&2
  exit 2
}

# gh is the credential broker; the stub answers auth and never touches a network.
mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<'SH'
#!/bin/sh
case "$1 $2" in
  "auth token") echo fixture-token ;;
esac
exit 0
SH
chmod +x "$tmp/bin/gh"

home="$tmp/home"
mkdir -p "$home"

sync() { # sync <vault-dir> <label> — sets rc, log at $tmp/<label>.log
  HOME="$home" LUMI_VAULT_DIR="$1" LUMI_VAULT_REMOTE="$origin" \
    PATH="$tmp/bin:$PATH" bash "$ctl" vault-sync >"$tmp/$2.log" 2>&1
  rc=$?
}

seed_push() { # seed_push <file> <message> — advance origin/main
  (
    cd "$tmp/seed" || exit 1
    echo "$2" >"$1"
    git add "$1"
    git commit -qm "$2"
    git push -q origin main
  )
}

# 1. A missing checkout is cloned.
v="$tmp/fresh"
sync "$v" fresh
ck "a missing checkout is cloned" 0 "$rc"
ck "the clone lands on origin/main" "$(git -C "$origin" rev-parse main)" "$(git -C "$v" rev-parse HEAD)"
ck "the clone records the canonical origin" "$origin" "$(git -C "$v" remote get-url origin)"

# 2. A checkout behind origin is fast-forwarded.
seed_push b.md c2
want="$(git -C "$origin" rev-parse main)"
cp -a "$v" "$tmp/behind"
sync "$tmp/behind" behind
ck "a behind checkout fast-forwards" 0 "$rc"
ck "the fast-forward reached origin/main" "$want" "$(git -C "$tmp/behind" rev-parse HEAD)"
ck "the fast-forward created no merge commit" 0 "$(git -C "$tmp/behind" rev-list --merges --count HEAD)"

# 3. A local commit is refused, not rebased, and HEAD does not move.
cp -a "$tmp/behind" "$tmp/ahead"
git -C "$tmp/ahead" commit -q --allow-empty -m local
local_sha="$(git -C "$tmp/ahead" rev-parse HEAD)"
sync "$tmp/ahead" ahead
ck "a local commit is refused" 1 "$rc"
says "the refusal says why" "$tmp/ahead.log" "ahead of or diverged"
ck "a refused ahead checkout keeps its commit" "$local_sha" "$(git -C "$tmp/ahead" rev-parse HEAD)"

# 4. A diverged main is refused with HEAD unmoved.
seed_push c.md c3
div_sha="$(git -C "$tmp/ahead" rev-parse HEAD)"
cp -a "$tmp/ahead" "$tmp/diverged"
sync "$tmp/diverged" diverged
ck "a diverged main is refused" 1 "$rc"
says "the diverged refusal says why" "$tmp/diverged.log" "ahead of or diverged"
ck "a refused diverged checkout keeps its commit" "$div_sha" "$(git -C "$tmp/diverged" rev-parse HEAD)"

# 5. A dirty tree is refused before any fetch can touch it.
cp -a "$tmp/behind" "$tmp/dirty"
echo scratch >>"$tmp/dirty/b.md"
dirty_sha="$(git -C "$tmp/dirty" rev-parse HEAD)"
sync "$tmp/dirty" dirty
ck "a dirty checkout is refused" 1 "$rc"
says "the dirty refusal says why" "$tmp/dirty.log" "local changes"
ck "a refused dirty checkout keeps HEAD" "$dirty_sha" "$(git -C "$tmp/dirty" rev-parse HEAD)"

# 6. A checkout on another branch is refused.
cp -a "$tmp/behind" "$tmp/topic"
git -C "$tmp/topic" checkout -q -b topic
sync "$tmp/topic" topic
ck "a non-main branch is refused" 1 "$rc"
says "the branch refusal names it" "$tmp/topic.log" "not main"

# 7. A checkout whose origin moved is refused.
git init -q --bare "$tmp/other.git"
cp -a "$tmp/behind" "$tmp/foreign"
git -C "$tmp/foreign" remote set-url origin "$tmp/other.git"
sync "$tmp/foreign" foreign
ck "a foreign origin is refused" 1 "$rc"
says "the origin refusal says why" "$tmp/foreign.log" "not the canonical"

# 8. A directory git does not own is refused instead of removed.
mkdir -p "$tmp/squatter"
echo notes >"$tmp/squatter/notes.md"
sync "$tmp/squatter" squatter
ck "a non-git directory is refused" 1 "$rc"
says "the squatter refusal says why" "$tmp/squatter.log" "not an empty git checkout"
ck "the refused directory is left alone" "notes" "$(cat "$tmp/squatter/notes.md" 2>/dev/null)"

if [ "$fail" -ne 0 ]; then
  echo "lumi vault sync: $fail of $((pass + fail)) case(s) failed — the lane's fast-forward-or-refuse rule is not what the script does"
  exit 1
fi
echo "lumi vault sync: $pass case(s), fast-forward or refuse"
exit 0
