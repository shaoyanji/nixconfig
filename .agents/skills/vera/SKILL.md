---
name: vera
description: "Use vera-elven-goddess, the LiveTerminal 4 vCPU / 8 GiB Ubuntu sandbox, for Python, npm, Cargo, Go and Nix tool work that is too heavy for lumi or too storage-constrained for clanker; includes the sops-to-lt token renewal flow, fixed ZeroClaw lanes, and task vera:* invocation."
version: 0.2.0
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
| SSH alias | `vera-elven-goddess.lt.internal` |
| Tasks | `task vera:*` (`taskfiles/vera.yml`) |
| Implementation | `scripts/task/vera.sh` |
| Shape | 4 vCPU, 8 GiB RAM, 20 GiB root, Ubuntu 24.04, user `dev` |
| Auth | LiveTerminal API token in sops as `liveterminal.api_token` |

Vera is a clean build and language sandbox, not a fleet service host. Use it for
Python, npm, Cargo, Go and `nix shell` work that would exceed lumi's 961 MiB
RAM or spend clanker's limited storage. The repo, caches and fleet hosts remain
the source of truth; a result leaves vera only when copied back or committed
elsewhere.

## Who may use which lane

- **Operator shell on lumi**: use the `task vera:*` commands below. Lumi is the
  verified control host.
- **Another active fleet host**: first activate the Home Manager generation that
  renders `liveterminal-api-token`, install or repair `lt` with `task vera:cli`,
  then run `task vera:auth`. Until those steps succeed, that host is not a Vera
  control host.
- **Devin or another operator-directed agent in a normal lumi shell**: use the
  same task commands, never print the token, and stop at the first auth error.
- **ZeroClaw on lumi**: use only the fixed tools
  `fleet_host_control__vera_status`, `fleet_host_control__vera_ssh_probe`, and
  `fleet_host_control__vera_nix_hello`. Raw `shell`, raw `lt`, `lt term`,
  arbitrary SSH, token renewal, SSH config repair, and project shell work on
  Vera are operator-only. Approval cannot enable the excluded raw `shell` tool;
  that is structural risk policy, not a broken task.

The fixed ZeroClaw lanes are deliberately narrow proof and inspection lanes.
They do not turn Vera into a general remote shell for ZeroClaw.

## Reach it from an operator shell

```bash
task vera:status                      # lt auth, VPS state, ssh probe, resources, Nix
task vera:probe                       # SSH-only probe; skips the lt control-plane query
task vera:nix-hello                   # proves nix run nixpkgs#hello on Vera
task vera:ssh                         # interactive shell
task vera:ssh -- 'nproc; df -h /'     # one operator-approved command
```

The generated alias is `vera-elven-goddess.lt.internal`. `lt ssh-config` owns
`~/.ssh/liveterminal.conf`; do not edit that file by hand. On lumi,
`scripts/task/vera.sh` prefers `/usr/bin/ssh`, avoiding the harmless GSSAPI
warning printed by the Nix OpenSSH build.

Do not use `lt term vera-elven-goddess` as the fleet path. It is an interactive
LiveTerminal flow, not the reproducible SSH lane, and a sandboxed agent may be
forbidden from starting it even when approval is enabled.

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
task vera:up          # install or repair single-user Nix
task vera:nix-hello   # small end-to-end Nix proof
task vera:gc          # collect unreachable Nix paths
```

`vera:up` is idempotent. It installs single-user Nix with the upstream
checksummed installer in `--no-daemon` mode and writes
`~/.config/nix/nix.conf` with the fleet substituters, including the Numtide
llm-agents cache, plus bounded jobs and free-space defaults. Vera is not yet a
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

## Diagnose one layer at a time

Run these in order and stop at the first failing layer:

```bash
lt auth status                 # local credential exists, account selected, expiry
lt vps list --json             # control plane still sees vera-elven-goddess running
task vera:status               # combined auth/VPS/SSH/Nix readout
task vera:probe                # isolates SSH from the lt control-plane query
task vera:ssh-config           # regenerate ~/.ssh/liveterminal.conf if the alias is stale
task vera:auth                 # only after the sops secret is refreshed and activated
```

Meaning of the layers:

| Failure | Where it is | Next action |
| :--- | :--- | :--- |
| `lt auth status` fails or token is expired | local LiveTerminal credential | rotate through sops, activate Home Manager, then `task vera:auth` |
| `lt vps list --json` lacks the VPS or it is stopped | LiveTerminal control plane | operator inspects the LiveTerminal account/console |
| `task vera:status` reaches the VPS list but SSH fails | generated SSH config or certificate material | run `task vera:ssh-config`, then `task vera:probe` |
| `task vera:probe` works but `nix` is absent | Vera guest setup | run `task vera:up` |
| `task vera:nix-hello` fails after probe works | Vera Nix/cache setup | inspect the exact error, then repair with `task vera:up` |

`Local storage is unavailable, unsafe or locked` is a client-side `lt` error.
It means the local CLI could not use its credential/session storage, often
because the process sandbox, home directory permissions, or config directory
state do not permit it. It happens before the network and before SSH; it does
**not** mean Vera's disk is full or that OpenSSH reached Vera and failed. Do not
work around it by pasting the token into argv, copying the token into a
workspace, or editing generated SSH files. Leave the sandbox and run the sops
renewal path as the operator.

## When ZeroClaw is blocked

ZeroClaw should report the exact fixed-tool result and stop. Examples:

- `fleet_host_control__vera_status` fails with local-storage/auth text → ask the
  operator to run `task vera:auth` from lumi after the sops secret is active.
- `fleet_host_control__vera_status` shows the VPS but SSH fails → ask the
  operator to run `task vera:ssh-config`, then retry
  `fleet_host_control__vera_ssh_probe`.
- `fleet_host_control__vera_ssh_probe` works but Nix is absent → ask the
  operator to run `task vera:up`.
- A Python/npm/Cargo/Go build or arbitrary command is needed → operator or a
  normal operator-directed shell runs it; ZeroClaw must not request raw shell
  or `lt` access for it.

A 90-day expiry is normal. Rotate the token in sops and activate Home Manager
before running `vera:auth`; do not paste the token into shell argv, chat, xs,
or an SSH config.

Truth: `scripts/task/vera.sh` and `taskfiles/vera.yml`; the ZeroClaw fixed lane
is `modules/user/ai/zeroclaw.nix`; the host facts are `inventory.toml` host
`vera`.
