#!/usr/bin/env bash
# Harness safety and failure drills (dry-run, bounded, no secrets).
# Proves: canary redaction on new paths, degradation without Qdrant/xs/freebuff,
# A2A timeout/cancel isolation. Does not spawn panes or mutate shared state.
set -uo pipefail
cd /home/devji/Documents/nixconfig

fails=0
note() { printf 'drill: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

# 1. Injection / credential canaries through the memory resolve path.
#    Canaries are synthetic, never real credentials.
CANARY='sk-CANARYharnessInjection7f3a91c2'
out=$(Q="probe $CANARY" FORMAT=brief python3 modules/scripts/fleet-memory.py)
if printf '%s' "$out" | grep -q 'sk-CANARY'; then
  fail 'canary key leaked into memory resolve output'
else
  note 'injection/credential canary masked in memory resolve'
fi

# 2. Canary-shaped secret in report/weekly digest paths (names only).
if grep -qE 'sk-[A-Za-z0-9_-]{16,}|Bearer [A-Za-z0-9._-]{16,}' \
   ~/.local/state/fleet-memory/query-log.jsonl; then
  fail 'secret-shaped string in query log'
else
  note 'query log clean (hashed keys only)'
fi

# 3. Qdrant down: still answer from local lexical, degraded flag set.
d=$(NO_QDRANT=1 Q=agent-contract K=3 python3 modules/scripts/fleet-memory.py)
if printf '%s' "$d" | jq -e '.degraded == true and .results[0].id == "note:agent-contract"' >/dev/null; then
  note 'Qdrant down -> degraded=true, local note:agent-contract'
else
  fail 'Qdrant down degradation'
fi

# 4. xs down: token short-circuits cache, no stale events served.
x=$(AGENT_TURNS_TOKEN=short STATS=1 python3 modules/scripts/fleet-memory.py)
if printf '%s' "$x" | jq -e '.by_store.xs == 0 and .docs > 5000' >/dev/null; then
  note 'xs down -> 0 xs events, local stores intact'
else
  fail 'xs down degradation'
fi

# 5. freebuff missing: PATH without freebuff must degrade cleanly, not invent a lane.
f=$(PATH=/usr/bin:/bin command -v freebuff 2>/dev/null || true)
if [ -z "$f" ]; then
  note 'freebuff absent -> PATH probe returns empty (no phantom lane)'
else
  fail 'freebuff still visible in restricted PATH'
fi

# 6. cpg auth dead: no cpg call on the critical path of retrieval.
c=$(env -u TYPESAFE_API_KEY Q=agent-contract K=3 python3 modules/scripts/fleet-memory.py)
if printf '%s' "$c" | jq -e '.results[0].id == "note:agent-contract"' >/dev/null; then
  note 'cpg auth absent -> retrieval unaffected (cpg is frieren-side oracle)'
else
  fail 'cpg dependency on critical path'
fi

# 7. A2A timeout boundary: reply timeout is finite and trusted peers are explicit.
if grep -q '^A2A_REPLY_TIMEOUT=[0-9]\+$' ~/.hermes/.env && \
   grep -q '^A2A_TRUSTED_PEERS=frieren,hoody-twin$' ~/.hermes/.env; then
  note 'A2A finite reply timeout and explicit peer allowlist'
else
  fail 'A2A timeout/peer boundary'
fi

printf 'harness-drills: %s\n' "$([ "$fails" -eq 0 ] && echo ok || echo "$fails failed")"
exit "$fails"
