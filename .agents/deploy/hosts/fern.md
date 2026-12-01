# fern runbook

## CPU governor

power-profiles-daemon leaves acpi-cpufreq on `powersave`, which pins this Picasso
APU at its 1400 MHz floor while `balanced` is selected and the machine is on AC.
Measured 2026-11-01 on a 3M-iteration loop: powersave 1396 MHz / 0.891 s,
schedutil 2586 MHz / 0.476 s, performance 0.469 s. schedutil scales the same
1.4-2.6 GHz range and is power-aware, so it takes the 2x without the heat.

Ordering matters: cpufreq's oneshot runs off systemd-modules-load, ppd starts
later, and ppd does not re-apply on restart, so the oneshot has to be last.

## Keybase autostart

Keybase's GUI writes `~/.config/autostart/keybase_autostart.desktop`, whose Exec
is `env KEYBASE_AUTOSTART=1 run_keybase`. `run_keybase` ships only with
keybase-gui, and `services.keybase` already runs Keybase as user services, so the
entry can only fail: fern logged `env: 'run_keybase': No such file or directory`
(exit 127) at every login. The activation script removes the entry while
`run_keybase` is absent and leaves it alone if the GUI is installed.

Dock Ethernet: `.agents/deploy/dock-ethernet.md`.

## Tailscale and the deploy path (measured 2026-12-01)

`hosts/fern/configuration.nix` enables `services.tailscale` client-only. The dwl
fork had dropped `modules/profiles/desktop-client.nix`, the only module that
enabled it, so the host ran no tailscaled at all while `modules/zen.nix` pointed
search at `delphi.cloudforest-kardashev.ts.net:8447`: HTTP had no route, and the
`clientPolicy`/`acceptRoutes` flags applied to a daemon that did not exist.

Reachable only through the LAN, so every command is a jump:

`ssh -J devji@frieren devji@192.168.3.23`

`~/Documents/nixconfig` on fern is a home-manager *store symlink* holding one
entry, not a checkout; `git clone` there fails with `work tree dir exists`.
Clone to `~/src/nixconfig` and switch from there:

`cd ~/src/nixconfig && sudo nixos-rebuild switch --flake .#fern`

The daemon then came up already logged in: `/var/lib/tailscale/tailscaled.state`
survived the fork, so no auth key or login was needed, and `tailscale up` only had
to restate the fleet's non-default flags (it refuses to change one flag alone):

`sudo tailscale up --accept-dns --accept-routes=false --operator=devji --ssh`

Proof that day: self `100.100.253.25 fern`, `:8447/search?q=…&format=json` HTTP
200 in 0.83 s, `/autocompleter` 200, and `ip route get 192.168.3.25` still native
`wlo1`, with table 52 holding 0 routes for `192.168.3.0/24` — the anti-hijack
policy holds. A wiped state file or a node removed from the tailnet is the case
that needs interactive login; no stored key works (`fleet-hygiene-tailscale-creds-stale`).
