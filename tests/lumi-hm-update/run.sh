#!/usr/bin/env bash
# Lumi hm-update must keep submodule checkouts aligned with HEAD's gitlinks.
# The lane fast-forwards the parent and clanker archives that HEAD; leaving the
# submodule one pin behind makes the checkout dirty and the activation refuse.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ctl="$root/scripts/task/lumi-control.sh"
[ -f "$ctl" ] || { echo "lumi-hm-update fixture: missing $ctl" >&2; exit 2; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/lumi-hm-update-XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT

export GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
export GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0

pass=0 fail=0 rc=0
ck() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; pass=$((pass + 1));
  else echo "FAIL $1: want [$2] got [$3]"; fail=$((fail + 1)); fi
}
says() {
  if grep -qF -- "$3" "$2" 2>/dev/null; then echo "ok   $1"; pass=$((pass + 1));
  else echo "FAIL $1: no '$3' in $2"; sed 's/^/    /' "$2" 2>/dev/null; fail=$((fail + 1)); fi
}

secret_origin="$tmp/secrets.git"
parent_origin="$tmp/nixconfig.git"
home="$tmp/home"
mkdir -p "$home"
export HOME="$home"

# hm-update requires the canonical GitHub remote string. The rewrite keeps that
# assertion intact while the fixture's network stays a local bare repository.
cat >"$home/.gitconfig" <<EOF_CONFIG
[url "$parent_origin"]
	insteadOf = https://github.com/shaoyanji/nixconfig
[protocol "file"]
	allow = always
EOF_CONFIG

# Private-secret-shaped submodule: master, then two commits. The parent pin is
# advanced after the client clones, so the client has to fetch the new gitlink.
git init -q --bare "$secret_origin"
git -C "$secret_origin" symbolic-ref HEAD refs/heads/master
git -c init.defaultBranch=master init -q "$tmp/secret-seed"
(
  cd "$tmp/secret-seed" || exit 1
  echo one >secret.txt
  git add secret.txt
  git commit -qm s1
  git remote add origin "$secret_origin"
  git push -q origin master
) || { echo "lumi-hm-update fixture: cannot seed secrets" >&2; exit 2; }
s1="$(git -C "$tmp/secret-seed" rev-parse HEAD)"

git init -q --bare "$parent_origin"
git -C "$parent_origin" symbolic-ref HEAD refs/heads/main
git -c init.defaultBranch=main init -q "$tmp/parent-seed"
(
  cd "$tmp/parent-seed" || exit 1
  git submodule add -q "$secret_origin" modules/secrets
  git add .gitmodules modules/secrets
  git commit -qm 'pin secrets s1'
  git remote add origin "$parent_origin"
  git push -q origin main
) || { echo "lumi-hm-update fixture: cannot seed parent" >&2; exit 2; }

clone_client() { # clone_client <path>
  git clone -q "$parent_origin" "$1" &&
    git -C "$1" submodule update -q --init modules/secrets &&
    git -C "$1" remote set-url origin https://github.com/shaoyanji/nixconfig
}

clone_client "$tmp/behind" || { echo "lumi-hm-update fixture: cannot clone behind client" >&2; exit 2; }
clone_client "$tmp/mismatch" || { echo "lumi-hm-update fixture: cannot clone mismatch client" >&2; exit 2; }
clone_client "$tmp/dirty" || { echo "lumi-hm-update fixture: cannot clone dirty client" >&2; exit 2; }
clone_client "$tmp/ahead-submodule" || { echo "lumi-hm-update fixture: cannot clone ahead client" >&2; exit 2; }

# Minimal command plane: gh answers the auth probe, task pretends the remote
# closure build succeeded, nix names one fake activationPackage, and activate
# records that the exact path was run.
mkdir -p "$tmp/bin" "$tmp/activation"
cat >"$tmp/bin/gh" <<'SH'
#!/bin/sh
[ "$1 $2" = "auth token" ] && echo fixture-token
exit 0
SH
cat >"$tmp/bin/task" <<'SH'
#!/bin/sh
exit 0
SH
cat >"$tmp/bin/nix" <<'SH'
#!/bin/sh
[ "$1" = eval ] && {
  echo eval >>"$FIXTURE_NIX_EVAL_LOG"
  printf '%s\n' "$FIXTURE_ACTIVATION"
}
exit 0
SH
chmod +x "$tmp/bin/gh" "$tmp/bin/task" "$tmp/bin/nix"
cat >"$tmp/activation/activate" <<'SH'
#!/bin/sh
echo activated >>"$FIXTURE_ACTIVATION_LOG"
SH
chmod +x "$tmp/activation/activate"
export FIXTURE_ACTIVATION="$tmp/activation"
export FIXTURE_ACTIVATION_LOG="$tmp/activation.log"
export FIXTURE_NIX_EVAL_LOG="$tmp/nix-eval.log"

