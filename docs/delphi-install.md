# delphi — the install walkthrough (2026-10-19/20)

The dated, one-time procedure for bringing delphi up from a fresh Always Free
instance, moved out of [`.agents/deploy/hosts/delphi.md`](../.agents/deploy/hosts/delphi.md)
when that runbook hit its 400-line budget. What a running delphi serves — the tailnet
mounts, the offloaded services, the Gemini capsule, the two compiled surfaces — is
[`docs/delphi-runtime.md`](delphi-runtime.md); reaching the host stays the runbook's
job.

Phases, in order: 0 facts · 1 sops bootstrap · 2 install · 3 first-boot repairs ·
4 cloud-side work no config can do · 4d the `10.99.0.53` failover pair ·
4c HTTPS · 4b rebuilding from the pushed flake · 5 verification.

## Phase 0 — facts first (measured 2026-10-20)

```bash
ssh -i ~/.ssh/'ssh-key-2026-10-20(1).key' ubuntu@92.5.115.103 \
  'uname -m; nproc; free -h | head -2; lsblk -o NAME,SIZE,TYPE,MOUNTPOINT; cat /proc/sys/kernel/kexec_load_disabled'
```

Settled facts: `aarch64`; **2 cores / 11 GiB** (the whole build budget — never compile
locally); boot disk `/dev/sda`; `CONFIG_KEXEC_FILE=y`, `kexec_load_disabled=0`, no
lockdown → nixos-anywhere can kexec; no IPv6 uplink (why crab-hole's upstreams are
IPv4 DoT).

## Phase 1 — sops bootstrap (before any install)

`sops-install-secrets` fails *activation* when a declared key cannot be decrypted, and
a failed activation aborts the install. Two paths exist:

- **OCI images already ship host keys** at `/etc/ssh/ssh_host_*` (used here, 2026-10-20).
  Derive the recipient and keep the identity:
  ```bash
  ssh ... 'sudo cat /etc/ssh/ssh_host_ed25519_key.pub' | nix run nixpkgs#ssh-to-age
  ```
  then carry the same files into the install with `--extra-files` (below).
- A fresh keypair is only needed if the image has none — `ssh-keygen` on the box, same
  conversion.

Add to `.sops.yaml`: `- &delphi age1…` under `keys:` **and** `- *delphi` in
the general modules creation rule's age recipients. Then `sops updatekeys` every file (the `infra:sops:update-keys`
task also commits and pushes the private secrets repo — do that deliberately, or run
`sops updatekeys` by hand and commit yourself).

`delphi` needs two keys beyond the fleet-wide ones: `hashedPassword` (exists) and
`delphi-telegram` (`TELEGRAM_BOT_TOKEN=…`, its own bot — frieren already polls the
first one and two pollers on one token fight). `delphi-private-key` already exists.

## Phase 2 — install

disko comes from the flake (`flake/host-inventory.nix`), so there is no `--disko` flag;
nixos-anywhere runs it. Verification of *this host* build happens on the host:

```bash
mkdir -p /tmp/delphi-extra/etc/ssh
scp -i ~/.ssh/'ssh-key-2026-10-20(1).key' \
  ubuntu@92.5.115.103:/root/.ssh/ssh_host_* /tmp/delphi-extra/etc/ssh/     # sudo: use `ssh … 'sudo cat …' > file`

nix run github:nix-community/nixos-anywhere -- \
  --flake .#delphi \
  --target-host ubuntu@92.5.115.103 \
  -i ~/.ssh/'ssh-key-2026-10-20(1).key' \
  --extra-files /tmp/delphi-extra \
  --build-on remote        # frieren is x86_64: local build of an aarch64 closure is impossible
```

`--build-on remote` evaluates and builds on the kexec'd aarch64 installer. Most of the
closure substitutes from cache.nixos.org / cache.numtide.com; only what is missing
compiles, on two cores. The LAN cache (`192.168.3.25`) is unreachable from OCI and only
costs a 5 s probe per miss.

