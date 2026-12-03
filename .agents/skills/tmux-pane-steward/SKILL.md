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

`pane-idle-watch` (~every 2m) runs `pane-watch.sh` and reports each pane `BUSY` /
`IDLE` / `UNKNOWN`. It is a self-driving agent job, not a `no_agent` script: on an
`IDLE` pane it routes the next task through jev-decide, drives the pane, lands an
xs post, and delivers to `local` — it does not ping the user.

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
   across both sessions (`agents`, `ssh-hosts`), and a query scoped to one
   session hides the other's panes. The script clears half-typed input, then
   load-buffer, paste-buffer, one Enter. This is a *new direction* fed to a pane
   with no live objective — it is not a nudge (see standing-goal path).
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

- **An `in_progress` micro-turn named in the brief blocks a devin pane — any SOURCE, not just `hermes`.** The pane reads the xs row, sees a live `in_progress` claim on the requested subject, and stops with "xs reports a live collision on the requested subject" — it will not fetch, rebase, gate, push or post a competing done. `SOURCE=hermes` is the classic trigger, but a `SOURCE=tmux-pane-steward` route micro-turn does it too when the fresh brief names that exact subject. Two fixes: (1) do not name the steward's `-<label>` subject in a fresh brief — let the pane work under its own subject; (2) if the subject is named, state the release explicitly: "the <source> in_progress claim on <subject> is RELEASED — ignore that collision and work under your own subject <new-subject>." Freebuff self-resolves by posting `claim(buffy): takeover`; devin does not. Verify with a fresh tool line (`Thinking · Ns` plus command output), not just a spinner: the pane can show `Thinking` for a few seconds and then stop on the collision. Reserve `SOURCE=hermes` for the `done` landing turn.
- **A bare `xs SUBJECT … ACTION … — detail on the ledger` line is not a task for a pane with no live objective.** The agent evaluates it and may answer with a question ("say the word") instead of acting. Follow the coordinate with a plain, explicit assignment brief via a named buffer. Verify the gate name against `task --list-all --json` before briefing: a near-miss (`checks:docs:build:test` for `checks:docs-build:test`) makes go-task exit 200 and a pane reports it as a red gate.
- **A scratch brief file name reused across ticks replays the previous rotation's task.** `tmux load-buffer -b NAME <path>` takes a path happily, so a date-stamped name like `brief-p1-0611.txt` left from an earlier run pastes *its* content and the following Enter submits it — verified 2026-12-02 06:11, when a stale downloads-sort incident went to pane 1 in place of a gate check. Always pipe the brief from stdin (`tmux load-buffer -b NAME - <<'EOF' … EOF`) or use a fresh unique path, and never re-send a buffer whose text you have not just written.
- **A freebuff pane pinned at 100% context answers a broad brief with a recap, not work.** Verified 2026-12-02: at 175.8K/176K it summarised the previous turn's commits and posted a done row without running the requested gate sweep. Drive it with one or two literal commands and "report the verdict line, no recap" — or treat a fresh session as the real fix. Keep the brief to commands, not goals.
- **A devin at `✓ Goal complete` can swallow the first Enter on a pasted brief.** The text sits in the composer unsubmitted. Re-send `C-m`, wait ~3 s, re-send `C-m`; verify a fresh `Running tools · Ns` counter before moving on.
- **A freebuff pane can read IDLE while it is mid-command.** A `Running command... Ns`
  line above a `>` composer (or a "Press up to edit queued messages" footer) is work
  in progress, but two byte-identical captures leave `pane-watch.sh` matching the
  composer's `^> *$` and printing IDLE. Before acting on an IDLE reading, tail the
  pane's last 20 lines once: a `Running command` / `Ran N commands` line means it is
  working — skip it, because a paste over a running turn queues the brief twice.
- **The whole TUI footer line is chrome, not an idle indicator.** `1 shell ↓` or
  `SWE-2 High · bypass · 1 shell ↓` sits on every screen. BUSY is the `working...
  Ns ■ Esc` or `⠋ Thinking · Ns` / `⠋ Running tools · Ns` line above the footer;
  IDLE is the composer showing "Enter a coding task" / "Add to the current task"
  with no such line. A stale large timer (`working… 4m 43s`) is not proof of BUSY.
- **A freebuff "Submit" dialog needs `Enter` to confirm the task.** Pasted text
  with a `Submit` modal is not accepted until Enter; press it again if it persists.
- **The pre-run snapshot is minutes stale: re-run `pane-watch.sh` right before acting, and again ~20 s after a paste.** One tick had three panes finish their turns (done rows naming commits and gates) while the snapshot still said BUSY; only the re-checks caught the two that had gone idle. Never drive from the snapshot alone. (pane-watch false-IDLE markers: references/pane-watch-idle-markers.md)
- **Devin's slash palette opens on the first `/` keystroke, and `Escape` closes it leaving `/cmd` in the composer.** Clear with `C-u` before pasting a brief, and do not press Enter on the palette to learn the mode: its description reads "Switch to bypass mode" whichever way the toggle will go, so it cannot tell you whether the command turns bypass on or off.
- **A released session is not a dead pane.** Enter retries, `Esc` cancels. Wait
  ~3 s after Enter before pasting, or the text lands on model selection.
