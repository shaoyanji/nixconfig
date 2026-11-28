# A power cut caught the nightly audit up into its own boot

Archived from the `AGENTS.nix` note `nightly-timer-boot-catchup` (kind experiment, status DELIVERED, dated 2026-11-06), moved here on 2026-11-28 to bring the notes file under its shrink-only ceiling. The note keeps its summary and this pointer.

The laptop was off from 00:19 to 07:53, so the 03:00 handoff and the 05:00
audit both missed their slot and both caught up in the same second of boot —
`Persistent=true` working as designed. What each did with that second is not.

**Handoff: a silent failure.** `flock -w 60` exits 1 and prints nothing when it
cannot get `/tmp/agent-scheduler.lock`, which the audit had just taken; 61 s in,
the unit was "Failed to start". A failed user unit is itself a trigger for the
next audit, so the outage became a repair run.

**Audit: judging a host mid-boot.** At 07:53:47 every frieren Gatus row was UP at
10000 ms — its own timeout — fleet sentinel was DOWN, and the dispatch died on
`[Errno 111]` to 127.0.0.1:5225 because simplex-chat was not listening yet. The
cascade then restarted pihole-ftl, tailscale-cert and fleet-sentinel: units that
were still legitimately activating.

**Fix (c83c5a18).** `modules/services/agent-scheduler.nix` runs jobs through a
wrapper that maps flock's conflict code to a logged skip (exit 0) and passes any
other status through untouched; the audit runner waits for 600 s of uptime
before Step 1. A normal 05:00 run is hours past boot and waits not at all.

**Measured.** Gate: 120 s uptime waits the exact 2 s delta to 122, 90000 s waits
0 ms. Lock: job status 7 → 7, held lock → logged skip, exit 0, job not run (the
old form: exit 1, silent). Deployed 09:47 (`9y7m7akh`, runner `fmvr394`, wrapper
`ww3hi46`); the live run at 09:48 saw all 11 services NOMINAL, dispatched the 05:00
scorecard to #Fleet and took the quiet gate for 0 tokens.