**Recovery:** if the flake fails *after* disko has wiped the disk (the
2026-10-20 run failed twice this way), the installer keeps SSH — nixos-anywhere copies
the target's `~/.ssh/authorized_keys` to `/root/.ssh` before kexec, so the OCI key still
opens `root@`. The disk stays formatted and mounted at `/mnt`, so skip the destructive
phases:

```bash
nix run github:nix-community/nixos-anywhere -- --flake .#delphi \
  --target-host root@92.5.115.103 -i ~/.ssh/'ssh-key-2026-10-20(1).key' \
  --extra-files /tmp/delphi-extra --build-on remote --phases install,reboot
```

Never `--phases kexec,disko` again on a host that already lost its disk: that is a second
wipe for no reason. Rapid SSH probes from one source trip the installer's
`MaxStartups` ("Not allowed at this time") — space the attempts out.

## Phase 3 — first boot repairs (only on a fresh install)

1. **`~/.config` is root-owned**, so `home-manager-devji` fails with
   `mkdir: cannot create directory '/home/devji/.config/…': Permission denied`.
   `sudo chown -R devji:users /home/devji/.config`, then `systemctl restart home-manager-devji`.
2. **The user secret plane needs an age identity — now declarative.** `modules/sops.nix`
   declares ten Home-Manager secrets (`ghsudo`, `ssh_user_ca_private_key`, …) against
   `~/.config/sops/age/keys.txt`, which a fresh VM does not have; the user
   `sops-nix.service` then failed with `0 successful groups required, got 0` and took HM
   activation with it. This host has no `~/.ssh/id_ed25519` (logins are CA certs), so
   there was nothing to derive from by hand. `profiles.sopsUserIdentity.enable = true`
   now derives the identity from `/etc/ssh/ssh_host_ed25519_key` during activation, which
   is **exactly** the `&delphi` recipient already in `.sops.yaml` — no new key, no rekey.
   Verified: `age-keygen -y ~/.config/sops/age/keys.txt` → `age1fg8xy2g…`, `sops -d`
   succeeds as `devji`. The one-time manual copy it replaced (frieren's identity) is gone.
   Procedure and the general case: [`docs/sops-rekey.md`](../docs/sops-rekey.md).

## Phase 4 — cloud-side work no config can do

- **OCI security list.** Ingress 80/443 reach the edge and get a RST until a listener
  exists, which is the correct shape; the host firewall was never involved
  (`iptables -S nixos-fw` shows both ACCEPT). **The trap that cost the first attempt:**
  the ports went into **Source** Port Range instead of **Destination**. An inbound
  connection arrives at port 80 *from* a client's ephemeral port, so "source port 80"
  matches nothing and every packet is dropped with no host-side symptom. Correct shape:
  Ingress · Stateless **No** · source CIDR `0.0.0.0/0` · source port **All** ·
  destination port **`80,443`** · TCP. The console splits that into two rules and the
  API needs two `tcpOptions` entries, because `min:80,max:443` would open 81-442 too.

  ```bash
  oci network security-list list --compartment-id <tenancy-ocid> --vcn-id <vcn-ocid>
  oci network security-list update --security-list-id <sl-ocid> \
    --ingress-security-rules '[{"source":"0.0.0.0/0","protocol":"6","isStateless":false,
      "tcpOptions":{"destinationPortRange":{"min":80,"max":80}}}]'
  # update replaces the WHOLE list — read it first and append, or you drop the 22 rule
  ```

  **Decisive test:** `tcpdump` on `enp0s6` while probing from outside. Zero captured
  packets means OCI dropped it before the NIC, so stop looking at nftables; a SYN that
  arrives with no reply is a host or service problem. If zero packets reappear, check in
  this order: the subnet's **Security Lists** link (a subnet may use a *custom* list, so
  editing the VCN's *Default* one changes nothing), any attached **NSG** (both are
  filters, not alternatives), then that the rule is Ingress, source type *CIDR*, TCP,
  ports in **Destination** Port Range, on the VCN this instance is in.

  Two OCI facts that bite later: **outbound TCP 25 is blocked tenancy-wide** (spam policy,
  no free-tier opt-out — use a relay on 587 if hermes ever sends mail), and the
  **ephemeral public IP changes on stop/start** unless reserved, so pin it before
  pointing DNS or ACME at it.
