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
# on a firewall list exits 1 calling it a hole; a frieren lane port that moved
# and a lumi one that moved each exit 1 naming `lane-port` and both numbers,
# and a lane URL with no port exits 1. One case runs the other way: frieren
# dropping its explicit port, because the module default is the number delphi
# dials, exits 0 — the rule reads the effective port, not a literal. The paths
# that cannot judge are cases too: a tree with no delphi config, no broker
# block, or one lane declared exits 2, and a proxy file with no lane config
# would too. The live tree exits 0.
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
  cp "$repo/hosts/frieren/firewall-scope.nix" "$repo/hosts/frieren/configuration.nix" "$1/hosts/frieren/"
  cp "$repo/hosts/lumi.nix" "$1/hosts/"
  cp "$repo/modules/services/tailnet-forward-proxy.nix" "$1/modules/services/"
}

report() {
  echo "FAIL $1"
  # The gate prints its violations first and a static hint last, so a tail cut
  # shows the boilerplate and drops the evidence — measured 2026-11-29: a real
  # refusal was undebuggable until the case was re-seeded by hand. Head keeps
  # the violations; past 20 lines the rest is elided with a count, because a
  # cascade should not bury the fixture log either.
  lines=$(printf '%s\n' "$2" | wc -l)
  if [ "$lines" -le 20 ]; then
    printf '%s\n' "$2"
  else
    printf '%s\n' "$2" | head -20
    echo "  … $((lines - 20)) more line(s) elided — run the gate directly for the full output"
  fi
  fail=1
}

