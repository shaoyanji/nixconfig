---
name: vera
description: "Use vera-elven-goddess, the LiveTerminal 4 vCPU / 8 GiB Ubuntu sandbox, for Python, npm, Cargo, Go and Nix tool work that is too heavy for lumi or too storage-constrained for clanker; includes the sops-to-lt token renewal flow and task vera:* invocation."
version: 0.1.0
author: Shaoyan Ji (shaoyanji), Devin
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['vera', 'liveterminal', 'vps', 'ssh', 'nix', 'sandbox', 'offload']
    related_skills: ['instabox', 'infra', 'host-facts', 'task-plane']
---

# vera — LiveTerminal development sandbox

| | |
| :--- | :--- |
| Host | `vera-elven-goddess` (`inventory.toml` key `vera`) |
| SSH | `ssh vera-elven-goddess.lt.internal` |
| Tasks | `task vera:*` (`taskfiles/vera.yml`) |
| Implementation | `scripts/task/vera.sh` |
| Shape | 4 vCPU, 8 GiB RAM, 20 GiB root, Ubuntu 24.04, user `dev` |
| Auth | LiveTerminal API token in sops as `liveterminal.api_token` |

Vera is a clean build and language sandbox, not a fleet service host. Use it for
Python, npm, Cargo, Go and `nix shell` work that would exceed lumi's 961 MiB
RAM or spend clanker's limited storage. The repo, caches and fleet hosts remain
the source of truth; a result leaves vera only when copied back or committed
elsewhere.

## Reach it

```bash
task vera:status                      # auth, VPS state, ssh probe, resources, Nix
task vera:ssh                         # interactive shell
task vera:ssh -- 'nproc; df -h /'     # one command
```

The generated alias is `vera-elven-goddess.lt.internal`. `lt ssh-config` owns
`~/.ssh/liveterminal.conf`; do not edit that file by hand. On lumi,
`/usr/bin/ssh` avoids the harmless GSSAPI warning printed by the Nix OpenSSH
build.

## Token renewal

The API token lasts at most 90 days. The fleet path is sops, not browser login:

1. Store the new token in canonical `modules/secrets/secrets.yaml` at
   `liveterminal.api_token`; never edit only the `modules/secrets.yaml` mirror.
2. Run `task infra:secrets:sync` and commit the submodule plus the parent mirror.
3. Activate the Home Manager generation on the control host. The secret is
   rendered as `liveterminal-api-token` in the user runtime secrets directory.
4. Run `task vera:auth`.

`lt auth configure` refuses symlinked token files, so `vera:auth` copies the
sops-rendered secret into the stable regular file
`~/.config/liveterminal/api-token` with mode 0600, configures `lt`, selects the
sole account (or `LT_ACCOUNT=<accountId>`), refreshes SSH config and prints
`lt auth status`. The token value is never printed.

## Nix and development work

```bash
task vera:up     # install or repair single-user Nix
task vera:gc     # collect unreachable Nix paths
```

`vera:up` is idempotent. It installs single-user Nix with the upstream
checksummed installer in `--no-daemon` mode and writes
`~/.config/nix/nix.conf` with the fleet substituters, `max-jobs = 4`,
`cores = 1`, `sandbox = false` and free-space bounds. Vera is not yet a
flake-managed Home Manager host; use plain project toolchains or `nix shell`
rather than expecting `home-manager` there.

Good work for vera:

- Python virtualenv, test and packaging runs
- npm install/build/test runs
- Cargo target directories and release builds
- Go module builds and tests
- Nix shells and medium compilation jobs that produce a copied-back result

Bad work for vera:

- production services or always-on state
- fleet sops keys, cache signing keys or deploy credentials
- unbounded language-toolchain caches on the 20 GiB root disk
- treating it as a NixOS or Home Manager host before the flake declares one

## If ssh fails

Read the first failing layer in order:

```bash
lt auth status                 # credential and expiry
lt account list --json         # selected account exists
lt vps list --json             # VPS exists and is running
task vera:ssh-config           # regenerate the SSH alias
task vera:auth                 # only after the sops secret is refreshed
```

A 90-day expiry is normal. Rotate the token in sops and activate Home Manager
before running `vera:auth`; do not paste the token into shell argv or an SSH
config.

Truth: `scripts/task/vera.sh` and `taskfiles/vera.yml`; the host facts are
`inventory.toml` host `vera`.
