# Vera disk hygiene — watermarks, weekly gc, root-first collection

Vera (`vera-elven-goddess`, the LiveTerminal batch + browser sandbox: 4 vCPU,
8 GiB RAM, 20 GB disk) is ephemeral by design, so its disk strategy is
aggressive: worst case is a re-provision, and the only durable bytes are the
qdrant env file (`~/.config/qdrant-fleet/env`) and `~/SYSTEM.md`. This page is
the repo copy of the audit that lives there; the vera skill carries the role.

## Verified facts (measured on vera 2026-12-03, not remembered)

- **16G/20G used, 3.4G free** before any intervention; **8.2G free** after.
- `/nix/store` was **8.0G** — the lever; everything else was rounding. After
  collection it is **4.0G** (7,449 store paths deleted, 3.0 GiB freed — the
  collector's own report).
- **323 GC roots** pinned the store. Roots are the cause, the store is the
  symptom: stale per-user profile generations and per-project `result` links
  pin paths forever, so a collection without root hygiene frees little.
- **No GC automation existed at all**: no nix-gc timer, and
  `grep -iE 'gc|min-free|max-free' /etc/nix/nix.conf` matched nothing.
- Cache composition surprised the first guess: the 1.2G `~/.cache` was **not**
  browser artifacts. It was `liveterminal` (564M) and `vera-lane` (225M)
  platform state — left intact, flushing risks the lane itself — plus
  `nix`/`go-build`/`zig` compiler caches (~400M), which regenerate freely and
  were flushed. Secondary debris: `/tmp` 558M, uncapped journald.

## Strategy

1. **Root hygiene before collection.** Wipe profile history and cull dead
   `result` links first, or the collect frees nothing:

   ```bash
   nix profile wipe-history --older-than 7d        # per profile, drops generations
   find ~ -maxdepth 3 -name result -type l -delete # dead build links, review first
   nix store gc                                    # the collection itself
   ```

2. **Watermark collection, not an event trigger.** A batch box has spiky usage,
   so the store should self-trim when free space crosses a floor. **Operator
   step (sudo):** edit `/etc/nix/nix.conf` to carry

   ```
   min-free = 2G
   max-free = 4G
   ```

3. **A weekly belt to the watermark's braces** — deployed
   (`nix-gc-weekly.timer`, user timer, Sundays 06:00 plus up to 30min jitter,
   `Persistent=true`, shaped like `qdrant-fleet-sync.timer`): wipe profile
   history older than 7d, then `nix store gc`. The unit bodies are in
   `~/.config/systemd/user/` on vera.

4. **Cache and journal, honestly scoped.** Flush only pure-regeneration caches
   (`~/.cache/nix`, `go-build`, `zig`); leave `liveterminal` and `vera-lane`
   alone. Cap the journal when it next matters: `sudo journalctl
   --vacuum-size=100M` (sudo, operator step).

## Verification habit

`df -h /` plus `du -sh /nix/store` before and after any change, and record the
pair in `~/SYSTEM.md` — the 2026-12-03 outcome is there. Numbers without a
measured before are decoration.
