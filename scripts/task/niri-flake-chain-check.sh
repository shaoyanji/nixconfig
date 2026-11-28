#!/usr/bin/env bash
# checks:niri-flake:chain — embedded HM imports niri's config module, not its enable wrapper.
#
# Why (2026-11-28): `inputs.niri.homeModules.niri` is a wrapper around
# `homeModules.config` whose package/keyring/portal half is gated by the HM
# option `programs.niri.enable`. Embedded fleet hosts enable niri in NixOS
# (`profiles.base-desktop-environment` or a host-owned compositor), never in
# HM, so that half was dead option surface on every desktop chain. The live
# half is the settings renderer in `homeModules.config` — the module that
# turns `programs.niri.settings` into niri/config.kdl and provides
# `config.lib.niri.actions`. Controlled dirty-tree byte-proof on poseidon left
# the toplevel drv unchanged when the wrapper was replaced by that config
# module, so the wrapper was eval weight only.
#
# Exit 0 = the chain imports the config module and no HM module enables the
# wrapper, 1 = the dead wrapper returned or the live renderer is missing,
# 2 = an HM enable exists and the gate can no longer prove the invariant.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export NIRI_CHAIN_ROOT="$root"

python3 <<'PYEOF'
import os
import re
import sys
from pathlib import Path

root = Path(os.environ["NIRI_CHAIN_ROOT"])
shared_path = root / "lib/hm-shared.nix"
if not shared_path.exists():
    print("niri-flake-chain: cannot tell — lib/hm-shared.nix is missing", file=sys.stderr)
    sys.exit(2)

shared = shared_path.read_text()
shape_errors = []
problems = []

if "inputs.niri.homeModules.niri" in shared:
    problems.append("DEAD HM IMPORT: lib/hm-shared.nix: inputs.niri.homeModules.niri is the enable wrapper; embedded HM only needs homeModules.config")
if "inputs.niri.homeModules.config" not in shared:
    problems.append("MISSING HM RENDERER: lib/hm-shared.nix: inputs.niri.homeModules.config no longer carries programs.niri.settings into niri/config.kdl")

enable_re = re.compile(r"(?m)^\s*programs\.niri\.enable\s*=")
for subtree in ("modules/user", "modules/roles"):
    base = root / subtree
    if not base.exists():
        shape_errors.append(f"{subtree}: missing")
        continue
    for path in sorted(base.rglob("*.nix")):
        for lineno, line in enumerate(path.read_text().splitlines(), 1):
            if enable_re.match(line):
                shape_errors.append(f"{path.relative_to(root)}:{lineno}: HM programs.niri.enable exists, so the wrapper may be live")

if shape_errors:
    for error in shape_errors:
        print(f"niri-flake-chain: cannot tell — {error}", file=sys.stderr)
    sys.exit(2)

if problems:
    for problem in problems:
        print(problem, file=sys.stderr)
    print("niri-flake-chain: embedded HM uses niri-flake for settings rendering; the NixOS compositor owns enable/package/portal", file=sys.stderr)
    sys.exit(1)

print("niri-flake-chain: clean — embedded HM imports niri-flake's config renderer, not its dead enable wrapper")
sys.exit(0)
PYEOF
