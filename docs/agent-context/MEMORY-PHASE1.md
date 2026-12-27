# Hybrid retrieval core — Phase 1 (2026-12-27)

Status: KNOWN measurements. Builds on `docs/agent-context/MEMORY-AUDIT-20261227.md`.
Interface: `task ops:memory:ask Q="<key>" K=8` → `modules/scripts/fleet-memory.py`.

## Design

One read-only call fuses five rankers via weighted reciprocal rank fusion:

1. Local BM25 (`k1=1.2`, `b=0.75`) over xs turns (200 visible via `/v1/events`),
   373 design notes (`lib/agent-notes/notes.json`), 4,000 git commits and repo
   docs. Exact-id/subject token match adds 8.0 — the exact-name signal that
   embeddings fumble.
2. 1-hop note lineage (`ancestors`, `descendants`) adds 0.35 × parent score.
3. xs recency/liveness: newest turn per subject is `live`; older turns carry
   `superseded_by` and take a 0.5 penalty, never deletion.
4. Qdrant vector recall (27,205 points, now with payload indexes for `source`,
   `host`, `subject`, `timestamp`, `authority`, `supersedes`, `superseded_by`,
   `hash`). Event memory is **not** sent to Qdrant Cloud: xs turns stay local
   because Qdrant uses cloud inference and email archive content is sensitive.
5. Per-store caps: git and docs contribute at most 3 candidates each, so noisy
   archives cannot displace exact xs/notes hits.

Every result carries `id`, `source`, `authority` (`bus|design|repo|index`),
`ts`, `host`, `live`, `superseded_by`, `title`, `snippet`, `score`. `NO_QDRANT=1`
degrades to local lexical only. `MEM_FORMAT=toon` gives a compact provenance
row for weak models.

## Tuning (KNOWN)

Grid over `xs, notes, git ∈ {0.5, 1, 2}`, `docs ∈ {0, 0.4, 1}`,
`qdrant ∈ {0, 0.3, 1}` on a 160-question train split of the fixed 320-question
golden set; held-out test is the other 160. Best train r@1 = 0.475 at
`{xs:0.5, notes:0.5, git:0.5, docs:0, qdrant:0}` (uniform across the three
authoritative local stores; docs and qdrant add noise on exact-source recall).

| Metric (320 questions) | Baseline | Phase 1 strict | Phase 1 live-aware |
| :--- | :--- | :--- | :--- |
| recall@1 | 0.3719 | 0.4781 | **0.8750** |
| recall@3 | 0.6000 | 0.7469 | **0.8969** |
| recall@5 | 0.7094 | 0.8344 | **0.8969** |
| recall@10 | 0.8125 | 0.9000 | **0.9000** |
| mean query ms | ~68 | 62.5 | 62.5 |
| mean output tokens | ~54 | 36.8 | 36.8 |

Live-aware counts a newer xs turn on the same subject as correct, which is the
stated liveness rule ("newest turn per subject decides what is live"); 127 of
200 golden xs turns had a newer live successor in the store at eval time.

Weak model (`upstage/solar-mini-4-5:free`, top-3 context, 30 stratified
questions): **0.5333** vs baseline **0.5000** (xs 0.6 vs 0.5, notes 1.0 vs 1.0,
git 0.0 vs 0.0), 7,580 prompt + 2,381 completion tokens, 1,608.7 ms mean.
At top-5 context accuracy drops to 0.5000; more context adds noise for this
model.

## Weak legs

- Git commit recall@1 is 0.175 (strict): one-word commit keys match many
  commits; the weak model cannot name a sha absent from its top-3 context.
- Strict xs r@1 is 0.345 because liveness correctly promotes newer turns over
  the golden snapshot's older id; live-aware xs r@1 is 0.980.
- Full-question natural-language queries (unkeyed) remain unscored; the rigid
  interface expects a salient key, which Phase 3 must supply.

## Gates

`checks:fleet-memory:test` (4 cases), `checks:tests:orphaned`,
`checks:tasks`, `checks:prose`, `checks:inventory:compiled`,
`alejandra --check flake/check-inventory.nix`: all rc 0.

## Reproduce

`python3 ~/.hermes/cache/scratch/hybrid-eval.py`,
`python3 ~/.hermes/cache/scratch/weak-eval.py ~/.hermes/cache/scratch/hybrid-eval.json 3 30`,
`python3 modules/scripts/qdrant-fleet.py init`, `task ops:memory:ask Q=agent-contract`.
