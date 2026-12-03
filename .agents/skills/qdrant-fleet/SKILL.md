---
name: qdrant-fleet
description: "Semantic memory over the fleet corpus — vault notes, nixconfig docs, email archive — on Qdrant Cloud free tier. qdrant-fleet sync/ask/status; cloud inference, so no embedding model ever runs locally."
version: 0.1.0
author: Shaoyan Ji (shaoyanji), Devin
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: [qdrant, semantic-search, embeddings, vault, email, memory]
    related_skills: [qmd, wikisearch, knowledge-base, mail-archive, master-toon]
---

# qdrant-fleet — semantic memory over the fleet's own corpus

One Qdrant Cloud free cluster, one collection (`fleet`, 384d cosine), three
sources: vault notes, nixconfig docs, the email archive. **Cloud inference does
the embedding inside the upsert/query request** (`sentence-transformers/
all-minilm-l6-v2`, free on free clusters) — there is no local embedding stack,
no qcloud CLI, no pip anything. The script is stdlib-python REST on purpose.

## Commands

```bash
qdrant-fleet status                 # points, sync state, per-source refs — start here
qdrant-fleet ask "question" [--source note|nixconfig|email] [--limit 5]
qdrant-fleet sync [--source …] [--limit N]   # incremental by content hash
qdrant-fleet init                   # collection + payload indexes (idempotent; done)
```

Truth: `modules/scripts/qdrant-fleet.py` in nixconfig (nix wrapper beside it).
Operational copy on **lumi, the corpus owner**: `~/.local/bin/qdrant-fleet`.
State per host: `~/.local/state/qdrant-fleet/state.json` — the OWNER state is
lumi's; a sync run anywhere else double-counts nothing (point ids are
content-independent uuid5s) but forks the incremental bookkeeping.

## Credentials — never a plaintext file

Chain: `$QDRANT_API_KEY`/`$QDRANT_URL` env → `/run/secrets/ai-services-shared-env`
(sops-nix plane) → `sops -d --extract '["ai-services-shared-env"]'`
in memory from `~/Documents/nixconfig/modules/secrets.yaml`. The last is what
runs on lumi: the host age key decrypts per-run, nothing is ever written down.
The keys landed in the plane 2026-12-03; a stale checkout that predates them
fails the extraction and says so.

## What a hit is worth — read this before citing one

A semantic hit is **extracted** evidence in the fleet lattice
(`flake/epistemics.nix`): a cosine match is a candidate for a relation, never a
proof — the same word can name two things, and a 0.4 score says nothing about
truth. `ops:claim:check` floors apply unchanged: resolve the hit (read the note,
the email, the doc) before it carries anything. Payload `ref` is the pointer
back to the source artifact — use it.

## Corpus and sync design

- **notes** — `~/vaults/personal/**/*.md` minus `_archive/`, `.obsidian/`,
  `publish/`; frontmatter and code blocks stripped, wikilinks flattened.
- **nixconfig** — `AGENTS.md`, `MANUAL.md`, `docs/*.md`, `.agents/skills/*/SKILL.md`.
- **emails** — the archive on delphi (`$EMAIL_ARCHIVE_API`, default tailnet
  8450): envelopes from `list-emails`, bodies one at a time from
  `message-body`. Newest first, `--limit` caps the run.
- Chunks are 200 words, capped at 8 per ref (the model truncates at 256
  tokens — longer chunks embed worse, not more). Edits re-upsert in place;
  vanished refs are deleted from the collection.

## Heavy runs — where they actually go

Embedding is server-side, so nothing is compute-heavy anywhere; what is heavy
in a first backfill is **volume**: ~13.7k archived emails, each a body fetch
plus inference batches (~an hour of network-bound API work). Vera gains
nothing — no CPU is spent locally — so do not pay the credential-copy cost of
putting secrets there. Run it in tmux on lumi (the corpus owner) and monitor
by point count, since python block-buffers a redirected log:

```bash
PYTHONUNBUFFERED=1 tmux new-session -d -s qdrant-backfill "~/.local/bin/qdrant-fleet sync --source email > ~/.local/state/qdrant-fleet/backfill.log 2>&1"
qdrant-fleet status   # watch points climb; state.json lands at the end
```

Incremental runs after the backfill are minutes at most.

**Weekly sync lives on vera** (since 2026-12-03): user timer
`qdrant-fleet-sync.timer` Sundays 04:30 +≤30min jitter, script at
`~/.local/bin/qdrant-fleet`, creds in `~/.config/qdrant-fleet/env` (0600) —
a deviation from secrets-are-encrypted, accepted because the key is
cluster-scoped to one rebuildable free-tier collection and vera has no sops
age key; enroll vera in `.sops.yaml` if that stops being acceptable. Vera
syncs `--source email` only (it reaches the atlas over the tailnet); notes
and docs still sync from lumi/delphi — point ids are content-independent
uuid5s, so the two state files never conflict and deletion is source-scoped.


## Free-tier truths (qdrant.tech/llms.txt, measured 2026-12-03)

- No backups, and the cluster is **suspended when idle** — a cold first query
  can be slow or flap; the corpus rebuilds from source, so nothing is lost.
- Free inference models run **in the US** even though the cluster is
  eu-central-1. Notes and mail cross the Atlantic for embedding. If that stops
  being acceptable: embed in the EU (or on eisen) and upsert raw vectors — the
  collection layout does not change.
- Strict mode rejects filters on unindexed fields; `source` and `date` are
  indexed at init. Never turn strict mode off.
- Vector size is fixed at creation. The older `obsidian-vault` collection
  (1536d, empty experiment) does NOT match the free model — it is unused.

## Kill criterion (inherited from `semantic-search` AGENTS.nix note)

This exists because BM25/qmd cannot answer "what did someone say / what did I
write about X" across email+notes+docs in one shot. If `ask` goes unused for a
month — measure by state file mtimes — the collection is a cost center with no
backup: say so and let it suspend.
