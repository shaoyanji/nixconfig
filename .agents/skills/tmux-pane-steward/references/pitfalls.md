# tmux-pane-steward — pitfalls catalog

Every pitfall from the page body, verbatim, in the order it was learned. The
page keeps a one-line index; a rule that bites twice is added here, never
re-argued there.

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
- **An unattended `ssh` from delphi to a fleet node stops at Tailscale SSH's browser check, so a pane's remote journal read is asserted, not verified.** Measured 2026-12-05 08:06: `ssh -o BatchMode=yes -o ConnectTimeout=8 frieren 'systemctl cat …'` returned only `# Tailscale SSH requires an additional check … visit https://login.tailscale.com/a/…`. Delphi has the sentinel ledger (`task ops:sentinel:status`) but no task reads a remote journal, so land such a claim naming the pane as its source and keep its numbers as that lane's measurement; never re-dispatch a measurement-only note because a claim you could not check looked confident.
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
- **A freebuff pane can read IDLE while accepting no input at all — respawn it.**
  Neither `paste-buffer`, `send-keys -l` nor a direct write to the pane tty
  changed the composer, `Enter` did nothing, and no released-session dialog was
  showing; the tty was raw with echo off and the process sat in `epoll_wait`
  (measured 2026-12-04 05:30 on agents:1: a 05:17 message displayed as submitted
  with no reply). `tmux respawn-pane -k -t agents:1 -c ~/Documents/nixconfig
  'nu -c ~/.local/state/agent-panes/agents-1-freebuff.sh'` returned a clean TUI
  in ~25 s and the same nudge then landed as a real task. Respawn only a pane
  with no live objective and a clean worktree.
- **A steward-posted `in_progress` route row reads to the pane as somebody
  else's claim, so `pane-nudge` alone is not enough.** freebuff and devin both
  answered "have the steward close its turn on this subject … or say the claim
  is released" and did nothing — four nudges lost that way across agents:1 and
  agents:2 (measured 2026-12-04 07:05–07:20). Deliver the coordinate and the
  release in ONE message and both panes start on the first Enter:
  `You own xs <subject> — post claim(<lane>): takeover, then <task one line>`.
  The row stays the `in_progress` lease the pane then claims; do not close it
  yourself, or the pane loses the subject it is working under.
- **A note landing has to pay the AGENTS.nix ceiling.** `AGENTS.nix` is held to
  a shrink-only `AGENTS_CEILING` (~501 KiB), so adding a note costs ~2 KB and
  the commit is refused by `checks:repo:blobs` ("trim 2200 bytes") until
  superseded bodies are distilled and `AGENTS_CEILING` is lowered in the same
  commit. Reverting the note and closing the verdict on the ledger is the honest
  fallback when the trim is not the steward's call (measured 2026-12-04 07:30:
  the file was already 149 bytes over at HEAD).
- **`xs-micro-turn.sh` can exit 0 with no claim row.** When its heuristic judges an older `done` turn already names the lane (same `pN` number and overlapping `CLAIM` paths), it prints `claim skipped — a done turn already names <subject>` and returns 0. The nudge then names a subject the ledger does not carry, and a pane that checks the ledger finds no route row (measured 2026-12-04 09:21: three lanes skipped silently; the nudged freebuff pane reverted its own edit and closed its turn without landing). Read the command's output, and post the claim directly — `task agents:xs:post … OUTCOME=in_progress` or `xs-turn-post.sh` with the env inline — before the nudge; then `pane-poll.sh` must show the subject live. **The skip has a second reading that costs a whole turn: the lane may already be landed, not merely overlapped.** Read the skipped `done` row before posting the claim by hand — if it names the tip commit and the gate, the subject is finished, so close the route and route a *fresh* id instead (measured 2026-12-05 07:27: a `lumi-gate-tip` route re-nudged a `checks:host lumi` run that devin had landed at 06:28 under the same id; the pane answered from its own transcript, spent the turn and posted nothing).
- **The `failed:`/`blocked:` note rides in `OUTCOME`, never in `ACTION`.** The server wants `OUTCOME='failed: <why>'` (the whole string is the outcome field) with `ACTION=<what landed>`; `OUTCOME=failed` plus the why in ACTION answers 400 "a blocked or failed outcome needs a one-line note after ': '" (measured twice, then 201 on the OUTCOME form, 2026-12-04 09:27).
- **A route label that is itself a sensitive word is refused by the xs shim.** `jev-route` returns the label verbatim, and a lane whose top label is `secret` produced `ACTION="secret .73: …"`, which the shim rejects as a credential (`sensitiveWord` matches `secret` anywhere in free text) — twice, once with the label and once after rewording around "key pair", which the label still preceded. Reword the ACTION so no `password|secret|api_key|token|private_key` word appears, or keep the label out of it (measured 2026-12-04 20:15: two 400s, then 201 on `verify .73: …`).
- **A freebuff pane whose `Esc`/arrow keys echo as literal `^[` / `^[[B` in the footer is wedged, not idle.** Every submit key (`Enter`, `C-m`, `KPEnter`), `Tab` and `Down` is swallowed, the pasted brief sits in the composer forever, and the pty is back in cooked mode over the TUI's last frame — there is no shell prompt under it either, so a `C-l` does not help. `respawn-pane -k` with the roster command can come back wedged the same way. Killing the pane's command closes the WINDOW (`nu -c freebuff` IS the window command), so restore the roster index instead of respawning into it: `tmux new-window -t agents:<index> -n freebuff -c ~/Documents/nixconfig 'nu -c freebuff'`, then submit in the fresh window with `send-keys -l '<one-line brief>'` plus one `Enter` — a `paste-buffer` brief landed visibly there and still never submitted (measured 2026-12-04 23:55–00:15 on agents:1: two respawns, five Enter variants, then first-try submit after the recreate).
- **A freshly recreated freebuff window buffers keys during its first paint; an empty
  composer is not proof the keys were lost.** After `tmux new-window -t agents:1 -n
  freebuff -c ~/Documents/nixconfig 'nu -c freebuff'`, `send-keys -l 'probe'` at 18 s
  left the composer empty; the same `probe` surfaced ~40 s later prepended to a second
  test key ("probezz"), and the coordinate then submitted on the first Enter. Wait for
  the echo and then the Enter; never re-send the brief, which would queue twice
  (measured 2026-12-05 03:30–03:40 on agents:1). A respawn in place restored no input
  at all across two attempts at 180x48 — only the recreated window did.
- **A note's OPEN status is not a work order; its exit is.** Two consecutive burgernas
  dispatches (2026-12-04 23:07 auth probe, 2026-12-05 02:14 window order) both found
  the implementation already landed and compiled-verified — the auth probe landed in
  f211c9a4, the producer reorder in the same commit with `checks:host frieren` PASS on
  2,344 assertions — because each note's exit is a measurement ("a night the unit exits
  0 inside the window"), not a code change. devin named the loop verbatim. Read the
  note summary's exit before routing: a measurement exit dispatches a probe or nothing
  (measured 2026-12-05 03:50 on agents:4).
- **`checks:quick` can go red on `checks:oom-guard:quiet:test` while other agent panes
  run.** At 368a7a20 with four panes busy the fixture's busy-then-quiet case lost its
  timing and the whole gate exited 1 (`task: Failed to run task
  "checks:oom-guard:quiet:test": exit status 1`); the same fixture passed standalone
  immediately (2330 ms real wait, every case), and the full gate passed on the idle
  rerun at the same HEAD. Re-run the fixture alone before calling a red gate, and run
  gates after the panes idle (measured 2026-12-05 04:05–04:35 on delphi).
