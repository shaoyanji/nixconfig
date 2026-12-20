---
name: xs-turns
description: "Pick me before and after shared work: read xs live claims, post one resumable turn, and query or add design notes on the xs agent.notes bus. Covers the delphi-only shim's queue and committed-snapshot fallback."
version: 0.3.0
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['xs', 'agent-turns', 'agent-notes', 'coordination', 'delphi', 'snapshot']
    related_skills: ['router', 'checks']
---

# xs turns and notes — one memory bus

The xs endpoint on delphi holds both memory streams: turns (`agent.turns`,
what happened and what is claimed now) and design notes (`agent.notes`, why
something is the way it is). Every agent reads and writes them. Other stores
(kg, qmd, vault, deep consult, `ai-memory`, persona files) are read-only
lookups (`task ops:notes:claims` shows the note side; `.#memoryLayers` the
table).

Truth: `scripts/task/xs-turn-post.sh`, `scripts/task/xs-turn-list.sh`,
`scripts/task/notes.sh`, `scripts/task/notes-add.sh`,
`scripts/task/notes-snapshot.sh`, `scripts/task/notes-doc.jq`,
`scripts/task/xs-note.jq`, `modules/services/agent-turns/shim/validate.go`,
`docs/agent-turns.md`.

## Turns: read claims, then post one summary

```bash
cd "${NIXCONFIG:-$HOME/Documents/nixconfig}" && git pull --ff-only
task agents:xs:list REPO=nixconfig LIMIT=20
task agents:xs:list SUBJECT=nixconfig:<task-id> CLAIM='path/a,path/b'
```

`agents:xs:list` resolves the token itself and prints the rows, the live claims
and a verdict. Exit 1 means a collision: someone is `in_progress` on your
subject or a live entry claims overlapping paths. Stop and report it. Liveness
is decided by the NEWEST entry per subject; `in_progress`, `blocked` and
`failed` all stay live until a `done` lands on top. `Q=` is AND grep over the
turn text; `LIVE=1` is the open queue; `STALE_DAYS=` (default 7) turns an
abandoned claim into `stale` without failing.

After the work, post one turn:

```bash
task agents:xs:post \
  SUBJECT=nixconfig:<task-id> \
  ACTION='landed: one line on what changed, with commit and gate' \
  RATIONALE='why, and the exact next step if any' \
  OUTCOME=done \
  COMMITS='<hash>' CLAIMS='path/a,path/b' SOURCE=<agent>
```

`OUTCOME` is `done`, `in_progress`, `blocked: <why>` or `failed: <why>`.
Reserve `blocked` for work that cannot start without a person or missing
credential; keep `in_progress` with the open question in `RATIONALE` when work
still moves. `task agents:xs:post` renders `scripts/task/xs-turn.jq`; never
hand-build the JSON. A transport failure queues the body in
`~/.local/state/agent-turns/queue.jsonl` and the next post replays it
(dedup is the client UUID). `task agents:xs:list` is read-only and does not
drain the queue. Use `task agents:xs:reap` dry; `APPLY=1` closes abandoned
subjects whose owner has moved on.

## Notes: query the design record before inventing

Notes live on xs topic `agent.notes`; `AGENTS.nix` is the ontology only
(`schemaVersion = 2`: kinds, statuses, limits, lineage edges). Nix never
fetches the shim: it reads the committed snapshot
`lib/agent-notes/notes.json` (`lib/agents-notes.nix` verifies its pin and
schema). The Go shim owns runtime validation (`validate.go`).

```bash
task ops:notes:near Q="backups have never been restored"   # ranked + lineage
task ops:notes:show ID=<note-id>                           # one note, newest version
task ops:notes                                             # list all (FORMAT=text for a table)
task ops:notes:lineage ID=<note-id>                        # where it came from / what it led to
task ops:notes:claims                                      # distribution by claim kind
task ops:notes:host HOST=<h>                               # reverse indexes: host, module, task, doc
task ops:notes:module PATH=<repo-path>
task ops:notes:search Q="<phrase>"
```

Read the status: `DELIVERED` with descendants is a solved area; `PROPOSED` or
`OPEN` with no descendants is a frontier to attach with `from`; a `PROPOSED`
leaf owes a commit or a rejection, not a second leaf. A note with refs is
distilled; a leaf carries its intent in prose. Vocabulary: `PROPOSED`,
`ACCEPTED`, `IN FLIGHT`, `DELIVERED`, `CLOSED`, `SUPERSEDED`, `REJECTED`,
`BLOCKED`, `OPEN`. Before editing, run `task ops:notes:module PATH=<file>`
or `task ops:notes:task TASK=<name>` for the area you are about to touch.

### Reading when the shim is unreachable

The shim exists on delphi only. `task ops:notes` tries the shim first, then
falls back to the committed snapshot and prints a notice on stderr with the
snapshot's `generated` time. A host with no tailnet or no token still gets the
same document shape. Force a path with `XS_NOTES_SOURCE=snapshot` or
`XS_NOTES_SOURCE=shim`; point at another file with `XS_NOTES_SNAPSHOT=<path>`.
A snapshot with a pin mismatch is refused, not silently served.

### Writing a note and refreshing the snapshot

```bash
task ops:notes:add KIND=decision NOTE=<note-id> \
  TITLE='...' SUMMARY='<=400 chars' BODY='...' \
  STATUS=PROPOSED PRIORITY=P2 DATE=$(date -u +%F) \
  HOSTS=delphi MODULES=path/to/file TASKS=checks:notes DOCS=docs/page.md \
  FROM=<parent-note> SOURCE=<agent>
```

`KIND` is `decision`, `proposal`, `open`, `experiment`, `handoff` or
`reference`; `NOTE` matches `[a-z0-9][a-z0-9-]*`; refs, links, `from` and
`supersedes` are comma-separated. One frame is one version. The post queues in
`~/.local/state/agent-turns/notes-queue.jsonl` when the endpoint does not
answer and replays on the next post. Exit 2 is bad input, 3 no token, 4 queued
on transport, 5 rejected by the shim.

Nix reads the snapshot, not the live log. After a note write (or a direct xs
write), refresh the committed view from a tailnet host that can reach the
shim: `task ops:notes:snapshot` (needs `agent-turns-token` from sops or
`AGENT_TURNS_TOKEN=`; refetches `GET /v1/notes`, refuses a read that drops a
note id, and rewrites `lib/agent-notes/notes.json`). Commit the snapshot with
the note change. When the shim is not reachable, leave the snapshot for a
delphi/tailnet run instead of faking the file; `task checks:notes` will report
drift.

## Gates after a turn or note change

```bash
task checks:notes          # snapshot schema, task refs, AGENTS.nix vs validate.go
task ops:docs:budget       # living documents within budget
task checks:prose          # unslop vocabulary in tracked prose
task checks:nix:comments   # Nix comment census stays at its ceiling
```

CI runs `checks:notes` offline on the committed snapshot; it needs no shim,
token or delphi host. Prefer `ops:notes:show` to `ops:notes:near` for an exact
id; never copy a note into a new root markdown file or write a second memory
lane.
