#!/usr/bin/env bash
# Fixture for checks:services:retired — seed a service nothing enables in a
# scratch worktree; the gate must name it and exit 1, not 2. HEAD must pass.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
command -v git >/dev/null || { echo "fixture: need git" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'git -C "$repo" worktree remove --force "$tmp/wt" 2>/dev/null; rm -rf "$tmp"' EXIT
git -C "$repo" worktree add --detach "$tmp/wt" HEAD >/dev/null 2>&1 ||
  { echo "fixture: cannot add worktree" >&2; exit 2; }
mkdir -p "$tmp/wt/scripts/task"
cp "$repo/scripts/task/retired-import-check.sh" "$tmp/wt/scripts/task/"

fail=0

# A plausible enable-gated module, imported nowhere, enabled nowhere.
cat > "$tmp/wt/modules/services/dead-retired-fixture.nix" <<'SEED'
{config, lib, ...}: let
  cfg = config.services.deadRetiredFixture;
in {
  options.services.deadRetiredFixture.enable = lib.mkEnableOption "nothing";
  config = lib.mkIf cfg.enable {};
}
SEED

out=$(cd "$tmp/wt" && bash scripts/task/retired-import-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && echo "$out" | grep -q 'dead-retired-fixture'; then
  echo "ok   never-enabled seed refused, named, exit 1"
else
  echo "FAIL seeded tree: rc=$rc — expected exit 1 naming dead-retired-fixture" >&2
  echo "$out" | tail -4; fail=1
fi

out=$(bash "$repo/scripts/task/retired-import-check.sh" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree" >&2; echo "$out" | tail -4; fail=1
fi

[ "$fail" = 0 ] && echo "services-retired:test: all cases pass"
exit "$fail"
