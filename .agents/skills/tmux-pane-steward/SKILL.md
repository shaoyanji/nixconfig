---
name: tmux-pane-steward
description: "Steward tmux panes: keep busy, recover dead server."
version: 0.4.3
platforms: [linux]
metadata:
  hermes:
    tags: ['tmux', 'panes', 'steward', 'monitor', 'cron', 'recovery']
---

# tmux-pane-steward — keep the agent panes moving

The steward keeps every coding-agent pane (freebuff, devin, delphi-freebuff) busy
on useful work, routes each task through jev-decide, and lands every turn with an
xs post. This page is the monitoring and recovery mechanics that cost time.

**No `goal_judge`.** The auxiliary goal_judge system (deepseek-v4-flash at
llm.onerouter.pro) is removed: every direction decision for an idle pane goes
through `jev-decide decide` with typesafe as provider. Feed the context (recent xs
turns, open claims, lane duties) as `state` and the candidate directions as
`criteria`.

## Waiting: a Fibonacci telescope, not one fixed interval

The cadence belongs to the pane, not the check. A WORKING pane is polled on a
Fibonacci telescope of 30 s — 30, 60, 90, 150, 240, 390, 630, 1020 … — one rung
per wait, uncapped: the longer a job runs, the fewer reads it costs. An IDLE pane
snaps back to 30 s, and that discovery is the only thing that resets it. Drive it
with `bash scripts/task/pane-backoff.sh tick PANE busy|idle`, then `wait PANE`
(sleeps the rung, prints it). When a rung ends and the pane still is not done,
route the next move through jev-decide; never invent a shorter wait or a second
nudge inside one tick.

## The pane-idle-watch cron — now a self-driving steward agent job

`pane-idle-watch` (every 5m) runs `pane-watch.sh` and reports each pane `BUSY` /
`IDLE` / `UNKNOWN`. It is a self-driving agent job, not a `no_agent` script: on an
`IDLE` pane it routes the next task through jev-decide, drives the pane, lands an
xs post, and delivers to `local` — it does not ping the user.

**It runs on the roster's host, nowhere else.** `[panes]` in inventory.toml
(compiled to `.#inventory.panes`) declares `host` and `session`; today that is
delphi / `agents`. `pane-watch.sh` reads the LOCAL tmux server, so a copy of the
job on another host reports that host's panes as absent and drives nothing —
frieren carried exactly such a copy on 2026-12-03, with a prompt naming
`ssh-hosts:1–4` while the roster said delphi. The job's prompt derives the panes
and the host from the roster and runs `STRICT=1 pane-watch.sh` so a wrong host
stops instead of reporting.

**Convert pattern** for any `no_agent` monitor: `no_agent=false`, give the cron a
prompt that calls the monitor and acts, add the relevant skills
(`tmux-pane-steward`, `agent-pane-session-recovery`, `jevdecide`), set
`deliver=local`, and add a landing step (`task agents:xs:post`, OUTCOME=done,
naming commit + gate).

**Driving an idle pane** (micro-turn scheme — one classify call, one ledger row,
one-line nudges, one consolidated poll; the pane pulls detail from xs itself):

1. Run `pane-watch.sh` for IDLE panes, and `pane-backoff.sh status` beside it:
   `reset` every BUSY pane, check `due PANE` before acting (`wait Ns` = skip),
   `act PANE` right after. One action per pane per tick — the ladder, not a
   sleep, is what stops a stuck pane burning cycles.
2. Route each idle pane's next task through `bash scripts/task/jev-route.sh`
   (stdin = the task sentence; stdout = `label|probability|margin`; exit 0
   selected, 2 needs_review, 1 error). On needs_review drive the printed top
   choice — the row is already the record.
3. Post the route as a micro-turn: `SUBJECT=nixconfig:<id> CLAIM=<paths>
   ACTION="<route + gate, one line>" OUTCOME=in_progress
   bash scripts/task/xs-micro-turn.sh`. ACTION ≤ ~60 chars (hard cap 72).
4. Deliver the routed coordinate, never the task prose: `TARGET=<target>
   SUBJECT=<id> CLAIM=<paths> ACTION=<line> bash scripts/task/pane-nudge.sh`.
   Targets are discovered, never hardcoded: `task agents:tmux` prints the map
   for the roster's session (`agents`), and a query scoped to one session hides
   any other. frieren's `ssh-hosts` session is the operator's own layout, not a
   steward target. The script clears half-typed input, then load-buffer,
   paste-buffer, one Enter. This is a *new direction* fed to a pane with no live
   objective — it is not a nudge (see standing-goal path).
5. Verify with one consolidated poll: `bash scripts/task/pane-poll.sh` — a single
   `agents:xs:list LIVE=1`, one row per live subject and its age. A pane's newest
   turn is its state; a quiet pane proves nothing either way.
