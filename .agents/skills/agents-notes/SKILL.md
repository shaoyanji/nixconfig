---
name: agents-notes
description: "Pick me when writing or promoting an AGENTS.nix note (experiment, proposal, open todo, handoff): kind and status choice, refs that must resolve, exit criteria, and promotion that lands code instead of prose."
version: 0.1.0
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['notes', 'agents', 'experiments', 'handoff', 'todo', 'promotion']
    related_skills: ['knowledge-base', 'task-plane', 'checks']
---

# agents-notes — author the trying, then promote the code

`AGENTS.nix` is where a design idea lives **before and after** the code exists.
The failure this prevents: an idea is written as prose, "graduates" into a second
markdown file, and the code that should embody it never lands. A note is a claim
with a pointer and an exit.

## The contract

Every note is exactly three things: **a claim** (`summary`, one outcome, ≤400
chars), **a pointer** (`refs` into the real tree — `hosts` / `modules` / `tasks` /
`docs` — validated at eval time, or a verbose body if nothing exists yet), and
**an exit** (the command or artifact that will make the note untrue).

If you cannot name the file that will change or the task that will prove it, you
have a conversation, not a note; keep it out of the tree until an artifact exists.

| Rule | Enforced by |
| :--- | :--- |
| id `[a-z0-9-]`, known `kind`, known `status`, valid `priority` | `checks.<system>.agents-notes-schema` |
| `refs.hosts` names a real inventory host | same gate (eval-time check) |
| `refs.modules` / `refs.docs` paths exist on disk | same gate |
| `links` / `from` / `supersedes` name an existing note, once, not itself | same gate |
| `from`/`supersedes` form no cycle | same gate |
| `supersedes` target is marked `SUPERSEDED` | same gate |
| a `SUPERSEDED` note is claimed by some `supersedes` | same gate — no dead ends |
| note **with** refs → body ≤30 lines | same gate — the code is the detail |
| note **without** refs → body ≥6 lines | same gate — a leaf must carry intent |

## Start here when the task is novel

Before writing a note, ask whether the thing already exists — the experiments are
a design record, not a graveyard, and asking costs a second (`nix eval` of the
compiled index, then jq; no host eval).

```bash
task ops:notes:near Q="backups have never been restored"      # ranked, with lineage + refs
task ops:notes:lineage ID=restic-drill-through-unit           # ancestors, descendants, replacement
task ops:notes:task TASK=checks:build:route                   # why this task exists
task ops:notes CLAIM=decision EVIDENCE=asserted               # the decisions, and only their assertions
```

Every note carries the claim kind its `kind` maps to (`.#epistemics.noteClaims`)
with `asserted` evidence: a note is one person's record, and `DELIVERED` is a
status, not a proof. `CLAIM=`/`EVIDENCE=` filter on that classification, and an
unmapped `kind` fails `agents-notes-schema` rather than vanishing from the table.

`near` takes an intent, not keywords: stopwords dropped, id/title/summary/refs
outweigh a body hit, and each hit prints `match n/total`, a confidence not a ranking.

Read the answer by **status**, the difference between a solved area and an open one:

| Hit | What it means | What to do |
| :--- | :--- | :--- |
| `DELIVERED`, has descendants | solved, and the solving was already extended | read the descendant and the `refs`; do not rebuild it |
| `DELIVERED`, no descendants | solved, nobody built on it | reference it, then decide: extend it (`from`) or leave it closed |
| `PROPOSED` / `OPEN`, refs | live work with an artifact | read `refs.tasks` first — the gate says how far it got |
| `PROPOSED`, leaf (no refs) | an idea owing a commit | promote it or `REJECTED` it with the reason; do not add a second leaf beside it |
| `REJECTED` | tried and killed | read the number that killed it before proposing the same thing |

An empty answer is a real answer: name the first artifact, and that becomes the note.

## Pick the kind by what can make it untrue

| You have… | `kind` | `status` | The exit is… |
| :--- | :--- | :--- | :--- |
| a hypothesis and a measurement | `experiment` | `PROPOSED` | the number that settles it |
| a design accepted, not started | `proposal` | `ACCEPTED` | a `priority` + a named gate |
| work in progress | `proposal` / `experiment` | `IN FLIGHT` | say exactly what is missing |
| one actionable outcome | `open` | `OPEN` / `BLOCKED` | a command that exits 0 |
| the queue's own rules / a closed cycle | `handoff` | `DELIVERED` | n/a — it is the record |
| standing policy, architecture shape | `reference` | `DELIVERED` | n/a — link the contract |

`BLOCKED` names its blocker (hardware, a UI action, another note id), `REJECTED`
keeps the number that killed it, `SUPERSEDED` links the replacement. A deleted note
is indistinguishable from an oversight: never delete one to make room.

## Templates

Copy these into the `notes` attrset in `AGENTS.nix`; `refs` is what lets a future
agent find the note from the code.

### Experiment that will land in code

