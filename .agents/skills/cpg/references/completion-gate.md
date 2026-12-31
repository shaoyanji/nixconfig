# cpg: image-batch completion gate

Rules for an orchestrator (Hermes) that briefs panes to generate an image batch.
They come from the 2026-12-18 self-repair: 97 of 100 images delivered, the wrong
style generated first, shell typed into panes, done declared on a partial count.
Pane mechanics are in the `tmux-panes` skill.

## Before any brief goes out

- **REQUIREMENTS LOCK in every brief.** The lock names `count`, `naming`,
  `style`, `subject`, `publish`, and restates the user's exact words; it is not
  written from memory. No lock, no brief.
- **Gate the briefs.** Require exit 0 from:

  ```bash
  task agents:brief:lock-check -- brief-a.md brief-b.md
  ```

  It fails on an incomplete lock and on two briefs that cover the same numbered
  range.
- **Disjoint ranges.** Give each pane one unique range before the first brief.
  The same preflight proves it.
- **Check the budget.** `cpg usage --json` shows the hourly burst limit. Do not
  spend quota on a style nobody has seen. During a rate-limit wait, route panes to
  other work, never leave them idle.

## While the batch runs

- **Briefs only, to freebuff panes only.** Send through `task agents:pane:send`.
  Never type shell into a pane: `nu` panes reject `&&`, `||`, `2>&1` and `$()`,
  and a raw shell pane (`SKIP`) takes nothing.
- **Verify style on image 1.** After the first image of a batch, compare it with
  the lock `style` before the rest runs. If it deviates, stop the pane at once and
  re-brief with the corrected style.
- **Keep pane sessions alive.** Watch the freebuff panes with
  `task agents:pane:watch`. If a session ended or a pane idled with work left,
  re-send the same brief once it reads IDLE. A RELEASED or DEAD pane is reported to
  the operator, not restarted by hand.

## Before anyone says done

```bash
task agents:brief:verify-done -- brief.md ./out
```

It must exit 0: the count equals the lock, every expected file exists, every
manifest row is present and returns HTTP 200. `style` and `subject` are advisory:
look at the artifacts, then pass `CONFIRM_ADVISORIES=yes`, never before.

A count that differs from the lock means NOT done. Report "N of M" and the
blocker, never "done".

Truth: `scripts/task/brief-lock-check.sh`, `scripts/task/verify-done.sh`, `taskfiles/agents.yml`