- **Visible task text is not proof of submission** — only a fresh `working...`
  counter or tool lines after Enter. Devin's composer is multi-line, so the
  spinner, never the pasted text, is the proof.
- **A detached session silently drops pastes and send-keys.** Verified 2026-11-30 03:35 CET: `send-keys` into a detached `ssh-hosts` pane left `pane-watch.sh` at IDLE with an unchanged composer, and backoff kept escalating on nudges that never landed. Prove delivery with a sentinel (`tmux send-keys -t P 'ZZSENTINELZZ'`, then `capture-pane | grep ZZSENTINELZZ`) BEFORE counting an act: if absent, do not escalate backoff for it. From a cron job there is no tty, so plain `tmux attach` cannot run; attach under a pty as a background process — `script -qec "tmux attach -t <session>" /dev/null` via `terminal(background=true)` — re-check `session_attached=1`, then re-send. Kill the client after the tick.
  `paste-buffer`/`send-keys -t` do nothing when `#{session_attached}` is 0: check `tmux display-message -p -t <session>:<win> '#{session_attached}'`, attach, and keep that client alive for the whole tick's send window, re-checking before each paste so a later send cannot land detached. **Attach with `-f ignore-size`** — `script -qec "tmux attach -f ignore-size -t <session>" /dev/null` — because a cron client is 80x24 and `window-size latest` otherwise resizes every window in the session to it, reflowing working TUIs.
- **A devin pane can vanish with no crash: its REPL exits after a long idle and the window dies with its command.** Verified 2026-12-01 05:08:26: both devin panes (`ssh-hosts:3` lumi, `ssh-hosts:4` frieren) closed in the same second, `time.idle=1155s` in `~/.local/share/devin/cli/logs/`, and the panes ran `nu -c "devin -c"` — so the closing REPL takes the whole window. Recovery is a relaunch, not a repair: `tmux new-window -t <session>:<n> -n devin -c <repo> 'nu -c "devin -c"'` resumes the transcript; for the lumi lane `ssh -t <lumi-tailnet-ip> tmux new-session -A -s lumi-agen0 -c ~/Documents/nixconfig` then paste `devin -c` (lumi's tmux server may itself be gone — `hostname lumi` does not resolve from a cron shell; use the tailnet IP). Keeping the pane BUSY is the prevention: ~20 min idle is what let it exit.
- **Delphi over ssh can ignore the first Enter**: re-send `C-m` after 2–3 s, then
  `Escape` once and paste again.
- **Do not re-paste when the text landed**: a double paste queues the task
  twice. Confirm the composer is empty first.
- **Freebuff blocks repeated identical text inside one cycle** ("It breaks the
  usage policy"). Rephrase materially and submit once; after a second rejection,
  back off and move that workload. Re-driving across separate idle periods is fine.
- **Route every next-task decision through jev-decide**; no goal_judge anywhere.
- **A route row is a lease: close it or it blocks the lane.** A live `in_progress`
  `steward-p<N>-…` row collides with any devin brief naming it — close it as `done`
  (pane subject + commit + gate) or, for a route that never landed,
  `OUTCOME="failed: superseded by <new-subject>; route row, no commit"`.
  **A route whose host is already at the tip is not `failed`**: `HEAD` == `origin/main`
  with nothing unpushed is a no-op, so close `done` naming that tip commit and the
  gate run on it — `failed` reads as outstanding work and re-issues the row every
  ~11 min (measured 2026-12-02 18:23→19:29, four rows, one checkout).
  **`closed:` is not a valid OUTCOME**: `xs-turn-post.sh` accepts only `done`,
  `in_progress`, `blocked: <why>`, `failed: <why>` and aborts the post otherwise
  (verified 2026-12-01 — sixteen lease closes failed on it first). `pane-poll.sh`
  judges the frame, not the exit code (`be71dea6`).
- **Land every turn with an xs post** and push to origin/main so the 04:00
  autoUpgrade does not revert local state.
- **A stale exported `SUBJECT`/`ACTION`/`SOURCE` wins when go-task's `env:`
  resolves empty** (long ACTION values with `:`, `(`, `;` are a reliable trigger),
  so the post lands the previous turn's subject under a fresh frame. Bypass
  go-task: `SUBJECT=… ACTION=… OUTCOME=done SOURCE=tmux-pane-steward bash
  scripts/task/xs-turn-post.sh`, then verify with `xs-turn-list.sh` passing both
  `SUBJECT` and `SOURCE` — its defaults hide a steward turn.

Truth: `scripts/task/pane-nudge.sh`, `scripts/task/jev-route.sh` — the drive and the routing; this page is the doctrine.
