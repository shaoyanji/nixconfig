#!/usr/bin/env bash
# checks:egress:broker — the lane is proven through the one door, not at the
# proxy's port.
#
# Why (2026-11-28): `checks:egress:route` reads delphi's lane config and
# `checks:egress:lanes` dials lumi:8470 and frieren:8471 directly. Nothing asked
# the broker — the only door a scraper actually uses — whether a fetch named
# `bulk` comes back out of delphi's own NIC. A mount pointed at a retired
# loopback port, a door serving a different service, a bulk lane that quietly
# went out through a proxy: all three read clean from both of those gates.
#
# The drift is real: main.go's flag defaults still carried the MagicDNS lane
# names bf17a3c6 shipped and f18b19fe found refusing, so a build that lost the
# Nix flags would have routed every lane out of delphi's datacenter address
# without a word. Both are backstopped here.
#
# Rules:
#   1. No lane address is compiled into the binary: `-us-proxy` and
#      `-local-proxy` default empty, so a build without them fails to start
#      instead of leaving by the wrong exit.
#   2. GET /healthz on the door answers 200 with `{"ok":true}`.
#   3. POST /v1/fetch {lane, cache:false} leaves by that lane
#      (`upstream_lane`), does not fall back, and brings a non-empty body back.
#
# The door is HTTPS by tailnet name: `tailscale serve` picks the certificate by
# SNI, so a probe dialling the bare IP dies in the handshake. The address comes
# from `inventory.toml` — delphi's `tailscale_ip`, `tailnet_domain` and the
# "Fetch broker" link port — the same compiled truth the mount and the port map
# are read from, so a door that moved without the inventory moving is red.
#
# Vars: ROOT=, BROKER_URL=, PROBE_URL=, LANE=, TIMEOUT=
# Exit 0 = the door serves and the lane arrived, 1 = the door or a lane drifted,
#      2 = cannot tell (no inventory, or the door did not answer from here).
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${ROOT:-$(cd "$here/../.." && pwd)}"
root="${root%/}"

PROBE_URL=${PROBE_URL:-https://example.com/}
LANE=${LANE:-bulk}
TIMEOUT=${TIMEOUT:-20}

fail=0
over() {
  printf 'OVER  %-14s %s\n' "$1" "$2"
  fail=1
}

if [ -z "${BROKER_URL:-}" ]; then
  inv="$root/inventory.toml"
  [ -f "$inv" ] || {
    echo "egress-broker: no inventory.toml at $inv" >&2
    exit 2
  }
  BROKER_URL="$(python3 - "$inv" <<'PY'
import sys, tomllib
d = tomllib.load(open(sys.argv[1], "rb"))
net = d["hosts"]["delphi"]["network"]
ip = net.get("tailscale_ip")
domain = net.get("tailnet_domain")
port = next((l.get("port") for l in net.get("links", [])
             if l.get("label") == "Fetch broker"), None)
if not ip or not domain or not port:
    sys.exit("egress-broker: inventory.toml is missing delphi tailscale_ip, "
             "tailnet_domain or the Fetch broker link port")
print("https://delphi.%s:%d" % (domain, port))
PY
)" || exit 2
fi
BROKER_URL="${BROKER_URL%/}"

# --- 1. no lane address compiled into the binary -----------------------------
go="modules/services/fetch-broker/main.go"
if [ -f "$root/$go" ]; then
  baked="$(grep -nE 'flag\.String\("(us|local)-proxy", *"[^"]' "$root/$go" | cut -c1-120)"
  [ -z "$baked" ] ||
    over "lane-default" "$go — a lane proxy has a baked-in address, so a build without the flag leaves by this host's own NIC: $baked"
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# --- 2. the door answers, and serves the broker ------------------------------
h_out="$(curl -sS --max-time "$TIMEOUT" -o "$tmp/health.json" -w '%{http_code}' \
  "$BROKER_URL/healthz" 2>"$tmp/health.err")"
h_rc=$?
if [ "$h_rc" -ne 0 ]; then
  echo "egress-broker: the door at $BROKER_URL did not answer from this host" >&2
  tail -n 1 "$tmp/health.err" >&2
  echo "egress-broker: a door that does not answer says nothing about a lane — cannot tell" >&2
  exit 2
fi
if [ "$h_out" != "200" ]; then
  over "door" "$BROKER_URL/healthz answered $h_out, not 200"
elif ! python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("ok") is True else 1)' "$tmp/health.json" 2>/dev/null; then
  over "door" "$BROKER_URL/healthz is not {\"ok\":true} — the mount does not point at the broker"
fi

# --- 3. a fetch named LANE leaves by LANE ------------------------------------
payload="$(python3 -c 'import json,sys
print(json.dumps({"url": sys.argv[1], "lane": sys.argv[2], "want": "raw", "cache": False}))' "$PROBE_URL" "$LANE")"

f_out="$(curl -sS --max-time "$TIMEOUT" -o "$tmp/fetch.json" -w '%{http_code} %{time_total}' \
  -X POST "$BROKER_URL/v1/fetch" -H 'content-type: application/json' -d "$payload" \
  2>"$tmp/fetch.err")" || f_rc=$?
f_rc=${f_rc:-0}
if [ "$f_rc" -ne 0 ]; then
  over "lane-dial" "$LANE fetch to $BROKER_URL failed: $(tail -n 1 "$tmp/fetch.err")"
else
  read -r f_code f_secs <<<"$f_out"
  read -r f_status f_up f_fb f_bytes <<<"$(python3 -c '
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    print("0 - true 0")
else:
    print("%s %s %s %s" % (d.get("status", 0), d.get("upstream_lane") or "-",
                           "true" if d.get("fallback") else "false",
                           d.get("body_bytes", 0)))' "$tmp/fetch.json")"
  [ "$f_code" = "200" ] || over "lane-status" "POST /v1/fetch answered HTTP $f_code"
  [ "$f_status" = "200" ] || over "lane-upstream" "$LANE upstream answered status ${f_status:-?}"
  [ "$f_up" = "$LANE" ] || over "lane-exit" "asked for $LANE, left by ${f_up:-nothing}"
  [ "$f_fb" = "false" ] || over "lane-fallback" "$LANE fell back — the named exit was not the exit"
  [ "${f_bytes:-0}" -gt 0 ] || over "lane-body" "$LANE returned no body"
fi

if [ "$fail" -eq 0 ]; then
  echo "ok     egress broker: $BROKER_URL served and the $LANE lane reached $PROBE_URL — ${f_bytes} bytes in ${f_secs}s"
  exit 0
fi

cat <<'HINT'

The door is `tailscale serve --https=<tailnetPort> http://127.0.0.1:<port>`, and
both numbers are `services.fetchBroker` options in the same tree that fills the
inventory link. A lane is proven here, not at the proxy: an `upstream_lane` that
is not the one asked for means the broker left by another exit — a flag missing
from `modules/services/fetch-broker.nix`, or a proxy that is up but answering
from the wrong address. `checks:egress:lanes` dials the proxies; this one pays
the lane's price through the door a caller uses.
HINT
exit 1