# drop_block FILE START END — remove a block that opens on the line holding
# START and closes on the first line whose stripped text is END.
drop_block() {
  python3 - "$1" "$2" "$3" <<'PY'
import sys
path, start, end = sys.argv[1:4]
out, on = [], False
for line in open(path).read().splitlines(True):
    if not on and start in line:
        on = True
        continue
    if on:
        if line.strip() == end:
            on = False
        continue
    out.append(line)
open(path, "w").writelines(out)
PY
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
if [ "$rc" -eq 1 ] && grep -q 'tailnet_domain' <<<"$out" ; then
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
if [ "$rc" -eq 1 ] && grep -q 'lane-bind' <<<"$out" ; then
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
if [ "$rc" -eq 1 ] && grep -q 'lan = false' <<<"$out" ; then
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
if [ "$rc" -eq 2 ] && grep -q 'no such file under' <<<"$out" ; then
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
if [ "$rc" -eq 1 ] && grep -q 'beyond the tailnet' <<<"$out" ; then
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
if [ "$rc" -eq 1 ] && grep -q 'lane-bind' <<<"$out" ; then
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
if [ "$rc" -eq 1 ] && grep -q 'tailnet = true' <<<"$out" ; then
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
if [ "$rc" -eq 1 ] && grep -q 'broker-door' <<<"$out" ; then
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
if [ "$rc" -eq 1 ] && grep -q "mount's upstream is not the loopback port" <<<"$out" ; then
  echo "ok   a non-loopback mount upstream refused, exit 1"
else
  report "wildcard upstream: rc=$rc — expected exit 1 naming the loopback" "$out"
fi

# Case 11 — a lane endpoint that is not an http proxy URL at all.
seed "$tmp/nothttp"
sed -i 's|usProxy = "http://${config.fleet.inventory.hosts.lumi.network.tailscale_ip}:8470";|usProxy = "100.110.93.14:8470";|' \
  "$tmp/nothttp/hosts/delphi/configuration.nix"
if ! grep -q 'usProxy = "100.110.93.14:8470";' "$tmp/nothttp/hosts/delphi/configuration.nix"; then
  echo "fixture: the schemeless endpoint was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/nothttp" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'not an http proxy URL' <<<"$out" ; then
  echo "ok   a schemeless lane endpoint refused, exit 1"
else
  report "schemeless endpoint: rc=$rc — expected exit 1 naming the URL" "$out"
fi

# Case 12 — an http endpoint that hardcodes an address instead of the inventory.
seed "$tmp/literal"
sed -i 's|usProxy = "http://${config.fleet.inventory.hosts.lumi.network.tailscale_ip}:8470";|usProxy = "http://100.110.93.14:8470";|' \
  "$tmp/literal/hosts/delphi/configuration.nix"
if ! grep -q 'usProxy = "http://100.110.93.14:8470";' "$tmp/literal/hosts/delphi/configuration.nix"; then
  echo "fixture: the literal lane address was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/literal" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'not an inventory tailnet IP' <<<"$out" ; then
  echo "ok   a lane addressed by literal IP refused, exit 1"
else
  report "literal address: rc=$rc — expected exit 1 naming the inventory" "$out"
fi

# Case 13 — no broker block to read.
seed "$tmp/nobroker"
drop_block "$tmp/nobroker/hosts/delphi/configuration.nix" 'services.fetchBroker = {' '};'
if grep -q 'services.fetchBroker = {' "$tmp/nobroker/hosts/delphi/configuration.nix"; then
  echo "fixture: the broker block was not dropped" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/nobroker" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && grep -q 'no services.fetchBroker block' <<<"$out" ; then
  echo "ok   no broker block cannot evaluate, exit 2"
else
  report "no broker block: rc=$rc — expected exit 2" "$out"
fi

# Case 14 — one lane declared where the gate wants two.
seed "$tmp/onelane"
sed -i '/localProxy = /d' "$tmp/onelane/hosts/delphi/configuration.nix"
if grep -q 'localProxy = ' "$tmp/onelane/hosts/delphi/configuration.nix"; then
  echo "fixture: the local lane was not dropped" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/onelane" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && grep -q 'declares 1 lane endpoint' <<<"$out" ; then
  echo "ok   a single declared lane cannot be judged, exit 2"
else
  report "one lane: rc=$rc — expected exit 2" "$out"
fi

# Case 15 — the lane port stops being declared at all.
seed "$tmp/norow"
drop_block "$tmp/norow/hosts/frieren/firewall-scope.nix" 'fetch-local-proxy = {' '};'
if grep -q 'fetch-local-proxy = {' "$tmp/norow/hosts/frieren/firewall-scope.nix"; then
  echo "fixture: the lane row was not dropped" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/norow" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'no fetch-local-proxy row' <<<"$out" ; then
  echo "ok   a lane port with no exposure row refused, exit 1"
else
  report "no lane row: rc=$rc — expected exit 1 naming the row" "$out"
fi

# Case 16 — the door is gone from the portal.
seed "$tmp/nodoor"
drop_block "$tmp/nodoor/hosts/delphi/configuration.nix" 'fetch-broker = {' '};'
if grep -q 'fetch-broker = {' "$tmp/nodoor/hosts/delphi/configuration.nix"; then
  echo "fixture: the portal mount was not dropped" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/nodoor" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'no fetch-broker portal mount' <<<"$out" ; then
  echo "ok   a broker with no portal mount refused, exit 1"
else
  report "no door: rc=$rc — expected exit 1 naming the mount" "$out"
fi

# Case 17 — the broker's loopback port opened in a firewall list.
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
if [ "$rc" -eq 1 ] && grep -q 'broker-loopback' <<<"$out" ; then
  echo "ok   the broker port on a firewall list refused, exit 1"
else
  report "firewall hole: rc=$rc — expected exit 1 naming broker-loopback" "$out"
fi

# Case 18 — frieren's lane port moved and delphi kept dialling the old one.
seed "$tmp/portdrift"
sed -i '/^  services\.tailnetForwardProxy = {/,/^  };/ s/port = 8471;/port = 8472;/' \
  "$tmp/portdrift/hosts/frieren/configuration.nix"
if ! sed -n '/^  services\.tailnetForwardProxy = {/,/^  };/p' \
  "$tmp/portdrift/hosts/frieren/configuration.nix" | grep -q 'port = 8472;'; then
  echo "fixture: the moved local lane port was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/portdrift" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'lane-port.*8472.*8471' <<<"$out" ; then
  echo "ok   a local lane port that moved under delphi refused, exit 1"
else
  report "moved local port: rc=$rc — expected exit 1 naming lane-port 8472/8471" "$out"
fi

# Case 19 — lumi's hand-rolled proxy moved its `Port` line.
seed "$tmp/usport"
sed -i "s|printf 'Port 8470|printf 'Port 8479|" "$tmp/usport/hosts/lumi.nix"
if ! grep -q "printf 'Port 8479" "$tmp/usport/hosts/lumi.nix"; then
  echo "fixture: the moved us lane port was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/usport" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'lane-port.*8479.*8470' <<<"$out" ; then
  echo "ok   a us lane port that moved under delphi refused, exit 1"
else
  report "moved us port: rc=$rc — expected exit 1 naming lane-port 8479/8470" "$out"
fi

# Case 20 — the other direction: frieren sets no port, so the module default is
# the number delphi dials. The rule reads the effective port, not a literal.
seed "$tmp/portdefault"
sed -i '/^  services\.tailnetForwardProxy = {/,/^  };/ { /^    port = 8471;$/d }' \
  "$tmp/portdefault/hosts/frieren/configuration.nix"
if grep -q '^    port = 8471;' "$tmp/portdefault/hosts/frieren/configuration.nix"; then
  echo "fixture: the explicit lane port was not dropped" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/portdefault" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   a lane port left to the module default accepted, exit 0"
else
  report "module default port: rc=$rc — expected exit 0" "$out"
fi

# Case 21 — a lane URL that names no port at all.
seed "$tmp/portless"
sed -i 's|usProxy = "http://${config.fleet.inventory.hosts.lumi.network.tailscale_ip}:8470";|usProxy = "http://${config.fleet.inventory.hosts.lumi.network.tailscale_ip}";|' \
  "$tmp/portless/hosts/delphi/configuration.nix"
if grep -q 'tailscale_ip}:8470' "$tmp/portless/hosts/delphi/configuration.nix"; then
  echo "fixture: the portless lane URL was not seeded" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/portless" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'names no port' <<<"$out" ; then
  echo "ok   a lane URL with no port refused, exit 1"
else
  report "portless lane: rc=$rc — expected exit 1 naming the port" "$out"
fi

exit "$fail"
