#!/usr/bin/env bash
# checks:shell:chain — user.base owns the shell HM leaf.
#
# Why (2026-11-28): `user.base`'s leaf list already imports the shell module,
# while the desktop role feature map, the container floor and the noDE
# missing-field fallback imported the same module a second time. The module
# system deduped that double import, so the chain entries were dead weight;
# worse, a host could not subtract the shell
# leaf through `hmBaseFeatures` because the outer chains re-imported it. The
# leaf owns the import; outer chains compose roles and leaves, not the same
# leaf again.
#
# Exit 0 = no shadowing import, 1 = an outer chain re-imports the leaf,
# 2 = the leaf owner itself is missing and the gate cannot prove the invariant.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export SHELL_CHAIN_ROOT="$root"

python3 <<'PYEOF'
import os
import re
import sys
from pathlib import Path

root = Path(os.environ["SHELL_CHAIN_ROOT"])
base_path = root / "modules/user/base.nix"
role_path = root / "modules/roles/home.nix"
inv_path = root / "flake/host-inventory.nix"
user_path = root / "modules/global/user.nix"
node_path = root / "modules/global/noDE.nix"

base = base_path.read_text()
role = role_path.read_text()
inv = inv_path.read_text()
user = user_path.read_text()
node = node_path.read_text()

if 'shell = [self.modules."shell"];' not in base:
    print("shell-chain: cannot tell — user.base no longer owns the shell leaf", file=sys.stderr)
    sys.exit(2)

problems = []

for lineno, line in enumerate(role.splitlines(), 1):
    if 'self.modules."shell"' in line:
        problems.append(f"modules/roles/home.nix:{lineno}: {line.strip()}")


def list_body(text, name):
    match = re.search(rf"(?ms)^\s*{re.escape(name)}\s*=\s*\[(.*?)\];", text)
    if match is None:
        return None, None
    return match.group(1), text[: match.start()].count("\n") + 1


container, container_lineno = list_body(inv, "hmContainerFloor")
suite, suite_lineno = list_body(user, "hmDesktopSuite")
fallback_match = re.search(r'hostField "hmModules" \[([^]]+)\]', node)
if container is None or suite is None or fallback_match is None:
    print("shell-chain: cannot tell — hmContainerFloor, hmDesktopSuite or the noDE fallback is missing", file=sys.stderr)
    sys.exit(2)
if '"shell"' in container:
    problems.append(f"flake/host-inventory.nix:{container_lineno}: hmContainerFloor names the shell leaf behind user.base")
if '"shell"' in suite:
    problems.append(f"modules/global/user.nix:{suite_lineno}: hmDesktopSuite names the shell leaf behind user.base")
if '"roles.minimal"' in fallback_match.group(1) and '"shell"' in fallback_match.group(1):
    fallback_lineno = node[: fallback_match.start()].count("\n") + 1
    problems.append(f"modules/global/noDE.nix:{fallback_lineno}: noDE fallback names the shell leaf behind roles.minimal")

if problems:
    for problem in problems:
        print(f"DEAD HM IMPORT: {problem}", file=sys.stderr)
    print("shell-chain: user.base owns the shell leaf; remove the shadowing outer-chain import", file=sys.stderr)
    sys.exit(1)

print("shell-chain: clean — user.base owns the shell leaf; outer chains carry no shadow")
sys.exit(0)
PYEOF
