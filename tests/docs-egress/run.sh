#!/usr/bin/env bash
# Regression fixture for `task checks:docs:egress`.
#
# The real failure: the docs that state the fetch broker's ports and lane hosts
# had drifted from the modules twice, and `checks:egress:route` could not see it
# because it reads config against config. Every case seeds a copy of the sources
# and the three pages, then moves one side.
#
# Cases: the live tree exits 0; frieren's proxy port moved exits 1 naming both
# numbers; the page's lane port moved exits 1; delphi's `local` lane repointed at
# lumi exits 1 naming both hosts; the proxy module dropping `ConnectPort 443`
# exits 1; a tree with no page and a tree with no broker module each exit 2.
# Then the egress page's own copies: the broker mount moved, a service mount
# moved, lumi moved its `us` port, the page's client count changed, lumi dropped
# its allow line, and a tree with no egress page — each drifting the page.
# The last six are the past mistake this gate is for: a page restating a port
# the modules moved.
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
  mkdir -p "$1/docs/agent-context" "$1/hosts/delphi" "$1/hosts/frieren" "$1/modules/services"
  cp "$repo/docs/frieren-access.md" "$repo/docs/delphi-runtime.md" "$1/docs/"
  cp "$repo/docs/agent-context/egress-architecture.md" "$1/docs/agent-context/"
  cp "$repo/hosts/delphi/configuration.nix" "$1/hosts/delphi/"
  cp "$repo/hosts/frieren/configuration.nix" "$1/hosts/frieren/"
  cp "$repo/hosts/lumi.nix" "$1/hosts/"
  cp "$repo/modules/services/fetch-broker.nix" "$repo/modules/services/tailnet-forward-proxy.nix" \
    "$repo/modules/services/job-db-scraper.nix" "$repo/modules/services/private-deals.nix" \
    "$repo/modules/services/link-vault.nix" "$1/modules/services/"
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
if [ "$rc" -eq 1 ] && grep -q 'lane-port.*:8471.*:8473' <<<"$out" ; then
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
if [ "$rc" -eq 1 ] && grep -q 'lane-port.*:8472.*:8471' <<<"$out" ; then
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
if [ "$rc" -eq 1 ] && grep -q 'lane-host.*frieren.*lumi' <<<"$out" ; then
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
if [ "$rc" -eq 1 ] && grep -q 'lane-allow.*CONNECT' <<<"$out" ; then
  echo "ok   a page claiming a CONNECT rule the module lost refused, exit 1"
else
  report "connect rule: rc=$rc — expected exit 1 naming the CONNECT claim" "$out"
fi

# Case 6 — nothing to read is not a pass.
seed "$tmp/nodoc"
rm "$tmp/nodoc/docs/frieren-access.md"
out="$(bash "$gate" "$tmp/nodoc" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && grep -q 'no such file' <<<"$out" ; then
  echo "ok   a tree with no page cannot tell, exit 2"
else
  report "no page: rc=$rc — expected exit 2" "$out"
fi

seed "$tmp/nobroker"
rm "$tmp/nobroker/modules/services/fetch-broker.nix"
out="$(bash "$gate" "$tmp/nobroker" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && grep -q 'no such file' <<<"$out" ; then
  echo "ok   a tree with no broker module cannot tell, exit 2"
else
  report "no broker: rc=$rc — expected exit 2" "$out"
fi

# Case 7 — the broker's mount moved under the egress page.
seed "$tmp/pagemount"
sed -i 's/default = 8469;/default = 8479;/' "$tmp/pagemount/modules/services/fetch-broker.nix"
if ! grep -q 'default = 8479;' "$tmp/pagemount/modules/services/fetch-broker.nix"; then
  echo "fixture: the moved broker mount was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/pagemount" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'page-mount.*:8469.*:8479' <<<"$out" ; then
  echo "ok   a page naming the old mount refused, both numbers named, exit 1"
else
  report "page mount: rc=$rc — expected exit 1 naming 8469 and 8479" "$out"
fi

# Case 8 — a service behind the page moved its tailnet mount.
seed "$tmp/servicemount"
sed -i 's/default = 8464;/default = 8466;/' "$tmp/servicemount/modules/services/job-db-scraper.nix"
if ! grep -q 'default = 8466;' "$tmp/servicemount/modules/services/job-db-scraper.nix"; then
  echo "fixture: the moved service mount was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/servicemount" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'page-service.*job-db-scraper.*:8464.*:8466' <<<"$out" ; then
  echo "ok   a page naming a service's old mount refused, exit 1"
else
  report "service mount: rc=$rc — expected exit 1 naming 8464 and 8466" "$out"
fi

# Case 9 — lumi moved its `us` lane port under the page.
seed "$tmp/usport"
sed -i "s/printf 'Port 8470/printf 'Port 8472/" "$tmp/usport/hosts/lumi.nix"
if ! grep -q "printf 'Port 8472" "$tmp/usport/hosts/lumi.nix"; then
  echo "fixture: the moved lumi port was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/usport" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'page-lane-port.*:8470.*:8472' <<<"$out" ; then
  echo "ok   a page naming lumi's old port refused, both numbers named, exit 1"
else
  report "us port: rc=$rc — expected exit 1 naming 8470 and 8472" "$out"
fi

# Case 10 — the page's client count drifted from the unit.
seed "$tmp/clients"
sed -i 's/US geography | 4 |/US geography | 12 |/' "$tmp/clients/docs/agent-context/egress-architecture.md"
if ! grep -q 'US geography | 12 |' "$tmp/clients/docs/agent-context/egress-architecture.md"; then
  echo "fixture: the client count was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/clients" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'page-clients.*12 clients.*MaxClients 4' <<<"$out" ; then
  echo "ok   a page with a stale client count refused, both named, exit 1"
else
  report "page clients: rc=$rc — expected exit 1 naming 12 and 4" "$out"
fi

# Case 11 — lumi stopped writing the allow line the page claims for both proxies.
seed "$tmp/usallow"
sed -i "\|printf 'Allow 100.64.0.0/10|d" "$tmp/usallow/hosts/lumi.nix"
if grep -q "printf 'Allow 100.64.0.0/10" "$tmp/usallow/hosts/lumi.nix"; then
  echo "fixture: the allow line was not dropped" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/usallow" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'page-us-allow.*lumi' <<<"$out" ; then
  echo "ok   a page claiming lumi's allow line refused, exit 1"
else
  report "page us allow: rc=$rc — expected exit 1 naming lumi" "$out"
fi

# Case 12 — the page itself gone is not a pass.
seed "$tmp/nopage"
rm "$tmp/nopage/docs/agent-context/egress-architecture.md"
out="$(bash "$gate" "$tmp/nopage" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && grep -q 'no such file' <<<"$out" ; then
  echo "ok   a tree with no egress page cannot tell, exit 2"
else
  report "no egress page: rc=$rc — expected exit 2" "$out"
fi

exit "$fail"
