# Lumi operator drill — the offsite pull lane's passworded preflight

frieren's `restic-backups-lumi-offsite` unit pulls lumi's small valuable set
over tailscale ssh at 02:30 daily into encrypted restic on BurgerNAS. The lane
is fully declarative except for one deliberate hole: the sudoers revision on
lumi is a passworded operator act, so no agent, timer or systemd unit can
perform it. This page is the complete drill — every command, in order, with
the pass/fail read for each. Design record: notes
`lumi-no-backup-open-2026-12-02` and
`lumi-offsite-backup-never-succeeded-2026-12-04` in `AGENTS.nix`; truth is
`scripts/task/lumi-control.sh` and `hosts/frieren/infra-stack.nix`.

## 1. Install the revised sudoers spec on lumi (the one passworded act)

Run on lumi, in an interactive shell, as devji:

```bash
cd ~/Documents/nixconfig
bash scripts/task/lumi-control.sh sudoers-spec > /tmp/90-devji
/usr/sbin/visudo -cf /tmp/90-devji    # expect: parsed OK
sudo install -m 0440 -o root -g root /tmp/90-devji /etc/sudoers.d/90-devji
```

The install cannot be non-interactive by design: once the narrowed spec is
live, the install command itself is outside it, so a revision is always a
deliberate passworded act. Never run this from a timer or an agent.

Equivalent shortcut: `bash scripts/task/lumi-control.sh sudoers-apply` does
the render, visudo check, install and both-directions verification in one —
it will prompt for the password, which is the point.

## 2. Verify both directions and the exact stream

`bash scripts/task/lumi-control.sh backup-probe` runs all of this read-only
and exits 1 on the first failure. By hand, the reads are:

```bash
sudo -k                       # drop any cached credential — see below
sudo -n true                  # silent: the baseline pin is live
sudo -n id                    # MUST answer "a password is required"
sudo -n -l | grep '/usr/bin/tar -cz'   # the tar lane is in the live pin
```

The `sudo -k` is load-bearing: an interactive sudo primes the timestamp
cache, and inside that window `sudo -n id` passes on the cached credential
through the `%sudo` group rule rather than the spec — the negative test
would convict a correct install.

Then the stream itself — exactly what frieren pulls, so bytes here mean the
lane is live:

```bash
sudo -n /usr/bin/tar -cz -C / --ignore-failed-read \
  etc/nix etc/cloudflared \
  etc/ssh/ssh_host_ed25519_key etc/ssh/ssh_host_ed25519_key.pub \
  var/lib/tailscale home/devji/.zeroclaw home/devji/vaults/personal \
  home/devji/.config home/devji/.ssh/authorized_keys | wc -c
# millions of bytes, no password prompt
```

If the path list here and the unit's ever disagree, the compiled assertion in
`hosts/lumi.nix` fails eval first — the stream text is extracted from the
spec itself, never duplicated.

## 3. Confirm frieren's key still authenticates

The unit ssh's as `devji@<lumi tailscale ip>` with
`/home/devji/.ssh/id_ed25519` in BatchMode. From frieren:

```bash
ssh -i /home/devji/.ssh/id_ed25519 -o BatchMode=yes -o ConnectTimeout=15 \
  devji@$(nix eval --raw ~/Documents/nixconfig#inventory.hosts.lumi.network.tailscale_ip) \
  'echo key-auth-ok'
```

`key-auth-ok` means the transport is live. The unit's own prepare probes the
same path on every run, so a key regression fails loudly at 02:30 — this
step exists to catch it before rather than after.

## 4. Convict or clear with one manual pull

On frieren:

```bash
sudo systemctl start restic-backups-lumi-offsite
systemctl status restic-backups-lumi-offsite | tail -5
```

Pass: `lumi pull staged` in the log, then a snapshot write. The pipefail in
the prepare is load-bearing — a refused sudo aborts the run instead of
snapshotting a partial stream, so a green run is proof the whole chain
(auth, sudo, tar, staging swap) is live.

## 5. The drill closes itself

`restic-drill-lumi` runs on frieren Sundays at 03:50: repository check, then
a sampled restore of `home/devji/.config` from the latest snapshot. Until
the first snapshot exists it reports zero-snapshots green by design; after
step 4 lands one, the next Sunday run either restores a sample or pages.
Operator confirmation once the week has passed:

```bash
journalctl -u restic-drill-lumi --since "8 days ago" | grep "drill OK"
```

## Exit

Both notes close when: the first snapshot is written (step 4 green), the
weekly drill prints `drill OK`, and the sudo err line is gone from lumi's
journal. Nothing else in the lane is operator work — the pull, pruning
(7 daily / 4 weekly / 6 monthly), staging hygiene and sentinel watch are all
declarative.
