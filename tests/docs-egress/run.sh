#!/usr/bin/env bash
# Regression fixture for `task checks:docs:egress`.
#
# The real failure: the docs that state the fetch broker's ports and lane hosts
# had drifted from the modules twice, and `checks:egress:route` could not see it
# because it reads config against config. Every case seeds a copy of the four
# sources and the two pages, then moves one side.
#
# Cases: the live tree exits 0; frieren's proxy port moved exits 1 naming both
# numbers; the page's lane port moved exits 1; delphi's `local` lane repointed at
# lumi exits 1 naming both hosts; the proxy module dropping `ConnectPort 443`
# exits 1; a tree with no page and a tree with no broker module each exit 2.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/egress-docs-check.sh"

[ -f "$gate" ] || {
  echo "fixture: no gate at $gate" >&2
  exit 2
}

fail=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

seed() {
  mkdir -p "$1/docs" "$1/hosts/delphi" "$1/hosts/frieren" "$1/modules/services"
  cp "$repo/docs/frieren-access.md" "$repo/docs/delphi-runtime.md" "$1/docs/"
  cp "$repo/hosts/delphi/configuration.nix" "$1/hosts/delphi/"
  cp "$repo/hosts/frieren/configuration.nix" "$1/hosts/frieren/"
  cp "$repo/modules/services/fetch-broker.nix" "$repo/modules/services/tailnet-forward-proxy.nix" "$1/modules/services/"
}

report() {
  echo "FAIL $1"
  printf '%s\n' "$2" | tail -6
  fail=1
}

# Case 1 — the live tree.
out="$(bash "$gate" "$repo" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   live tree accepted, exit 0"
else
  report "live tree: rc=$rc — expected exit 0" "$out"
fi

# Case 2 — frieren moved its lane port under the page.
seed "$tmp/laneport"
sed -i '/^  services\.tailnetForwardProxy = {/,/^  };/ s/port = 8471;/port = 8473;/' "$tmp/laneport/hosts/frieren/configuration.nix"
if ! sed -n '/^  services\.tailnetForwardProxy = {/,/^  };/p' "$tmp/laneport/hosts/frieren/configuration.nix" | grep -q 'port = 8473;'; then
  echo "fixture: the moved lane port was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/laneport" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'lane-port.*:8471.*:8473'; then
  echo "ok   a moved lane port refused, both numbers named, exit 1"
else
  report "lane port: rc=$rc — expected exit 1 naming 8471 and 8473" "$out"
fi

# Case 3 — the page's own number moved.
seed "$tmp/pageport"
sed -i 's/| Fetch lane proxy (`local` egress) | 8471 |/| Fetch lane proxy (`local` egress) | 8472 |/' "$tmp/pageport/docs/frieren-access.md"
if ! grep -q '(`local` egress) | 8472 |' "$tmp/pageport/docs/frieren-access.md"; then
  echo "fixture: the page port was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/pageport" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'lane-port.*:8472.*:8471'; then
  echo "ok   a page that names the old port refused, exit 1"
else
  report "page port: rc=$rc — expected exit 1 naming 8472 and 8471" "$out"
fi

# Case 4 — delphi repointed its `local` lane at lumi.
seed "$tmp/lanehost"
sed -i 's|localProxy = "http://${config.fleet.inventory.hosts.frieren.network.tailscale_ip}:8471";|localProxy = "http://${config.fleet.inventory.hosts.lumi.network.tailscale_ip}:8471";|' \
  "$tmp/lanehost/hosts/delphi/configuration.nix"
if ! grep -q 'localProxy = "http://${config.fleet.inventory.hosts.lumi' "$tmp/lanehost/hosts/delphi/configuration.nix"; then
  echo "fixture: the repointed lane was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/lanehost" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'lane-host.*frieren.*lumi'; then
  echo "ok   a lane that moved host refused, both hosts named, exit 1"
else
  report "lane host: rc=$rc — expected exit 1 naming frieren and lumi" "$out"
fi

# Case 5 — the proxy stopped holding CONNECT to 443.
seed "$tmp/connect"
sed -i "/printf 'ConnectPort 443/d" "$tmp/connect/modules/services/tailnet-forward-proxy.nix"
if grep -q 'ConnectPort 443' "$tmp/connect/modules/services/tailnet-forward-proxy.nix"; then
  echo "fixture: the CONNECT line was not dropped" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/connect" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'lane-allow.*CONNECT'; then
  echo "ok   a page claiming a CONNECT rule the module lost refused, exit 1"
else
  report "connect rule: rc=$rc — expected exit 1 naming the CONNECT claim" "$out"
fi

# Case 6 — nothing to read is not a pass.
seed "$tmp/nodoc"
rm "$tmp/nodoc/docs/frieren-access.md"
out="$(bash "$gate" "$tmp/nodoc" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'no such file'; then
  echo "ok   a tree with no page cannot tell, exit 2"
else
  report "no page: rc=$rc — expected exit 2" "$out"
fi

seed "$tmp/nobroker"
rm "$tmp/nobroker/modules/services/fetch-broker.nix"
out="$(bash "$gate" "$tmp/nobroker" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'no such file'; then
  echo "ok   a tree with no broker module cannot tell, exit 2"
else
  report "no broker: rc=$rc — expected exit 2" "$out"
fi

exit "$fail"
