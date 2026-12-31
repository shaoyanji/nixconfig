# Cron audit — 2026-12-28

Phase 3B of the harness tidy. One row per scheduled job, plus the eight open
incidents that made `task checks:hermes` fail. Read-only except for the incident
acknowledgements recorded at the bottom.

Run the machine half again with:

```bash
bash scripts/task/cron-audit.sh          # table plus verdict, read-only
bash scripts/task/cron-audit.sh --check  # exit 1 on an open incident or a bad job
```

## Jobs

Source: `~/.hermes/cron/jobs.json`, `hermes cron list`, and the ledger
`~/.hermes/cron/executions.db`.

| Job | Owner | Stop condition | Bounded output | Failure signal someone reads |
| :--- | :--- | :--- | :--- | :--- |
| `bb845bb69858` Privacy Sweep (monthly), `0 9 1 * *` | operator (Matt, delivered to the Telegram origin chat) | none: repeats monthly until removed with `hermes cron remove`; no success count | one consolidated report, or the exact line `No changes to report.`; drafts only, never sends | delivered to the origin chat on failure; incident in `cron_incidents`; `checks:hermes` cron row; last run 2026-12-01 completed in 516 s |
| `a2015cb94f01` Frieren activation in 10 hours, once | boot-priming lane (not this lane) | `repeat.times=1` and `completed=1`; terminal, disabled | one report to the origin chat; the activation itself is one bounded rebuild | terminal failure recorded: run 2026-12-27 failed after 1361 s, `failure_streak=2`; output at `~/.hermes/cron/output/a2015cb94f01/2026-12-27_10-47-09.md` |

Both jobs have a delivery target (`deliver=origin` with a Telegram chat) and a
non-empty prompt. Neither is paused or has a live run. The one-shot job is
terminal; its failed activation is a separate work item and this audit does not
claim it landed.

## Incidents

Eight rows were in state `detected` or `alerted`, which is what the check counts.

| Incident | Job | Type | First seen | Cause |
| :--- | :--- | :--- | :--- | :--- |
| `850042_43f6ab2d806b` | `85004267ad87` | timeout | 2026-12-05 11:30 | `halibel-batch.sh` hit the 3600 s cap |
| `3f3561_d5d98b6df253` | `3f3561d0f013` | timeout | 2026-12-05 13:00 | same script, same cap |
| `0e10c7_9d8d65038910` | `0e10c7d818b8` | timeout | 2026-12-05 18:00 | same script, same cap |
| `99c957_6012c7adc641` | `99c9573fb6ee` | timeout | 2026-12-05 19:00 | same script, same cap |
| `5131d5_981444aa2f3b` | `5131d5c766de` | timeout | 2026-12-06 18:13 | same script, same cap |
| `95acaa_8d972c2d0fdc` | `95acaac52728` | timeout | 2026-12-07 02:00 | same script, same cap |
| `a2015c_ffe4380a42e6` | `a2015cb94f01` | unknown | 2026-12-27 10:45 | execution unverified: gateway connection failed, no local fallback |
| `a2015c_bdf3adad2f9f` | `a2015cb94f01` | agent | 2026-12-27 10:47 | `RuntimeError: agent reported failure` on the one-shot activation |

The six `halibel-batch.sh` jobs are not in `jobs.json` any more. Their rows are
orphans from removed jobs: nothing can re-run or resolve them, and the script's
3600 s cap is the whole story. The two `a2015cb94f01` rows belong to a job that
is completed, disabled and one-shot; a successful later run cannot resolve them.

Resolution: acknowledged each row with the supported command, which moves it to
`closed` (terminal for that error signature):

```bash
hermes cron incidents ack <incident-id>
```

Record kept in this file because the ack hides the row from the open list; the
rows stay in `cron_incidents` with `closed_at` set. The output files for each
incident are listed in the table from `hermes cron incidents --state alerted`
and are not deleted.

## Open items

- The failed activation (`a2015cb94f01`) is a work item for the boot-priming
  lane, not a cron defect. It is documented here so the closed incident is not
  read as "the activation landed".
- No job declares a success-count stop; the monthly job is expected to run until
  the operator removes it. That is a decision, recorded, not a gap.
- The audit script does not create, edit or run jobs. It only reads
  `jobs.json` and `executions.db`.

## Verify

```bash
hermes cron list
hermes cron incidents
task checks:hermes
bash scripts/task/cron-audit.sh --check
```

`checks:hermes` must print `ok   no open cron incidents` and keep every other
row unchanged.
