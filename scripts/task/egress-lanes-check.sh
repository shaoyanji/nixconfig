#!/usr/bin/env bash
# checks:egress:lanes — a lane that cannot dial is not a lane.
#
# Why (2026-11-28): f18b19fe probed the two proxy lanes and found them refusing
# in 13 ms (frieren:8471) and 518 ms (lumi:8470) while the config in the tree was
# correct on every host. `checks:egress:route` reads that config and cannot see
# it: a proxy that is declared, bound to the tailnet address and never started is
# exactly the state that read clean. The egress note's own exit criterion is
# "both lanes answer a CONNECT", and nothing asked.
#
# The control is the point. A box with no route fails every probe, and reporting
# that as two dead lanes sends the next reader to lumi and frieren instead of to
# the network. So `bulk` — delphi's own NIC, no proxy — is asked first: if it
# cannot reach the probe URL, this exits 2 (cannot tell) and never blames a lane.
#
# Addresses come from `inventory.toml` (`network.tailscale_ip`), the same source
# delphi's own assertions use. MagicDNS is off on delphi, so the probe dials by
# IP: the note's "by name" half is not reachable from here and is not claimed.
#
# Vars: ROOT=, US_PROXY=, LOCAL_PROXY=, PROBE_URL=, TIMEOUT=
# Exit 0 = every lane answered, 1 = a lane refused while the box had route,
#      2 = cannot tell (no inventory, probe URL unreachable from bulk, no answer).
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${ROOT:-$(cd "$here/../.." && pwd)}"
root="${root%/}"

inv="$root/inventory.toml"
[ -f "$inv" ] || {
  echo "egress-lanes: no inventory.toml at $inv" >&2
  exit 2
}

ips="$(python3 - "$inv" <<'PY'
import sys, tomllib
d = tomllib.load(open(sys.argv[1], "rb"))
try:
    for host in ("lumi", "frieren"):
        ip = d["hosts"][host]["network"]["tailscale_ip"]
        if not ip:
            raise KeyError(host)
        print(ip)
except KeyError as exc:
    sys.exit("egress-lanes: inventory.toml has no tailscale_ip for %s" % exc)
PY
)" || exit 2

us_ip="$(printf '%s\n' "$ips" | sed -n 1p)"
local_ip="$(printf '%s\n' "$ips" | sed -n 2p)"
[ -n "$us_ip" ] && [ -n "$local_ip" ] || {
  echo "egress-lanes: could not read both lane addresses from $inv" >&2
  exit 2
}

US_PROXY=${US_PROXY:-http://$us_ip:8470}
LOCAL_PROXY=${LOCAL_PROXY:-http://$local_ip:8471}
PROBE_URL=${PROBE_URL:-https://example.com/}
TIMEOUT=${TIMEOUT:-20}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# probe PROXY LABEL -> sets p_code, p_rc, p_secs, p_err
probe() {
  local proxy=$1 label=$2
  local -a args=(-sS -o /dev/null -w '%{http_code} %{time_total}' --max-time "$TIMEOUT")
  [ -n "$proxy" ] && args+=(-x "$proxy") || args+=(--noproxy '*')
  p_out="$(curl "${args[@]}" "$PROBE_URL" 2>"$tmp/$label.err")"
  p_rc=$?
  p_code="${p_out%% *}"
  p_secs="${p_out##* }"
  [ "$p_code" = "$p_out" ] && p_secs=""
  p_err="$(tail -n 1 "$tmp/$label.err" 2>/dev/null)"
}

probe "" bulk
if [ "$p_rc" -ne 0 ] || [ "$p_code" != "200" ]; then
  echo "egress-lanes: the bulk control (no proxy) could not reach $PROBE_URL" >&2
  echo "  rc=${p_rc} code=${p_code} ${p_err}" >&2
  echo "egress-lanes: no route from this host, so a lane's failure says nothing about the lane — cannot tell" >&2
  exit 2
fi
echo "ok   bulk control reached $PROBE_URL in ${p_secs}s"

fail=0
for lane in us local; do
  case $lane in
    us) proxy="$US_PROXY" ;;
    local) proxy="$LOCAL_PROXY" ;;
  esac
  probe "$proxy" "$lane"
  if [ "$p_rc" -eq 0 ] && [ "$p_code" = "200" ]; then
    echo "ok   $lane lane answered through $proxy in ${p_secs}s"
  else
    printf 'OVER %-8s %s — rc=%s code=%s in %ss: %s\n' "$lane" "$proxy" "$p_rc" "$p_code" "${p_secs:-?}" "${p_err:-no answer}"
    fail=1
  fi
done

if [ "$fail" -eq 0 ]; then
  echo "ok     egress lanes: both declared proxies serve, and delphi has route"
  exit 0
fi

cat <<'HINT'

A declared lane is not a serving lane. Check that the proxy is running where the
config says it is — `tailnet-forward-proxy` on frieren (systemd), `fetch-us-proxy`
on lumi (a user unit, so it is off until that account logs in) — then re-run. The
route gate proves the binding; this one proves there is something behind it.
HINT
exit 1
