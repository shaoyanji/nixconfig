#!/usr/bin/env bash
# Fixture for checks:modules:validate — the validate_registry exit path.
#
# 2026-11-28: the function counted errors and printed them red, then fell off
# the end returning success — the gate could never fail. This fixture is the
# proof it now can. Seeds in a scratch worktree (built from HEAD, script under
# test installed over it):
#   1. a knob pointing at a file that does not exist → nonzero, output names it
#   2. corrupt TOML                       → nonzero, output names the syntax
#   3. the live tree                      → zero
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
command -v git >/dev/null || { echo "fixture: need git" >&2; exit 2; }
command -v yq >/dev/null || { echo "fixture: need yq" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'git -C "$repo" worktree remove --force "$tmp/wt" 2>/dev/null; rm -rf "$tmp"' EXIT
git -C "$repo" worktree add --detach "$tmp/wt" HEAD >/dev/null 2>&1 ||
  { echo "fixture: cannot add worktree" >&2; exit 2; }
mkdir -p "$tmp/wt/scripts/task"
cp "$repo/scripts/task/modules-menu.sh" "$tmp/wt/scripts/task/"

fail=0

# 1. knob pointing at a missing file
cp "$repo/modules.toml" "$tmp/wt/modules.toml"
cat >> "$tmp/wt/modules.toml" <<'SEED'

[knobs.dead-fixture-knob]
name = "Fixture knob"
type = "toggle"
category = "fixture"
option = "services.deadFixture.enable"
path = "modules/services/no-such-fixture-file.nix"
hosts = []
description = "seeded by tests/modules-validate"
SEED
out=$(cd "$tmp/wt" && bash scripts/task/modules-menu.sh validate 2>&1); rc=$?
if [ $rc -ne 0 ] && echo "$out" | grep -q 'dead-fixture-knob'; then
  echo "ok   missing-file knob refused, named, nonzero (rc=$rc)"
else
  echo "FAIL missing-file seed: rc=$rc — expected nonzero naming dead-fixture-knob" >&2
  echo "$out" | tail -4; fail=1
fi

# 2. corrupt TOML
cp "$repo/modules.toml" "$tmp/wt/modules.toml"
printf 'this is not [valid toml\n' >> "$tmp/wt/modules.toml"
out=$(cd "$tmp/wt" && bash scripts/task/modules-menu.sh validate 2>&1); rc=$?
if [ $rc -ne 0 ] && echo "$out" | grep -qi 'invalid TOML'; then
  echo "ok   corrupt TOML refused, syntax named, nonzero (rc=$rc)"
else
  echo "FAIL corrupt-TOML seed: rc=$rc — expected nonzero naming invalid TOML" >&2
  echo "$out" | tail -4; fail=1
fi

# 3. live tree passes
out=$(cd "$repo" && bash scripts/task/modules-menu.sh validate 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   live tree passes"
else
  echo "FAIL live tree: validate refused the real registry" >&2
  echo "$out" | tail -4; fail=1
fi

[ "$fail" = 0 ] && echo "modules-validate:test: all cases pass"
exit "$fail"