6. Land the pane's own xs post when its work finishes (done names commit + gate)
   and push to origin/main. Re-drive on the next IDLE.

**All-`UNKNOWN` is the signature of a dead tmux server**, not a broken script: a
reboot kills every pane with it. Check `tmux ls` before touching the script, then
`task agents:panes:rebuild` — the roster (`.#inventory.panes` from `[panes]` in
inventory.toml) holds window order, each window's agent and host, and the session a
remote window attaches to (`-A`: attach a live lumi session, never twin it).
`APPLY=1` rebuilds and refuses a window whose plan reads UNPROVEN — fix the
inventory row, never an address from memory; `RECREATE=1` is the destructive
path. Trust a pane only when `pane-watch.sh` reads BUSY (IDLE is alive, no turn).

- **An `UNKNOWN` on ONE pane is not a dead server: it is usually a `nix`
  flake-config prompt, SIGTTIN-stopped inside the shell hook.** A `flake.lock`
  bump (even one that only moves mtime — a 03:47 commit invalidated a two-day-old
  cache) makes nix-direnv re-run `nix print-dev-env`; Nix then asks `do you want
  to allow configuration setting 'extra-substituters' … (y/N)?` on the pane tty.
  The backgrounded read stops the whole chain (`STAT=T` in `ps -t <pane_tty>`), no
  keystroke reaches it, and the TUI shows that prompt above a dead composer.
  Recovery: `kill -9` the `direnv export json` / `print-dev-env` chain, then
  `touch .direnv/flake-profile-*.rc` — the profile hash still matches the lock, so
  the cache IS valid and only the mtime was stale; `direnv export json` then
  returns in <1 s with `Using cached dev shell`. Verified 2026-12-03 08:36: two
  freebuff windows died inside this loop and had to be recreated
  (`tmux new-window -t ssh-hosts:1 -n freebuff -c <repo> 'nu -c freebuff'`).
- **The delphi lane needs its OWN tmux session; attaching to delphi's shared
  `agents` session loses the screen.** The active window is session-global and
  delphi has other clients, so a paste lands in whichever window is active
  (observed: a freebuff brief executed inside devin). Create
  `ssh delphi 'export TMUX_TMPDIR=/run/user/1000; tmux new-session -d -s
  steward-freebuff -c ~/Documents/nixconfig "nu -c freebuff"'` and point the outer
  window at `tmux new-session -A -s steward-freebuff`.
- **A bare command line is read by freebuff as a question.** Pasting
  `task checks:toon; task checks:tasks` alone produced a chat titled as a request
  with suggestion chips and no execution. Phrase it as an instruction — "Run
  `task checks:toon`, then `task checks:tasks`, and report each verdict line, no
  recap" — and keep `&&` out of anything the shell hook may execute: the pane's
  shell is Nushell, where `&&` is a parse error.

**Cron lacks `TMUX_TMPDIR`**, so `tmux` looks in `/tmp/tmux-1000/` while the
socket lives in `/run/user/1000/tmux-1000/`. `pane-watch.sh` must export
`TMUX_TMPDIR="${TMUX_TMPDIR:-/run/user/1000}"`; prove it with
`env -u TMUX_TMPDIR -u TMUX bash pane-watch.sh`.

**An `ssh` pane running an agent TUI IS driveable through the tunnel.** Include
ssh panes, but classify `SKIP` (never typed into) only when the capture shows no
agent-TUI marker — a raw remote shell. The old `awk '$2 != "ssh"'` filter in
`pane-watch.sh` left remote panes permanently idle.

## Standing-goal trigger (user's explicit instruction)

The standing goal is: **"make sure pane 1 2 and 0 are always active and not going
idle. use jev decide for giving directions. just feed the context for the
decisions."** Same procedure as the cron path, triggered by the user rather than
a cron fire:

1. `task agents:tmux` for the live map across both sessions, then
   `agents:tmux:show NAME=` for a lane's tail. A `working...` / `Thinking ·` /
   `Running tools ·` timer is BUSY — skip it, but read the timer trap in
   Pitfalls before trusting one.
2. Pull fresh ledger context each cycle; the JSON `state` must reflect the current
   ledger, never a static template:
   ```bash
   curl -sS -H "Authorization: Bearer $AGENT_TURNS_TOKEN" \
     "https://delphi.cloudforest-kardashev.ts.net:8449/v1/events?repo=nixconfig&limit=30" \
     | jq -r '.events[] | "[\(.ts)] (\(.source)) \(.subject) [\(.outcome)]: \(.action|.[0:120])"'
   ```
3. Build one `~/.hermes/cache/scratch/jev-<pane>-<version>.json` per idle pane —
   schema in `references/jev-decide-decision-format.md`.
4. `jev-decide decide <file>.json --provider typesafe --min-probability 0.8
   --min-margin 0.15`. On `needs_review` with margin < 0.3, duel the top two with
   a second call holding only those criteria; still < 0.15 → drive the top choice,
   never a third call.
