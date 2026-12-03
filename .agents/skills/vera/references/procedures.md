# vera operational procedures

Detail moved out of ../SKILL.md 2026-12-03 under the prose budget: load
this file only when driving `lt term` or renewing the LiveTerminal token.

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
