#!/usr/bin/env bash
# checks:docs:egress — the docs that state the fetch-broker's ports and lane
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
# 2026-11-29: `docs/agent-context/egress-architecture.md` repeats every one of
# those numbers and five more — lumi's `:8470`, the three unbrokered service
# mounts, both client counts, `45s` and 8 MiB — so the same join covers it. A
# page that restates a compiled port without a gate is the stale copy this
# gate exists to catch.
#
# Usage: egress-docs-check.sh [ROOT]   (ROOT defaults to this checkout)
# Exit 0 = docs state the compiled wiring, 1 = drift, 2 = cannot evaluate.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${1:-${ROOT:-$(cd "$here/../.." && pwd)}}"
root="${root%/}"

for f in docs/frieren-access.md docs/delphi-runtime.md \
  docs/agent-context/egress-architecture.md \
  hosts/delphi/configuration.nix hosts/frieren/configuration.nix hosts/lumi.nix \
  modules/services/fetch-broker.nix modules/services/tailnet-forward-proxy.nix \
  modules/services/job-db-scraper.nix modules/services/private-deals.nix \
  modules/services/link-vault.nix; do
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
    print("OVER  %-16s %s" % (rule, why))
    problems += 1


fri_doc = read("docs/frieren-access.md")
del_doc = read("docs/delphi-runtime.md")
del_cfg = read("hosts/delphi/configuration.nix")
fri_cfg = read("hosts/frieren/configuration.nix")
lumi = read("hosts/lumi.nix")
broker = read("modules/services/fetch-broker.nix")
proxy = read("modules/services/tailnet-forward-proxy.nix")
page = read("docs/agent-context/egress-architecture.md")
scraper_cfg = read("modules/services/job-db-scraper.nix")
deals_cfg = read("modules/services/private-deals.nix")
vault_cfg = read("modules/services/link-vault.nix")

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

