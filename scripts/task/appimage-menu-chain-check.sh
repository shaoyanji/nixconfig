#!/usr/bin/env bash
# checks:appimage-menu:chain — the AppImage menu has exactly one owner: the
# dwl system profile. A Home Manager copy on scratch installed the byte-identical
# store path a second time, so the HM wrapper was dead eval weight.
#
# Why (2026-11-28): scratch enables profiles.dwl-desktop, whose
# environment.systemPackages already carries scripts.appimage-menu. The retired
# user.desktop.appimage-menu module imported the same script into home.packages;
# evaluation proved both names resolved to the same /nix/store path. If the menu
# moves, this gate's ownership shape must move with it rather than recreating a
# second HM chain.
#
# Exit 0 = one owner; 1 = the dead HM copy or wrapper returned; 2 = the system
# ownership shape moved and this gate can no longer judge.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export APPIMAGE_MENU_CHAIN_ROOT="$root"

python3 <<'PYEOF'
import os
import re
import sys
from pathlib import Path

root = Path(os.environ["APPIMAGE_MENU_CHAIN_ROOT"])
scratch_path = root / "hosts/scratch/configuration.nix"
dwl_path = root / "modules/profiles/dwl-desktop.nix"
wrapper_path = root / "modules/user/desktop/appimage-menu.nix"
for path in (scratch_path, dwl_path):
    if not path.exists():
        print(f"appimage-menu-chain: cannot tell — {path.relative_to(root)} is missing", file=sys.stderr)
        sys.exit(2)

scratch = scratch_path.read_text()
dwl = dwl_path.read_text()

if 'self.modules."scripts.appimage-menu"' not in dwl or re.search(r'(?m)^\s+appimageMenu\s*$', dwl) is None:
    print("appimage-menu-chain: cannot tell — profiles.dwl-desktop no longer owns scripts.appimage-menu", file=sys.stderr)
    sys.exit(2)

failures = []
if wrapper_path.exists():
    failures.append("modules/user/desktop/appimage-menu.nix returned after the byte-identical HM copy was retired")
if 'user.desktop.appimage-menu' in scratch:
    failures.append("hosts/scratch/configuration.nix re-imports user.desktop.appimage-menu even though profiles.dwl-desktop owns the same store path")
if 'fleet.hmUserModules' not in scratch:
    failures.append("hosts/scratch/configuration.nix no longer exposes the custom HM fork this invariant audits")

if failures:
    for failure in failures:
        print(f"DEAD HM IMPORT: {failure}", file=sys.stderr)
    sys.exit(1)

print("appimage-menu-chain: clean — the dwl system profile is the only appimage-menu owner")
PYEOF
