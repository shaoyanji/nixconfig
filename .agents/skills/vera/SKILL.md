---
name: vera
description: "Use vera-elven-goddess, the LiveTerminal 4 vCPU / 8 GiB Ubuntu sandbox, for Python, npm, Cargo, Go, Nix and browser work that is too heavy for lumi or too storage-constrained for clanker; includes lt term driving and the sops-to-lt token renewal flow."
version: 0.3.0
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

## Who may use which lane

- **Operator shell on lumi**: use the `task vera:*` commands below. Lumi is the
  verified control host.
- **Another active fleet host**: first activate the Home Manager generation that
  renders `liveterminal-api-token`, install or repair `lt` with `task vera:cli`,
  then run `task vera:auth`. Until those steps succeed, that host is not a Vera
  control host.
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
`stop` and `status`. `start` opens the desktop and holds the single agent mark;
`touch` renews that mark and `stop` releases it. The desktop needs about 2 GiB
of memory. `env` prints export lines for shells inside Vera (`eval "$(lt-screen
env)"` there, not on lumi). `browser [url]` opens Chrome on the visible
desktop. `term [name]` shows a shared terminal on that desktop, `type NAME ...`
sends keys or `text:...` to it, and `read NAME` prints what that terminal
shows. `ask` waits for a person to press Done or Cancel; do not use it in an
unattended proof.

Live proof 2026-11-30: ZeroClaw's shell on lumi ran `status`, `start`,
`browser https://example.com`, `term demo`, `type`, `read demo` and `stop`
over SSH, all rc 0; the final status was `screen desktop: stopped; no agent`.
Bounded SSH probes also passed `env` and `touch`; `ask` was intentionally not run.

`lt-screen` is neither `agent-browser` nor `lt term`: `agent-browser` is a
headless CLI browser, `lt term` is a persistent terminal session, and
`lt-screen` is the visible Ubuntu desktop. An `agent-browser` proof does not
prove that the visible desktop works.

## Browser work on Vera

Keep Chromium and its runtime memory on Vera, not lumi. Vera already trusts the
Numtide llm-agents cache; use Nix ephemeral acquisition:

```bash
nix shell github:numtide/llm-agents.nix#agent-browser -c bash
```

Chromium on Vera needs `--no-sandbox`: the Nix store cannot provide its
setuid sandbox helper as root-owned mode 4755. Inside that shell use the
normal agent-browser loop:

```bash
agent-browser open --args '--no-sandbox' https://duckduckgo.com
agent-browser snapshot
agent-browser fill @e2 'search terms'
agent-browser click @e3
agent-browser snapshot
agent-browser screenshot /tmp/ddg.png
```

Always snapshot after opening or acting; element refs belong to the current
snapshot generation. Use a distinct `AGENT_BROWSER_SESSION` when parallel
browser sessions matter. Bound hangs with `timeout`, close the browser when
finished, and copy artifacts back only when they are the requested result.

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
