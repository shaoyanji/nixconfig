#!/usr/bin/env bash
# checks:docs:egress — the two docs that state the fetch-broker's ports and lane
# hosts must state the compiled ones.
#
# Why (2026-11-28): `docs/frieren-access.md` and `docs/delphi-runtime.md` carry
# the lane contract a reader acts on — 8471 is the `local` proxy on frieren, 3002
# is the render door, 8469 the tailnet mount, 8107 the loopback port, `us` is
# lumi and `local` is frieren. Those are five numbers and two host names copied
# out of the modules, and the copy went stale twice: `checks:egress:route` reads
# config against config, so a moved port left the docs green and the reader
# misled. This joins the prose to the source, both directions, and names both
# numbers when they part.
#
# Usage: egress-docs-check.sh [ROOT]   (ROOT defaults to this checkout)
# Exit 0 = docs state the compiled wiring, 1 = drift, 2 = cannot evaluate.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${1:-${ROOT:-$(cd "$here/../.." && pwd)}}"
root="${root%/}"

for f in docs/frieren-access.md docs/delphi-runtime.md \
  hosts/delphi/configuration.nix hosts/frieren/configuration.nix \
  modules/services/fetch-broker.nix modules/services/tailnet-forward-proxy.nix; do
  [ -f "$root/$f" ] || {
    echo "egress-docs: no such file under $root: $f" >&2
    exit 2
  }
done

exec python3 - "$root" <<'PY'
import re
import sys

root = sys.argv[1]


def read(path):
    with open("%s/%s" % (root, path), encoding="utf-8", errors="replace") as fh:
        return fh.read()


def block(text, opener, closer):
    m = re.search(re.escape(opener) + r"(.*?)" + re.escape(closer), text, re.S)
    return m.group(1) if m else ""


def need(text, pattern, what):
    m = re.search(pattern, text, re.S)
    if not m:
        print("egress-docs: %s is not in the source — cannot tell" % what, file=sys.stderr)
        sys.exit(2)
    return m.group(1)


problems = 0


def over(rule, why):
    global problems
    print("OVER  %-14s %s" % (rule, why))
    problems += 1


fri_doc = read("docs/frieren-access.md")
del_doc = read("docs/delphi-runtime.md")
del_cfg = read("hosts/delphi/configuration.nix")
fri_cfg = read("hosts/frieren/configuration.nix")
broker = read("modules/services/fetch-broker.nix")
proxy = read("modules/services/tailnet-forward-proxy.nix")

# --- source side -------------------------------------------------------------
broker_port = need(broker, r"port = lib\.mkOption \{.*?default = (\d+);", "fetch-broker port default")
mount_port = need(broker, r"tailnetPort = lib\.mkOption \{.*?default = (\d+);", "fetch-broker tailnetPort default")
door_port = need(broker, r'renderDoor = lib\.mkOption \{.*?default = "http://127\.0\.0\.1:(\d+)";', "renderDoor default")
proxy_default = need(proxy, r"port = lib\.mkOption \{.*?default = (\d+);", "tailnet-forward-proxy port default")
fri_lane = re.search(r"services\.tailnetForwardProxy = \{.*?port = (\d+);", fri_cfg, re.S)
fri_lane = fri_lane.group(1) if fri_lane else proxy_default
lane_us = need(del_cfg, r"usProxy = \"http://\$\{[^}]*hosts\.([a-z0-9-]+)\.network", "usProxy host")
lane_local = need(del_cfg, r"localProxy = \"http://\$\{[^}]*hosts\.([a-z0-9-]+)\.network", "localProxy host")
allow_cidr = "Allow 100.64.0.0/10" in proxy
connect_443 = "ConnectPort 443" in proxy

# --- prose side --------------------------------------------------------------
m = re.search(r"Fetch lane proxy \(`local` egress\) \| (\d+) \|", fri_doc)
if not m:
    print("egress-docs: no `local` lane row in docs/frieren-access.md — cannot tell", file=sys.stderr)
    sys.exit(2)
doc_lane = m.group(1)

m = re.search(r"firecrawl-local[^|]*\| (\d+) \|", fri_doc)
doc_door = m.group(1) if m else None

m = re.search(r"Fetch broker \((.*?)\) \| `fetch-broker\.service` \| `127\.0\.0\.1:(\d+)`", del_doc, re.S)
if not m:
    print("egress-docs: no fetch-broker row in docs/delphi-runtime.md — cannot tell", file=sys.stderr)
    sys.exit(2)
doc_row, doc_loopback = m.group(1), m.group(2)
mount_cell = re.search(r"^\| (\d+) \| Fetch broker", del_doc, re.M)
doc_mount = mount_cell.group(1) if mount_cell else None
doc_us = re.search(r"`us` via ([a-z0-9-]+)", doc_row)
doc_local = re.search(r"`local` via ([a-z0-9-]+)", doc_row)

# --- the joins ---------------------------------------------------------------
if doc_lane != fri_lane:
    over("lane-port", "docs/frieren-access.md says the `local` proxy is :%s, hosts/frieren accepts :%s" % (doc_lane, fri_lane))
if doc_door != door_port:
    over("render-door", "docs/frieren-access.md says firecrawl-local is :%s, modules/services/fetch-broker.nix renders to :%s" % (doc_door, door_port))
if doc_mount != mount_port:
    over("mount-port", "docs/delphi-runtime.md says the broker mounts at :%s, tailnetPort default is :%s" % (doc_mount, mount_port))
if doc_loopback != broker_port:
    over("loopback-port", "docs/delphi-runtime.md says the broker upstream is :%s, its port default is :%s" % (doc_loopback, broker_port))
if not doc_us or doc_us.group(1) != lane_us:
    over("lane-host", "docs/delphi-runtime.md says `us` exits via %s, delphi dials hosts.%s" % (
        doc_us.group(1) if doc_us else "nothing", lane_us))
if not doc_local or doc_local.group(1) != lane_local:
    over("lane-host", "docs/delphi-runtime.md says `local` exits via %s, delphi dials hosts.%s" % (
        doc_local.group(1) if doc_local else "nothing", lane_local))
if not allow_cidr:
    over("lane-allow", "docs/frieren-access.md claims `Allow 100.64.0.0/10`, which modules/services/tailnet-forward-proxy.nix no longer writes")
if not connect_443:
    over("lane-allow", "docs/frieren-access.md claims `CONNECT` is held to 443, which modules/services/tailnet-forward-proxy.nix no longer writes")
if "127.0.0.1:%s" % door_port not in fri_doc:
    over("render-door", "docs/frieren-access.md never names 127.0.0.1:%s, so a reader cannot find the render door" % door_port)

if problems:
    print("egress-docs: %d claim(s) disagree with the compiled wiring" % problems, file=sys.stderr)
    sys.exit(1)

print("ok     egress docs: local :%s, render door :%s, mount :%s, loopback :%s, us via %s, local via %s — the prose and the modules agree" % (
    fri_lane, door_port, mount_port, broker_port, lane_us, lane_local))
sys.exit(0)
PY
