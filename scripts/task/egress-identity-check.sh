#!/usr/bin/env bash
# checks:egress:identity — an egress identity is recorded as an AS, never as an
# address.
#
# Why (2026-11-28): the `egress-architecture` note pinned `local` at
# 79.215.107.59 while the residential lease had already moved to 93.217.87.153
# — same ISP, same town, a different address. A recorded address is a fact with
# a lease-length lifetime: a reader trusts it, a blocklist inherits it, and
# nothing in the record says it changed. The AS is the part that survives.
#
# Fail-first: tests/egress-identity/past-egress-note.nix is the note's own text
# as it stood in 4e699181, and this gate refuses it. The fixture is the drift,
# not a synthetic case.
#
# Exempt by rule, because none of them is an identity a scraper presents to a
# third party: loopback (the render door is 127.0.0.1:3002 on the far side of
# the lane proxy), RFC1918, and the tailnet CIDR.
#
# Exit 0 = clean, 1 = an address is recorded, 2 = cannot evaluate.
set -uo pipefail

path="${1:-AGENTS.nix}"
[ -f "$path" ] || {
  echo "egress-identity: no such file: $path" >&2
  exit 2
}

block="$(awk '/^[[:space:]]+egress-architecture = \{/ { on = 1 }
             on { print }
             on && /^[[:space:]]+\};[[:space:]]*$/ { exit }' "$path")"
[ -n "$block" ] || {
  echo "egress-identity: no egress-architecture note in $path" >&2
  exit 2
}

found="$(printf '%s\n' "$block" | awk '
  {
    line = $0
    while (match(line, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/)) {
      ip = substr(line, RSTART, RLENGTH)
      line = substr(line, RSTART + RLENGTH)
      if (ip ~ /^127\./) continue
      if (ip ~ /^10\./) continue
      if (ip ~ /^192\.168\./) continue
      if (ip ~ /^172\.(1[6-9]|2[0-9]|3[01])\./) continue
      if (ip ~ /^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\./) continue
      if (ip == "0.0.0.0") continue
      printf "%d:%s\n", NR, ip
    }
  }')"

if [ -z "$found" ]; then
  echo "ok     egress identity: no address recorded in $path (AS names only)"
  exit 0
fi

echo "egress-identity: $path records an egress address, which rotates:"
printf '%s\n' "$found" | while IFS=: read -r line ip; do
  printf '  OVER  %-16s %s:%s\n' "$ip" "$path" "$line"
done
cat <<'HINT'

An address is a lease, not an identity: `local` moved 79.215.107.59 ->
93.217.87.153 without the lane changing. Record the AS and the city
(`frieren AS3320 Deutsche Telekom Waldkirch`), keep the address in the
measurement that produced it, or note that it rotated.
HINT
exit 1