- **Tailscale login** starts in `NeedsLogin`:
  `sudo tailscale up --accept-dns=false --accept-routes=true --advertise-exit-node --advertise-routes=10.99.0.53/32`,
  then approve the exit node and the route in the console. Both switches (nameservers,
  route approval) are `docs/dns-failover.md`'s tailnet layer.

## Phase 4d — the 10.99.0.53 failover pair

Both hosts bind `10.99.0.53/32` on `lo` through `modules/net/dns/tailnet-address.nix`
(one module, not a copy) and advertise it; identical /32s form one active/passive group,
so Tailscale moves the route to the survivor in ~15 s.

```bash
ip -4 addr show lo | grep 10.99.0.53                      # both hosts
sudo tailscale debug prefs | jq .AdvertiseRoutes          # what was offered
sudo tailscale status --json | jq .Self.PrimaryRoutes     # what is in force
```

`AdvertiseRoutes` is the offer and `PrimaryRoutes` the truth; `extraSetFlags` applies at
boot only, so a switch does not re-run `tailscaled-set.service`. Approval, the
`autoApprovers` rule, the re-offer trap and the nameserver list are in
`docs/dns-failover.md`.


## Phase 4c — HTTPS (done 2026-10-20)

The domain is the whole switch, and the lever is the inventory, not the host
file: `network.domain = "delphi.bountystash.com"` in `inventory.toml`, which the
host config reads as `hostMeta.network.domain` into `publicDomain`. Where it is
non-empty, `enableACME` + `forceSSL` generate the :443 server, the :80 redirect
and the ACME renewal timer. The only non-declarable step is the **DNS record**: a **DNS-only**
A record to the instance (`proxied = false`). A proxied (orange-cloud) record
cannot work — HTTP-01 would be answered by Cloudflare, not the origin.

```bash
# created via the API, token in sops CLOUDFLARE.API.TOKEN (modules/secrets/apikeys.yaml)
curl -X POST -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  "https://api.cloudflare.com/client/v4/zones/$ZONE/dns_records" \
  -d '{"type":"A","name":"delphi","content":"92.5.115.103","ttl":300,"proxied":false}'
```

**The trap that cost an hour:** do not declare `listen = [{port = 443; ssl = true;}]`
on the vhost by hand. It suppresses the `listen` on the *generated* :80 redirect
block, so that block lands in a different listen group from the IP-addressed
default vhost; the exact `server_name` then never matches, HTTP-01 gets **404
while the token sits in `/var/lib/acme/acme-challenge`**, and the journal reads
"your DNS records are set up incorrectly" — which is a lie. Let `forceSSL`
generate both blocks.

Diagnose with the server-selection test, not with DNS:
`curl -o /dev/null -w '%{http_code} %{redirect_url}' -H 'Host: delphi.bountystash.com' http://127.0.0.1/`
must answer `301`; a `200` means the default vhost is catching the request and
ACME can never succeed.

## Phase 4b — rebuilding from the pushed flake (the autoupgrade path)

Once a change is on `main`, the host can update itself exactly the way the daily
job will:

```bash
ssh delphi 'sudo nixos-rebuild switch --refresh --flake github:shaoyanji/nixconfig#delphi'
```

