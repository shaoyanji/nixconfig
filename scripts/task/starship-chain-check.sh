#!/usr/bin/env bash
# checks:starship:chain — shell owns the starship HM leaf.
#
# Why (2026-11-28): kali's standalone-HM module list named both
# `shell.starship` and `roles.minimal`. The role already reaches starship
# through roles.minimal → user.base → shell → shell.starship, so the direct
# entry was dead weight and made the leaf impossible to subtract through the
# leaf list. The owner chain, not the outer inventory list, carries the leaf.
#
# Exit 0 = no shadowing import, 1 = a standalone-HM list names the leaf beside
# roles.minimal, 2 = the owner chain itself is missing and the gate cannot
# prove the invariant.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export STARSHIP_CHAIN_ROOT="$root"

python3 <<'PYEOF'
import os
import re
import sys
from pathlib import Path

root = Path(os.environ["STARSHIP_CHAIN_ROOT"])
shell_path = root / "modules/shell/default.nix"
base_path = root / "modules/user/base.nix"
minimal_path = root / "modules/roles/minimal.nix"
inv_path = root / "flake/host-inventory.nix"

shell = shell_path.read_text()
base = base_path.read_text()
minimal = minimal_path.read_text()
inv = inv_path.read_text()

missing = []
if 'self.modules."shell.starship"' not in shell:
    missing.append("modules/shell/default.nix no longer imports shell.starship")
if 'shell = [self.modules."shell"];' not in base:
    missing.append("modules/user/base.nix no longer owns the shell leaf")
if 'self.modules."user.base"' not in minimal:
    missing.append("modules/roles/minimal.nix no longer imports user.base")
if missing:
    for item in missing:
        print(f"starship-chain: cannot tell — {item}", file=sys.stderr)
    sys.exit(2)

# Strip comments without dropping newlines, so the report keeps the source line.
code = "\n".join(line.split("#")[0] for line in inv.splitlines())
problems = []
for match in re.finditer(r"hmModules\s*=\s*\[([^\]]*)\]", code):
    body = match.group(1)
    entries = re.findall(r'"([A-Za-z0-9_.-]+)"', body)
    if "roles.minimal" in entries and "shell.starship" in entries:
        lineno = code[: match.start()].count("\n") + 1
        problems.append(
            f"flake/host-inventory.nix:{lineno}: hmModules names shell.starship beside roles.minimal"
        )

if problems:
    for problem in problems:
        print(f"DEAD HM IMPORT: {problem}", file=sys.stderr)
    print(
        "starship-chain: roles.minimal already reaches shell.starship through user.base → shell; remove the direct entry",
        file=sys.stderr,
    )
    sys.exit(1)

print("starship-chain: clean — shell owns starship; no standalone-HM list shadows it beside roles.minimal")
sys.exit(0)
PYEOF
