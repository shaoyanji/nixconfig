#!/usr/bin/env bash
# checks:antigravity:chain — the antigravity-cli HM leaf has one owner.
#
# Why (2026-11-28): `modules/user/ai/antigravity-cli.nix` says being imported
# is the enable decision of the `hmAiFeatures` leaf list. roles.home's `ai`
# feature once imported the same module directly, making subtraction through
# `hmAiFeatures` impossible. Fern then showed the opposite half of the same
# invariant: it disabled the option while still importing the leaf, paying for
# option surface that could never activate. The leaf list owns both directions:
# outer chains do not shadow it, and a host that cannot run it subtracts it.
#
# Exit 0 = the leaf owner and fern's subtraction are clean, 1 = a shadowing
# import or option-level disable returned, 2 = the owner or host shape moved
# and the gate cannot prove the invariant.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export ANTIGRAVITY_CHAIN_ROOT="$root"

python3 <<'PYEOF'
import os
import re
import sys
from pathlib import Path

root = Path(os.environ["ANTIGRAVITY_CHAIN_ROOT"])
leaf_path = root / "modules/user/ai/default.nix"
role_path = root / "modules/roles/home.nix"
inv_path = root / "flake/host-inventory.nix"
fern_path = root / "hosts/fern/configuration.nix"

leaf = leaf_path.read_text()
role = role_path.read_text()
inv = inv_path.read_text()
fern = fern_path.read_text()

if 'antigravity-cli = [self.modules."user.ai.antigravity-cli"];' not in leaf:
    print("antigravity-chain: cannot tell — user.ai no longer owns the antigravity-cli leaf", file=sys.stderr)
    sys.exit(2)
if "fern = {" not in inv:
    print("antigravity-chain: cannot tell — fern is missing from flake/host-inventory.nix", file=sys.stderr)
    sys.exit(2)

problems = []

for lineno, line in enumerate(role.splitlines(), 1):
    if 'self.modules."user.ai.antigravity-cli"' in line:
        problems.append(f"DEAD HM IMPORT: modules/roles/home.nix:{lineno}: {line.strip()}")

fern_inv = re.search(r"(?ms)^    fern = \{.*?^    \};", inv)
if fern_inv is None:
    print("antigravity-chain: cannot tell — fern's inventory block shape moved", file=sys.stderr)
    sys.exit(2)
subtraction = 'hmAi = lib.remove "antigravity-cli" user.hmAiFeatures;'
if subtraction not in fern_inv.group(0):
    problems.append("DEAD HM CHAIN: flake/host-inventory.nix: fern does not subtract the antigravity-cli leaf through hmAi")

for lineno, line in enumerate(fern.splitlines(), 1):
    if "programs.antigravity-cli.enable" in line:
        problems.append(f"DEAD HM DISABLE: hosts/fern/configuration.nix:{lineno}: {line.strip()}")

if problems:
    for problem in problems:
        print(problem, file=sys.stderr)
    print("antigravity-chain: user.ai owns the leaf; fern subtracts it instead of disabling a dead import", file=sys.stderr)
    sys.exit(1)

print("antigravity-chain: clean — user.ai owns the leaf, roles.home carries no shadow, fern subtracts it")
sys.exit(0)
PYEOF
