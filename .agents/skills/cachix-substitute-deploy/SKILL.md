---
name: cachix-substitute-deploy
description: "Deploy a constrained host from a CI-built Cachix closure, never a local build."
version: 0.1.0
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['cachix', 'deploy', 'substitute', 'lumi', 'home-manager', 'ci']
    related_skills: ['infra', 'nixos-deploy']
---

# cachix-substitute-deploy — CI builds, Cachix serves, the host substitutes

A constrained host (`max-jobs = 0`, no local compile) activates a new closure by
substituting from Cachix. GitHub Actions builds and **pushes**; the target host
only fetches and runs `activate`. Never push Cachix from frieren: the NAS is the
fleet DNS resolver and its build saturates the disk that answers every client.

Use when a Home Manager activation must land on a host whose normal builder is
unavailable (e.g. clanker reports `/data` below its overlay minimum) or when a
change must be proven substitutable before activation. Do not use for NixOS host
switches — use `infra:plan:host:<h>` / `infra:apply:host:<h>`.

## Prerequisites

- The commit is on `origin/main`; a dispatched workflow builds that commit.
- `CACHIX_AUTH_TOKEN` is a GitHub Actions secret; no token on the target.
- Target's `/etc/nix/nix.conf` lists `https://shaoyanji.cachix.org` in
  `substituters` with its matching `trusted-public-keys` (lumi already does).

## Procedure

1. **Dispatch CI for the one host.** `task dev:ci:trigger:<h>` is
   `gh workflow run nixcachix.yml -f host=<h>`; add `-f shared_strategy=none`
   via `gh workflow run` directly when the change is host-local. Wait for
   `gh run view <run-id>` to reach `completed success`. Gate: the
   `build-machines (<h>, home, …, homeConfigurations.<h>.activationPackage)`
   job succeeded — without it Cachix has no closure to serve.
2. **Confirm the cache serves that exact path.** Read the output path:
   `nix eval --raw '.?submodules=1#homeConfigurations.<h>.activationPackage.outPath'`.
   Take its store hash and check `https://shaoyanji.cachix.org/<hash>.narinfo`
   returns HTTP 200. A 404 means CI built a different tree — re-check that the
   workflow ran on the pushed commit; do not activate.
3. **Prove zero local builds on the target.** Over SSH, in the host's clean
   checkout:
   `nix build --dry-run --max-jobs 0 '.?submodules=1#homeConfigurations.<h>.activationPackage'`.
   The output must say `these N paths will be fetched`. Any `will be built`
   line means the closure is incomplete — stop instead of compiling there.
4. **Substitute.** Over SSH, with
   `NIX_CONFIG=$'max-jobs = 0\nbuilders =\nsubstituters = https://shaoyanji.cachix.org https://cache.nixos.org'`,
   run `nix build --no-link --print-out-paths '.?submodules=1#homeConfigurations.<h>.activationPackage'`.
   Gate: the printed path equals step 2's path.
5. **Activate the exact path.** With `NIX_CONFIG=$'max-jobs = 0\nbuilders ='`,
   run `<activation-path>/activate` on the target. Gate: exit 0 and
   `readlink -f ~/.local/state/nix/profiles/home-manager` equals the path.
   Keep `max-jobs = 0` so activation realizes no derivation locally.
6. **Verify the artifact, not the socket.** Check the file or service the
   change was for (e.g. `grep -c hermes@managed-instance
   ~/.ssh/authorized_keys`) and reset a stale failed activation unit with
   `systemctl --user reset-failed lumi-home-manager-update.service`.

## Why not the other lanes

- `lumi:hm:switch` / `lumi:hm:update` call `clanker:closure`, which needs 1 GiB
  free on the builder's `/data`. When that gate fails the change is still
  correct — the builder is full. Do not clean overlay caches just to proceed.
- Pushing from frieren with `dev:nixbuild:warm` spends the remote-builder budget
  and copies from the DNS host; CI already does this on every push.
- `infra:apply:host:<h>` serves LAN NixOS hosts from harmonia; it does not
  activate Home Manager generations.

## Pitfalls

- A `github:` flake ref is a tarball and rejects `?submodules=1`; keep the
  on-host ref as `.?submodules=1` in a checkout for a path match with CI's
  git-tree build.
- Cachix can serve the generation path while a small helper still comes from
  the edge cache; both are substitute hits, neither is a build.
- A failed earlier `hm-update` leaves the unit failed after a successful manual
  activation; reset it so the next daily run starts clean.
- Never print a token or a decrypted secret; check presence by name or length.

## Verification

CI job success + narinfo HTTP 200 + dry-run with only `will be fetched` +
activation exit 0 + the changed artifact checked on the target + xs `done` turn
naming the commit and the gate.

Truth: `taskfiles/infra.yml` — the activation lane contract; `scripts/task/lumi-control.sh` — the `max-jobs = 0` activation sequence.