**Use `--refresh`, or pin the rev, while iterating.** `github:` resolves the branch
with the tarball fetcher, which caches branch→rev for `tarball-ttl` (1 h). A rebuild
that was started and then killed leaves the cache pointing at the OLD rev, so the
next run rebuilds the old tree and reports *its* failures. Measured 2026-10-20: a
run after pushing `42011edb` rebuilt `914af3d1` and failed on `AGENTS-delphi.md.drv`,
an x86_64-pinned derivation that was already fixed — a false failure that costs an
hour of looking in the wrong place. Prefer an explicit rev
(`--flake github:shaoyanji/nixconfig/<rev>#delphi`) when what you want to prove is
"does the pushed tree build"; use `--refresh` for an ordinary update.

A healthy switch ends at generation N with the pushed rev as the configuration
revision — `42011edb` here, 0 failed units, `/healthz` 200 on both loopback and the
public IP.

## Phase 5 — verification

```bash
curl -fsS http://92.5.115.103/healthz                     # needs the security-list hole
ssh devji@delphi 'curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1/healthz'
ssh devji@delphi 'systemctl is-active nginx crab-hole tailscaled; systemctl --failed --no-legend'
ssh devji@delphi 'dig +short @10.99.0.53 github.com'
ssh devji@delphi 'dig @10.99.0.53 doubleclick.net +noall +comments | head -1'   # NXDOMAIN = blocked
ssh devji@delphi 'systemctl --user status hermes-gateway; journalctl --user -u hermes-gateway -n 5'
# Fleet monitors (a second vantage OUTSIDE the LAN). Tailnet-only: bound to
# 0.0.0.0 because the tailnet address is assigned at login, reachable only via
# the tailscale0 firewall rule — :8181 on the public IP is refused by design.
curl -s http://100.123.145.53:8181/api/v1/endpoints/statuses \
  | jq -r '.[] | "\(.group)\t\(.name)\t\(.results[-1].success)"'
# TLS: expect a valid Let's Encrypt chain, 200, and the :80 redirect.
curl -sS --resolve delphi.bountystash.com:443:92.5.115.103 \
  -o /dev/null -w '%{http_code} verify=%{ssl_verify_result}\n' https://delphi.bountystash.com/healthz
```

`task checks:dns:failover` covers this host's client fallback: delphi declares its local
resolver first and frieren's tailnet node second, while frieren declares delphi after its
VRRP resolver. The LAN group and VIP ownership still come from frieren's declaration. The
tailnet group is verified with `dig` against `10.99.0.53`.

## DoT upstreams (2026-11-05)

IPv4 only: OCI free-tier instances have no IPv6 uplink, and a resolver that
prefers IPv6 root servers SERVFAILs every lookup, the same failure class as the
2026-10-14 frieren outage. The third upstream is envs.net (157.180.15.214,
Hetzner DE), the only one here that publishes that it keeps no query log, and it is a host
this fleet already trusts with mail. Measured from this box: 21 ms RTT, DNSSEC
validating (`dnssec-failed.org` SERVFAILs), no filtering (`doubleclick.net`
resolves to its real addresses). It is ordered last because the anycast
primaries answer in about 1 ms and only cache misses reach it; a fourth would
cost failover time, not buy it.

## Fleet monitors

The resolver monitor has no DNS endpoint on purpose. crab-hole v0.1.12 has no
TCP listener on 53 (its downstream protocols are udp, tls, https and quic), so a
`tcp://…:53` probe is refused and stays permanently red. A real assertion needs
a `dns://` endpoint with a query name, which `services.fleetMonitors` does not
model yet; until then the resolver is proven by `dig @10.99.0.53 example.com`.
The monitor uses the tailnet IP rather than MagicDNS because delphi runs
`--accept-dns=false`.

## EFI without NVRAM

`canTouchEfiVariables` is false on purpose. OCI's paravirtualized instances
present a firmware whose efivarfs is frequently read-only, and a bootloader
install that writes NVRAM entries aborts. systemd-boot still writes the
removable-media fallback at `EFI/BOOT/BOOTAA64.EFI`, which is what a cloud VM
boots without NVRAM. `mkDefault` keeps it overridable if a tenancy does have
writable variables.
