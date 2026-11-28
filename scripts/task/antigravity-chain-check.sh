#!/usr/bin/env bash
# checks:antigravity:chain — roles.home may not import the antigravity-cli leaf.
#
# Why (2026-11-28): `modules/user/ai/antigravity-cli.nix` says being imported
# is the enable decision of the `hmAiFeatures` leaf list. roles.home's `ai`
# feature nevertheless imported the same module directly, while every desktop
# chain already reached it through `minimal → user.ai`. The module system
# deduped the double import, so the feature-line was dead weight; worse, a host
# could not subtract the leaf through `hmAiFeatures` because the feature map
# re-imported it. The leaf owns the import; the role feature carries only what
# the leaf list does not own.
#
# Exit 0 = no shadowing import, 1 = roles.home re-imports the leaf,
# 2 = the leaf owner itself is missing and the gate cannot prove the invariant.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
role="$root/modules/roles/home.nix"
leaf="$root/modules/user/ai/default.nix"

if ! grep -qF 'antigravity-cli = [self.modules."user.ai.antigravity-cli"];' "$leaf"; then
  echo "antigravity-chain: cannot tell — user.ai no longer owns the antigravity-cli leaf" >&2
  exit 2
fi

hits=$(grep -nF 'self.modules."user.ai.antigravity-cli"' "$role" 2>/dev/null || true)
if [ -n "$hits" ]; then
  echo "$hits" | while IFS= read -r line; do
    echo "DEAD HM IMPORT: $line" >&2
  done
  echo "antigravity-chain: roles.home shadows the hmAiFeatures leaf; remove the feature-map import" >&2
  exit 1
fi

echo "antigravity-chain: clean — user.ai owns the antigravity-cli leaf; roles.home carries no shadow"
exit 0
