#!/usr/bin/env bash
# checks:nushell:abi — nushell and its plugins must share one version.
#
# Why (2026-11-28): the nushell-plugins-compat overlay in modules/global/
# nixos.nix was proven a byte-exact no-op — stock and overlaid plugins are the
# same store path because nothing overrides nushell — and the module
# collapsed into the shared baseline. The drift that would make compat
# handling real again is exactly one: an override pulls nushell ahead of the
# plugins (or a pin lands them apart), and every plugin then fails to load at
# runtime with an ABI error. Versions are the cheap proxy for that break, and
# this gate reads them from the pinned nixpkgs without building anything.
#
# Exit 0 = all one version, 1 = drift, 2 = cannot evaluate.
set -uo pipefail

plugins="query gstat formats polars"

nu=$(nix eval --raw nixpkgs#nushell.version 2>/dev/null) ||
  { echo "nushell-abi: cannot evaluate nixpkgs#nushell.version" >&2; exit 2; }

fail=0
for plugin in $plugins; do
  pv=$(nix eval --raw "nixpkgs#nushellPlugins.$plugin.version" 2>/dev/null) ||
    { echo "nushell-abi: cannot evaluate nushellPlugins.$plugin" >&2; exit 2; }
  if [ "$pv" = "$nu" ]; then
    echo "ok   nushellPlugins.$plugin $pv == nushell $nu"
  else
    echo "FAIL nushellPlugins.$plugin $pv != nushell $nu — plugins break at runtime; an override needs compat handling, not this pin" >&2
    fail=1
  fi
done

exit "$fail"
