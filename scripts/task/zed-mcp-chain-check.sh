#!/usr/bin/env bash
# checks:zed-mcp:chain — user.ai may not import the zed-mcp pilot while its
# fragment has no consumer.
#
# Why (2026-11-28): modules/user/ai/zed-mcp.nix rendered
# ~/.config/zed/mcp-servers-nix.json and installed zed-mcp-merge, but Zed reads
# context_servers from settings.json only after that merge runs. No activation,
# service, keybinding, script or other module invoked zed-mcp-merge or read the
# fragment, so the canonical hmAiFeatures import installed dead HM output on
# every AI chain. If the pilot is revived, the merge consumer lands with the
# import; an import alone is still dead.
#
# Exit 0 = the leaf is absent, or an import has a real merge consumer;
# 1 = the leaf is imported with no consumer; 2 = the owner shape moved.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export ZED_MCP_CHAIN_ROOT="$root"

python3 <<'PYEOF'
import os
import re
import sys
from pathlib import Path

root = Path(os.environ["ZED_MCP_CHAIN_ROOT"])
user_path = root / "modules/global/user.nix"
ai_path = root / "modules/user/ai/default.nix"
for path in (user_path, ai_path):
    if not path.exists():
        print(f"zed-mcp-chain: cannot tell — {path.relative_to(root)} is missing", file=sys.stderr)
        sys.exit(2)

user = user_path.read_text()
ai = ai_path.read_text()

list_match = re.search(r"(?ms)^\s*hmAiFeatures\s*=\s*\[(.*?)^\s*\];", user)
if list_match is None:
    print("zed-mcp-chain: cannot tell — modules/global/user.nix no longer exposes the hmAiFeatures list", file=sys.stderr)
    sys.exit(2)

canonical_import = '"zed-mcp"' in list_match.group(1)
leafmap_import = 'self.modules."user.ai.zed-mcp"' in ai

scan_roots = ("flake", "hosts", "lib", "modules", "scripts")
excluded = {
    Path("modules/user/ai/zed-mcp.nix"),
    Path("scripts/task/zed-mcp-chain-check.sh"),
}
consumer_needles = ("zed-mcp-merge", "zed/mcp-servers-nix.json")
consumers = []
references = []

for base_name in scan_roots:
    base = root / base_name
    if not base.exists():
        continue
    for path in sorted(base.rglob("*")):
        if not path.is_file() or path.suffix in {".png", ".jpg", ".jpeg", ".webp", ".pdf", ".lock"}:
            continue
        rel = path.relative_to(root)
        if rel in excluded or ".shadow." in path.name:
            continue
        try:
            text = path.read_text(errors="replace")
        except OSError:
            continue
        for lineno, line in enumerate(text.splitlines(), 1):
            code = line.split("#", 1)[0]
            if path.suffix == ".nix" and ('self.modules."user.ai.zed-mcp"' in code or '"zed-mcp"' in code):
                references.append(f"{rel}:{lineno}: {line.strip()}")
            if any(needle in line for needle in consumer_needles):
                consumers.append(f"{rel}:{lineno}: {line.strip()}")

imported = canonical_import or leafmap_import or bool(references)

if imported and not consumers:
    if canonical_import:
        print("DEAD HM IMPORT: modules/global/user.nix: hmAiFeatures carries zed-mcp", file=sys.stderr)
    if leafmap_import:
        print("DEAD HM IMPORT: modules/user/ai/default.nix: aiFeatures exposes user.ai.zed-mcp", file=sys.stderr)
    for reference in references:
        print(f"DEAD HM IMPORT: {reference}", file=sys.stderr)
    print("zed-mcp-chain: the fragment is inert until zed-mcp-merge writes Zed settings.json; no live consumer does that", file=sys.stderr)
    sys.exit(1)

if imported:
    print("zed-mcp-chain: clean — zed-mcp is imported and its merge consumer exists:")
    for consumer in consumers[:5]:
        print(f"  consumer {consumer}")
else:
    print("zed-mcp-chain: clean — user.ai does not import the retired zed-mcp pilot")
sys.exit(0)
PYEOF
