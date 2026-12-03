# PostgreSQL 19 migration — frieren and delphi

Task: move both postgres hosts to PG 19 after the nixos-26.11 channel switch, with no
empty-cluster incident and no service loss beyond the pg_upgrade window itself.

## Verified facts (2026-11-30, measured not remembered)

- **postgresql_19 is 19.0 final in the nixos-26.11 stable pin.** No unstable channel is
  needed; the pin the fleet moved to in `ac5088fd` already carries it, so "choose that
  nixpkgs" means the stable pin, not a channel island.
- pgvector 0.8.7 and vectorchord 1.1.1 **eval for pg17, pg18 and pg19** in the pin, and
  every one of postgres 17.12 / 18.7 / 19.0 plus both extensions is substitutable from
  cache.nixos.org (narinfo 200) — no host compiles postgres or the Rust extension.
- **frieren live: PG 17.12**, dataDir `/var/lib/postgresql/17` — 416 MiB whole cluster,
  755 GiB free on `/` (probed 2026-12-03, so copy mode is not space-blocked).
  Databases: `immich` (vector 0.8.7, vchord 1.1.1, cube, earthdistance, pg_trgm, unaccent),
  `atuin` and `fleet` (plpgsql only).
- **delphi live: PG 19.0** — measured on the host on 2026-12-03, not read from the
  dump headers: `psql -V` answers 19.0, `version()` answers `PostgreSQL 19.0 on
  aarch64-unknown-linux-gnu`, and `pg_controldata /var/lib/postgresql/19` reads "in
  production". The earlier "16.16" reading came from the nightly dumps in
  `/srv/backup/offload/delphi-postgres` and was a day behind the 2026-11-30
  migration. Databases: `email_archive` (pg_trgm 1.6 + plpgsql), `umami`,
  `miniflux`. mataroa and zettel-graph do not use postgres. The shut-down old
  cluster is still at `/var/lib/postgresql/16` (273M) as the rollback, beside the
  pre-upgrade dump (`pre-pg19-final-20261130-1641.sql.gz`) and one leftover failed
  initdb (`19.initdb-nochecksum-20261130-1642`, 40M — the checksum trap above).
- The stateVersion ladder means **the channel switch itself moves nothing**: the pg18
  default only applies to stateVersion ≥ 26.11. frieren (26.05) stays 17, delphi (25.05)
  stays 16 even with no pin. The pins are insurance against a ladder misread, not a fix
  for an imminent break.
- immich in the pin is 3.4.2 and its module now wires **both** pgvector and vectorchord
  into the cluster with `shared_preload_libraries = ["vchord.so"]` — frieren's live
  cluster already loads vchord 1.1.1 that way (probed 2026-12-03), so the switch adds
  no extension the pg17 cluster lacks. That is an immich-module concern, independent
  of the pg19 migration.

## Why the migration can never ride the channel switch

`services.postgresql.dataDir` defaults to `/var/lib/postgresql/<psqlSchema>`. A rebuild
that changes the package major without a prior pg_upgrade starts the new major against
an EMPTY directory: every consumer sees a fresh database while the real data sits one
directory over. So the pin flip is always a separate commit after `upgrade-pg-cluster`
has run, never part of the Dec 1 switch.

## Status: both hosts on 19

- **delphi migrated 2026-11-30** (commit `477cb573`): pg_upgrade moved the 16.16 cluster
  (email_archive, umami, miniflux) to `/var/lib/postgresql/19` after enabling data
  checksums on the old cluster — PG 19's initdb defaults to checksums on and pg_upgrade
  refuses a mismatch. delphi now pins `pkgs.postgresql_19` and the upgrade tooling
  retired there. frieren's live cluster already has `data_checksums = on`, so the
  gotcha does not apply to it.
