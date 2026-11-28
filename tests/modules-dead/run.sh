#!/usr/bin/env bash
# Regression fixture for `task checks:modules:dead` — seeds a module nothing
# imports and a dead service hidden behind a dead importer in a scratch
# worktree; the gate must name every unreachable file and exit 1, not 2.
# HEAD must stay clean.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
command -v git >/dev/null && command -v nix >/dev/null ||
  { echo "fixture: need git and nix" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'git -C "$repo" worktree remove --force "$tmp/wt" 2>/dev/null; rm -rf "$tmp"' EXIT

git -C "$repo" worktree add --detach "$tmp/wt" HEAD >/dev/null 2>&1 ||
  { echo "fixture: cannot add worktree" >&2; exit 2; }

fail=0

# A module with a plausible name and valid content that nothing imports.
cat >"$tmp/wt/modules/services/dead-fixture.nix" <<'SEED'
_: {
  services.deadFixture.enable = true;
}
SEED

out=$(bash "$repo/scripts/task/modules-dead-check.sh" "$tmp/wt" 2>&1); rc=$?
if [ $rc -eq 1 ] && echo "$out" | grep -q 'services.dead-fixture'; then
  echo "ok   unreferenced seed module refused, named, exit 1"
else
  echo "FAIL seeded tree: rc=$rc — expected exit 1 naming services.dead-fixture"; echo "$out" | tail -6; fail=1
fi

# A dead service must not hide behind a dead importer: reachability starts at
# the live roots, so an unreferenced carrier cannot keep its import alive.
cat >"$tmp/wt/modules/services/dead-carrier.nix" <<'SEED'
{self, ...}: {
  imports = [self.modules."services.dead-fixture"];
}
SEED
out=$(bash "$repo/scripts/task/modules-dead-check.sh" "$tmp/wt" 2>&1); rc=$?
if [ $rc -eq 1 ] &&
  echo "$out" | grep -q 'services.dead-carrier' &&
  echo "$out" | grep -q 'services.dead-fixture'; then
  echo "ok   dead service behind a dead importer refused, both named, exit 1"
else
  echo "FAIL dead-importer tree: rc=$rc — expected exit 1 naming services.dead-carrier and services.dead-fixture"; echo "$out" | tail -8; fail=1
fi
rm -f "$tmp/wt/modules/services/dead-carrier.nix" "$tmp/wt/modules/services/dead-fixture.nix"

# A shadow seed must NOT fire: the archive mechanism is exempt by rule.
cat >"$tmp/wt/modules/services/dead-fixture.shadow.nix" <<'SEED'
_: {
}
SEED
out=$(bash "$repo/scripts/task/modules-dead-check.sh" "$tmp/wt" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   shadow seed is exempt by rule"
else
  echo "FAIL shadow seed: rc=$rc — expected the shadow exemption"; echo "$out" | tail -4; fail=1
fi
rm -f "$tmp/wt/modules/services/dead-fixture.shadow.nix"

out=$(bash "$repo/scripts/task/modules-dead-check.sh" "$repo" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; echo "$out" | tail -6; fail=1
fi

[ "$fail" = 0 ] && echo "modules-dead:test: all cases pass"
exit "$fail"
