# Memory hygiene — Phase 2 (2026-12-27)

Status: KNOWN measurements on 200 visible xs turns + 373 design notes.
Interface: `task ops:memory:hygiene OUT=<path>` → `modules/scripts/fleet-memory-hygiene.py`.
Always dry-run; `APPLY=1` is refused with exit 2. Marks, never deletes.

## Dry-run report (2026-12-27 22:08 UTC)

- Supersession edges: **134** (xs newest-turn-per-subject + 7 explicit note
  `supersedes` links). Older turns keep `superseded_by` and get a 0.5 penalty
  in `fleet-memory`; retrieval explains the chain instead of hiding it.
- Contradictions: **11**, all `xs_outcome_flip` (`done`↔`blocked`/`failed` on
  consecutive turns of the same subject); 0 `note_status_conflict`. Example:
  `nixconfig:a2a-recheck-1227` flipped `blocked` 20:52 → `done` 21:00 after
  DNS pin `1dcedb97` landed. Mark-only; no rewrite of history.
- Distillation clusters: **33** subjects with ≥3 turns (top:
  `nixconfig:panes-roster-drift-1227` 5 turns / 1,245 input chars,
  `nixconfig:agents-session-down-1227` 4 / 1,146). Distilled entries carry
  pointers to every original and authority `distilled` — originals win on
  conflict, so distillation is a compaction cache, not a new authority.
- Decay/TTL: event 14d (200 live), ephemeral 2d (5 expired), decision 180d
  (259 live), procedure 365d (44 live), open 90d (64 live), preference 0 =
  permanent (1 live). **5** rows would expire; 0 pruned.

## Weak-model write policy (proposal)

`memory.write_approval` stays on. The weak default model (`upstage/solar-mini-4-5:free`):

- **May write alone:** one xs turn per subject via `task agents:xs:post` with
  `SUBJECT=<repo>:<task-id>`, `ACTION=` stating measured evidence, `RATIONALE=`
  carrying continuation, `OUTCOME=done|in_progress|blocked|failed`; one
  `task ops:notes:add` design note only when explicitly asked.
- **Needs approval:** `task ops:notes:add` that contradicts a DELIVERED note;
  any TTL prune or distillation apply; any write to `modules/secrets`,
  `~/.hermes/MEMORY.md`, `USER.md`, `SOUL.md`, or a peer's config; any A2A
  broadcast to more than the addressed peer.
- **Must never write:** secrets, tokens, credentials, connection strings,
  private keys, or unverified claims stated as facts; `~/.hermes/handoff*.md`
  or `~/.agents/handoffs/*` (fails `checks:hermes`); bulk email or vault notes
  as event memory; anything that presents a distilled or advisory index hit as
  authority over a live xs turn.
- **Read-first rule:** `task agents:xs:list LIVE=1` before mutating shared
  work, then `task ops:memory:ask Q=<key>`; write xs last.

## Gates

`checks:fleet-memory-hygiene:test` (4 cases), `checks:tests:orphaned`,
`checks:tasks`, `checks:prose`, `checks:inventory:compiled`,
`alejandra --check flake/check-inventory.nix`: all rc 0.

## Reproduce

`task ops:memory:hygiene`, `bash tests/fleet-memory-hygiene/run.sh`.