- **frieren migrated 2026-12-03**: pg_upgrade moved the 17.12 cluster (immich, atuin,
  fleet) to `/var/lib/postgresql/19`, the pin flipped in the same edit, and the rebuild
  came up on generation 326. Verified live: 19.0 in production, `vchord.so` preloaded,
  immich 654 assets / 10 people, fleet 2 422 turns, atuin 32 938 store rows,
  `vacuumdb --all --analyze-in-stages` rc=0, 19's `pg_dump` reads the cluster (21 MB for
  immich), immich-server and atuin active with `:2283/api/server/ping` 200,
  `task checks:host HOST=frieren` rc=0, and `services:validate:host:frieren` reports
  systemd `running`. `/var/lib/postgresql/17` is untouched as the rollback.

  The first `upgrade-pg-cluster` run failed at pg_upgrade's library check: `could not
  load library "vchord": ERROR: vchord must be loaded via shared_preload_libraries`.
  initdb writes a default `postgresql.conf` and NixOS only rewrites it on activation —
  which happens after the pin flip — so the check ran against a cluster that did not
  preload vchord. The script now carries `pg.settings.shared_preload_libraries` into the
  new cluster's conf before pg_upgrade; the migration above ran with that line in place.
  Two adjacent traps: a detached rebuild under `systemd-run` has no `nixos-rebuild` on
  PATH (call `/run/current-system/sw/bin/nixos-rebuild`), and as root Nix refuses the
  git tree of a repo owned by `devji` ("not owned by current user"), so build with
  `--flake path:/Volumes/data/projects/nixconfig#frieren`.

## What is already landed

- `modules/services/postgres-upgrade.nix` — ships `upgrade-pg-cluster` on the host.
  The new package is built as `target.withPackages config.services.postgresql.extensions`,
  so the extension set cannot drift from what the cluster actually loads (immich's
  pgvector+vectorchord come through that exact option). Copy mode by default, never
  clobbers an existing new datadir, refuses if the old cluster is missing or disk is short.
- frieren: `services.postgresql.package = pkgs.postgresql_19`, and `postgresqlUpgrade`
  retired with the migration — it asserts the target differs from the running major
  (hosts/frieren/infra-stack.nix).
- delphi: `services.postgresql.package = pkgs.postgresql_19` — the pin flipped with
  the migration (hosts/delphi/backups.nix), and `postgresqlUpgrade` is retired there.

## Execution runbook — per host, after the channel switch is verified green

Do frieren first; it is the local host and the smaller blast radius. delphi needs an
interactive tailscale ssh check, which automation cannot do unattended.

1. **Pre-flight**
   - channel-switch generation verified green: `task checks:host HOST=<host>` and the
     sentinel ledger quiet
   - tonight's backup fresh: frieren `/srv/backup/postgresql/immich.sql.gz`,
     delphi `/var/backup/postgresql/*.sql.gz` mirrored to frieren's offload — verify
     the timestamp is inside 24 h
   - postgres-backup-drill last run green on delphi
2. **Migrate** (downtime window: postgres consumers degrade, minutes not hours —
   frieren's cluster is 416 MiB, delphi's smaller)
   - `sudo upgrade-pg-cluster` as root — it stops postgresql, initdb's the new cluster,
     carries `shared_preload_libraries` into that cluster's conf, then runs pg_upgrade
     with the matching extension set, copy mode. A library that refuses an on-demand
     load (vchord does) fails this step otherwise.
3. **Flip the pin** — `services.postgresql.package = pkgs.postgresql_19` in the same
   host file, push, rebuild. The service starts against the migrated dataDir.
4. **Post-migration**
   - `sudo -u postgres /nix/store/.../bin/vacuumdb --all --analyze-in-stages`
     (the exact path prints at the end of the upgrade run)
   - frieren: `vector` AND `vchord` load in the immich database; immich-server,
     atuin and the fleet projection reconnect
   - delphi: email-archive API answers on 8450, miniflux and umami connect,
     mail-atlas tagger runs clean
   - `task checks:host HOST=<host>` on the new generation
5. **Cleanup** — only after a full day green: remove the old dataDir
   (`/var/lib/postgresql/16` / `17`) in a separate commit-free shell step, and record
   the xs turn `OUTCOME=done` naming the generation.

## Rollback

Copy mode means the old cluster is untouched. Rollback is: flip the pin back, rebuild —
the old major starts against its own untouched dataDir. This is why --link is not the
default.

## Deferred

- PG 19 is a .0 major. The directive chose it because it is available and substitutable;
  the fallback if a .0 defect surfaces is the same runbook with `targetPackage` and the
  pin moved to `pkgs.postgresql_18` — a one-line change in two files.
- The execution itself is NOT done in this lane: it needs the channel switch green first
  and an interactive tailscale ssh check for delphi. The lane delivers everything the
  execution needs to be a thirty-minute per-host operation.
