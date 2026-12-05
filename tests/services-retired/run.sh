#!/usr/bin/env bash
# Fixture for checks:services:retired — seed a service nothing enables in a
# scratch clone; the gate must name it and exit 1, not 2. HEAD must pass.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
. "$repo/tests/lib/fixture-tree.sh"
command -v git >/dev/null || { echo "fixture: need git" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fixture_tree "$tmp/wt" HEAD ||
  { echo "fixture: cannot materialise the tree" >&2; exit 2; }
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
if [ $rc -eq 1 ] && grep -q 'dead-retired-fixture' <<<"$out" ; then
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

# A hyphenated attribute is quoted in Nix. `services."quoted-fixture"` enabled
# on a host is wiring; the literal dotted grep missed it and called a live
# service dead (measured 2026-12-05 on services."immich-amazon-import").
cat > "$tmp/wt/modules/services/quoted-fixture.nix" <<'SEED'
{config, lib, ...}: let
  cfg = config.services."quoted-fixture";
in {
  options.services."quoted-fixture".enable = lib.mkEnableOption "quoted";
  config = lib.mkIf cfg.enable {};
}
SEED
mkdir -p "$tmp/wt/hosts/frieren"
cat > "$tmp/wt/hosts/frieren/quoted-fixture.nix" <<'SEED'
_: {
  services."quoted-fixture" = {
    enable = true;
  };
}
SEED

out=$(cd "$tmp/wt" && bash scripts/task/retired-import-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && ! grep -q 'quoted-fixture' <<<"$out" && grep -q 'dead-retired-fixture' <<<"$out"; then
  echo "ok   a quoted hyphenated enable counts as wiring"
else
  echo "FAIL quoted enable: rc=$rc — an enabled services.\"quoted-fixture\" was not seen" >&2
  echo "$out" | tail -4; fail=1
fi

# The same block commented out is a shadow, not wiring (dsh-web lives this way
# in hosts/delphi/dsh-web.shadow.nix); it must stay a retirement candidate.
cat > "$tmp/wt/modules/services/commented-fixture.nix" <<'SEED'
{config, lib, ...}: let
  cfg = config.services.commentedFixture;
in {
  options.services.commentedFixture.enable = lib.mkEnableOption "commented";
  config = lib.mkIf cfg.enable {};
}
SEED
cat > "$tmp/wt/hosts/frieren/commented-fixture.nix" <<'SEED'
_: {
  # services.commentedFixture = {
  #   enable = true;
  # };
}
SEED

out=$(cd "$tmp/wt" && bash scripts/task/retired-import-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'commented-fixture' <<<"$out" && ! grep -q 'quoted-fixture' <<<"$out"; then
  echo "ok   a commented-out enable stays a retirement candidate"
else
  echo "FAIL commented enable: rc=$rc — commented wiring counted as live" >&2
  echo "$out" | tail -4; fail=1
fi

[ "$fail" = 0 ] && echo "services-retired:test: all cases pass"
exit "$fail"
