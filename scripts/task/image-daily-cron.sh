#!/usr/bin/env bash
# image-daily-cron.sh — one bulk batch, autonomous. Trigger once, check xs ledger later.
# Delegates to halibel-batch.sh: rate-limit, 429/502 retries (120s), 90s between
# plates, 20-plate default chunk, publish, xs turn — all inside halibel-batch.sh.
# No agent in the loop.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
prompt=${1:-}
count=${2:-20}
lane=${3:-wall/$(date +%Y-%m-%d)}

[ -n "$prompt" ] || { echo "image-daily-cron: usage: image-daily-cron.sh <prompt> <count> [lane]" >&2; exit 2; }

bash /home/devji/.hermes/scripts/halibel-batch.sh "$prompt" "$count" "$lane"
