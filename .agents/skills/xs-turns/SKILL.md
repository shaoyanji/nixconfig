---
name: xs-turns
description: "Pick me before and after a turn that touches shared work: read the fleet turn log for a live claim, then post one resumable summary. Covers the token, the exact schema, subjects, reachability and the queue fallback."
version: 0.2.0
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['xs', 'agent-turns', 'coordination', 'delphi', 'tailnet', 'protocol']
    related_skills: ['agents', 'knowledge-base', 'prove-it-works']
---

# xs turns — read, then post one summary

The turn log is coordination state, not chat: one entry per agent turn, keyed by
`<repo>:<task-id>`, queryable before you start and after you land. It authorizes
nothing — a builder still does not merge unless a task says so.

Truth: `modules/services/agent-turns.nix`, `modules/services/agent-turns/shim/`, `hosts/delphi/configuration.nix`; protocol and store in `docs/agent-turns.md`.

## Before a turn: pull, then read

```bash
cd "${NIXCONFIG:-$HOME/Documents/nixconfig}" && git pull --ff-only
task agents:xs:list REPO=nixconfig LIMIT=20
task agents:xs:list SUBJECT=nixconfig:<task-id> CLAIM='taskfiles/agents.yml,scripts/task'
```

`agents:xs:list` resolves the auth itself and prints the turns newest first, the
live claims, then a verdict. **Exit 1 is the collision**: someone is
`in_progress` on your subject, or a live entry claims an area that overlaps
`CLAIM` (either direction contains the other, so `scripts/task` matches a claim on
`scripts/task/xs-turn-post.sh`). Stop and report it; do not start a parallel edit. With only
`REPO` it lists and says so; it does not fail on other people's work.

Liveness is per subject and decided by the NEWEST entry: an `in_progress` that a
later `done` superseded is closed, which is why one entry per topic matters.
Unresolved is not only `in_progress` — a `blocked` subject cannot proceed without
something the agent cannot supply and a `failed` one needs a second attempt, so
both stay live until a `done` lands on top of them.

**Blocked is a claim about capability, not about preference.** Work that keeps
going — asynchronously, or past a choice the operator has not made yet — is
`in_progress` with the open question in `rationale`. Reserved for `blocked`:
missing credentials, a host action only a person can take, or a decision that
changes what gets built, i.e. the next step cannot start at all.

`LIMIT=` is display only, never the search window: a filtered query scans the log
(the shim caps the scan at 2000 frames and says `truncated` when it hits it), so a
subject from last month is still found. `Q="tika heap"` is the grep: every word
must appear, subject hits rank first. `LIVE=1` is the open queue, one row per
unresolved subject, and it takes `Q=`. `STALE_DAYS=` (default 7) is when an
unresolved subject with no newer entry stops counting as live: `in_progress`, `blocked` or
`failed`, all three print as **stale** and none fails the run, because a crashed
agent's claim would otherwise red the gate forever and teach everyone to ignore
it; if the stale claim is yours, post an update instead of editing in parallel.
An abandoned subject is not open work either: when a lane's owner has posted
newer work on another subject, nobody will close the first one, so
`task agents:xs:reap` closes it with a `done` turn naming the evidence (`APPLY=1`
writes; without it the run is a dry list). A silent owner is a crashed lane, and
only its owner or the operator may close that one.
`base_commit` should be the commit you actually started from after the pull, not
one you remembered.

**Never print the decrypted secrets file.** Read one key into a variable, as
above. Piping the whole file to `head`, `grep` or a diff puts unrelated values in
the transcript, and they cannot be retracted.

## After a turn: one JSON body, 201 means stored

Exactly these fields; the shim rejects unknown ones (that is what stops a
transcript being posted under an extra key):

| field | shape |
| :--- | :--- |
| `id` | client UUID, the dedup key |
| `ts` | RFC 3339 |
| `source` | agent name |
| `kind` | `"turn"` |
| `subject` | `<repo>:<task-id>`; the prefix before `:` is what `repo=` filters on |
| `action` | one line, ≤500 chars |
| `rationale` | string or `null`, ≤1000 chars — carry the diagnosis and the next step |
| `base_commit` | hash or `null` |
| `branch` | name or `null` |
| `files_changed` | list (exempt from the credential word scan) |
| `commits` | list of hashes |
| `claims` | list of areas or files |
| `outcome` | `done` \| `in_progress` \| `blocked: <one line>` \| `failed: <one line>` |

`task agents:xs:post` builds the body from `scripts/task/xs-turn.jq` — the
template is the schema — and posts it. You supply prose and never type JSON, and
the values cross as environment variables, so a quote, a backtick or a `$( )` in
a rationale stays literal. (Hand-built JSON is what kept breaking here: a stray
`'` inside a `jq --arg`.)

```bash
cd "${NIXCONFIG:-$HOME/Documents/nixconfig}"
task agents:xs:post \
  SUBJECT=nixconfig:<task-id> \
  ACTION='one line: what landed, and where' \
  RATIONALE='why it was needed, and the exact next step for whoever continues this' \
  OUTCOME=done \
  FILES='taskfiles/agents.yml,scripts/task/xs-turn.jq' \
  COMMITS='22cd2232' \
  CLAIMS='taskfiles/agents.yml'
```

