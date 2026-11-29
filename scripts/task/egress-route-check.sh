#!/usr/bin/env bash
# checks:egress:route — a scrape leaves by the lane it named, over the tailnet,
# not by the caller's own uplink behind a name that does not resolve.
#
# Why (2026-11-28): bf17a3c6 wired the broker's two proxy lanes as
# `lumi.${hostMeta.network.tailnet_domain}` and `frieren.${hostMeta...}` while
# delphi runs MagicDNS off (`--accept-dns=false`, `~.` pinned to the fleet
# resolver), so neither name resolved. f18b19fe probed both ports and found
# them refusing: the route collapsed onto delphi's own NIC, `us` fell back to
# `bulk` (the datacenter exit the note says must never retry a blocked source)
# and `local` 502'd at CONNECT. A lane that cannot dial is not a lane.
#
# Five rules, each naming the file it read:
#   1. delphi's lane endpoints are inventory `tailscale_ip`s, never names.
#   2. each lane proxy binds the address `tailscale ip -4` reports and allows
#      only 100.64.0.0/10 — not 0.0.0.0, not the LAN.
#   3. frieren's lane port is a tailnet-only firewall row (`lan = false`).
#   4. the broker's loopback port is rendered only into loopback URLs, and the
#      one door is the servicePortal mount at `tailnetPort`.
#   5. the port delphi dials is the port that lane host binds — frieren's
#      `tailnetForwardProxy.port` (or the module's default), lumi's own `Port`
#      line. A lane URL is an address and a number, and the number was never
#      read: a host that moved its proxy left delphi dialling the old one with
#      all four rules above still green.
#
# Usage: egress-route-check.sh [ROOT]   (ROOT defaults to this checkout)
# Exit 0 = route intact, 1 = a rule is broken, 2 = cannot evaluate.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${1:-${ROOT:-$(cd "$here/../.." && pwd)}}"
root="${root%/}"

fail=0
over() {
  printf 'OVER  %-22s %s\n' "$1" "$2"
  fail=1
}
need() {
  [ -f "$root/$1" ] || {
    echo "egress-route: no such file under $root: $1" >&2
    exit 2
  }
}

# --- 1. delphi addresses a lane by inventory tailnet IP -----------------------
delphi="hosts/delphi/configuration.nix"
need "$delphi"

block="$(awk '/^  services\.fetchBroker = \{/ { on = 1 }
             on { print }
             on && /^  \};/ { exit }' "$root/$delphi")"
[ -n "$block" ] || {
  echo "egress-route: no services.fetchBroker block in $delphi" >&2
  exit 2
}

start="$(grep -nE '^  services\.fetchBroker = \{' "$root/$delphi" | head -n 1 | cut -d: -f1)"
lanes="$(printf '%s\n' "$block" | grep -nE '(us|local)Proxy[[:space:]]*=')"
count="$(printf '%s\n' "${lanes:-}" | grep -c . || true)"
[ "$count" -ge 2 ] || {
  echo "egress-route: $delphi declares ${count} lane endpoint(s), expected us and local" >&2
  exit 2
}

while IFS=: read -r n line; do
  at="${start:-0}"
  [ "$at" -gt 0 ] && at=$((at + n - 1)) || at="$n"
  case "$line" in
    *http://*) : ;;
    *) over "lane-endpoint" "$delphi:$at — not an http proxy URL: $line" ;;
  esac
  case "$line" in
    *tailscale_ip*) : ;;
    *) over "lane-endpoint" "$delphi:$at — the lane is not an inventory tailnet IP: $line" ;;
  esac
  case "$line" in
    *tailnet_domain* | *ts.net*)
      over "lane-endpoint" "$delphi:$at — a MagicDNS name, which does not resolve on delphi: $line"
      ;;
  esac
done < <(printf '%s\n' "$lanes")

# --- 2. a lane proxy binds the tailnet address only --------------------------
for f in modules/services/tailnet-forward-proxy.nix hosts/lumi.nix; do
  need "$f"
  emit="$(grep -nE "printf '(Port|Listen|Allow)|tinyproxy|tailscale ip -4" "$root/$f")"
  [ -n "$emit" ] || {
    echo "egress-route: no lane proxy config in $f" >&2
    exit 2
  }
  # Decisions use [[ == */* ]] and =~, never a grep pipeline: a grep that
  # dies under memory pressure (this gate runs in a parallel battery on small
  # hosts) reads as "absent" and fires a spurious violation — twice measured
  # on lumi (2026-11-29). Shell-native matching has no subprocess to lose.
  if ! { [[ "$emit" == *'tailscale ip -4'* ]] && [[ "$emit" == *'Listen %s'* ]]; }; then
    over "lane-bind" "$f — the bind address is not the one \`tailscale ip -4\` reports"
  fi
  [[ "$emit" == *'Allow 100.64.0.0/10'* ]] ||
    over "lane-allow" "$f — the allow list is not the tailnet CIDR"
  bad=""
  while IFS= read -r l; do
    [[ "$l" =~ Listen\ 0\.0\.0\.0|Allow\ 0\.0\.0\.0/0|Allow\ 192\.168|Allow\ all ]] &&
      bad="${bad:+$bad; }$l"
  done <<< "$emit"
  [ -z "$bad" ] || over "lane-allow" "$f — the lane is reachable beyond the tailnet: $bad"
