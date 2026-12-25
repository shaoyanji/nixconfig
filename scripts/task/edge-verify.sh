#!/usr/bin/env bash
# edge-verify.sh — probe every compiled fleet.exposure row from the public IP,
# with a spoofed Host, and from a tailnet client; compare each status with the
# row's `expect`. Spec: docs/specs/exp-124-public-edge/ (task 6).
# Exit 0 = every probe matched, 1 = a mismatch, 2 = no rows or missing input.
set -euo pipefail

usage() {
  cat <<'USAGE'
usage: edge-verify.sh [--json] [--verbose] [--host H] [--public-host N] [--public-ip IP]
env: EDGE_HOST (nixos host, default delphi), EDGE_PUBLIC_HOST, EDGE_PUBLIC_IP,
     EDGE_TAILNET_HOST (default: config.fleet.edge.tailnetHost),
     EDGE_SCHEME (https), EDGE_PORT (443), EDGE_ROWS_FILE (compiled.verify JSON, skips nix eval)
USAGE
}

json=0
verbose=0
host="${EDGE_HOST:-delphi}"
pub_host="${EDGE_PUBLIC_HOST:-}"
pub_ip="${EDGE_PUBLIC_IP:-}"
tailnet_host="${EDGE_TAILNET_HOST:-}"
scheme="${EDGE_SCHEME:-https}"
port="${EDGE_PORT:-443}"
rows_file="${EDGE_ROWS_FILE:-}"

while [ $# -gt 0 ]; do
  case "$1" in
    --json) json=1 ;;
    --verbose) verbose=1 ;;
    --host) host="${2:?--host needs a value}"; shift ;;
    --public-host) pub_host="${2:?--public-host needs a value}"; shift ;;
    --public-ip) pub_ip="${2:?--public-ip needs a value}"; shift ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
  shift
done

die() {
  printf 'edge-verify: %s\n' "$1" >&2
  exit 2
}
log() { [ "$verbose" -eq 0 ] || printf '%s\n' "$*" >&2; }

[ -n "$pub_host" ] || die "set EDGE_PUBLIC_HOST (or --public-host)"
[ -n "$pub_ip" ] || die "set EDGE_PUBLIC_IP (or --public-ip)"

attr=".#nixosConfigurations.${host}.config.fleet.edge"
if [ -n "$rows_file" ]; then
  rows="$(cat "$rows_file")"
else
  command -v nix >/dev/null || die "nix is required to read compiled.verify (or set EDGE_ROWS_FILE)"
  log "nix eval --json ${attr}.compiled.verify"
  rows="$(nix eval --json "${attr}.compiled.verify")"
fi
if [ -z "$tailnet_host" ]; then
  command -v nix >/dev/null || die "set EDGE_TAILNET_HOST when nix is absent"
  tailnet_host="$(nix eval --raw "${attr}.tailnetHost")"
fi
[ -n "$tailnet_host" ] || die "tailnetHost is empty"

count="$(jq 'length' <<<"$rows")"
[ "$count" -gt 0 ] || die "compiled.verify has no rows: an exposure with no probe is not accepted"

status() {
  local out
  out="$(curl -sS -o /dev/null -m 10 -w '%{http_code}' "$@")" || out=000
  printf '%s' "$out"
}

matches() {
  case "$1" in
    2xx) [[ "$2" =~ ^2[0-9][0-9]$ ]] ;;
    *) [ "$1" = "$2" ] ;;
  esac
}

public_url() { printf '%s://%s:%s%s' "$scheme" "$1" "$port" "$2"; }

results='[]'
mismatches=0
while IFS= read -r row; do
  name="$(jq -r '.name' <<<"$row")"
  probe="$(jq -r '.probe' <<<"$row")"
  got_public="$(status --resolve "${pub_host}:${port}:${pub_ip}" -H "Host: ${pub_host}" "$(public_url "$pub_host" "$probe")")"
  got_spoof="$(status --resolve "${tailnet_host}:${port}:${pub_ip}" "$(public_url "$tailnet_host" "$probe")")"
  got_tailnet="$(status "$(public_url "$tailnet_host" "$probe")")"
  log "probe ${name} ${probe}: public=${got_public} spoofed=${got_spoof} tailnet=${got_tailnet}"
  line="$(jq -c --arg pub "$got_public" --arg spoof "$got_spoof" --arg tail "$got_tailnet" '
    {name, probe,
     probes: [
       {leg: "publicHost", expect: .expect.publicHost, got: $pub},
       {leg: "spoofedHost", expect: .expect.spoofedHost, got: $spoof},
       {leg: "tailnet", expect: .expect.tailnet, got: $tail}]}' <<<"$row")"
  row_ok=1
  annotated='[]'
  while IFS= read -r p; do
    exp="$(jq -r '.expect' <<<"$p")"
    got="$(jq -r '.got' <<<"$p")"
    if matches "$exp" "$got"; then ok=true; else ok=false; row_ok=0; fi
    annotated="$(jq -c --argjson ok "$ok" --argjson p "$p" '. + [$p + {ok: $ok}]' <<<"$annotated")"
  done < <(jq -c '.probes[]' <<<"$line")
  line="$(jq -c --argjson a "$annotated" --argjson ok "$([ "$row_ok" -eq 1 ] && echo true || echo false)" '.probes = $a | .ok = $ok' <<<"$line")"
  results="$(jq -c --argjson l "$line" '. + [$l]' <<<"$results")"
  if [ "$json" -eq 0 ]; then
    printf '%s %s %s\n' "$([ "$row_ok" -eq 1 ] && echo ok || echo FAIL)" "$name" "$probe"
    jq -r '.probes[] | "    \(.leg): expect \(.expect) got \(.got) \(if .ok then "ok" else "MISMATCH" end)"' <<<"$line"
  fi
  if [ "$row_ok" -eq 0 ]; then
    mismatches=$((mismatches + 1))
    if [ "$json" -eq 0 ]; then
      exit 1
    fi
  fi
done < <(jq -c '.[]' <<<"$rows")

if [ "$json" -eq 1 ]; then
  jq -n --argjson r "$results" --argjson m "$mismatches" \
    '{ok: ($m == 0), mismatches: [$r[] | select(.ok | not)], rows: $r}'
fi
[ "$mismatches" -eq 0 ] || exit 1
exit 0
