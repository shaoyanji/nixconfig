#!/usr/bin/env bash
# net-seams.sh — measure N parallel range streams and judge whether a source is a seam.
#
# The rule from the gigabit-seams note: a delphi fetch pays only when the source
# is faster than the home line (or the consumer is delphi itself, or many
# connections are needed). With the line quiet, 8 parallel streams fix the home
# ceiling; a source within 1.5x of that baseline is not a seam and stays direct.
#
# Usage: net-seams.sh URL [N]   (N defaults to 8)
# Env: BYTES=8388608, HOME_BASELINE_MBPS=<measured home ceiling in MB/s>
# Output: JSON {url, streams, per_stream_mbps, total_mbps, verdict}
# Task: ops:net:seams
set -euo pipefail

URL="${1:-${URL:-}}"
if [ -z "$URL" ]; then
  echo "usage: net-seams.sh URL [N]" >&2
  exit 2
fi
N="${2:-${N:-8}}"
case "$N" in
'' | *[!0-9]*)
  echo "net-seams: N must be a positive number: $N" >&2
  exit 2
  ;;
esac
[ "$N" -ge 1 ] || {
  echo "net-seams: N must be at least 1" >&2
  exit 2
}
BYTES="${BYTES:-8388608}"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

pids=()
for i in $(seq 1 "$N"); do
  (
    curl -fsS --max-time 120 -r "0-$((BYTES - 1))" -o /dev/null \
      -w '%{speed_download}' "$URL" >"$tmp/s$i" 2>/dev/null || echo 0 >"$tmp/s$i"
  ) &
  pids+=("$!")
done
for p in "${pids[@]}"; do wait "$p" || true; done

total=0
for f in "$tmp"/s*; do
  v="$(cat "$f")"
  total="$(awk -v a="$total" -v b="${v:-0}" 'BEGIN { printf "%.2f", a + b }')"
done

per_mb="$(awk -v t="$total" -v n="$N" 'BEGIN { printf "%.2f", t / 1000000 / n }')"
total_mb="$(awk -v t="$total" 'BEGIN { printf "%.2f", t / 1000000 }')"
verdict="unknown"
if [ -n "${HOME_BASELINE_MBPS:-}" ]; then
  verdict="$(awk -v s="$total_mb" -v h="$HOME_BASELINE_MBPS" 'BEGIN {
    if (h <= 0) print "unknown";
    else if (s <= h * 1.5) print "not-a-seam";
    else print "seam";
  }')"
fi

jq -cn \
  --arg url "$URL" \
  --argjson streams "$N" \
  --argjson per_stream_mbps "$per_mb" \
  --argjson total_mbps "$total_mb" \
  --arg verdict "$verdict" \
  '{url: $url, streams: $streams, per_stream_mbps: $per_stream_mbps,
    total_mbps: $total_mbps, verdict: $verdict}'
