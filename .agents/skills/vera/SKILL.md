---
name: vera
description: "Pick me when work needs the vera-elven-goddess LiveTerminal sandbox (4 vCPU / 8 GiB Ubuntu 24.04) instead of lumi or clanker: Python, npm, Cargo, Go, Nix, and the fleet's browser host for job boards and application pages."
version: 0.3.1
author: Shaoyan Ji (shaoyanji), Devin
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['vera', 'liveterminal', 'vps', 'ssh', 'nix', 'sandbox', 'offload', 'browser']
    related_skills: ['instabox', 'infra', 'host-facts', 'task-plane', 'agent-browser']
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

Vera is a clean build, language and browser sandbox. Use it for work that would
exceed lumi's 961 MiB RAM or spend clanker's limited storage. The repo, caches
and fleet hosts remain the source of truth; a result leaves Vera only when
copied back or committed elsewhere.

## What vera is for — the offload doctrine (operator-set 2026-12-03)

Vera is the fleet's **stateless batch and browser plane**, never a service
host: 20 GB ephemeral disk owns nothing durable, but tailnet membership
(2026-12-03) lets it read and write the tailnet APIs directly.

1. **Browser automation for lumi and delphi's stack and workflow** — the
   primary role. Chrome-class memory cannot run on lumi's 961 MiB or
   delphi's 2 OCPU, so any agent-browser/firecrawl need those hosts meet —
   job boards today, their general web workflows as they grow — runs here.
2. **Mail triage batch passes** — approved: scoring/linking sweeps over
   `delphi:8450` (jev-email-cleansing shape, appflow linking) run here
   instead of on delphi.
3. **qdrant-fleet weekly email sync** — deployed, see the qdrant-fleet skill.
4. **Nix builds: strict fallback only** — nixbuild.net is the build plane;
   vera builds only when that is unavailable.

## Who may use which lane

- **Any fleet host**: use the `task vera:*` commands below. When a host has no
  `lt` of its own, `vera.sh` runs the `lt` command and the ssh hop on lumi and
  re-quotes the arguments per hop, so delphi, eisen and frieren reach vera
  without installing anything. `lt` is a glibc-dynamic binary and NixOS cannot
  exec it — `task vera:cli` there fails with "This build cannot run on this OS",
  which is expected, not a broken install. Only lumi, which owns the credential,
  runs `lt` locally.
- **ZeroClaw on lumi**: the operator has enabled the yolo risk profile. Raw
  `shell` is available, so use `lt`, SSH, tmux and Vera directly. The fixed
  `fleet_host_control__vera_*` aliases are proof shortcuts, not boundaries.
- **Any agent**: never paste, print, copy, or probe the LiveTerminal token.
  Credentials stay in files owned by the operator-controlled host.

## Reach it

```bash
task vera:status                      # lt auth, VPS state, ssh probe, resources, Nix
task vera:probe                       # SSH-only probe; skips the lt control-plane query
task vera:nix-hello                   # proves nix run nixpkgs#hello on Vera
task vera:ssh                         # interactive shell
task vera:ssh -- 'nproc; df -h /'     # one noninteractive command
```

The generated alias is `vera-elven-goddess.lt.internal`. `lt ssh-config` owns
`~/.ssh/liveterminal.conf`; do not edit that file by hand. On lumi,
`scripts/task/vera.sh` prefers `/usr/bin/ssh`, avoiding the harmless GSSAPI
warning printed by the Nix OpenSSH build.

## `lt term` terminal driving

There is no `lt screen` subcommand. LiveTerminal's persistent terminal surface
is `lt term [VPS] --session NAME`; it is interactive and needs a terminal. Drive
it through a detached tmux session when the caller is an agent:

```bash
tmux -L zc-vera new-session -d -s vera \
  "$HOME/.local/bin/lt term vera-elven-goddess --session agent-browser"
tmux -L zc-vera send-keys -t vera 'echo vera-ready; nproc' Enter
sleep 2
tmux -L zc-vera capture-pane -p -t vera -S -80
```

Send one command at a time with `send-keys`, then inspect the terminal with
`capture-pane`. Detaching or disconnecting does not end the Vera-side session;
`lt term ... --session agent-browser` reattaches it. For a simple noninteractive
command, direct SSH is cheaper:

```bash
ssh vera-elven-goddess.lt.internal 'nproc; command -v nix; nix --version'
```

## LiveTerminal desktop: `lt-screen`

`lt-screen` exists only inside Vera at `/usr/local/bin/lt-screen`; it is absent
on lumi. From lumi or ZeroClaw, reach it through SSH:

```bash
ssh vera-elven-goddess.lt.internal 'lt-screen status'
ssh vera-elven-goddess.lt.internal 'lt-screen start'
ssh vera-elven-goddess.lt.internal 'lt-screen browser https://example.com'
ssh vera-elven-goddess.lt.internal 'lt-screen term demo'
ssh vera-elven-goddess.lt.internal 'lt-screen read demo'
ssh vera-elven-goddess.lt.internal 'lt-screen stop'
```

