#!/usr/bin/env bash
# tailnet-inventory.sh — align the live tailnet with inventory.toml.
#
# WHY THIS EXISTS: route approval and ACL tags are tailnet state, not host
# state. inventory.toml carries `network.tailscale_tags` for fleet hosts and
# `[tailnet.unmanaged]` for live devices that are not fleet hosts; this gate
# compares both with the live device list and the policy file's `tagOwners`.
#
#   tailnet-inventory.sh
#
# Fails when:
#   - an active host with `network.tailscale = true` is not enrolled;
#   - a matched host's live IP or tags differ from inventory.toml;
#   - a live device is neither a fleet host nor a `[tailnet.unmanaged]` row;
#   - a recorded unmanaged row is gone or its IP/tags changed;
#   - a tag in inventory or anywhere in the policy has no `tagOwners` entry.
# Preserved hosts not enrolled are reported as warnings and do not fail.
#
# Reads through the sops OAuth client (scope `all:read`), like
# tailnet-policy.sh and tailnet-routes.sh. No write scope is needed.
# Exit: 0 = aligned, 1 = drift, 2 = no credential or unreadable input.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
policy="$repo/modules/config/tailnet-policy.hujson"
inventory="$repo/inventory.toml"
# shellcheck source=lib/tailnet-api.sh
source "$here/lib/tailnet-api.sh"

if [ ! -f "$inventory" ]; then
  echo "tailnet-inventory.sh: $inventory is missing" >&2
  exit 2
fi
if [ ! -f "$policy" ]; then
  echo "tailnet-inventory.sh: $policy is missing" >&2
  exit 2
fi

token="$(tailnet_token)" || exit 2
auth="Authorization: Bearer $token"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

code="$(curl -sS -m 20 -H "$auth" \
  "https://api.tailscale.com/api/v2/tailnet/-/devices?fields=all" \
  -o "$work/devices.json" -w '%{http_code}' || true)"
if [ "$code" != "200" ]; then
  echo "tailnet-inventory.sh: could not read the device list (HTTP $code)" >&2
  head -c 300 "$work/devices.json" >&2 || true
  exit 2
fi

rc=0
python3 - "$inventory" "$policy" "$work/devices.json" <<'PY' || rc=$?
import json
import re
import sys
import tomllib

inventory_path, policy_path, devices_path = sys.argv[1:4]


def norm_tags(tags):
    return sorted({str(t).strip().lower() for t in (tags or []) if str(t).strip()})


def hujson_load(path):
    src = open(path, encoding="utf-8").read()
    out, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if c == '"':
            j = i + 1
            closed = False
            while j < n:
                if src[j] == "\\":
                    j += 2
                    continue
                if src[j] == '"':
                    j += 1
                    closed = True
                    break
                j += 1
            if not closed:
                raise ValueError(f"{path}: unterminated string at offset {i}")
            out.append(src[i:j])
            i = j
            continue
        if src.startswith("//", i):
            k = src.find("\n", i)
            i = n if k < 0 else k
            continue
        if src.startswith("/*", i):
            k = src.find("*/", i + 2)
            if k < 0:
                raise ValueError(f"{path}: unterminated /* comment at offset {i}")
            i = k + 2
            continue
        out.append(c)
        i += 1
    stripped = re.sub(r",(\s*[}\]])", r"\1", "".join(out))
    return json.loads(stripped)


def policy_strings(obj):
    if isinstance(obj, str):
        yield obj
    elif isinstance(obj, dict):
        for key, value in obj.items():
            yield key
            yield from policy_strings(value)
    elif isinstance(obj, list):
        for value in obj:
            yield from policy_strings(value)


def live_name(device):
    return (device.get("name") or "").split(".")[0]


def live_ip4(device):
    for address in device.get("addresses") or []:
        if ":" not in address:
            return address
    return ""


errors = []
warnings = []

try:
    with open(inventory_path, "rb") as fh:
        inventory = tomllib.load(fh)
except (OSError, tomllib.TOMLDecodeError) as exc:
    print(f"tailnet-inventory: cannot read {inventory_path}: {exc}", file=sys.stderr)
    raise SystemExit(2)

try:
    policy = hujson_load(policy_path)
except (OSError, ValueError, json.JSONDecodeError) as exc:
    print(f"tailnet-inventory: cannot parse {policy_path}: {exc}", file=sys.stderr)
    raise SystemExit(2)

try:
    devices = json.load(open(devices_path, encoding="utf-8")).get("devices")
    if not isinstance(devices, list):
        raise ValueError("response has no devices list")
except (OSError, ValueError, json.JSONDecodeError) as exc:
    print(f"tailnet-inventory: cannot read the device response: {exc}", file=sys.stderr)
    raise SystemExit(2)

hosts = inventory.get("hosts") or {}
unmanaged = (inventory.get("tailnet") or {}).get("unmanaged") or []

# --- policy tagOwners -------------------------------------------------------
tag_owners = norm_tags((policy.get("tagOwners") or {}).keys())
owned = set(tag_owners)
for tag in sorted({t.lower() for s in policy_strings(policy) if s.lower().startswith("tag:") for t in [s]}):
    if tag not in owned:
        errors.append(f"policy references {tag} but tagOwners has no entry for it")