5. To nudge a pane that already holds its objective, type literally `continue`
   then Enter twice — not a brief, not a restated task, not an xs reference:
   `tmux send-keys -t <pane> 'continue'` + Enter + Enter. Use load-buffer +
   paste-buffer + Enter only when the pane has *no* live objective and needs a
   fresh brief. Verify ~4 s later with `pane-watch.sh` that the pane reads BUSY.

## The codification phase (user meta-instruction)

To "codify its own process", a lane reviews its tool-call chain, authors a named
taskfile plus a `SKILL.md` whose description mirrors it, lands both and posts the
chain — the repo's task + skill pair.

## When the loop stops re-driving (stuck cycle or dead model)

**A stuck `running` row holds the single job slot**: `next_run` defers
indefinitely while a row has been `running` past ~450 s with no live child.
`hermes cron status` shows the deferral; confirm and free it:

```bash
sqlite3 ~/.hermes/cron/executions.db \
  "SELECT started_at,status FROM executions WHERE job_id='<id>' ORDER BY started_at DESC LIMIT 3"
hermes cron cancel <job_id>    # cooperative; the slot clears and next_run advances
```

That same row is what `checks:hermes` flags — `checks:hermes-cron` does not exist at tip.

**A dead or rate-limited model stalls every cycle**: a 404 or 429 makes hermes
retry with long backoff, so each cycle takes 10–17 min and drives nothing. Check
`journalctl --user -u hermes-gateway --since '10 min ago' | grep -iE
'429|404|RateLimit|model_deprecated'`, verify a replacement with the same key,
then flip `model.default` and `providers.<provider>.default_model` and put the
working model first in the allowlist, keeping the dead one as failover. A running
gateway holds the old model, and its restart is on the frieren deny-list, so it
may be a user action.

## Recovering a rate-limited agent (agy)

Free-tier 429, the account-route relaunch, and when to leave the pane alone:
`references/agy-rate-limit.md`.

## Driving a pane with long task text

Named buffers, the tmux 3.8 client-target trap, and agy's vim editor on Enter:
`references/pane-inputs.md`.

## Pitfalls

The catalog is `references/pitfalls.md`: every rule verbatim, with the
measurement and the pane it was seen on. Read it before driving; this page
keeps one line per rule, so a reader knows what exists without loading it.

- A live `in_progress` micro-turn named in the brief blocks a devin pane — any SOURCE.
- A steward route row is read as a foreign claim: send "You own xs <subject>" too.
- A note landing must pay the AGENTS.nix shrink-only ceiling or the commit is refused.
- A bare `xs SUBJECT … ACTION …` line is not a task for a pane with no objective.
- A scratch brief file name reused across ticks replays the previous rotation's task.
- A freebuff pane pinned at 100% context answers a broad brief with a recap, not work.
- A devin at `✓ Goal complete` can swallow the first Enter on a pasted brief.
- A freebuff pane can read IDLE while it is mid-command.
- A freebuff pane can read IDLE and take no input at all: recreate the window, not respawn.
- A recreated freebuff buffers keys during its first paint — wait for the echo, never re-send.
- An OPEN note is not a work order: route by its exit, and a measurement exit dispatches nothing.
- `checks:quick` flakes on `checks:oom-guard:quiet:test` under concurrent panes: rerun it idle.
- A freebuff pane echoing `^[` on Esc/arrows is wedged — recreate the window and `send-keys -l`, never paste.
- The whole TUI footer line is chrome, not an idle indicator.
- A freebuff "Submit" dialog needs `Enter` to confirm the task.
- The pre-run snapshot is minutes stale: re-run `pane-watch.sh` before acting.
- Devin's slash palette opens on the first `/` keystroke.
- A released session is not a dead pane.
- Visible task text is not proof of submission.
- A detached session silently drops pastes and send-keys.
- An unattended ssh to a fleet node stops at Tailscale SSH's check: a pane's remote read is asserted.
- A devin pane can vanish with no crash: its REPL exits after a long idle.
- Delphi over ssh can ignore the first Enter.
- Do not re-paste when the text landed.
- Freebuff blocks repeated identical text inside one cycle.
- Route every next-task decision through jev-decide; no goal_judge anywhere.
- A route row is a lease: close it or it blocks the lane.
- Land every turn with an xs post and push to origin/main.
- A stale exported `SUBJECT`/`ACTION`/`SOURCE` wins when go-task's `env:` resolves empty.
- `xs-micro-turn` can skip the claim and still exit 0 — a done turn claiming an overlapping path suppresses it; post it yourself.

A rule that bites twice belongs in the catalog, not here: add it to
`references/pitfalls.md` and one index line above. That is what keeps the
page inside its budget while the catalog keeps growing.

Truth: `scripts/task/pane-nudge.sh`, `scripts/task/jev-route.sh` — the drive and the routing; this page is the doctrine.
