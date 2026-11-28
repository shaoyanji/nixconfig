#!/usr/bin/env bash
# Fixture for checks:profiles:retired — seeds in a scratch worktree (built from
# HEAD, script under test installed over it):
#   1. a never-enabled enable-gated profile → exit 1 naming it
#   2. the same module enabled via mkDefault in another module → passes
#      (the dell-dock/nas-media enablement channels must not false-positive)
#   3. the live tree → passes
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
command -v git >/dev/null || { echo "fixture: need git" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'git -C "$repo" worktree remove --force "$tmp/wt" 2>/dev/null; rm -rf "$tmp"' EXIT
git -C "$repo" worktree add --detach "$tmp/wt" HEAD >/dev/null 2>&1 ||
  { echo "fixture: cannot add worktree" >&2; exit 2; }
mkdir -p "$tmp/wt/scripts/task"
cp "$repo/scripts/task/profiles-retired-check.sh" "$tmp/wt/scripts/task/"

fail=0

seed() {
  cat > "$tmp/wt/modules/profiles/dead-profile-fixture.nix" <<'SEED'
{config, lib, ...}: let
  cfg = config.profiles.deadProfileFixture;
in {
  options.profiles.deadProfileFixture.enable = lib.mkEnableOption "nothing";
  config = lib.mkIf cfg.enable {};
}
SEED
}

# 1. never-enabled seed refused
seed
out=$(cd "$tmp/wt" && bash scripts/task/profiles-retired-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && echo "$out" | grep -q 'dead-profile-fixture'; then
  echo "ok   never-enabled seed refused, named, exit 1"
else
  echo "FAIL seed: rc=$rc — expected exit 1 naming dead-profile-fixture" >&2
  echo "$out" | tail -4; fail=1
fi

# 2. mkDefault enablement through another module clears it
cat > "$tmp/wt/modules/profiles/fixture-enabler.nix" <<'SEED'
{lib, ...}: {
  profiles.deadProfileFixture.enable = lib.mkDefault true;
}
SEED
out=$(cd "$tmp/wt" && bash scripts/task/profiles-retired-check.sh 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   mkDefault enablement channel clears the seed"
else
  echo "FAIL mkDefault channel: rc=$rc — a module enabled via mkDefault must not flag" >&2
  echo "$out" | tail -4; fail=1
fi
rm -f "$tmp/wt/modules/profiles/dead-profile-fixture.nix" "$tmp/wt/modules/profiles/fixture-enabler.nix"

# 3. live tree passes
out=$(bash "$repo/scripts/task/profiles-retired-check.sh" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   live tree passes"
else
  echo "FAIL live tree: gate refused the real tree" >&2; echo "$out" | tail -4; fail=1
fi

[ "$fail" = 0 ] && echo "profiles-retired:test: all cases pass"
exit "$fail"