us_lane_port = need(lumi, r"printf 'Port (\d+)", "hosts/lumi.nix fetch-us-proxy Port")
us_lane_clients = need(lumi, r"printf 'MaxClients (\d+)", "hosts/lumi.nix fetch-us-proxy MaxClients")
proxy_clients = need(proxy, r"maxClients = lib\.mkOption \{.*?default = (\d+);", "tailnet-forward-proxy maxClients default")
fri_clients = re.search(r"services\.tailnetForwardProxy = \{.*?maxClients = (\d+);", fri_cfg, re.S)
fri_clients = fri_clients.group(1) if fri_clients else proxy_clients
broker_timeout = need(broker, r"timeout = lib\.mkOption \{.*?default = \"([0-9]+s)\";", "fetch-broker timeout default")
broker_body = need(broker, r"maxBodyBytes = lib\.mkOption \{.*?default = (\d+);", "fetch-broker maxBodyBytes default")
broker_body_mib = str(int(broker_body) // (1024 * 1024))
service_mounts = [
    ("job-db-scraper", need(scraper_cfg, r"tailnetPort = lib\.mkOption \{.*?default = (\d+);", "job-db-scraper tailnetPort")),
    ("private-deals", need(deals_cfg, r"tailnetPort = lib\.mkOption \{.*?default = (\d+);", "private-deals tailnetPort")),
    ("link-vault", need(vault_cfg, r"tailnetPort = lib\.mkOption \{.*?default = (\d+);", "link-vault tailnetPort")),
]
lumi_allow = "printf 'Allow 100.64.0.0/10" in lumi
lumi_connect = "printf 'ConnectPort 443" in lumi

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

page_loopback = need(page, r"binds loopback `:(\d+)`", "page loopback port")
page_mount = need(page, r"tailnet-only at \*\*`:(\d+)`\*\*", "page tailnet mount")
page_door = need(page, r"render door, `http://127\.0\.0\.1:(\d+)` by default", "page render door")
page_timeout = need(page, r"`-timeout` is `([0-9]+s)`", "page timeout")
page_body = need(page, r"`-max-body-bytes` is (\d+) MiB", "page max body size")


def lane_row(lane):
    m = re.search(r"^\| `%s` \| ([a-z0-9-]+) \| `:(\d+)` \|.*?\| (\d+) \|\s*$" % lane, page, re.M)
    if not m:
        print("egress-docs: no `%s` lane row in docs/agent-context/egress-architecture.md — cannot tell" % lane, file=sys.stderr)
        sys.exit(2)
    return m.group(1), m.group(2), m.group(3)


page_us_host, page_us_port, page_us_clients = lane_row("us")
page_local_host, page_local_port, page_local_clients = lane_row("local")


def service_row(name):
    m = re.search(r"^\| `%s`[^|]*\| `:(\d+)` \|" % re.escape(name), page, re.M)
    if not m:
        print("egress-docs: no `%s` row in docs/agent-context/egress-architecture.md — cannot tell" % name, file=sys.stderr)
        sys.exit(2)
    return m.group(1)


page_services = [(name, service_row(name)) for name, _ in service_mounts]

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

# --- the same joins, for the page an agent stands at --------------------------
if page_loopback != broker_port:
    over("page-broker", "the page says the broker binds loopback :%s, modules/services/fetch-broker.nix port default is :%s" % (page_loopback, broker_port))
if page_mount != mount_port:
    over("page-mount", "the page says the door is published at :%s, tailnetPort default is :%s" % (page_mount, mount_port))
if page_door != door_port:
    over("page-door", "the page says the render door is :%s, renderDoor default is :%s" % (page_door, door_port))
if page_us_port != us_lane_port:
    over("page-lane-port", "the page puts the `us` proxy at :%s, hosts/lumi.nix binds :%s" % (page_us_port, us_lane_port))
if page_local_port != fri_lane:
    over("page-lane-port", "the page puts the `local` proxy at :%s, hosts/frieren accepts :%s" % (page_local_port, fri_lane))
if page_us_host != lane_us:
    over("page-lane-host", "the page says `us` is on %s, delphi dials hosts.%s" % (page_us_host, lane_us))
if page_local_host != lane_local:
    over("page-lane-host", "the page says `local` is on %s, delphi dials hosts.%s" % (page_local_host, lane_local))
if page_us_clients != us_lane_clients:
    over("page-clients", "the page gives `us` %s clients, hosts/lumi.nix writes MaxClients %s" % (page_us_clients, us_lane_clients))
if page_local_clients != fri_clients:
    over("page-clients", "the page gives `local` %s clients, frieren's proxy takes maxClients %s" % (page_local_clients, fri_clients))
for (name, page_port), (_, mount) in zip(page_services, service_mounts):
    if page_port != mount:
        over("page-service", "the page mounts %s at :%s, its tailnetPort default is :%s" % (name, page_port, mount))
if not lumi_allow:
    over("page-us-allow", "the page claims both proxies write `Allow 100.64.0.0/10`, which hosts/lumi.nix no longer writes")
if not lumi_connect:
    over("page-us-allow", "the page claims both proxies hold `CONNECT` to 443, which hosts/lumi.nix no longer writes")
if page_timeout != broker_timeout:
    over("page-bounds", "the page says -timeout is %s, the broker default is %s" % (page_timeout, broker_timeout))
if page_body != broker_body_mib:
    over("page-bounds", "the page says -max-body-bytes is %s MiB, the default is %s bytes (%s MiB)" % (page_body, broker_body, broker_body_mib))

if problems:
    print("egress-docs: %d claim(s) disagree with the compiled wiring" % problems, file=sys.stderr)
    sys.exit(1)

print("ok     egress docs: local :%s, render door :%s, mount :%s, loopback :%s, us via %s, local via %s — the prose and the modules agree" % (
    fri_lane, door_port, mount_port, broker_port, lane_us, lane_local))
print("ok     egress page: us :%s on %s (%s clients), local :%s on %s (%s clients), mounts %s, timeout %s, body %s MiB" % (
    page_us_port, page_us_host, page_us_clients, page_local_port, page_local_host, page_local_clients,
    " ".join("%s :%s" % (name, port) for name, port in page_services), page_timeout, page_body))
sys.exit(0)
PY