run_update() { # run_update <repo> <label>
  HOME="$home" NIXCONFIG_REPO="$1" PATH="$tmp/bin:$PATH" \
    bash "$ctl" hm-update >"$tmp/$2.log" 2>&1
  rc=$?
}

# Advance the submodule upstream and then the parent's pin to it.
(
  cd "$tmp/secret-seed" || exit 1
  echo two >secret.txt
  git add secret.txt
  git commit -qm s2
  git push -q origin master
) || { echo "lumi-hm-update fixture: cannot advance secrets" >&2; exit 2; }
s2="$(git -C "$tmp/secret-seed" rev-parse HEAD)"
(
  cd "$tmp/parent-seed/modules/secrets" || exit 1
  git fetch -q origin
  git checkout -q "$s2"
  cd "$tmp/parent-seed" || exit 1
  git add modules/secrets
  git commit -qm 'pin secrets s2'
  git push -q origin main
) || { echo "lumi-hm-update fixture: cannot advance parent pin" >&2; exit 2; }
parent_head="$(git -C "$parent_origin" rev-parse main)"

# 1. The ordinary lane: a parent fast-forward that moves the gitlink must move
# the initialized submodule too, otherwise cmd_hm_switch sees a dirty tree.
: >"$FIXTURE_NIX_EVAL_LOG"
run_update "$tmp/behind" behind
ck "parent fast-forward aligns the submodule" 0 "$rc"
ck "the submodule reached the new pin" "$s2" "$(git -C "$tmp/behind/modules/secrets" rev-parse HEAD)"
ck "the aligned parent is clean" "" "$(git -C "$tmp/behind" status --porcelain)"
ck "the parent reached origin/main" "$parent_head" "$(git -C "$tmp/behind" rev-parse HEAD)"
ck "activation ran after alignment" "activated" "$(cat "$tmp/activation.log" 2>/dev/null)"
ck "hm-update evaluates the activation package once" "1" "$(wc -l <"$FIXTURE_NIX_EVAL_LOG")"

# 2. The failure observed on lumi: the parent is already at the new gitlink but
# the clean submodule still sits on the old one. hm-update must repair that
# fast-forward mismatch before its clean-tree assertion, not refuse forever.
(
  cd "$tmp/mismatch" || exit 1
  git fetch -q origin main
  git merge -q --ff-only origin/main
) || { echo "lumi-hm-update fixture: cannot make mismatched client" >&2; exit 2; }
run_update "$tmp/mismatch" mismatch
ck "a clean fast-forward submodule mismatch self-heals" 0 "$rc"
ck "the self-healed submodule reached the new pin" "$s2" "$(git -C "$tmp/mismatch/modules/secrets" rev-parse HEAD)"
ck "the self-healed parent is clean" "" "$(git -C "$tmp/mismatch" status --porcelain)"

# 3. Dirty submodule content is operator state. The lane may repair a clean pin
# mismatch, but it must not overwrite or delete local submodule changes.
(
  cd "$tmp/dirty" || exit 1
  git fetch -q origin main
  git merge -q --ff-only origin/main
  echo operator-note >modules/secrets/untracked.txt
) || { echo "lumi-hm-update fixture: cannot make dirty submodule" >&2; exit 2; }
run_update "$tmp/dirty" dirty
ck "a dirty submodule is refused" 1 "$rc"
says "the dirty refusal says why" "$tmp/dirty.log" "has local changes"
ck "the refused dirty submodule did not move" "$s1" "$(git -C "$tmp/dirty/modules/secrets" rev-parse HEAD)"
ck "the refused dirty content survives" "operator-note" "$(cat "$tmp/dirty/modules/secrets/untracked.txt" 2>/dev/null)"

# 4. A committed submodule checkout that is not behind the parent pin may be
# local unpublished work. Aligning only fast-forwards; anything else refuses.
(
  cd "$tmp/ahead-submodule/modules/secrets" || exit 1
  echo local >local.txt
  git add local.txt
  git commit -qm local-submodule-work
) || { echo "lumi-hm-update fixture: cannot make ahead submodule" >&2; exit 2; }
ahead_sha="$(git -C "$tmp/ahead-submodule/modules/secrets" rev-parse HEAD)"
run_update "$tmp/ahead-submodule" ahead
ck "a non-fast-forward submodule is refused" 1 "$rc"
says "the non-fast-forward refusal says why" "$tmp/ahead.log" "not a fast-forward"
ck "the non-fast-forward submodule did not move" "$ahead_sha" "$(git -C "$tmp/ahead-submodule/modules/secrets" rev-parse HEAD)"

if [ "$fail" -ne 0 ]; then
  for log in behind mismatch dirty ahead; do
    [ ! -s "$tmp/$log.log" ] || { echo "--- $log.log"; sed 's/^/    /' "$tmp/$log.log"; }
  done
  echo "lumi hm update: $fail of $((pass + fail)) case(s) failed — submodule checkout alignment is not the lane's rule"
  exit 1
fi
echo "lumi hm update: $pass case(s), submodule gitlinks aligned or refused"
exit 0
