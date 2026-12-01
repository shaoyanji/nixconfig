#!/usr/bin/env bash
# Regression fixture for `task checks:modules:dead` — seeds a module nothing
# imports and a dead service hidden behind a dead importer in a scratch
# clone; the gate must name every unreachable file and exit 1, not 2.
# HEAD must stay clean.
#
# The cannot-tell case is a case too: a clone whose `lib/nix-files.nix`
# throws must exit 2 naming the throw. The gate used to send the eval's stderr
# to /dev/null, so every 2 said the same sentence — including the intermittent
# one seen under a parallel sweep (2026-11-28), whose cause was then
# unrecoverable without re-running the eval by hand.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
. "$repo/tests/lib/fixture-tree.sh"
command -v git >/dev/null && command -v nix >/dev/null ||
  { echo "fixture: need git and nix" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fixture_tree "$tmp/wt" HEAD ||
  { echo "fixture: cannot materialise the tree" >&2; exit 2; }

# The gate input is the module tree plus the registry walker. Mirror uncommitted
# edits in both — especially a deletion — so a retired file is not resurrected by
# the HEAD clone while the dirty keep-list or edge walk under test has changed.
git -C "$repo" diff HEAD --name-only -- modules | while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  if [ -f "$repo/$rel" ]; then
    mkdir -p "$(dirname "$tmp/wt/$rel")"
    cp "$repo/$rel" "$tmp/wt/$rel"
  else
    rm -f "$tmp/wt/$rel"
  fi
done
git -C "$repo" ls-files --others --exclude-standard -- modules | while IFS= read -r rel; do
  [ -n "$rel" ] && [ -f "$repo/$rel" ] || continue
  mkdir -p "$(dirname "$tmp/wt/$rel")"
  cp "$repo/$rel" "$tmp/wt/$rel"
done
if ! git -C "$repo" diff --quiet HEAD -- lib/nix-files.nix; then
  cp "$repo/lib/nix-files.nix" "$tmp/wt/lib/nix-files.nix"
fi

fail=0

# A module with a plausible name and valid content that nothing imports.
cat >"$tmp/wt/modules/services/dead-fixture.nix" <<'SEED'
_: {
  services.deadFixture.enable = true;
}
SEED

out=$(bash "$repo/scripts/task/modules-dead-check.sh" "$tmp/wt" 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'services.dead-fixture' <<<"$out" ; then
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
  grep -q 'services.dead-carrier' <<<"$out" &&
  grep -q 'services.dead-fixture' <<<"$out" ; then
  echo "ok   dead service behind a dead importer refused, both named, exit 1"
else
  echo "FAIL dead-importer tree: rc=$rc — expected exit 1 naming services.dead-carrier and services.dead-fixture"; echo "$out" | tail -8; fail=1
fi
rm -f "$tmp/wt/modules/services/dead-carrier.nix" "$tmp/wt/modules/services/dead-fixture.nix"

# An unregistered host is not a root: a file under hosts/ that nothing's
# inventory reaches cannot keep a module alive by naming it.
cat >"$tmp/wt/modules/services/dead-unregistered.nix" <<'SEED'
_: {
  services.deadUnregistered.enable = true;
}
SEED
cat >"$tmp/wt/hosts/dead-keeper.nix" <<'SEED'
{self, ...}: {
  imports = [self.modules."services.dead-unregistered"];
}
SEED
out=$(bash "$repo/scripts/task/modules-dead-check.sh" "$tmp/wt" 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'services.dead-unregistered' <<<"$out" ; then
  echo "ok   unregistered host reference does not keep a module alive"
else
  echo "FAIL unregistered host tree: rc=$rc — expected exit 1 naming services.dead-unregistered"; echo "$out" | tail -6; fail=1
fi
rm -f "$tmp/wt/modules/services/dead-unregistered.nix" "$tmp/wt/hosts/dead-keeper.nix"

# A registry-addressed library import is a real edge: the live host inventory
# reaches the carrier, the carrier reaches lib/ through self.nixFiles, and only
# then does the module the helper imports count as live.
cat >"$tmp/wt/modules/services/dead-via-nixfiles.nix" <<'SEED'
_: {
  services.deadViaNixfiles.enable = true;
}
SEED
out=$(bash "$repo/scripts/task/modules-dead-check.sh" "$tmp/wt" 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'services.dead-via-nixfiles' <<<"$out" ; then
  echo "ok   registry-edge seed starts unreachable"
else
  echo "FAIL registry-edge seed: rc=$rc — expected exit 1 naming services.dead-via-nixfiles"; echo "$out" | tail -6; fail=1
fi
cat >"$tmp/wt/lib/dead-fixture-helper.nix" <<'SEED'
{self, ...}: {
  imports = [self.modules."services.dead-via-nixfiles"];
}
SEED
cat >"$tmp/wt/modules/services/nixfiles-carrier-fixture.nix" <<'SEED'
{self, ...}: {
  imports = [(import self.nixFiles.lib."dead-fixture-helper.nix" {inherit self;})];
}
SEED
python3 - "$tmp/wt/flake/host-inventory.nix" <<'PYEOF'
import sys
from pathlib import Path
path = Path(sys.argv[1])
text = path.read_text()
old = "      modules = [../hosts/frieren/configuration.nix];"
new = """      modules = [
        ../hosts/frieren/configuration.nix
        moduleFiles."services.nixfiles-carrier-fixture"
      ];"""
if old not in text:
    raise SystemExit("fixture: frieren module list shape changed")
path.write_text(text.replace(old, new, 1))
PYEOF
out=$(bash "$repo/scripts/task/modules-dead-check.sh" "$tmp/wt" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  echo "ok   self.nixFiles library import reaches the module it carries"
else
  echo "FAIL self.nixFiles edge: rc=$rc — expected the carried module to become reachable"; echo "$out" | tail -8; fail=1
fi
rm -f "$tmp/wt/modules/services/dead-via-nixfiles.nix" \
  "$tmp/wt/modules/services/nixfiles-carrier-fixture.nix" \
  "$tmp/wt/lib/dead-fixture-helper.nix"
git -C "$tmp/wt" checkout -q -- flake/host-inventory.nix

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

# A cannot-tell must say why: break the registry the gate imports and the eval's
# own throw must be the message, not a bare "registry eval failed".
cp "$tmp/wt/lib/nix-files.nix" "$tmp/nix-files.bak"
printf '{ ... }: throw "fixture: nix-files registry is broken"\n' >"$tmp/wt/lib/nix-files.nix"
out=$(bash "$repo/scripts/task/modules-dead-check.sh" "$tmp/wt" 2>&1); rc=$?
if [ $rc -eq 2 ] && grep -q 'nix-files registry is broken' <<<"$out" ; then
  echo "ok   a failing registry eval exits 2 naming the eval's own reason"
else
  echo "FAIL broken registry: rc=$rc — expected exit 2 naming the seeded throw"; echo "$out" | tail -6; fail=1
fi
if grep -q '^warning:' <<<"$out" ; then
  echo "FAIL broken registry: nix's progress warning leaked into the reason"; echo "$out" | tail -4; fail=1
else
  echo "ok   the reason carries no warning noise"
fi
cp "$tmp/nix-files.bak" "$tmp/wt/lib/nix-files.nix"

[ "$fail" = 0 ] && echo "modules-dead:test: all cases pass"
exit "$fail"
