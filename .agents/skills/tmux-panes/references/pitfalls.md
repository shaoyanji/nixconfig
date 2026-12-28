# tmux-panes pitfalls

Measured symptoms, one rule each. Distilled from the deleted tmux-pane-steward
catalog (commit 8e5f147e^); dated where the measurement was.

- **Pasted text visible in the composer** is not submission. Only a fresh `working... Ns` or `Thinking · Ns` line after Enter is. Devin's composer is multi-line.
- **A detached session drops pastes and send-keys silently** (2026-11-30: the pane read IDLE with an unchanged composer while backoff kept escalating). Check `#{session_attached}` before every send; `agents:pane:send` does.
- **A pre-run snapshot is minutes stale**: three panes finished while it still said BUSY. Re-run `task agents:pane:watch` right before acting and about 20 s after a paste.
- **IDLE can be wrong while a command runs**: a `Running command... Ns` line above a `>` composer is work. Tail 20 lines before acting on IDLE; a paste over a running turn queues the brief twice.
- **Footer chrome is not a state**: `1 shell ↓` and `SWE-2 High · bypass` sit on every screen. A stale large timer (`working... 4m 43s`) is not proof of BUSY either.
- **A double paste queues the task twice.** Confirm the composer is empty before a second send; on "not confirmed" read the pane, do not resend.
- **A reused scratch brief file replays the old task** (2026-12-02: a stale downloads-sort brief went out). Pipe the brief on stdin to `load-buffer -b <name> -`, never from a reused path.
- **A pane at 100% context answers a broad brief with a recap** (175.8K/176K: no gate run). Give one or two literal commands and "report the verdict line, no recap".
- **A live `in_progress` row naming the subject blocks the pane**: it reads the row as someone else's claim and stops. Send the coordinate and the release in one message: `You own xs <subject>, post claim(freebuff): takeover, then <task>`.
- **A released session is not a dead pane.** Enter retries. Wait about 3 s after Enter before pasting or the text lands on model selection.
- **Freebuff blocks repeated identical text inside one cycle** ("It breaks the usage policy"). Rephrase materially, submit once, and after a second rejection back off.
- **A freshly recreated window buffers keys during its first paint** (about 40 s): an empty composer is not lost input. Wait for the echo, never re-send the brief.
- **A pane that echoes `^[` or `^[[B` is wedged, not idle**: every submit key is swallowed. Report it to the operator; recreating the window is an operator call.
- **A devin REPL can exit after about 20 minutes idle and take its window** (`nu -c "devin -c"`). Keeping the lane busy is the prevention; relaunch is the operator's.
- **A cron or tool shell has no `TMUX_TMPDIR`**: tmux looks in `/tmp/tmux-<uid>`, says "no tmux server" and every pane reads UNKNOWN while the server is alive. The scripts here derive it from `id -u`.
- **Unattended `ssh` to a fleet node stops at a Tailscale SSH browser check**: a remote claim you could not read is asserted, not verified. Say so in the turn.
