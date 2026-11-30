#!/usr/bin/env bash
# Fail when two machines in the host map claim one address.
#
# `inventory.toml` is the fleet's host map, and an address naming two hosts cannot
# be resolved by configuration or by an operator: `fcaae9aa` registered diogenes by
# copying bitlockerpremium's `lan_ip`, so 192.168.3.29 pointed at both while
# `modules/profiles/base-node.nix` assigns it to diogenes alone. Uniqueness is what
# this gate owns; which of two rows is stale is a judgement for the fix, and
# coverage between the TOML and the flake stays with `checks:inventory:compiled`.
#
# Usage: inventory-hostmap.sh [--inventory FILE]
# Exit:  0 every field names one host · 1 a field names two · 2 no parser or file
set -euo pipefail

inventory=inventory.toml
while [ "$#" -gt 0 ]; do
  case "$1" in
    --inventory)
      inventory=${2:?--inventory needs a path}
      shift 2
      ;;
    *)
      printf 'unknown argument: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

# `tomllib` arrived in 3.11 and is what inventory-sync.py already reads the TOML
# with, so no second parser is installed for one gate.
if ! command -v python3 >/dev/null 2>&1; then
  printf 'CANNOT TELL: python3 is absent, and it is the only reader of the TOML\n' >&2
  exit 2
fi
[ -r "$inventory" ] || {
  printf 'CANNOT TELL: %s is not readable\n' "$inventory" >&2
  exit 2
}

python3 - "$inventory" <<'PY'
import sys
import tomllib
from collections import defaultdict

path = sys.argv[1]
try:
    with open(path, "rb") as handle:
        document = tomllib.load(handle)
except (OSError, tomllib.TOMLDecodeError) as error:
    print(f"CANNOT TELL: {path}: {error}")
    sys.exit(2)

hosts = document.get("hosts") or {}

# Each field names exactly one machine, so each is unique or the map is wrong.
fields = (
    ("lan_ip", lambda network: network.get("lan_ip")),
    ("tailscale_hostname", lambda network: network.get("tailscale_hostname")),
    ("tailscale_ip", lambda network: network.get("tailscale_ip")),
)

failed = False
for label, read in fields:
    claims = defaultdict(list)
    for name in sorted(hosts):
        host = hosts[name]
        if not isinstance(host, dict):
            continue
        value = read(host.get("network") or {})
        value = str(value).strip() if value is not None else ""
        if value:
            claims[value].append(name)
    for value, names in sorted(claims.items()):
        if len(names) > 1:
            failed = True
            print(f"FAIL {label} {value} names {len(names)} hosts: {', '.join(names)}")

if failed:
    print("")
    print("One address names more than one machine; correct the stale row.")
    sys.exit(1)

print(f"PASS {len(hosts)} hosts: every LAN IP, tailnet name and tailnet IP is unique.")
PY