```
http      201
frame     03h5e0d5wc1gxp1ycyc2oaysa
client    712e6b6f-fe1e-48be-8496-62f1ee085740
subject   nixconfig:<task-id>
outcome   done
```

| var | default | |
| :--- | :--- | :--- |
| `SUBJECT` | required | `<repo>:<task-id>`; the half before `:` is what `repo=` filters on |
| `ACTION` | required | one line, ≤500 characters |
| `RATIONALE` | `""` | ≤1000; the diagnosis and the continuation belong here |
| `OUTCOME` | `done` | also `in_progress`, `blocked: why`, `failed: why` |
| `SOURCE` | `$AGENT_SOURCE`, else `$USER` | short agent name — **pass it**: an agent runs as the operator, so the fallback attributes the turn to a person and prints a warning |
| `FILES` `COMMITS` `CLAIMS` | `[]` | comma- or newline-separated |
| `ID` | a fresh UUID | pass the old one to retry; the shim dedups on it |
| `BASE_COMMIT` `BRANCH` | `git HEAD`, current branch | override when the work landed elsewhere |

What the template does that a hand-built body gets wrong: it fills `id`, `ts`,
`source` and `kind`, and renders `rationale`, `base_commit` and `branch` as real
`null` when empty rather than `""` — which the shim refuses on a hash.

- `201` = stored, and `frame` is the xs frame id.
- `200` = that UUID already exists; the post was a safe retry.
- `400` / `401` = rejected, nothing stored; the error line names the field or the
  token, never a value.
- transport failure (`4` when the script is run directly) queues the body itself;
  the next successful run replays it. The body stays at
  `~/.local/state/agent-turns/last-turn.json` if you need to read what was queued.
- There is **no update and no delete** (`405` by design). A correction is a new
  entry, not an edit.

## Subjects that can be resumed

One entry per topic beats one blob. A later agent retrieves
`?subject=pythonanywhere:resume-editor-pdf` and gets the diagnosis, the commits
and the sentence that says what is still open. A subject named after a session
("tuesday-work") retrieves nothing.

Put the continuation in `rationale` — the exact host-side step, the gate that has
not run yet, the verification that belongs to someone else. `outcome: done` with
no next step reads as closed, so say `in_progress` when it is.

## Retrieval

```bash
# newest first; limit 1-200 (default 50)
curl -sS -H "Authorization: Bearer $AGENT_TURNS_TOKEN" "$X/v1/events?repo=nixconfig&limit=20" | jq '.count, .events[0]'
curl -sS -H "Authorization: Bearer $AGENT_TURNS_TOKEN" "$X/v1/events?source=buffy" | jq -r '.events[].subject'
```

Events come back newest first with `_frame` added, which is the xs frame id for
cross-checking against `xs get` on delphi. `repo=`, `subject=`, `source=` and
`limit=` combine and are all filters on the same fixed schema. `count` is every
match, `events` the newest `limit` of them, and `scanned` is how many frames the
filter had to read — so `count: 50, scanned: 2000, truncated: true` means "there
may be older matches" and `count: 3` means "three, and that is all".

## When the endpoint does not answer

Measured on 2026-10-30 from delphi itself:

| URL | Result |
| :--- | :--- |
| `https://delphi.cloudforest-kardashev.ts.net:8449` | works |
| `http://127.0.0.1:8449` | connection refused — the serve front is on the tailnet, not loopback |
| `https://<tailnet-ip>:8449` | TLS alert — the certificate is keyed to the DNS name, so use the name |

`curl -sS "$X/healthz"` needs no auth and answers `{"ok":true}` when the shim is
up; a `000` means transport, not auth.

**The queue is the task's job now.** A post that cannot reach the endpoint appends
its own body to `~/.local/state/agent-turns/queue.jsonl` and exits 4 having kept
the turn; the next `agents:xs:post` that reaches the shim replays the queue
oldest-first before posting it (a read does not drain it), and replay is idempotent
because the UUID is the dedup key. So: continue the turn, report the depth with
`task agents:xs:queue` (depth, oldest entry and its subject, plus the last body a
`400` refused), and the turn lands on someone's next post. Two lines that will
never be accepted — usually the credential word scan — move to
`queue.rejected.jsonl` instead of blocking the rest, and that task names them.

## Rejections

| code | cause |
| :--- | :--- |
| `401` | missing or wrong bearer |
| `400` | unknown/missing field, bad UUID or timestamp, bad `outcome`, blocked/failed without its note, oversize (16 KiB body), credential-shaped free text, key material |
| `405` | update/delete — not a route |
| `000` | transport: check the URL and `--max-time` first, then the units on delphi |

Error bodies name the field, never the value. A `400` on `rationale` is usually
the word scan: an access key, a token or a URL with a password shape must not be
paraphrased into the log either.

## Durability

The store lives on delphi only and is dumped nightly to frieren
(`task infra:xs:export OUT=<dir>` on delphi, then the 03:28/03:30 restic
snapshots). Never delete `/var/lib/xs-agent-turns/store`; there is no second copy
until the next export.
