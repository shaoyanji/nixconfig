# Shared memory, observability and maintenance — Phases 4–5 (2026-12-27)

Status: KNOWN measurements. Operator decision: the weak default model holds the
line and keeps budget in line; freebuff in a tmux pane is the handoff.

## Scoping (Phase 4)

| Scope | Contents | Authority | Transport |
| :--- | :--- | :--- | :--- |
| fleet-shared | xs turns (`/v1/events:8449`), design notes (`lib/agent-notes/notes.json`), git history, repo docs | xs bus newest-per-subject | tailnet :8449 + repo |
| host-local | local `session_search` FTS5 (`~/.hermes/state.db`), boot priming (`~/.hermes/*.md`) | none (priming / history) | local only |
| peer-private | A2A DM context and per-peer pair tokens (`A2A_PAIR_TOKEN_FRIEREN_DELPHI`) | peer identity | A2A :8475 |

`SCOPE=peer-private` returns `results: []` and never touches shared stores;
`HOST=<name>` filters rows to `fleet` or the named host. Every result carries
`host`, `authority`, `ts`, `live` and `superseded_by`.

## Sync, conflict rules and rebuild proof (KNOWN)

- xs is the bus; Qdrant is an index rebuilt from sources, never an authority.
- Local BM25 rebuild from scratch (`STATS=1`): 5,773 docs (200 xs, 373 notes,
  4,000 git, 1,200 docs) in **700.8 ms** on delphi; **2,670.2 ms** on frieren
  with identical counts and identical top hit `note:agent-contract` /
  `CONFIDENCE=high` (cross-host parity proven by running the same module on
  frieren with its checkout).
- Qdrant bounded rebuild path (`sync --source nixconfig`, incremental by content
  hash): **5.536 s**, `synced 43 / unchanged 33 / removed 74 / points_written
  245`, status green at 26,946 points. Payload indexes extended to 9 fields.
- Conflict rule: newest live xs turn per subject wins; `live=False` rows get
  `superseded_by` and a 0.5 penalty; contradictions are marked, never deleted;
  distilled entries are advisory and lose to originals.

## Privacy tiers

1. **Never to cloud vector inference:** xs event memory, credentials, secrets,
   peer-private A2A DMs. `redact()` masks `sk-`, `Bearer`, postgres URIs,
   GitHub/AWS token shapes, private-key headers and `password|token|secret=`
   values in every emitted title/snippet. Query logs store only a 16-hex sha256
   of the key, never the raw query or result text.
2. **May go to Qdrant Cloud (free tier):** nixconfig docs, public skill docs,
   vault zettels and the existing email archive (sensitive; treat as read-only
   index, never as repo authority). Email archive content is not copied into xs.
3. **Tailnet only:** xs bus, design notes, A2A peer exchange.

## Observability (Phase 5)

`LOG=1` is on in `ops:memory:resolve`, appending one compact JSON line per
query to `~/.local/state/fleet-memory/query-log.jsonl`: timestamp, hashed key,
scope, host, k, degraded flag, confidence, ms, sources hit, result ids.
`task ops:memory:report` prints hit rate, stale-answer incidents, degraded
count, mean ms and cost per answer (0 on the free route; freebuff pane cost is
outside this log). No writes.

## Maintenance tasks (dry-run default, bounded output)

- `ops:memory:reindex` — `STATS=1` rebuild proof
- `ops:memory:distill` — hygiene dry-run (supersession, distillation, decay)
- `ops:memory:contradictions` — contradictions only (`MODE=contradictions`)
- `ops:memory:regression` — `checks:fleet-memory:test` + `checks:fleet-memory-hygiene:test`
- Weekly self-report: `ops:memory:report`. **Scheduled**: cron job
`fleet-memory-weekly` (`c824372447dd`, `every monday 9am` Europe/Berlin,
`no_agent`, `deliver: local`, script `~/.hermes/scripts/fleet-memory-weekly.sh`
→ `scripts/task/fleet-memory-weekly.sh` in repo). Next fire 2026-12-28 09:00 CET;
the digest runs report, contradictions, regression and drills with zero LLM cost.

## Failure drills (KNOWN, `task ops:memory:drills`)

- Qdrant down (`NO_QDRANT=1`): `degraded: true`, top hit still
  `note:agent-contract` from local lexical.
- xs shim down (`AGENT_TURNS_TOKEN=short`): `xs: 0`, 5,573 remaining docs
  (373 notes, 4,000 git, 1,200 docs), rebuild 138.4 ms; no event memory
  fabricated from priming.
- supermemory/mem0 down (keys unset) and `CONFIDENCE=none` on an unknown key:
  zero rows emitted, no hallucination; peer-private scope returns empty.

## Gates

`checks:fleet-memory:test` (9 cases), `checks:fleet-memory-hygiene:test` (4),
`checks:tests:orphaned`, `checks:tasks`, `checks:prose`,
`checks:inventory:compiled`, `alejandra --check flake/check-inventory.nix`:
all rc 0.

## Reproduce

`task ops:memory:reindex`, `task ops:memory:report`, `task ops:memory:drills`,
`task ops:memory:resolve Q=agent-contract`, `task ops:memory:hygiene`,
`python3 modules/scripts/qdrant-fleet.py sync --source nixconfig`.
