#!/usr/bin/env bash
# Regression fixture for `task checks:egress:route` — the gate must refuse the
# wiring bf17a3c6 shipped and accept today's.
#
# The real failure: the broker's `us`/`local` endpoints were addressed as
# `lumi.${hostMeta.network.tailnet_domain}` and `frieren.${...}` on delphi,
# which runs MagicDNS off, so neither name resolved. f18b19fe probed both
# ports refusing and the route fell back to delphi's own datacenter NIC.
#
# One case per rule, because a rule no case deletes is a rule nobody knows
# works. Cases: the past endpoints exit 1 naming `tailnet_domain`; a proxy
# bound 0.0.0.0 exits 1 naming the bind; a `Listen` no longer computed from
# `tailscale ip -4` exits 1 calling it the bind; an allow list widened to
# `Allow all` exits 1 calling it reachable beyond the tailnet; a lane row with
# `lan = true`, and one with `tailnet = false`, each exit 1 naming the row; a
# portal mount that hardcodes its port exits 1 naming `tailnetPort`; a
# non-loopback mount upstream exits 1 naming the loopback; `fetchBroker.port`
# on a firewall list exits 1 calling it a hole; the live tree exits 0; a tree
# with no broker block exits 2.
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
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'lane-bind'; then
  echo "ok   lane bound 0.0.0.0 refused, bind named, exit 1"
else
  report "open bind: rc=$rc — expected exit 1 naming lane-bind" "$out"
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

# Case 6 — the allow list widened past the tailnet.
seed "$tmp/allow"
sed -i 's|Allow 100.64.0.0/10|Allow all|' \
  "$tmp/allow/modules/services/tailnet-forward-proxy.nix"
if ! grep -q 'Allow all' "$tmp/allow/modules/services/tailnet-forward-proxy.nix"; then
  echo "fixture: the widened allow list was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/allow" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'beyond the tailnet'; then
  echo "ok   lane opened beyond the tailnet refused, exit 1"
else
  report "widened allow: rc=$rc — expected exit 1 naming the allow list" "$out"
fi

# Case 7 — the bind address stopped being computed from the tailnet address.
seed "$tmp/bind"
sed -i "s|printf 'Listen %s|printf 'Listen 10.0.0.5|" \
  "$tmp/bind/modules/services/tailnet-forward-proxy.nix"
if ! grep -q "Listen 10.0.0.5" "$tmp/bind/modules/services/tailnet-forward-proxy.nix"; then
  echo "fixture: the literal bind was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/bind" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'lane-bind'; then
  echo "ok   a bind not taken from \`tailscale ip -4\` refused, exit 1"
else
  report "literal bind: rc=$rc — expected exit 1 naming lane-bind" "$out"
fi

# Case 8 — the lane row keeps its LAN exclusion but drops the tailnet one.
seed "$tmp/notailnet"
sed -i '/fetch-local-proxy = {/,/};/ s/tailnet = true;/tailnet = false;/' \
  "$tmp/notailnet/hosts/frieren/firewall-scope.nix"
if ! sed -n '/fetch-local-proxy = {/,/};/p' "$tmp/notailnet/hosts/frieren/firewall-scope.nix" | grep -q 'tailnet = false;'; then
  echo "fixture: the row without tailnet was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/notailnet" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'tailnet = true'; then
  echo "ok   lane row off the tailnet refused, exit 1"
else
  report "tailnet row: rc=$rc — expected exit 1 naming tailnet = true" "$out"
fi

# Case 9 — the mount stops publishing the option and pins the number.
seed "$tmp/hardport"
sed -i 's|port = config.services.fetchBroker.tailnetPort;|port = 8469;|' \
  "$tmp/hardport/hosts/delphi/configuration.nix"
if ! grep -q 'port = 8469;' "$tmp/hardport/hosts/delphi/configuration.nix"; then
  echo "fixture: the hardcoded mount port was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/hardport" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'broker-door'; then
  echo "ok   a mount that hardcodes its port refused, exit 1"
else
  report "hardcoded port: rc=$rc — expected exit 1 naming broker-door" "$out"
fi

# Case 10 — the mount's upstream is not the loopback port.
seed "$tmp/upstream"
sed -i 's|upstream = "http://127.0.0.1:${toString config.services.fetchBroker.port}";|upstream = "http://0.0.0.0:${toString config.services.fetchBroker.port}";|' \
  "$tmp/upstream/hosts/delphi/configuration.nix"
if ! grep -q 'upstream = "http://0.0.0.0' "$tmp/upstream/hosts/delphi/configuration.nix"; then
  echo "fixture: the wildcard upstream was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/upstream" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q "mount's upstream is not the loopback port"; then
  echo "ok   a non-loopback mount upstream refused, exit 1"
else
  report "wildcard upstream: rc=$rc — expected exit 1 naming the loopback" "$out"
fi

# Case 11 — the broker's loopback port opened in a firewall list.
seed "$tmp/hole"
sed -i '/^    allowedTCPPorts = \[$/a\
      config.services.fetchBroker.port' \
  "$tmp/hole/hosts/delphi/configuration.nix"
if ! grep -A2 'allowedTCPPorts' "$tmp/hole/hosts/delphi/configuration.nix" | grep -q 'fetchBroker.port'; then
  echo "fixture: the firewall hole was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/hole" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'broker-loopback'; then
  echo "ok   the broker port on a firewall list refused, exit 1"
else
  report "firewall hole: rc=$rc — expected exit 1 naming broker-loopback" "$out"
fi

exit "$fail"
