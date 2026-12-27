# Weak-model affordances and handoff eval — Phase 3 (2026-12-27)

Status: **STOPPED — eval does not beat baseline.** Known measurements below.
Do not build Phases 4–6 on this handoff layer until the weak model improves.

## Artifacts

- `task ops:memory:resolve Q="<key>"` → `fleet-memory.py` `FORMAT=brief`,
  `K=5`: `CONFIDENCE=high|low|none` plus at most five provenance rows with a
  120-char snippet on the top three; `none` emits zero rows.
- `task ops:memory:boot` → `scripts/task/hermes-boot-regenerate.sh`: dry-run
  regeneration of boot priming from `.#memoryLayers`, live xs count and
  delivered decisions. Dry-run sizes: USER 1163→419 B, MEMORY 4372→1105 B,
  SOUL 745→277 B (6,280→1,801 B, −71%). `APPLY=1` not run:
  `memory.write_approval` stays on; operator approval required.
- Live skills `fleet-memory-retrieval` and `fleet-memory-escalation`: rigid
  read order, authority tiers, freebuff-first / agy `-p` / devin escalation,
  REQUIREMENTS LOCK gate (`brief-lock-check.sh --preflight`), disjoint numeric
  ranges, `verify-done.sh` evidence gate, xs write-back.

## Handoff eval (KNOWN)

`upstage/solar-mini-4-5:free`, Nous OAuth, 160 max_tokens, exact-answer token
overlap ≥0.5. Reproduce with
`python3 ~/.hermes/cache/scratch/handoff-eval.py`.

| Run | n | accuracy | tokens (prompt+completion) | mean ms |
| :--- | :--- | :--- | :--- | :--- |
| Phase 0 baseline, golden30 top-3 | 30 | **0.5000** | 7,186 + 2,320 | 1,412 |
| Phase 1 full context, golden30 top-3 | 30 | **0.5333** | 7,580 + 2,381 | 1,609 |
| Phase 3 brief, golden30 | 30 | **0.1333** | 14,382 + 1,700 | 1,639 |
| fresh50 baseline context | 50 | 0.0000 | 15,767 + 150 | 1,138 |
| fresh50 brief | 50 | 0.0800 | 20,960 + 1,102 | 1,603 |

By kind (golden30 brief): xs 0.3, note 0.1, git 0.0. By kind (fresh50 brief):
git 0.033, note 0.15. First brief iteration without snippets scored 0.0000 on
golden30 and 0.0200 on fresh50; adding 120-char snippets lifted it to 0.1333
and 0.0800 but still far below baseline.

## Why it failed

1. Brief rows carry titles and 120-char snippets, not the measured claim. The
   weak model paraphrases or picks a `live=False` row instead of the live
   successor (example: `dsh-free-models` answered from the superseded row).
2. Confidence is a rank-gap heuristic, not a calibrated verifier: it reported
   `high` for exact keys even when the top result was the wrong note.
3. Prompt tokens nearly doubled (14,382 vs 7,186) because five brief rows plus
   the instruction outweighed three full context snippets; no token savings.
4. Git sha recall stays 0.0 on golden30: one-word commit keys are ambiguous,
   and the weak model declines (`NOT_FOUND`) or quotes the wrong id.

## Gate and next step

`checks:fleet-memory:test` (6 cases), `checks:tasks`, `checks:prose`,
`checks:inventory:compiled`: rc 0. The interface and skills are usable as
assistive lookup for stronger models, but the Phase 3 handoff criterion failed.
Next step before Phases 4–6: either (a) give the weak model a full compact
context (Phase 1 `MEM_FORMAT=json`, top-3) instead of the brief, or (b) move the
weak default model off `upstage/solar-mini-4-5:free` to a stronger free lane
and re-run this exact eval. Do not treat this layer as a handoff success.