Commands are `start`, `env`, `browser`, `term`, `type`, `read`, `ask`, `touch`,
`stop` and `status`: `start` opens the desktop and holds the single agent mark
(`touch` renews it, `stop` releases it, ~2 GiB), `term`/`type`/`read` drive a
shared terminal on it, and `ask` waits for a person — never in an unattended
proof. Proven 2026-11-30 over SSH with every command except `ask`.

`lt-screen` is neither `agent-browser` nor `lt term`: `agent-browser` is a
headless CLI browser, `lt term` is a persistent terminal session, and
`lt-screen` is the visible Ubuntu desktop. An `agent-browser` proof does not
prove that the visible desktop works.

## Browser work on Vera

Chrome and its runtime memory stay on Vera, never on lumi's 961 MiB or
`delphi`'s 2 OCPU. The tools are installed, not acquired per run: `agent-browser
0.43.0` and `lt-screen`/`agent-desktop` in `/usr/local/bin`, `firecrawl-local
0.1.1` on loopback `:3002`, plus node/npm/pnpm, python3 and cargo.
`task vera:tools` prints the probe; `inventory.toml` keeps the record.

Vera joined the tailnet 2026-12-03 (`vera`, 100.114.16.46 — `tailscale ping
vera` proves it). It can now read and write the tailnet services directly:
the email-atlas and appflow APIs on `delphi:8450` need no hop, so sweeps and
triage on Vera talk to the same databases the fleet does. The two-hop lane
(your host → lumi → vera's LiveTerminal alias) that `scripts/task/vera-lane.sh`
owns is still how you reach vera the machine, since the lt alias is what
ssh-config knows; prefer its tasks to a hand-built `ssh` line.

```bash
task vera:tools                                  # binaries, versions, :3002 health
task vera:browser -- open https://job-boards.greenhouse.io/anthropic
task vera:page -- https://job-boards.greenhouse.io/anthropic   # postings, as JSON
task vera:jd -- anthropic-platform <posting url>              # the ad, into appflow's jd dir
task vera:scrape -- <url>                        # markdown via firecrawl-local
task vera:scout -- --url <board> [--apply]       # dedupe + file through apps:scout
```

Three traps cost a run each. Chromium needs `--no-sandbox` (the store cannot
ship a root-owned setuid helper), which the lane sets through
`AGENT_BROWSER_ARGS`; each session gets its own profile under
`~/.cache/vera-lane` so it never collides with the LiveTerminal desktop
browser's `SingletonLock`; and a datacenter IP is walled by some German boards
(arbeitnow answers `Just a moment…`, Stepstone drops the HTTP/2 connection), so
`vera:jd` falls back to `fetch-broker` lane `local`, the residential render door
on frieren. Nav with no section headings is refused (exit 3), never an ad.

Snapshot after opening or acting (refs belong to the current snapshot), bound
hangs with `timeout`, and close with `task vera:browser -- close`.

## Credentials belong to lumi

`rbw` is unlocked on lumi and nowhere else; vera holds no fleet secret.
`task vera:vault -- appflow/<item> [field]` reads one allowlisted field there
(`RBW_ALLOW`, default `appflow/*`), and `task vera:login -- <name> <url>
appflow/<item>` feeds it to `agent-browser auth save` over stdin. A locked
agent is exit 4 naming the unlock command — never a typed password, never argv.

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
checksummed installer in `--no-daemon` mode and writes `~/.config/nix/nix.conf`
with the fleet substituters, including the Numtide llm-agents cache, plus
bounded jobs and free-space defaults. Vera is not yet a flake-managed Home
Manager host; use plain project toolchains or `nix shell` rather than expecting
`home-manager` there.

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

| Failure | Where it is | Next action |
| :--- | :--- | :--- |
| `lt auth status` fails or token is expired | local LiveTerminal credential | rotate through sops, activate Home Manager, then `task vera:auth` |
| `lt vps list --json` lacks the VPS or it is stopped | LiveTerminal control plane | inspect the LiveTerminal account/console |
| VPS is present but SSH fails | generated SSH config or certificate material | run `task vera:ssh-config`, then `task vera:probe` |
| SSH works but `nix` is absent | Vera guest setup | run `task vera:up` |
| `task vera:nix-hello` fails after probe works | Vera Nix/cache setup | inspect the exact error, then repair with `task vera:up` |

`Local storage is unavailable, unsafe or locked` is a client-side `lt` error.
It means the local CLI could not use its credential/session storage, often
because a sandbox, home-directory permissions, or config-directory state block
it. It happens before the network and before SSH; it does **not** mean Vera's
disk is full or that OpenSSH reached Vera and failed. Do not paste the token
into argv, copy it into a workspace, or edit generated SSH files. Repair the
local storage/permissions layer or use the sops renewal path.

Truth: `scripts/task/vera.sh` and `taskfiles/vera.yml`; ZeroClaw's generated
runtime guidance is `modules/user/ai/zeroclaw.nix`; the host facts are
`inventory.toml` host `vera`.