done

# --- 3. frieren's lane port is a tailnet row ---------------------------------
scope="hosts/frieren/firewall-scope.nix"
need "$scope"
row="$(awk '/^      fetch-local-proxy = \{/ { on = 1 }
            on { print }
            on && /^      \};/ { exit }' "$root/$scope")"
if [ -z "$row" ]; then
  over "lane-exposure" "$scope — no fetch-local-proxy row; the lane port is not declared tailnet-only"
else
  [[ "$row" == *'lan = false;'* ]] ||
    over "lane-exposure" "$scope — fetch-local-proxy is not marked \`lan = false\`"
  [[ "$row" == *'tailnet = true;'* ]] ||
    over "lane-exposure" "$scope — fetch-local-proxy is not marked \`tailnet = true\`"
fi

# --- 4. one door, on loopback behind the portal ------------------------------
mount="$(awk '/^        fetch-broker = \{/ { on = 1 }
              on { print }
              on && /^        \};/ { exit }' "$root/$delphi")"
if [ -z "$mount" ]; then
  over "broker-door" "$delphi — no fetch-broker portal mount; the broker has no tailnet door"
else
  [[ "$mount" == *'tailnetPort'* ]] ||
    over "broker-door" "$delphi — the mount does not publish \`tailnetPort\`"
  [[ "$mount" == *'127.0.0.1'* ]] ||
    over "broker-door" "$delphi — the mount's upstream is not the loopback port"
fi

# --- 5. the port dialled is the port that lane host binds --------------------
frieren_cfg="hosts/frieren/configuration.nix"
need "$frieren_cfg"

lane_port() {
  printf '%s\n' "$lanes" |
    grep -E "$1Proxy[[:space:]]*=" |
    grep -oE ':[0-9]+"' |
    head -n 1 |
    sed 's/[:\"]//g'
}

us_dial="$(lane_port us)"
local_dial="$(lane_port local)"
[ -n "$us_dial" ] ||
  over "lane-port" "$delphi — the us lane URL names no port, so the dial falls to http's default"
[ -n "$local_dial" ] ||
  over "lane-port" "$delphi — the local lane URL names no port, so the dial falls to http's default"

us_bind="$(grep -oE "printf 'Port [0-9]+" "$root/hosts/lumi.nix" | head -n 1 | grep -oE '[0-9]+$')"
if [ -z "$us_bind" ]; then
  over "lane-port" "hosts/lumi.nix — fetch-us-proxy writes no \`Port\` line; delphi dials :${us_dial:-?}"
fi
if [ -n "$us_bind" ] && [ -n "$us_dial" ] && [ "$us_bind" != "$us_dial" ]; then
  over "lane-port" "hosts/lumi.nix binds :$us_bind, $delphi dials :$us_dial"
fi

local_bind="$(awk '/^  services\.tailnetForwardProxy = \{/ { on = 1 }
                    on { print }
                    on && /^  \};/ { exit }' "$root/$frieren_cfg" |
  grep -oE 'port = [0-9]+;' | head -n 1 | grep -oE '[0-9]+')"
if [ -z "$local_bind" ]; then
  local_bind="$(awk '/^    port = lib\.mkOption \{/ { on = 1 }
                      on { print }
                      on && /^    \};/ { exit }' "$root/modules/services/tailnet-forward-proxy.nix" |
    grep -oE 'default = [0-9]+;' | head -n 1 | grep -oE '[0-9]+')"
  [ -n "$local_bind" ] ||
    over "lane-port" "modules/services/tailnet-forward-proxy.nix — no default for \`port\`; delphi dials :${local_dial:-?}"
fi
if [ -n "$local_bind" ] && [ -n "$local_dial" ] && [ "$local_bind" != "$local_dial" ]; then
  over "lane-port" "$frieren_cfg binds :$local_bind (the effective port), $delphi dials :$local_dial"
fi

while IFS=: read -r file n line; do
  case "$line" in
    *127.0.0.1*) : ;;
    *) over "broker-loopback" "${file#"$root/"}:$n — the broker port is used outside a loopback URL (a firewall hole?): $line" ;;
  esac
done < <(grep -rn 'fetchBroker\.port' "$root/hosts" "$root/modules" --include=*.nix 2>/dev/null |
  grep -v '/modules/services/fetch-broker\.nix:')

if [ "$fail" -eq 0 ]; then
  echo "ok     egress route: lanes are tailnet IPs, proxies bind the tailnet address, the door is the portal"
  exit 0
fi

cat <<'HINT'

A lane is the exit a scrape is charged to. Address it by inventory `tailscale_ip`
(delphi runs --accept-dns=false, so `*.ts.net` resolves nowhere there), bind the
proxy to `tailscale ip -4`, allow only 100.64.0.0/10, keep the lane port on the
tailnet rows, dial the number that host actually binds, and leave the broker's
loopback port off every firewall list: the servicePortal mount at :8469 is the
one door.
HINT
exit 1
