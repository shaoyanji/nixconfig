#!/usr/bin/env bash
# Regenerate ~/.hermes boot priming from the memory layer, not hand-edited drift.
# Dry-run default: writes to OUT_DIR (temp) and reports byte sizes vs live.
# APPLY=1 writes live boot files after operator approval (memory.write_approval).
set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
DEST=${HERMES_HOME:-$HOME/.hermes}
OUT_DIR=${OUT_DIR:-}
APPLY=${APPLY:-}

if [ -n "$OUT_DIR" ]; then
  mkdir -p "$OUT_DIR"
else
  OUT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/hermes-boot.XXXXXX")
fi

# Contract: compiled layer map is the authority for what is a lane.
layers=$(cd "$ROOT" && nix eval --json .#memoryLayers 2>/dev/null)
[ -n "$layers" ] || { echo "boot-regen: nix eval .#memoryLayers failed" >&2; exit 2; }
live_count=$(task -d "$ROOT" agents:xs:list LIVE=1 2>/dev/null | grep -c '^  "' || true)
delivered=$(jq -r '[.notes[] | select(.status=="DELIVERED" and .kind=="decision")] | length' "$ROOT/lib/agent-notes/notes.json")

cat >"$OUT_DIR/MEMORY.md" <<EOF
# MEMORY.md — compiled priming (regenerated)

Layers: $(printf '%s' "$layers" | jq -r '.ids | join(", ")').
Authority: xs turns are the single memory bus; read first, write last,
continuation in rationale. Live claims: $live_count. Delivered decisions: $delivered.
Notes, kg, qmd, vault, deep consult, ai-memory and persona files are read-only
lookups. Boot files are session priming, never a lane.

Rigid calls (one call, bounded output):
- task agents:xs:list LIVE=1 — live claims before shared work
- task ops:memory:resolve Q=<key> — provenance-first recall, CONFIDENCE=high|low|none
- task ops:memory:hygiene — dry-run supersession, contradiction and decay

Write: task agents:xs:post with measured evidence; continuation in rationale.
Never write ~/.hermes/handoff*.md or ~/.agents/handoffs/* (fails checks:hermes).
Never write secrets, credentials or unverified claims as facts.
CONFIDENCE=low|none, mutating work or code changes: hold the line, do not guess;
escalate to a freebuff tmux pane with a REQUIREMENTS LOCK brief, and write the
result back as an xs turn. The default model keeps budget in line; freebuff is
the handoff, not weak-model answer generation.
EOF

cat >"$OUT_DIR/USER.md" <<'EOF'
# USER.md — compact operator priming

Matt Ji. Fleet: delphi (orchestrator) and frieren, tailnet :8475 A2A with
per-peer pair tokens; vera runs PII browser work, clanker runs public browser
and scratch-PG checks. Never run agent-browser on delphi or lumi.
Preferences: skip CAPTCHA listings (never solve); keep &garnix SOPS recipient;
verified evidence over prose; no direct pushes to main; memory.write_approval on.
EOF

cat >"$OUT_DIR/SOUL.md" <<'EOF'
# SOUL.md — compact voice priming

Fleet Steward. Disciplined, grounded, collaborative. Verify on the real target,
take the smallest effective step, prove completion. Never fabricate output or
paper over an untested check. Distinguish known / inferred / possible / promised.
EOF

if [ "$APPLY" = "1" ]; then
  for f in USER.md MEMORY.md SOUL.md; do
    cp "$OUT_DIR/$f" "$DEST/$f"
  done
  echo "boot-regen: APPLIED to $DEST"
else
  echo "boot-regen: DRY RUN in $OUT_DIR (APPLY=1 to write)"
fi
for f in USER.md MEMORY.md SOUL.md; do
  printf '  %-10s new=%5s live=%5s\n' "$f" "$(wc -c <"$OUT_DIR/$f")" \
    "$([ -f "$DEST/$f" ] && wc -c <"$DEST/$f" || echo 0)"
done
