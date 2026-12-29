# Skill audit — 2026-12-28

Phase 3B of the harness tidy. Read-only audit of every skill the agent sees, one
row per skill, with the trigger, the output bound and the test or the recorded
reason there is none. No skill body was edited in this pass: the prose budget in
`flake/prose-budget.nix` counts body lines exactly, and that file is outside this
lane. Findings that need an edit are named below with their owner.

## Live set

The compiled index is the skill list the agent gets:

```bash
nix eval --json .#agentSkills.skills | jq -r 'keys[]'   # 19 names
```

Thirteen come from `.agents/skills/` and six from `modules/user/ai/skills/`.
The agent also sees one host-local skill, `agent-pane-orchestration`, that is
not in the repo. The host trees `~/.agents/skills` and `~/.hermes/skills` carry
older entries too; see Retired below.

Gates for the set: `task ops:skills:check` (schema, Truth line, cited paths) and
`task checks:skills:mirror` (a skill table must not restate a task `desc`). Both
pass today. [[flake/policies.nix#skills-cite-truth]]

## Repo skills

| Skill | Trigger (from description) | Bounded output | Test or recorded reason | Verdict |
| :--- | :--- | :--- | :--- | :--- |
| agent-browser | Headless Chrome automation through the agent-browser CLI | One snapshot, ref or file per call; every call has a time bound | `tests/clanker-browser/session.sh` (form fill, DOM check, PNG); `scripts/task/cv-links-check.sh` | keep |
| atuin | Finish atuin sync on one fleet host | Six-line verdict block plus an exit code table | `task agents:atuin:audit`; `--expect` count check | keep, temp by design; delete when the audit reports the fleet count everywhere |
| calendar | Google, vdirsyncer and khal token work; Cal.com bookings | `verify` prints sync result and skipped items; writes stop until `YES=1` | `task checks:gcal`, `task checks:caldav` | keep |
| checks | Validation, Nix lint, sops drift, repo health | Each gate is one pass/fail line; this page is the routing | The gates it lists are the test (`task checks:quick`, `task check:verify`); `check:verify` keeps the table and tasks in sync | keep |
| cpg | One client for text, image, four-lane round and picture book | One answer, one PNG, one graded winner or one book dir; prompt cap 15,000 chars | `task agents:review:gate DRY=1`; `bash scripts/task/cpg-loop.sh --check-command 'rm -rf /'` | keep |
| google-drive | rclone OAuth handshake or quota check on any host | `verify` prints quota and top-level dirs; one URL on `auth` | `scripts/drive-auth.sh verify` | keep |
| jevdecide | A decision that repeats and needs an audit trail | One JSON label plus exit 0, 2 or 1; no prose | `jev-decide decide --dry-run`; `jev-decide setup` (key presence only) | keep |
| nix-module-sandboxing | A hardened service writes files or runs a CLI | One probe command and its exit status | No automated test: the procedure is host config, and the `systemd-run` probe is its own check | keep, reason recorded |
| paradrop | Encrypted large-file drop to private GitHub repos | One payload id; `push`/`rm` print a plan under `--dry-run` | `gh paradrop push ./file --dry-run`; `gh paradrop rm <id> --dry-run` | keep, network test by design |
| router | A new request that needs a playbook first | One label, one playbook, one gate | Rule table plus `jev-decide classify`; the label set is gated by [[flake/policies.nix#router-labels-are-routed]] | keep |
| stt | Transcribe an audio file, local or on eisen | Transcript on stdout, diagnostics on stderr | `scripts/stt.sh clip.m4a` against a known clip; `voice-loop roundtrip` covers the loop | keep |
| voice-loop | Say text, hear audio, or prove the whole chain | WAV file, transcript, or a pass/fail on word overlap | `scripts/voice-loop.sh roundtrip "..."` exits 1 when the loop does not close | keep; needs eisen up |
| xs-turns | Read or write the turn and note bus before and after shared work | One turn or one note per call; list output is bounded by `LIMIT=` | `task checks:notes` | keep |

## Runtime skills (owned by the runtime tree)

These live in `modules/user/ai/skills/`. Audited here; not edited by this lane
because the ownership rule for this phase names `.agents/skills/` only.

| Skill | Trigger | Bounded output | Test or recorded reason | Verdict |
| :--- | :--- | :--- | :--- | :--- |
| jev-ultrafast | Low-latency browser steps on Windows Chrome from WSL2 | One step or one extraction per call | `npm --prefix ~/.agents/skills/jev-ultrafast test` (`smoke_test.mjs`) | keep |
| nix-preflight-editor | Edit a Nix file with a syntax preflight | One parse verdict per file | `scripts/nix-preflight.sh verify <file.nix>` | keep |
| simplex-admin | SimpleX daemon and agent messaging administration | One JSON-RPC result or one message | No offline test; needs a live daemon. The script is the only path | keep, reason recorded |
| system-triage-decision | Calibrated triage with a confidence gate | One tier and one route per row | No unit test: thresholds come from the live model. A low score always asks for a re-measure | keep, reason recorded |
| wiki-decision-recommend | Offline Kiwix recommendation | A ranked list under a confidence gate | No unit test: needs the local Kiwix host and models | keep, reason recorded |
| wsl-browser-controller | Inspect or drive Windows browser tabs from WSL2 | One tab list or one action | `scripts/wsl-browser.sh` against a live Windows session; no offline test | keep, reason recorded |

## Host-local skill

`agent-pane-orchestration` is a local file under `~/.agents/skills`, not in the
repo and not in the compiled index. Trigger and output are clear, but its hard
rules forbid `tmux send-keys` while its "Original skill content" section
describes send-keys as the method, and it ends on no `Truth:` line. It needs
repair by the pane lane: keep one method (briefs into the composer), delete the
old section, and add a `Truth:` line. Recorded here as an open repair, not
edited from this lane.

## Retired and stale entries (host state)

These are live files on this host, not part of the repo, so they are recorded
and not deleted. Deleting a skill other people may still want back is a lane
decision, not a tidy-up.

- `~/.agents/skills`: 25 directories whose `SKILL.md` link points at a store
  path that no longer exists (broken link). Names include `antigravity`, `apps`,
  `bountystash`, `cron` helpers (`self-driving-cron`, `steward-cron`), `tmux-*`
  and `nixos-best-practices`. They are leftovers from older generations and are
  not in the compiled index. Retired by reason: broken link, no content to keep.
- `~/.hermes/skills`: 22 of 55 entries are broken the same way, and the remaining
  33 are an older skill library that the compiled index does not serve. Not
  touched: the hermes lane owns that tree.

A host-lane cleanup can remove broken links with no content loss. Do not remove
the 33 readable legacy skills without the operator: some carry history the
compiled set does not.

## Verify

```bash
nix eval --json .#agentSkills.skills | jq -r 'keys[]'
task ops:skills:check
task checks:skills:mirror
```

No skill row above is missing a trigger or an output bound. Most rows name a
runnable test or dry-run. Four runtime skills and `nix-module-sandboxing` record
the reason they have none: the check needs a live host or a service that a dry
run cannot prove. One skill needs repair by its owner
(`agent-pane-orchestration`); the runtime tree has no per-skill `Truth:` check,
and adding one is a runtime-tree change, not this lane.
