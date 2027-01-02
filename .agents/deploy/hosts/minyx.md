# minyx — Pi 3B jump box, pushed to the device from delphi

Deployment is a **closure push**, not a flash. The host is built on delphi (the
fleet's only aarch64 builder) and activated over ssh on the running system; no
sdImage is built for it any more. The device's own FAT partition already boots
U-Boot, which reads `/boot/extlinux/extlinux.conf` from the root filesystem — the
file a switch writes. Inventory says `status = "active"` since 2026-10-27, but the
fleet's own activate path still does not fit it — see the ownership section below.

## Built by delphi (ownership)

`inventory.toml` declares `builder = "delphi"` and `managed = true` for this host,
and the declaration is enforced rather than decorative:

- `scripts/task/minyx-keeper.sh` refuses to run where it is not the declared
  builder, so a copy of the checkout on another host cannot quietly deploy this one.
- delphi runs it from `minyx-keeper.timer` — 06:15 daily, `Persistent = true`, after
  frieren's 05:00 upgrade: fetch `origin/main`, compare with
  `/var/lib/minyx-keeper/deployed-rev`, and do nothing when they match. A change
  builds on delphi with `--builders ""`, pushes over the LAN, then requires `blocky`
  and `keepalived` active and the zone to answer. A board that does not answer on
  the LAN is a *skip*, not a failure: the run exits 0 and writes
  `skipped: … unreachable` to `/var/lib/minyx-keeper/status`, so a switched-off Pi
  cannot hold delphi red while the deployment gap stays recorded.
- `task infra:minyx:keep` runs the same script by hand; `DRY=1` reports only.

Why delphi and not the board: a `nix-shell -p` on a 1 GiB single-core Pi is slower
than the closure copy over the LAN, and the x86 hosts cannot build aarch64 at all.

## Push topology — the canonical deploy

```bash
# on delphi, from the checkout, as devji — NOT sudo
cd ~/Documents/nixconfig
nixos-rebuild switch -L --builders "" --flake .#minyx \
  --target-host devji@192.168.3.3 --use-remote-sudo
```

- **`devji`, not `sudo`.** root cannot evaluate a devji-owned git tree (`repository
  path is not owned by current user`, which root's `safe.directory` does not
  suppress), and only the activation needs privilege on the target —
  `--use-remote-sudo` supplies it there. `root@` is not a target either:
  `PermitRootLogin = "no"`, and `ssh.ca.enable` + passwordless wheel sudo (the
  two settings this host lacked) are what leave a way back in.
- **Reachable without a tailnet on the Pi:** frieren advertises `192.168.3.0/24`
  and delphi runs `--accept-routes=true`, so the cloud host opens TCP/22 to a LAN
  address.
- **The build is native and cheap, unlike the image.** Delphi and minyx are both
  aarch64, so nothing is emulated; the kernel and modules substitute from
  `cache.nixos.org` (mainline, see "Kernel" below) and a few small derivations
  compile in minutes. `--builders ""` keeps a routine push off nixbuild.net. Once built, the
  switch is a closure copy plus activation — measured 19.7 s in
  `switch-to-configuration` on 2026-10-27.
- **Nothing goes through frieren or harmonia.** The copy is delphi → minyx over the
  LAN route. Harmonia is an x86 store: an aarch64 closure parked there is dead
  weight that `nix store optimise` would then churn for no benefit.
- **`infra:deploy:host:minyx` and `infra:apply:host:minyx` are still the wrong path for this host.** It is
  active now, so they no longer refuse — which is worse: `activate-host.sh` pulls
  from harmonia, an x86 store, and expects a builder to have put an aarch64 closure
  there. Use the push above, or `task infra:minyx:keep`.
- **Exception: after `nix flake update`.** A nixpkgs bump turns most of the aarch64
  closure into new derivations, which 2 OCPU / 11 GiB cannot absorb on its own.
  Attach remote builders for that one push (nixbuild.net — budgeted, 25
  build-hours/month) instead of letting delphi grind, then push as usual. Routine
  config changes never need them.
- **Rollback is a boot-entry edit, not a reflash.** The previous generation stays on
  the stick (`nixos-<N>-default` in `/boot/extlinux/extlinux.conf`, kernel in
  `/boot/nixos`). The board is headless, so see "Kernel" for the stick-in-a-laptop path.

## Kernel: mainline, so a nixpkgs bump is cache-only

`nixos-hardware`'s `raspberry-pi-3` module sets `boot.kernelPackages` with `mkDefault`
to the vendor kernel (`linux-rpi-6.18.65-stable_20261127`, `raspberry-pi/common/kernel.nix`
at the locked rev `c9ac4ad6`). That kernel is built from `raspberrypi/linux` and is in no
public cache, so every nixpkgs bump recompiled it: on the aarch64 CI runner for over an hour
in run 52258921934, and on delphi for the daily keeper, which builds with `--builders ""`.
`configuration.nix` now sets `boot.kernelPackages = pkgs.linuxPackages`, the mainline kernel
Hydra builds and `cache.nixos.org` serves. Everything else the module sets stays: extlinux,
`console=ttyS0`, the Pi wireless firmware in `hardware.firmware`, the initrd modules.

What minyx uses, and where mainline has it (checked against the sources, not on the board):

| Need | Mainline |
| :--- | :--- |
| USB stick root, initrd | `USB_DWC2=y`, `USB_STORAGE=y` in the arm64 defconfig; DT `bcm283x-rpi-usb-host.dtsi` sets `dr_mode = "host"` |
| Wired `enu1u1` | `USB_NET_SMSC95XX` (LAN9514 on the same hub); the name encodes the USB path (root port 1, hub port 1) |
| Wifi `wlan0` | `brcmfmac` on `&sdhci` (`bcm283x-rpi-wifi-bt.dtsi`); firmware `brcmfmac43430-sdio.raspberrypi,3-model-b.{bin,txt,clm_blob}` is in RPi-Distro `firmware-nonfree` at the pinned rev, via `hardware.firmware` |
| Bluetooth | `BT_HCIUART_BCM`; `BCM43430A1.hcd` from the same firmware package |
| DTB | `dtbs/broadcom/bcm2837-rpi-3-b.dtb`, the name U-Boot asks for; the vendor build had to copy `bcm2710-*` to it |
| Undervoltage log | `SENSORS_RASPBERRYPI_HWMON`; the `dmesg \| grep -ci undervoltage` check still works |
| blocky, keepalived, tailscale, NetworkManager | userland; no vendor-kernel dependency |

Not proven without the board: that `enu1u1` and the LAN9514 MAC are unchanged, and that
wifi associates. Both profiles autoconnect, so either link alone keeps the host reachable;
if both fail the box is dark until the stick is edited (below). Mainline modules are larger
than the vendor kernel's, which is cheap on a 15 GB stick holding 2.2 GB.

### Deploy the kernel change once, attended

The merge arms the keeper: its next 06:15 run does `nixos-rebuild switch`, which makes the
new kernel the default extlinux entry, and any later power blip then boots it unattended.
Do this instead:

```bash
# 0. delphi, before merging: the kernel must be fetched, not built
nix build --dry-run .#nixosConfigurations.minyx.config.system.build.toplevel 2>&1 | grep -E 'linux-6|linux-rpi'
#    expect only "will be fetched" lines; a "will be built" kernel means the pin is not in cache
# 1. delphi: hold the keeper until the board is verified
sudo systemctl stop minyx-keeper.timer
# 2. on the board, record the baseline
uname -r; ip -br link; ip -br addr; grep -E '^(DEFAULT|LABEL)' /boot/extlinux/extlinux.conf
# 3. delphi: install as the next boot entry, do not switch
nixos-rebuild boot -L --builders "" --flake .#minyx --target-host devji@192.168.3.3 --use-remote-sudo
# 4. with HDMI + keyboard (or a serial adapter on ttyS0, 115200) attached:
ssh devji@192.168.3.3 'sudo systemctl reboot'
```

After boot: `uname -r` has no `-rpi` suffix; `ip -br link` shows `enu1u1` with the MAC from step 2
(DHCP reservations are per MAC); `wlan0` is up; `systemctl is-active blocky keepalived
NetworkManager tailscaled` all active; `dmesg | grep -iE 'brcmfmac|firmware|undervoltage'`; the
checks under "DNS failover role". Only then `sudo systemctl start minyx-keeper.timer` on delphi.
Do not run `nix-collect-garbage -d` on the board before this passes: it deletes the old entry.

### Rollback

Reachable but misbehaving: `sudo nix-env -p /nix/var/nix/profiles/system --rollback &&
sudo /nix/var/nix/profiles/system/bin/switch-to-configuration boot`, then reboot.

Not reachable: pull the stick, mount its root partition (label `NIXOS_SD`) on any Linux
machine, edit `boot/extlinux/extlinux.conf` so `DEFAULT` names the previous generation's
`nixos-<N>-default` (the `LABEL` lines list them), unmount, put the stick back. With a
keyboard on HDMI the same entry can be picked at the U-Boot menu. The firmware (FAT)
partition and U-Boot are untouched by a kernel change. Revert the commit afterwards so the
keeper does not push the mainline kernel again.

## DNS failover role (declared 2026-10-27; `status = "active"`)

This board is the **DNS failover** for frieren's Pi-hole: blocky answers the
`*.frieren.lan` zone from local records, and keepalived holds `192.168.3.50` at
priority 1 — it can never preempt a healthy frieren (200), and claims the address
when frieren's resolver stops answering the zone. Peers are unicast
(`192.168.3.25` here, the reserved address of the role's link there): multicast VRRP
split brain on this LAN is
what put one address on two MACs on 2026-10-27.

Do not push this role until all four are true. The first attempt skipped them and
took the LAN down:

| Precondition | Why | Check |
| :--- | :--- | :--- |
| **5 V/2.5 A supply** | **Failing, and it is the one thing software cannot fix.** `dmesg` on the board alternates `Undervoltage detected!` with `Voltage normalised` continuously — 765 events in the 2026-10-27 boot alone. A failover that browns out mid-outage is worse than none, and a flapping supply on a no-TRIM stick also rewrites live data | `sudo dmesg \| grep -ci undervoltage` (`vcgencmd` is not in this closure) |
| **the role link reserved** | `unicastPeers` on frieren hardcodes this address, so a new lease silently points the group at nothing. Reservations are **per MAC** and this board has two (wifi + USB ethernet), so reserving one link does not cover the other | router admin page |
| **`.50` outside the pool** | the VIP has no MAC to reserve, so only the pool's bounds protect it. `.53` failed exactly here: the router was already leasing it to this board | `task checks:dns:pool POOL=<start>-<end>` → exit 0 |
| **clean install on the card** | **Met.** The board runs the fleet's own NixOS (`26.11.20261016`), not the interim image the preserved note was waiting to replace | `nixos-version` |

Then the push (from delphi, aarch64 → aarch64, no emulation):

```bash
nixos-rebuild switch -L --builders "" --flake .#minyx \
  --target-host devji@192.168.3.3 --use-remote-sudo
```

Verify on the board, in this order — both units fail quietly with a green config:

```bash
systemctl is-active blocky keepalived                      # both active
ip -br addr | grep -v lo                                   # wlan0 UP: the role's link, not enu1u1
journalctl -u keepalived -b | grep -iE 'track script|state'  # must NOT say "track script dns not found"
ip -br addr show wlan0                                     # no .50 while frieren is healthy
dig +short @127.0.0.1 photos.frieren.lan                    # 192.168.3.25
```

A rejected track script is the silent failure: keepalived then holds the VIP with no
health check, so it looks healthy while the resolver behind it is dead. Then run the
two-direction takeover in [`docs/dns-failover.md`](../../../docs/dns-failover.md)
("The failover test"); until the address has moved out *and* back, the group is
unproven.

Known gap, by backend design: blocky has no dnsmasq-style conditional forward, so
`*.cloudforest-kardashev.ts.net` and `gok` do **not** resolve on it. The LAN zone and
the static `eisen.lan` / `laya.lan` / `tts.lan` records do. Do not "fix" this by
pointing blocky at frieren — a failover that needs the primary is not one.

## Label declaration must match the media (the brick of 2026-10-26)

`fileSystems."/"` is generated from `sdImage.rootVolumeLabel`, so the pushed
system's stage-1 mounts `/dev/disk/by-label/<that string>`. The flashed media
carried the stock image's `NIXOS_SD` while the tree declared `NIXER`; the next
reboot panicked in stage-1 and the host had no network to fix itself. Two things
made it recoverable: the closure and boot entries were already on the card, and a
stock `nixos`/`nixos` console login still worked.

Before any push to this host, compare the declared label with the target's:

```bash
nix eval --raw .#nixosConfigurations.minyx.config.sdImage.rootVolumeLabel
ssh devji@192.168.3.3 'sudo blkid -p /dev/sda2 | grep -o "LABEL=\"[^\"]*\""'
```

The declaration now matches the flashed media (`NIXOS_SD`), so relabelling the
stick is not part of this workflow. `sudo e2label /dev/sda2 <label>` is the online
fix if the two ever diverge again.

## Verified state (2026-10-27, after a reboot that came back unattended)

- **sops is enrolled and decrypting.** `configuration.nix` declares `defaultSopsFile`,
  `age.sshKeyPaths = ["/etc/ssh/ssh_host_ed25519_key"]` and the `github-token`
  secret (`key = "ghsudo"`, owner `devji`). The host's own tooling names the
  identity it derived — *Imported /etc/ssh/ssh_host_ed25519_key as age key with
  fingerprint age155uxts5…* — which is `&minyxhost` in both `.sops.yaml` files.
  `/run/secrets/github-token` renders `0400 devji` and `gh auth status` with it
  reports account `shaoyanji`, so `ghcs` works.
- **Push as `devji`, not as root.** Under `sudo` the store copy authenticates as
  root, whose key holds no cert for `devji` — observed as `devji@192.168.3.9:
  Permission denied (publickey,keyboard-interactive)` after a successful build.
  devji's `~/.ssh` on delphi carries the CA cert; `--use-remote-sudo` elevates on
  the target only.
- **Tailscale is enrolled** (verified 2026-10-27: `tailscale status` on the board
  reports `minyx 100.64.159.82`, and `tailscale0` is up). The node key lives in
  `/var/lib/tailscale` on the card and this host has no impermanence, so it
  survives a reboot.
- **Disk after GC: 2.2 GB of 15 GB** (`nix-env --delete-generations old` +
  `nix-collect-garbage -d` freed 752 paths / 2.3 GiB; the stock generation and the
  superseded initrd are gone, and `switch-to-configuration boot` pruned
  `/boot/nixos`).
- **Wireless is declarative** (`configuration.nix`): NetworkManager with
  `ensureProfiles.environmentFiles` pointed at the sops template that renders the
  fleet SSID and PSK — the same `gokrazy/gok/wifi_ssid` and `wifi_psk` entries the
  gok appliance uses. Verified on the box: `wlan0` connected to the sops SSID with a
  DHCP lease, ethernet still the preferred path, and the store copy of the profile
  holding only `psk=$WIFI_PSK` while
  `/run/NetworkManager/system-connections/fleet-wifi.nmconnection` holds the
  substituted value. `useDHCP` is *not* set: the NetworkManager module assigns it
  `false` outright, and two definitions of one option is a hard eval error.
- **sops-nix key paths are slash-separated.** `key = "gokrazy.gok.wifi_psk"`
  fails the build-time manifest check ("the key … cannot be found") because
  `pkgs/sops-install-secrets/main.go` splits the path on `/`; the dotted form
  belongs to `gok.sh`, which parses the same entry its own way. A dotted key is
  looked up as one literal name, and the failure only appears when the derivation
  is built — the eval gate cannot see it.

- **Every client terminal works, and none of them is pinned.** kitty / foot /
  alacritty reach this box as three different `TERM`s, so `configuration.nix` sets
  `environment.enableAllTerminfo = true` instead of base-node's
  `TERM=xterm-256color`. Verified after the 2026-10-27 push: `xterm-kitty`,
  `foot`, `alacritty` and `ghostty` entries present under
  `/run/current-system/sw/share/terminfo`, `infocmp xterm-kitty` resolves, and
  `tmux new -d` starts under each. Cost: 11 store paths, 65 KB.
- **Channels are gone, not just disabled.** The stock image's
  `/root/.nix-defexpr/channels` and `/nix/var/nix/profiles/per-user/root/channels`
  made every activation warn (NixOS/nix#9574: Nix may still read them when
  `NIX_PATH` is unset). `systemd.tmpfiles.rules` in `configuration.nix` removes both,
  plus the `channels-N-link` generations, so a reflash and re-push cannot bring a
  second nixpkgs back.

## The medium (why the write policy exists)

Measured on the candidate stick (SanDisk Cruzer, 2026-10-26): 16.9 MB/s read and
`discard_max_bytes = 0` — **no TRIM at all**. Without it the controller cannot learn
which blocks the filesystem freed, so GC churn rewrites live data instead of
reclaiming dead writes, which is how a USB stick on a NixOS host dies early.

`hosts/minyx/configuration.nix` therefore treats write volume as a policy rather
than a tuning: the journal is volatile with a 32 MB cap, `/tmp` is tmpfs, dirty
writeback is batched into fewer and larger bursts, and `fstrim` is off — a weekly
trim against a device that reports no discard support is a request the controller
drops.

## Image layout (the flash path, retired)

Kept because it is the ownership map for anyone who goes back to flashing.

`hosts/minyx/hardware-configuration.nix` imports the **generic**
`installer/sd-card/sd-image.nix`, not `sd-image-aarch64.nix`. The aarch64
wrapper also imports `nixos/modules/profiles/base.nix` — the minimal
installation CD's package list — which cost 70 MB of direct packages (vim alone
46 MB) plus samba via `cifs-utils`, and nine filesystem types.

Ownership of the two halves:

- FAT firmware partition: nixos-hardware's `raspberry-pi` module, which sets
  `sdImage.populateFirmwareCommands` with `mkForce`. A firmware block written in
  the host file is dead code.
- `/boot` on the root partition: the host file, via
  `sdImage.populateRootCommands` and extlinux. That is the piece
  `sd-image-aarch64.nix` used to supply, and the one thing to suspect first if
  the image does not boot.

`sd-image.nix` also forces `hardware.enableAllHardware = true`, which implies
`enableRedistributableFirmware`: `linux-firmware` at 1.98 GB for a board with one
Broadcom SDIO radio. `configuration.nix` forces it off and keeps the all-hardware
kernel modules, which the initrd needs to find a root disk on USB.

## Measured

Same-basis cache walk (systemPackages + kernel, narinfo over HTTPS, no build):

```
with profiles/base   344 paths  1.31 GB
without              240 paths  0.85 GB      systemPackages 166 → 133
```

- `vim` 46 MB, removed with the profile; `programs.nano.enable` defaults true,
  so an editor remains.
- `python3` 147 MB was transitive — `git` was the largest referrer — and
  `gitMinimal` (34 paths / 0.19 GB) drops it.
- `helix` is 297 MB on aarch64 against vim's 46 MB. Adding it is one line in
  `configuration.nix` and a quarter of the image.
- `binutils` is absent, so there is no `ld`: `pip install` of anything with C
  extensions cannot build on the box.

## Traps

- **The eval gate does not force option values.** `checks:host HOST=minyx
  MODE=eval` passes on a config with a duplicate option definition (it caught
  nothing when `nix.gc.options` was defined in both `configuration.nix` and
  `modules/global/global.nix`), because a conflict is only detected when the
  value is read. A build, or a forced toplevel, is the only proof.
- The host had no system account before this work — only a Home Manager user
  entry — so a preserved config was never loginable.
- Anything that authenticates the host still has to be added deliberately: the
  Tailscale auth key and the `github-token` `ghcs` reads are declared by no module.
  The sops side of that is now closed — `&minyxhost`
  (`age155uxts5…`, derived from the board's own ssh host key) is a recipient in
  both `.sops.yaml` files, so a fleet rekey covers this host.
- **Resolve the device's own address before the reboot, not after.** hostname is
  served by DHCP on `192.168.3.3`; a switch does not change the kernel hostname
  (`hostname` still printed `nixos` while `/etc/hostname` said `minyx`).
