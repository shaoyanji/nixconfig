#!/usr/bin/env bash
# Regression fixture for `task checks:egress:route` — the gate must refuse the
# wiring bf17a3c6 shipped and accept today's.
#
# The real failure: the broker's `us`/`local` endpoints were addressed as
# `lumi.${hostMeta.network.tailnet_domain}` and `frieren.${...}` on delphi,
# which runs MagicDNS off, so neither name resolved. f18b19fe probed both
# ports refusing and the route fell back to delphi's own datacenter NIC.
#
# Cases: the past endpoints exit 1 naming `tailnet_domain`; a proxy bound
# 0.0.0.0 exits 1 naming the bind; a lane row with `lan = true` exits 1; the
# live tree exits 0; a tree with no broker block exits 2.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/egress-route-check.sh"

[ -f "$gate" ] || {
  echo "fixture: no gate at $gate" >&2
  exit 2
}

fail=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

seed() {
  mkdir -p "$1/hosts/delphi" "$1/hosts/frieren" "$1/modules/services"
  cp "$repo/hosts/delphi/configuration.nix" "$1/hosts/delphi/"
  cp "$repo/hosts/frieren/firewall-scope.nix" "$1/hosts/frieren/"
  cp "$repo/hosts/lumi.nix" "$1/hosts/"
  cp "$repo/modules/services/tailnet-forward-proxy.nix" "$1/modules/services/"
}

report() {
  echo "FAIL $1"
  printf '%s\n' "$2" | tail -6
  fail=1
}

# Case 1 — the past wiring, verbatim from bf17a3c6.
seed "$tmp/past"
sed -i \
  -e 's|usProxy = "http://${config.fleet.inventory.hosts.lumi.network.tailscale_ip}:8470";|usProxy = "http://lumi.${hostMeta.network.tailnet_domain}:8470";|' \
  -e 's|localProxy = "http://${config.fleet.inventory.hosts.frieren.network.tailscale_ip}:8471";|localProxy = "http://frieren.${hostMeta.network.tailnet_domain}:8471";|' \
  "$tmp/past/hosts/delphi/configuration.nix"
if ! grep -q 'tailnet_domain' "$tmp/past/hosts/delphi/configuration.nix"; then
  echo "fixture: the past wiring was not restored, the case would prove nothing" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/past" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'tailnet_domain'; then
  echo "ok   past MagicDNS lanes refused, name named, exit 1"
else
  report "past wiring: rc=$rc — expected exit 1 naming tailnet_domain" "$out"
fi

# Case 2 — a lane bound on every interface instead of the tailnet one.
seed "$tmp/open"
sed -i "s|printf 'Listen %s|printf 'Listen 0.0.0.0|" \
  "$tmp/open/modules/services/tailnet-forward-proxy.nix"
if ! grep -q "Listen 0.0.0.0" "$tmp/open/modules/services/tailnet-forward-proxy.nix"; then
  echo "fixture: the open bind was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/open" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q '0\.0\.0\.0'; then
  echo "ok   lane bound 0.0.0.0 refused, bind named, exit 1"
else
  report "open bind: rc=$rc — expected exit 1 naming 0.0.0.0" "$out"
fi

# Case 3 — the lane port put on the LAN row.
seed "$tmp/lan"
sed -i '/fetch-local-proxy = {/,/};/ s/lan = false;/lan = true;/' \
  "$tmp/lan/hosts/frieren/firewall-scope.nix"
if ! sed -n '/fetch-local-proxy = {/,/};/p' "$tmp/lan/hosts/frieren/firewall-scope.nix" | grep -q 'lan = true;'; then
  echo "fixture: the LAN row was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/lan" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'lan = false'; then
  echo "ok   lane port on the LAN refused, exit 1"
else
  report "lan row: rc=$rc — expected exit 1" "$out"
fi

# Case 4 — the live tree.
out="$(bash "$gate" "$repo" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   live tree accepted, exit 0"
else
  report "live tree: rc=$rc — expected exit 0" "$out"
fi

# Case 5 — nothing to read.
mkdir -p "$tmp/empty"
out="$(bash "$gate" "$tmp/empty" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ]; then
  echo "ok   empty tree cannot evaluate, exit 2"
else
  report "empty tree: rc=$rc — expected exit 2" "$out"
fi

exit "$fail"
