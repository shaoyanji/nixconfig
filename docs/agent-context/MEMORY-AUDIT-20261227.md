# Memory system audit — 2026-12-27 (Phase 0)

Status: KNOWN measurements unless marked inferred. No code changes in this phase.
Reproduce: `task agents:xs:list LIVE=1`, `nix eval --json .#memoryLayers`,
`python3 modules/scripts/qdrant-fleet.py status`,
`python3 ~/.hermes/cache/scratch/golden-build.py`,
`python3 ~/.hermes/cache/scratch/baseline-eval.py`,
`python3 ~/.hermes/cache/scratch/weak-eval.py ~/.hermes/cache/scratch/baseline-eval.json 3 30`.

## Store inventory (measured on delphi, 2026-12-27)

| Store | Holds | Write path | Read path | Freshness | Authority | Failure mode | Cost |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| xs turns | 200 visible events (2026-12-27 04:25–21:41 UTC), 73 distinct subjects | `task agents:xs:post` | `task agents:xs:list` → `/v1/events` | newest per subject = live | single memory bus | HTTP read model hard-caps `scanned=200`; `limit=500` and `offset=200` ignored; older events only in `/var/lib/xs-agent-turns` (root) | ~0 |
| notes (`agent.notes`) | 373 design notes (489 KB, `lib/agent-notes/notes.json`, pin `644426ae`, generated 2026-12-26) | `task ops:notes:add` (xs topic) | `task ops:notes:near`, `ops:notes:lineage` | daily snapshot | design intent, never event memory | snapshot drift vs live xs topic | ~0 |
| qdrant-fleet | 27,205 points: email archive (majority), vault zettels (`note:`, 302 state refs), nixconfig docs (`nixconfig:`, 141 state refs) | `qdrant-fleet.py sync` (content hash) | `qdrant-fleet.py ask` | incremental | index only | 384d MiniLM cloud inference; no xs turns, design notes or git commits indexed; cloud dependency | 0 (free tier) |
| kg | `.#knowledgeGraph` structural edges | nix evaluation | `task ops:kg:*` | commit-time | structure only | no prose or events | ~0 |
| qmd | prose index over docs + code | — | `qmd` | — | search hits | **MISSING** on delphi (`command -v qmd` fails) | n/a |
| vault | Obsidian-Git-Sync zettels | read-only | path `/Volumes/data/Obsidian-Git-Sync` | — | personal prose | **ABSENT** on delphi | n/a |
| deep consult | mem0 + supermemory REST | read-only | keys in `~/.config/hermes/hermes.env` | — | advisory | unverified reachability this phase | — |
| ai-memory | wiki + SQLite :49374 | read-only | HTTP :49374 | — | none | **DOWN** (`http=000`, cold start) | n/a |
| boot files | `~/.hermes/{USER,MEMORY,SOUL}.md` = 1163/4372/745 B | home-manager | session priming | drift vs repo | none | priming, not a lane | ~6 KB/turn |
| session_search | `~/.hermes/state.db` (2.0 GB), `messages_fts` + trigram FTS5 | Hermes runtime | `session_search` tool | live | conversation history | local to delphi, not peer-visible | 0 |

Additional measured drift: `jev-decide` is **MISSING** on delphi (`MEMORY.md` claims `~/.local/bin/jev-decide`), while `agy`, `devin`, `freebuff` are present. Frieren's `~/.hermes/config.yaml` now pins `qwen/qwen4-35b-a3b-uncensored:free` (operator applied the infron correction).

## Golden set and baseline (KNOWN)

320 questions from real sources (`~/.hermes/cache/scratch/golden-240.jsonl`): 200 xs turns, 80 design notes, 40 nixconfig commits. Every row has known answer + exact source id + salient query key. Baseline retrieval (keyed query, top-10):

| Store | r@1 | r@3 | r@5 | r@10 | mean latency | mean out tokens |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| xs lexical | 0.2250 | 0.4688 | 0.5625 | 0.6219 | 1.48 ms | 32.2 |
| notes lexical | 0.2469 | 0.2500 | 0.2500 | 0.2500 | 2.86 ms | 3.9 |
| qdrant vectors | 0.0000 | 0.0000 | 0.0000 | 0.0000 | 200.88 ms | 179.1 |
| session FTS5 | 0.0000 | 0.0000 | 0.0000 | 0.0000 | 0.15 ms | 12.0 |
| naive RRF fusion | 0.3719 | 0.6000 | 0.7094 | 0.8125 | — | — |

Per-kind: xs lexical r@10=0.995 on xs questions but r@1=0.360 (no recency/supersession ranking); notes lexical r@1=0.988 on note questions; qdrant and session FTS score 0 on every kind because none of the three source classes is indexed there. Stratified 50-question content overlap ≥0.5: xs 20/50, notes 21/50, qdrant 0/50.

Weak model (`upstage/solar-mini-4-5:free`, Nous OAuth, cost=0) on 30 stratified questions with top-3 fused context: **accuracy 0.50** (xs 0.5, note 1.0, git 0.0), 7,186 prompt + 2,320 completion tokens, 1,412.4 ms mean latency.

## Findings that shape Phase 1

1. The bus is real but horizon-capped at 200 events; recency/supersession is not implemented, so newest-turn-wins is manual.
2. Qdrant is an email/zettel/doc index, not a fleet-memory index; it must be extended with xs/design-note payloads and authority tiers before fusion can help.
3. Git history is unrepresented in every retriever — commit questions score 0.
4. Lexical exact-key lookup already beats vectors by a wide margin; fusion must preserve exact-id priority rather than dilute it.
5. Weak-model failure is concentrated on xs state ambiguity and git provenance, not note lookup.

## What was NOT run

- mem0/supermemory and kg retrieval were not scored on the golden set.
- Full-question (unkeyed) natural-language queries were not scored; all baseline queries used the salient key a rigid interface would extract.
- A2A caller scoping and cross-host sync were not measured in Phase 0.
