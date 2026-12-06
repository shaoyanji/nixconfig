# BurgerNAS window measurement

Evidence leaf for the AGENTS.nix notes `burgernas-auth-retry-prestage` and `burgernas-restic-ssh-auth-broken-2026-12-03`. The question: can one cold-wake night of `restic-backups-frieren-burgernas.service` fit the 02:30–04:00 window that ends at the DSM scheduled poweroff?

## Night read 2026-12-05

The chain fired exactly as written — magic packet, port open after 2s, "SSH auth ready after 5s of probing" — so the auth question is answered in production. The unit still failed for the window reason.

## Night read 2026-12-06 (the measurement)

Wake chain, healthy and not the problem:

```
02:30:09  magic packet sent
02:31:45  SSH port open (+40s, NAS still booting)
02:31:59  publickey auth ready (+10s)
02:33:03  sftp-server present (+40s)
02:33:14  restic scanning — 3min08s wake total
```

The scan:

- `no parent snapshot found, will read all files` — no usable parent exists at all (not even 2026-10-31), so every night is a full scan.
- 306.7 GiB read in 107 minutes before death, ~48 MB/s, still incomplete. A full scan needs more than 110 minutes against the 87 the window leaves after wake (02:33 → 04:00).
- 1.8 GiB outgoing in the same span — dedup proves the write side is small; with a parent, incrementals measure in minutes.

The death:

```
04:00    DSM scheduled poweroff — ssh exit 255 from 04:03:14
04:03→04:18  lock-refresh failures every 5min
04:20:45 Fatal: unable to save snapshot: context canceled, status=130
```

(autoUpgrade also fired 04:00 this night; its move to 05:00 landed after this run — the DSM poweroff is the wall that does not move.)

## The compounding trap

no parent → full scan → cannot fit the window → no snapshot → no parent. restic does not resume incomplete snapshots, so the window math never improves by itself. **The window cannot bootstrap the first snapshot at any scanning throughput this host has shown; the bootstrap has to come from outside the window** — one daytime seed or one extended night with the DSM poweroff held off — after which the window fits trivially.

Sentinel ledger job row 2026-12-06: `exit-code`, matching the journal.

Reproduce: `journalctl -u restic-backups-frieren-burgernas.service --since today` on frieren; the fleet-sentinel ledger job row on delphi.
