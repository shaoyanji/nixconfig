#!/usr/bin/env bash
# checks:dms:chain — dwl fork hosts subtract the dms shell chain.
#
# Why (2026-11-28): fern and scratch run profiles.dwl-desktop, but their
# inventory feature lists still carried `dms`; modules/global/dms.nix then
# supplied a greeter the hosts had to disable. The HM side independently
# evaluated the niri/DMS input modules because fleet.dankShell defaulted true.
# Controlled dirty-tree byte-proofs left fern and scratch toplevel drvs
# byte-identical after subtracting both halves, so the imports and disables
# were dead eval weight. A desktop fork subtracts the chain; it does not
# disable options on imports it still carries.
#
# Exit 0 = both dwl forks subtract the feature and HM inputs cleanly,
# 1 = a dead import or option-level disable returned, 2 = the host shape moved
# and the gate cannot prove the invariant.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export DMS_CHAIN_ROOT="$root"

python3 <<'PYEOF'
import os
import re
import sys
from pathlib import Path

root = Path(os.environ["DMS_CHAIN_ROOT"])
inv_path = root / "flake/host-inventory.nix"
inv = inv_path.read_text()

hosts = {
    "fern": root / "hosts/fern/configuration.nix",
    "scratch": root / "hosts/scratch/configuration.nix",
}

shape_errors = []
problems = []

for host, path in hosts.items():
    block_match = re.search(rf"(?ms)^    {host} = \{{.*?^    \}};", inv)
    if block_match is None:
        shape_errors.append(f"{host}: missing from flake/host-inventory.nix")
        continue
    block = block_match.group(0)
    features = re.search(r"(?m)^\s*features\s*=\s*\[(?P<features>[^\]]*)\];", block)
    if features is None:
        shape_errors.append(f"{host}: inventory block has no features list")
        continue
    if '"dms"' in features.group("features"):
        problems.append(f"DEAD CHAIN IMPORT: flake/host-inventory.nix: {host} still carries the dms feature while dwl owns the session")

    cfg = path.read_text()
    direct_enable = "profiles.dwlDesktop.enable = true;" in cfg
    block_enable = re.search(r"(?ms)^\s*profiles\.dwlDesktop\s*=\s*\{.*?^\s*enable\s*=\s*true\s*;", cfg) is not None
    if not (direct_enable or block_enable):
        shape_errors.append(f"{host}: no longer enables profiles.dwlDesktop")
        continue
    if "fleet.dankShell.enable = false;" not in cfg:
        problems.append(f"DEAD HM IMPORT: hosts/{host}/configuration.nix: fleet.dankShell.enable is not false, so the niri/DMS HM inputs evaluate on the dwl fork")

    for lineno, line in enumerate(cfg.splitlines(), 1):
        if re.match(r"^\s*programs\.niri\.enable\s*=", line):
            problems.append(f"DEAD CHAIN DISABLE: hosts/{host}/configuration.nix:{lineno}: {line.strip()}")
        if re.match(r"^\s*programs\.dms-greeter\.enable\s*=", line):
            problems.append(f"DEAD CHAIN DISABLE: hosts/{host}/configuration.nix:{lineno}: {line.strip()}")

if shape_errors:
    for error in shape_errors:
        print(f"dms-chain: cannot tell — {error}", file=sys.stderr)
    sys.exit(2)

if problems:
    for problem in problems:
        print(problem, file=sys.stderr)
    print("dms-chain: dwl forks subtract dms and fleet.dankShell; they do not disable dead imports", file=sys.stderr)
    sys.exit(1)

print("dms-chain: clean — fern and scratch subtract the dms feature and the HM shell inputs")
sys.exit(0)
PYEOF
