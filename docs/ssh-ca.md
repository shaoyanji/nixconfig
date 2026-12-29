# SSH CA workflow and TOTP secrets

The CA keypair, recipient sets, signer hosts, cert validity and the rekey procedure are
canonical in [`docs/sops-rekey.md`](sops-rekey.md) (§ SSH CA) and
[[flake/policies.nix#ssh-ca-declarative]]. This page holds the day-to-day workflow around them.

## Daily flow

Servers trust a single CA public key embedded in `modules/ssh-ca.nix` instead of
per-host `authorized_keys`. Workstations sign short-lived certificates:

```bash
rotate-ssh-cert      # sign a cert for yourself
ssh frieren          # any host that trusts the CA accepts it
```

`rotate-ssh-cert` is installed on hosts with `ssh.ca.enableSigner = true` (frieren and delphi
only, enforced by an assertion in `modules/ssh-ca.nix`). Certs are valid 90 days (`-V "+90d"`).
The cert is cached in `~/.ssh/id_ed25519-cert.pub` and used through `CertificateFile` in the SSH config.

## Provisioning a new server

Follow [Commission a new host](host-lifecycle.md#commission-a-new-host).

- `ssh.ca.enable = true` is inherited from `base-node.nix`, so the CA is trusted on every new host.
- No `authorized_keys` management: sign a cert and SSH in.
- The host's age key (from `ssh_host_ed25519_key`) must be in `.sops.yaml` for `hashedPassword`
  decryption ([Add the SOPS key](host-lifecycle.md#3-add-the-sops-key)).

## Provisioning a new workstation

A workstation is any machine you SSH from and sign certificates on, including a fresh
laptop or a home-manager-only machine.

1. Build the flake on the new machine.
2. Add its age public key as a recipient of the CA key file:

   ```bash
   sops --rotate --add-age <NEW_AGE_KEY> modules/ssh-ca-key.yaml
   ```

3. Commit and push the rekeyed file.
4. Rebuild on the new workstation; sops-nix places `~/.ssh/user_ca_key`.
5. Run `rotate-ssh-cert` to sign your first certificate.

Bootstrap of bare metal is outside the CA model; see `docs/sops-rekey.md`.

## TOTP secrets with cloak

TOTP tokens are managed with [cloak](https://github.com/evansmurithi/cloak), a CLI OTP
authenticator, with the accounts file encrypted in SOPS (`totp-cli` was replaced by it).

```bash
task dev:cloak:view          # pick from a list (gum filter)
task dev:cloak:view:github   # or directly by name
task dev:cloak:edit          # opens the SOPS file; navigate to the `cloak` key
```

Importing from Bitwarden: export unencrypted JSON (Settings → Export), review with
`--diff`, then apply to the encrypted file:

```bash
./scripts/bw-to-cloak.sh ./bitwarden_export.json --diff
./scripts/bw-to-cloak.sh ./bitwarden_export.json --apply
```