# --- inventory tags ---------------------------------------------------------
for key, host in sorted(hosts.items()):
    net = host.get("network") or {}
    for tag in norm_tags(net.get("tailscale_tags") or []):
        if tag not in owned:
            errors.append(f"host {key}: inventory tag {tag} has no tagOwners entry in the policy")
for row in unmanaged:
    for tag in norm_tags(row.get("tags") or []):
        if tag not in owned:
            errors.append(
                f"unmanaged device {row.get('name') or '?'}: tag {tag} has no tagOwners entry in the policy"
            )

# --- match live devices to inventory ---------------------------------------
tracked = {}
host_ips = {}
host_names = {}
for key, host in sorted(hosts.items()):
    net = host.get("network") or {}
    if not (net.get("tailscale") or net.get("tailscale_ip") or net.get("tailscale_hostname")):
        continue
    tracked[key] = host
    ip = (net.get("tailscale_ip") or "").strip()
    if ip:
        host_ips[ip] = key
    names = {key.lower()}
    for value in (host.get("hostname") or "", net.get("tailscale_hostname") or ""):
        if value.strip():
            names.add(value.strip().lower())
    for name in names:
        host_names.setdefault(name, key)

matched = {}
unmatched_live = []
for device in devices:
    name = live_name(device)
    ip = live_ip4(device)
    key = host_ips.get(ip) or host_names.get(name.lower())
    if key:
        matched.setdefault(key, []).append(device)
    else:
        unmatched_live.append(device)

for key, host in sorted(tracked.items()):
    net = host.get("network") or {}
    devices_for_host = matched.get(key, [])
    if not devices_for_host:
        if (host.get("status") or "") == "active" and net.get("tailscale"):
            errors.append(f"active host {key} is not enrolled in the tailnet")
        elif net.get("tailscale"):
            warnings.append(f"preserved host {key} is not enrolled in the tailnet")
        continue
    if len(devices_for_host) > 1:
        names = ", ".join(sorted(live_name(d) for d in devices_for_host))
        errors.append(f"host {key} matches more than one live device: {names}")
        continue
    device = devices_for_host[0]
    name = live_name(device)
    ip = live_ip4(device)
    expected_ip = (net.get("tailscale_ip") or "").strip()
    if expected_ip and expected_ip != ip:
        errors.append(
            f"host {key} ({name}): inventory tailscale_ip={expected_ip} but live device is {ip or '-'}"
        )
    expected_tags = norm_tags(net.get("tailscale_tags") or [])
    live_tags = norm_tags(device.get("tags") or [])
    if expected_tags != live_tags:
        errors.append(
            f"host {key} ({name}): tags live={live_tags or '-'} inventory={expected_tags or '-'}; "
            "update network.tailscale_tags or the live device"
        )

# --- unmanaged devices ------------------------------------------------------
records = {}
for row in unmanaged:
    name = str(row.get("name") or "").strip()
    ip = str(row.get("ip") or "").strip()
    tags = norm_tags(row.get("tags") or [])
    if not name or not ip:
        errors.append(f"[tailnet.unmanaged] row needs name and ip: {row!r}")
        continue
    key = name.lower()
    if key in records:
        errors.append(f"[tailnet.unmanaged] duplicate name {name}")
        continue
    records[key] = {"name": name, "ip": ip, "tags": tags}

seen_unmanaged = set()
for device in sorted(unmatched_live, key=live_name):
    name = live_name(device)
    ip = live_ip4(device)
    tags = norm_tags(device.get("tags") or [])
    key = name.lower()
    record = records.get(key)
    if record is None:
        errors.append(
            f"live device {name} ({ip or '-'}, tags={tags or '-'}) is not in inventory; "
            f"add a [hosts.{name}] row or a [[tailnet.unmanaged]] row"
        )
        continue
    seen_unmanaged.add(key)
    if record["ip"] != ip:
        errors.append(f"unmanaged device {name}: inventory ip={record['ip']} but live device is {ip or '-'}")
    if record["tags"] != tags:
        errors.append(
            f"unmanaged device {name}: tags live={tags or '-'} inventory={record['tags'] or '-'}"
        )

for key, record in sorted(records.items()):
    if key not in seen_unmanaged:
        errors.append(
            f"recorded unmanaged device {record['name']} ({record['ip']}) is not in the live tailnet; "
            "remove or recheck the row"
        )

for warning in warnings:
    print(f"warn  {warning}")
for error in errors:
    print(f"DRIFT {error}")
if errors:
    print(f"tailnet inventory: {len(errors)} drift(s), {len(warnings)} warning(s)")
    raise SystemExit(1)
print(
    "ok: tailnet devices, tags and tagOwners match inventory.toml "
    f"({len(tracked)} fleet hosts, {len(unmatched_live)} unmanaged devices)"
)
PY

# Literal exits keep the summary's exit-code claim visible to the exitDrift audit.
if [ "$rc" -eq 1 ]; then exit 1; fi
if [ "$rc" -eq 2 ]; then exit 2; fi
exit "$rc"
