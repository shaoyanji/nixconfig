#!/usr/bin/env bash
# egress-flags-check.sh — the flags Nix passes are the flags the broker defines.
#
# Why (2026-11-28): `checks:egress:broker` proves a lane through the door with a
# live request, so it cannot be pointed at a seeded defect and cannot run where
# the door is unreachable (it exits 2 there). The flag list had no static judge at
# all, and both directions of drift are silent in a different way:
#
#   - a flag `main.go` registers and the module never passes silently takes its
#     Go default. For `-us-proxy` that default was a MagicDNS lane name (bf17a3c6)
#     which f18b19fe found refusing — a build without the Nix value left every
#     lane by delphi's own NIC and said nothing;
#   - a flag the module passes and `main.go` never registers is `flag provided but
#     not defined`, which kills the unit at start — argv vs definition, invisible
#     to every lane gate because the service is simply down;
#   - a lane flag that goes back to having a default stops the empty-value
#     refusal from ever running, so the loudest of the three failures becomes the
#     quietest: a broker that starts and exits by the wrong address.
#
# Rules, each with a seeded break in `checks:egress:flags:test`:
#   1. flag-unpassed — every flag `main.go` registers is passed by `execArgs`
#   2. flag-undefined — every flag `execArgs` passes is registered by `main.go`
#   3. lane-default — a `*-proxy` flag declares an empty default; a baked-in
#      address is a lane that leaves by this host's own NIC when it is missing
#   4. no-refusal — for each of those, `main.go` refuses to start on the empty
#      value and the refusal names the flag, so rule 3's failure is loud
#
# Files are read, never evaluated: no nix, no network, no door.
# Vars: ROOT= (default this tree)
# Exit 0 = the two flag sets agree, 1 = a drift, 2 = cannot tell (no source).
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${ROOT:-$(cd "$here/../.." && pwd)}"
root="${root%/}"

go="$root/modules/services/fetch-broker/main.go"
nix="$root/modules/services/fetch-broker.nix"

for f in "$go" "$nix"; do
  [ -f "$f" ] || {
    echo "egress-flags: no ${f#"$root"/} under $root" >&2
    echo "egress-flags: cannot tell which flags the broker defines — a missing source is not a clean tree" >&2
    exit 2
  }
done

fail=0
over() {
  printf 'OVER  %-14s %s\n' "$1" "$2"
  fail=1
}

parsed="$(python3 - "$go" "$nix" <<'PY'
import re, sys

go_path, nix_path = sys.argv[1], sys.argv[2]
go = open(go_path, encoding="utf-8").read()
nix = open(nix_path, encoding="utf-8").read()

REG_RE = re.compile(
    r'(\w+)\s*:=\s*flag\.(String|Int|Int64|Bool|Duration|Float64)\(\s*"([A-Za-z0-9-]+)"\s*,\s*([^,]+),'
)
registered = {}
for var, kind, name, default in REG_RE.findall(go):
    registered[name] = {"var": var, "kind": kind, "default": default.strip()}

# execArgs = [ ... ]; — the argv the unit starts with, one flag per line pair.
block = re.search(r'execArgs\s*=\s*\[(.*?)\n\s*\];', nix, re.S)
passed = [] if not block else re.findall(r'"(-[A-Za-z0-9-]+)"', block.group(1))
passed = [p.lstrip("-") for p in passed]

# A refusal is a line that raises an error and names the flag.
def refuses(name):
    want = "-" + name
    for line in go.splitlines():
        if "Errorf(" in line or "errors.New(" in line:
            if want in line:
                return True
    return False

for name, info in registered.items():
    if name not in passed:
        print("unpassed\t%s\t%s" % (name, info["var"]))
for name in passed:
    if name not in registered:
        print("undefined\t%s\t-" % name)
for name, info in registered.items():
    if not name.endswith("-proxy"):
        continue
    if info["default"] not in ('""', ""):
        print("default\t%s\t%s" % (name, info["default"][:60]))
    if not refuses(name):
        print("refusal\t%s\t%s" % (name, info["var"]))
print("registered\t%d\t%s" % (len(registered), " ".join(sorted(registered))))
print("passed\t%d\t%s" % (len(passed), " ".join(sorted(passed))))
PY
)" || {
  echo "egress-flags: could not parse the flags — cannot tell" >&2
  exit 2
}

n_reg=""
n_pass=""
while IFS=$'\t' read -r kind a b; do
  case "$kind" in
    unpassed) over "flag-unpassed" "-$a is registered in main.go ($b) and never passed by execArgs — it silently takes its Go default" ;;
    undefined) over "flag-undefined" "-$a is passed by execArgs and never registered in main.go — the unit dies at start: flag provided but not defined" ;;
    default) over "lane-default" "-$a has a baked-in default ($b) — a build without the flag leaves by this host's own NIC" ;;
    refusal) over "no-refusal" "-$a defaults empty and no error names it — an empty value starts the broker silently instead of refusing" ;;
    registered) n_reg="$b" ;;
    passed) n_pass="$b" ;;
  esac
done <<<"$parsed"

if [ "$fail" -eq 0 ]; then
  echo "ok     egress flags: $n_reg registered in main.go, $n_pass passed by fetch-broker.nix — the same set, and each empty lane flag refuses by name"
  exit 0
fi

cat <<'HINT'

The two halves are `modules/services/fetch-broker/main.go` (what the binary
defines) and `modules/services/fetch-broker.nix` (what systemd passes). Adding a
flag means editing both, and a lane flag keeps an empty default so a missing
`execArgs` entry fails at start instead of routing a lane out of this host.
Exit 2 means a source was missing: that is not a clean tree.
HINT
exit 1
