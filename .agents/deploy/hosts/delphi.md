# delphi — OCI Ampere A1 provisioning & verification

Contract: `inventory.toml [hosts.delphi]`, `flake/host-inventory.nix`.
Config: `hosts/delphi/{configuration,disko,hardware-configuration}.nix`.
Nothing here is executable truth — the commands are the runbook, the flake is the config.

**Target:** OCI `VM.Standard.A1.Flex`, **2 OCPU / 11 GiB** (measured; the 4 OCPU / 24 GB
figure was the shape ceiling, not what was created), aarch64-linux, 200 GB paravirt
boot volume on `/dev/sda` (GPT/UEFI, confirmed by `lsblk`).
Reached as `ubuntu@92.5.115.103` pre-install, `devji@92.5.115.103` after.

Jobs: **webserver** (nginx + `/healthz`), **hermes agent** (CLI + gateway,
own Telegram bot), **tailnet resolver** (crab-hole on the shared `10.99.0.53`).
The fourth job — the **`sandbox` microVM guest** — is retired (below).

## Switching this host from the NAS

`ssh delphi` does not resolve on frieren, and every tailnet form of the name now
lands on **Tailscale SSH**, which demands a browser check per client: measured
2026-11-04 from frieren, `devji@delphi.cloudforest-kardashev.ts.net`,
`devji@100.123.145.53` and `root@…` all answered *"requires an additional
check"* and blocked. The door that works is the **public name** the install
used — `devji@delphi.bountystash.com`, BatchMode-safe over 22, with the fleet
user certificate, NOPASSWD sudo, and `devji` in `wheel` so it is a trusted user
for `nix copy`. Use the name, not the IP it resolves to: `inventory.toml` records
the public IP as ephemeral, so an address that works today can move without a
config change.

The switch never reads a checkout on the host. `/root/Documents/nixconfig` was a
leftover October clone — `main` at `e1216fa2` (2026-10-26), never fetched,
`modules/secrets` uninitialised, and no unit, `/etc/nixos` file or keeper path
naming it — removed on 2026-12-02 with its refs kept in
`/root/delphi-oct-clone-e1216fa2-20261202.bundle`. Its history was *not* this
tree's (the same commit subject exists here as `57679c54`), so it could never
fast-forward to what runs; a `nixos-rebuild --flake` there rebuilt October. The
deployed commit, `c91730ad`, is on `origin/main`, so there is a published tree to
reconcile the host against.

delphi is `warmOn = "self"` (`inventory.cache.delphi`): it builds its own
fleet-specific derivations and substitutes the rest from cachix, so no builder is
involved and no push is needed:

```bash
nix flake archive --to ssh://devji@delphi.bountystash.com '.?submodules=1'   # ~1 min
ssh devji@delphi.bountystash.com 'sudo nixos-rebuild switch --flake /nix/store/<src>#delphi'
```

Run the switch **detached** (`systemd-run --unit=… --collect`) so a dropped
connection cannot kill activation mid-way — and give that unit a PATH:
`--setenv=PATH=/run/current-system/sw/bin:/run/wrappers/bin`. Without it
`nixos-rebuild`'s Python dies on `[Errno 2] No such file or directory: 'test'`
**after** a successful build, so the closure is ready and the switch never
happened (measured 2026-11-04; the retry took 9 s because everything was warm).
Check the delta first with `nix build --dry-run --json --builders ""`: an aarch64
paperless rebuild is ~41 minutes, a config-only change is ~18 small derivations.

## Guest layer — retired

The `sandbox` microVM was removed at e8e87ea2 (OCI A1 exposes no KVM): no `microvm*`
units exist, `sandbox` resolves nowhere, and the `/microvm/*` proxy paths answer 404.
Rationale and the traps that shaped the guest stay in the `AGENTS.nix` note
`microvm-guests` (`task ops:notes:show ID=microvm-guests`); the guest module and the
in-guest slides terminal deck are git history — no inventory knob revives either,
and the only microvm shape in the fleet is frieren's canary (`task vm:canary:ssh`).
Measured 2026-12-05: `/slideshow/` still answers 200 on the public name and a `slides`
hop account exists, but the hop has no guest behind it. They are dead edge residue,
not a revival path.

## Runtime layer (moved)

The DeepSeek harness, the tailnet service mounts, the three offloaded services, the
Gemini capsule and the compiled dossier/console live in
[`docs/delphi-runtime.md`](../../../docs/delphi-runtime.md). What stays here is how to
reach the host, the guest layer, and what this install fixed.

## Install (moved)

The fresh-install walkthrough — phases 0 to 5, including the OCI security-list
traps and the HTTPS/autoUpgrade path — is [`docs/delphi-install.md`](../../../docs/delphi-install.md).
What a running delphi needs instead is the runtime layer above and the traps below.

## DNS failover topology

Why `10.99.0.53`, what a VIP buys, how the pair is approved: `docs/dns-failover.md`.
delphi is the only member today, so the /32 is served by delphi alone.

## Fixed during this install (they were not config typos)

- `disko` has **no `label` option** on a filesystem content — a stable handle comes from
  the partition `name` (`disk-main-root`, `disk-main-ESP`). Caught by `checks:host MODE=eval`.
- **crab-hole v0.1.12 has no `tcp` downstream protocol** (`udp|tls|https|quic`). No
  DNS-over-TCP, so no truncation retry. Caught only by the build (`validate-config`).
- **`.#homeAgents.<host>` was an x86_64-pinned derivation** (`agentDocs.writeText`), so
  no aarch64 host could build its `~/AGENTS.md`; it is pure text and is now
  `builtins.toFile`. Caught only by the build on the target.
- **User lingering was undeclared fleet-wide** (frieren had `loginctl enable-linger` by
  hand). `users.users.devji.linger = true` on delphi is what lets `hermes-gateway`
  survive logout and start at boot.

## Never on this host

- **MicroVM guests.** No `microvm*` unit exists here, so one is not a fault to chase.
  `checks:units` skips `microvm*` defensively because starting a guest on this KVM-less
  host is a known failure — never start one to "see what happens".
