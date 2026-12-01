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

## Tailscale auth (once, after any rebuild that adds the daemon)

`hosts/fern/configuration.nix` enables `services.tailscale` client-only. The
dwl fork had dropped `modules/profiles/desktop-client.nix`, the only module that
enabled it, so the host had no tailscaled at all while `modules/zen.nix` still
pointed search at `delphi.cloudforest-kardashev.ts.net:8447`. A fresh daemon
starts `NeedsLogin` and proves nothing until it is authenticated by hand:

`sudo tailscale up --accept-routes=false --accept-dns=true`

Then `tailscale status` shows fern and the delphi search URL answers. No auth key
is stored for fern (only `hosts/gok` uses one), so this stays an operator step.
