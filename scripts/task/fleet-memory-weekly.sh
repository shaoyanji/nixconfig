#!/usr/bin/env bash
# Weekly fleet-memory maintenance digest (dry-run, bounded, no LLM).
# Cron script-only job: prints self-report, contradictions, regression and drills.
set -euo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

echo "=== memory report ==="
task ops:memory:report
echo "=== contradictions (dry-run) ==="
task ops:memory:contradictions | head -c 1200
echo
echo "=== regression ==="
task ops:memory:regression
echo "=== drills ==="
task ops:memory:drills
echo "=== boot drift (dry-run) ==="
task ops:memory:boot:check | tail -4
echo "=== harness drills ==="
task ops:harness:drills
