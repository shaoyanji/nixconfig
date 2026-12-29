# Tailnet operations

Use `inventory.toml` to identify the intended host, then match its existing
machine record in the Tailscale admin console by Tailnet address. An active
inventory entry does not necessarily mean a machine is enrolled.

| Layer | What to check | What to do |
| :--- | :--- | :--- |
| Enrollment | `tailscale status --json` reports `NeedsLogin` on a fresh install or after state loss. | Enroll once with `sudo tailscale up` or a scoped, non-ephemeral enrollment key for a headless bootstrap. Keep `/var/lib/tailscale` across reboots and reinstalls where possible; it holds the device identity. An enrollment key's expiry is not the enrolled device's node-key expiry. |
| Node-key expiry | The existing machine record is expired or shows an expiry date. | For a trusted unattended host, open **Machines → device menu → Disable key expiry**. If already expired, reauthenticate from a console first. Do not disable expiry fleet-wide or re-enroll a healthy device to change this setting. |
| Tailscale SSH | The node is online but an SSH connection opens a browser check. | `modules/config/tailnet-policy.hujson` uses SSH `accept` rather than `check` for the existing member-to-self rule. After the policy lands, eligible sessions still authenticate as Tailnet identities but no longer need periodic browser verification. Source, destination and allowed Linux users are unchanged. |
| Route approval | A router advertises a prefix but the admin console does not show it enabled. | Compare offered and approved routes with `task ops:tailnet:routes`. Check `autoApprovers` in the policy or approve the specific route in **Machines → Edit route settings**. |

The SSH rule does not enable Tailscale SSH on a node, change OpenSSH, or renew an
expired device key. From an already authenticated operator device, check one
intended host with a bounded noninteractive connection before relying on deploys:

```bash
ssh -o BatchMode=yes -o ConnectTimeout=10 <user>@<tailnet-address> true
```

For unattended hosts, verify after a controlled restart that the same machine
record and address are present and that any required routes are still approved.
Keep a console or LAN recovery path open while changing access.

## Review and verify policy

`task ops:tailnet:policy` compares the checked-in policy with the live copy.
The GitOps workflow tests it on pull requests when credentials are available and
applies it on main. `task ops:tailnet:policy:apply` replaces the whole live policy,
not just the SSH rule; it requires write scope.

## Inventory tags and drift

`[hosts.<name>.network] tailscale_tags` records the ACL tags on a fleet device,
and `[[tailnet.unmanaged]]` records live devices that are not fleet hosts.
`task ops:tailnet:inventory` compares both with the live device list and the
policy file: a fleet host must match on IP and tags, an unlisted live device
fails until it is recorded, and every tag in inventory or policy must have a
`tagOwners` entry. Active hosts marked `tailscale = true` must be enrolled;
preserved hosts are reported but do not fail.

The policy auto-approves the resolver and frieren LAN prefixes when offered by
an admin-owned device. Exit nodes have a separate auto-approver rule. A new
`autoApprovers` rule does not retroactively approve a pending offer; re-offer
that route and verify it. See [DNS failover](./dns-failover.md) for the resolver
pair's exact prefixes and recovery commands.
