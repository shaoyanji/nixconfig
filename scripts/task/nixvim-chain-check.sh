#!/usr/bin/env bash
# checks:nixvim:chain — no embedded chain may import the nixvim input module.
#
# Why (2026-11-28): hmShared.nixvim rode every embedded HM chain — the nixos
# desktop baseline, noDE's containers, demo — so every host in the fleet
# evaluated the nixvim module tree, yet `programs.nixvim` was configured in
# exactly one place fleet-wide: hosts/penguin.nix, a standalone home-manager
# host that imports the input directly and never touches the chains. An
# import with no consumer is dead eval weight on every host; if a host ever
# wants nixvim in an embedded chain again, the import belongs on that host,
# the way penguin carries it.
#
# Exit 0 = no chain carries it, 1 = a chain import without consumers.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

hits=$(grep -rn 'hmShared\.nixvim' "$root/modules/global/" 2>/dev/null || true)
if [ -z "$hits" ]; then
  echo "nixvim-chain: clean — no embedded chain imports the nixvim input (penguin carries its own)"
  exit 0
fi

echo "$hits" | while IFS= read -r line; do
  echo "DEAD IMPORT: $line" >&2
done
consumers=$(grep -rln 'programs\.nixvim' "$root/modules" "$root/hosts" 2>/dev/null | grep -v 'hosts/penguin.nix' || true)
if [ -z "$consumers" ]; then
  echo "nixvim-chain: chain import has zero embedded consumers — the import belongs on the host that wants it" >&2
  exit 1
fi
echo "nixvim-chain: clean — consumers exist: $consumers"
exit 0