```nix
    exp-114 = {
      title = "Short imperative title";
      kind = "experiment";
      status = "PROPOSED";
      date = "2026-10-19";
      summary = "Hypothesis, and the measurement that would settle it.";
      from = ["exp-107"];                           # optional: what it grew out of
      refs = {
        hosts = ["frieren"];                        # inventory names only
        modules = ["modules/services/thing.nix"];   # where the trying lives (must exist)
        tasks = ["checks:thing"];                   # the gate that will prove it (must exist)
        docs = [".agents/deploy/hosts/frieren.md"];
      };
      body = ''
        Hypothesis: …
        Measurement: `…` — record … .
        Exit: `checks:thing` green; else REJECTED with the number that killed it.
      '';
    };
```

> `modules` is the promotion target: point at the file you will **modify**, or
> write a leaf — never invent a path, the gate rejects it.

### Leaf experiment and open todo

Same attrset, no `refs`: a `body` stating intent, constraints, what was rejected
and the first artifact, plus `priority` (P0–P6) for `kind = "open"`. A leaf is a
debt of one commit: when the artifact exists, add `refs` and cut the body to ≤30
lines. A leaf surviving two cycles is rot — promote it or `REJECTED` it. An open
todo is one outcome; two exits are two notes with a `links` edge, and state is
`status`, never `- [x]`.

`kind = "handoff"` is queue **state**: queue rules, the closed-cycle record, and
the rule that `~/HANDOFF.md` is live host state written by `agy-nightly-*`, never
promoted into a note. One line per landed change, naming the module. A `proposal`
is an accepted experiment: same fields plus `priority`, a `body` stating the
option surface and exit criterion; promotion edits that note, not a new document.

## Promotion ladder

```
leaf experiment (no refs, verbose intent)
  → experiment + refs to the module under trial + the measurement task
  → proposal/ACCEPTED (+ priority)                     ← design agreed
  → IN FLIGHT (+ refs.modules = what landed so far)    ← partial, be specific
  → DELIVERED (+ refs.modules = the landed module, refs.tasks = the gate)
  → one xs turn, note stays as the design record
  → someone writes a note with from = [this]           ← provenance
```

That last rung gets skipped, and skipping it is why a delivered note is unreadable
six months later: the module says *what* landed, only the edge says *what it
answered*. Two fields, both new → old:

- `from` — this note exists because of that one (grew out of, closes, inspired
  by). Transitive: ancestry is a chain, and `ops:notes:lineage` prints it.
- `supersedes` — this note replaces that one; the gate then requires the target
  to be `SUPERSEDED`, and `replacedBy` is derived on the target. Never delete
  the replaced record: the rejection reason is the expensive part.

`links` stays for "same thread" with no order claimed; unsure which you have, use
`links`.

The rung between "idea" and "delivered" is where slop forms. Two rules keep it
code: **the note moves, the code appears** (a status change without a new
`refs.modules` entry usually means nothing landed — say what is missing, not prose
that sounds finished), and **the gate is named at authoring time** (`refs.tasks`
must carry the `checks:*` task that proves the exit; if none exists, creating it
is the first step).

## Anti-slop rules

- **Never graduate a note into a markdown file.** `ARCHITECTURE.md`, `TODO.md`,
  `HANDOFF.md`, `EXPERIMENTS.md` are stubs on purpose; `ops:docs:budget` fails if
  content creeps back. Delivered means `refs.modules` + one xs turn.
- **Do not paste measurements** — keep the command that reproduces the number.
- **`summary` sells the decision, not the topic**; "Investigate X" says nothing.
- **Related notes use ids**, never titles — a rename must not orphan the edge.
- **Update `date` when status changes**: the only recency signal.

## Verify before you commit

```bash
task ops:notes:show ID=<id>                        # the note as the compiler sees it
nix eval --json .#agentsNotes.issues | toon -e     # [] = clean (0.2 s, no host eval)
```
`checks.x86_64-linux.agents-notes-schema` is the build gate; `task
ops:notes:lineage ID=<id>` prints from / supersedes / descendants / replacedBy.

All four reverse indexes (`:host`, `:module`, `:task`, `:doc`) compile from the
same `refs` block, so there is nothing to sync by hand: `:module` names the notes
that touch a file, `:task` why a task exists, `:doc` why a contract looks so.

**Common trap:** a skill or runbook path under `refs.docs` is not found by
`ops:notes:module`, which reads `refs.modules` — keep the classification honest:
`refs.modules` is code you could edit, `refs.docs` the contract that explains it.
Then check the surfaces: `task docs:build` and `task docs:site`.

## Where it renders

| Surface | How |
| :--- | :--- |
| markdown | `.#artifacts.docs` → `docs/generated/agents-notes.md` + one page per note, refs as repo links |
| site | `.#sites.fleet-docs-site` → Planner → **Agent notes (AGENTS.nix)**, one slice per note |
| query | `task ops:notes[:near\|:lineage\|:claims\|:show\|:host\|:module\|:task\|:doc\|:search]` |
| code | `nix eval .#agentsNotes.{index,lineage,byHost,byModule,byTask,byDoc,byStatus,origins,frontier,open}` |

## Related

`knowledge-base` (where knowledge lives), `task-plane` (which task, and when not
to add one), `checks` (what each gate proves). Contract: `.agents/SCHEMA.md` §2.

Truth: `lib/agents-notes.nix` — the schema the gate runs; this page is the procedure.
