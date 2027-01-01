#!/usr/bin/env bash
# Regression fixture for modules/scripts/fleet-memory.py (ops:memory:ask core).
# Offline: short AGENT_TURNS_TOKEN disables xs reads and NO_QDRANT=1 disables
# vector recall. Proves exact-key BM25 priority, provenance fields, bounded K,
# toon output and the Q= requirement. No tailnet, token or secret needed.
set -euo pipefail

here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(CDPATH='' cd -- "$here/../.." && pwd)
script=$repo/modules/scripts/fleet-memory.py
[ -f "$script" ] || { echo "fleet-memory-test: $script missing" >&2; exit 2; }
command -v jq >/dev/null || { echo "fleet-memory-test: jq required" >&2; exit 2; }

export FLEET_MEMORY_ROOT="$repo" AGENT_TURNS_TOKEN=short NO_QDRANT=1

out=$(Q=agent-contract K=3 python3 "$script")
echo "$out" | jq -e '
  .degraded == true and (.results | length) == 3
  and .results[0].id == "note:agent-contract"
  and .results[0].authority == "design"
  and .results[0].source == "notes"
  and (.results[0].ts | type) == "string"
  and (.results[0].score | type) == "number"
' >/dev/null || { echo "fleet-memory-test: provenance or ranking failed" >&2; exit 1; }

toon=$(Q=agent-contract K=3 FORMAT=toon python3 "$script")
[ "$(printf '%s\n' "$toon" | wc -l)" -eq 3 ] || { echo "fleet-memory-test: toon row count" >&2; exit 1; }
printf '%s\n' "$toon" | grep -q '^notes|design|' || { echo "fleet-memory-test: toon provenance" >&2; exit 1; }

if python3 "$script" >/dev/null 2>&1; then
  echo "fleet-memory-test: missing Q= must exit 2" >&2; exit 1
fi

brief=$(Q=agent-contract K=5 FORMAT=brief python3 "$script")
printf '%s\n' "$brief" | head -1 | grep -q '^CONFIDENCE=high ' || { echo "fleet-memory-test: brief high" >&2; exit 1; }
none=$(Q=zzzz-nonexistent-fleet-key K=5 FORMAT=brief python3 "$script")
[ "$(printf '%s\n' "$none" | wc -l)" -eq 1 ] && printf '%s\n' "$none" | grep -q '^CONFIDENCE=none ' \
  || { echo "fleet-memory-test: brief none must emit zero rows" >&2; exit 1; }

peer=$(SCOPE=peer-private Q=agent-contract python3 "$script")
echo "$peer" | jq -e '.scope == "peer-private" and (.results | length) == 0' >/dev/null \
  || { echo "fleet-memory-test: peer-private scope" >&2; exit 1; }
STATS=1 python3 "$script" | jq -e '.docs > 0 and (.by_store.xs == 0) and (.rebuild_ms | type) == "number"' >/dev/null \
  || { echo "fleet-memory-test: stats rebuild" >&2; exit 1; }
Q=agent-contract K=3 python3 "$script" | jq -e '.degraded == true' >/dev/null \
  || { echo "fleet-memory-test: degraded flag" >&2; exit 1; }

echo "fleet-memory-test: ok (9 cases)"
