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
# The scan runs to the note's own closing line (`indent` taken from the opening
# line), not to the first `};`: `refs` closes with one, and in the live note the
# `body` — the only place the address was ever written — comes after it. Until
# 2026-11-28 the block ended at `refs`, so a note printing 79.215.107.59 in its
# prose read clean; tests/egress-identity/refs-then-body.nix is that shape.
#
# Exempt by rule, because none of them is an identity a scraper presents to a
# third party: loopback (the render door is 127.0.0.1:3002 on the far side of
# the lane proxy), RFC1918, and the tailnet CIDR.
#
# A rotation record is exempt too, because the HINT below asks for one: the live
# note says "a lease that moved 79.215.107.59 -> 93.217.87.153 in a day", which
# is the evidence that the address is not stable rather than a pin on it. Only
# the `A -> B` pair is removed from the line, so a third address sitting beside
# a rotation is still caught.
#
# Exit 0 = clean, 1 = an address is recorded, 2 = cannot evaluate.
set -uo pipefail

path="${1:-lib/agent-notes/notes.json}"
[ -f "$path" ] || {
  echo "egress-identity: no such file: $path" >&2
  exit 2
}

# The live note is a JSON snapshot entry; the .nix fixtures stay readable for
# the regression cases. `jq -e` tells the two apart, so a fixture that starts
# with `{` is still scanned as Nix.
if jq -e '.notes | type == "array"' "$path" >/dev/null 2>&1; then
  block="$(jq -r '.notes[] | select(.note == "egress-architecture") | .body // empty' "$path")"
else
  block="$(awk '
    /^[[:space:]]+egress-architecture = \{/ {
      on = 1
      match($0, /^[[:space:]]+/)
      indent = substr($0, 1, RLENGTH)
    }
    on { print }
    on && $0 == indent "};" { exit }
  ' "$path")"
fi
[ -n "$block" ] || {
  echo "egress-identity: no egress-architecture note in $path" >&2
  exit 2
}

found="$(printf '%s\n' "$block" | awk '
  {
    line = $0
    while (match(line, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+[[:space:]]*->[[:space:]]*[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/)) {
      line = substr(line, 1, RSTART - 1) " " substr(line, RSTART + RLENGTH)
    }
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
