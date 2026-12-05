---
name: nix-module-sandboxing
description: "Pick me when writing a NixOS module whose service writes to disk or shells out to a CLI under hardening: the parent-traversal, ProtectHome, ReadWritePaths and secret-owner traps that build green and fail on first start, plus the systemd-run probe that finds them without a redeploy."
version: 0.1.0
author: Shaoyan Ji (shaoyanji)
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['nixos', 'systemd', 'sandboxing', 'permissions', 'modules']
    related_skills: ['nixos-best-practices', 'nixos-deploy', 'prove-it-works']
---

# Nix module sandboxing

A module can pass `checks:host`, format, lint and the unit-file gate and still
fail 30 seconds after activation — because every one of these traps is a
*first-start* failure, not an evaluation failure. Each one below cost a deploy
on `services.immich-amazon-import` on 2026-12-05.

## Decide the writable surface before the service body

Three different concepts, three different options:

| what | option | who creates it |
| :--- | :--- | :--- |
| private state (manifest, offsets, `$HOME`) | `StateDirectory = cfg.stateDirectory` | systemd, owned by `User=`, mode `StateDirectoryMode` |
| a data tree shared with other services | `systemd.tmpfiles.rules = [ "d <path> 0750 ${cfg.user} ${cfg.group} -" ]` | tmpfiles at switch and boot |
| a path that already exists and belongs to someone else | nothing — declare it in the host config, not the module | the host |

Never `mkdir -p` your way into a tree whose parent you do not own; the module
must own every directory it needs, all the way down from a path that exists.

## The four failures

1. **`mkdir: cannot create directory '/srv/data/media': Permission denied`.**
   The leaf directory was created correctly by tmpfiles, but the *parent* was
   `root:root 0770`, so the service user could not even traverse it. Declaring
   the leaf is not enough: check `namei -l <path>` for every component. Parents
   that a service user must cross need `x` for that user — group `users` with
   `0770`, or `0755`.

2. **`ProtectHome=true` hides `$HOME`.** A third-party CLI that reads
   `~/.config/<tool>/config.yaml` on every call reports something like
   `CONFIG_ERROR (exit 8)` — not a permissions error, which is why it looks
   like a bug in your script. Keep `ProtectHome=true` and point the process at
   writable state instead:
   `Environment = "HOME=${stateDir}";`. Prefer this over adding
   `--config <path>` to every invocation: one line covers every subcommand.

3. **`ProtectSystem=strict` plus a `ReadWritePaths` entry that does not exist
   yet** fails the unit before `ExecStart`. The ordering is tmpfiles →
   the unit; if you add a path to `ReadWritePaths`, add the tmpfiles rule that
   creates it in the same module.

4. **A sops secret the service cannot read.** `owner`/`group`/`mode` on
   `sops.secrets` must match `User=`/`Group=` in the unit. `mode = "0400"` owned
   by the login user is unreadable to a `DynamicUser` or a service account, and
   the unit dies on `cat` with a bare exit 1.

5. **`awk` (or any tool) not in `makeBinPath`.** A `writeShellScript` gets only
   the PATH it declares, with no `/run/current-system/sw/bin` fallback, so a
   script that runs for eight minutes and then reports `awk: command not found`
   is missing a `buildInputs` entry, not logic. Grep the script body for every
   binary it calls (`awk`, `sha1sum`, `split`, `jq`, `find`, `sed`, `grep`) and
   list each one, `pkgs.gawk` included. A shell that exists on the host is not
   evidence the unit can see it.

6. **`awk 'NR == FNR ...'` with an empty first file.** On a first run the
   "already seen" file is empty, NR keeps counting across files, so the second
   file's first line also satisfies `NR == FNR` and awk treats the whole file as
   seen. The service then reports `0 new` forever with a valid manifest on disk.
   Guard with `[ -s "$state_file" ]` and copy the input when it is empty, rather
   than trusting the one-liner on both sides of the first run.

7. **Node ids, filenames and paths that begin with `-`.** 819 of Amazon's ids
   start with `-`, and a CLI reads the first one as a flag, exits 1, and prints
   usage on *stdout* — which a `> out.json` redirect absorbs. Put flags first,
   then `--`, then the operands: `tool --flag -- "${ids[@]}"`.

## Never swallow the CLI's stderr

`tool --json > out.json 2>/dev/null || rc=$?` throws away the only sentence that
names the cause; exit 8 tells you nothing. Keep stderr, or log it once per
attempt. A retry loop that hides stderr turns one clear error into three
identical ones and a "resuming next run" line that hides it further.

## Probe before you redeploy

Reproduce the unit's environment in seconds instead of a build-and-switch:

```bash
sudo -n systemd-run --pipe --wait --collect --unit=probe \
  --uid=<user> --gid=<group> \
  -p ProtectSystem=strict -p ProtectHome=true -p PrivateTmp=true \
  -p NoNewPrivileges=true -p RestrictAddressFamilies='AF_INET AF_INET6 AF_UNIX' \
  -p ReadWritePaths=<staging> -p ReadWritePaths=<state> \
  -p 'Environment=HOME=<state>' -p 'Environment=<TOKEN_FILE>=<path>' \
  -- /run/current-system/sw/bin/<tool> <the exact subcommand>
```

`--pipe --wait` returns the real exit status and the real stderr. Run the same
command once *outside* the sandbox: if it works there and not inside, the
difference is one of the four traps above, not the tool and not the cookies.

## Checklist before the deploy

- `namei -l <staging>` as the service user: every component traversable.
- `systemctl cat <unit>` shows the `Environment=HOME` and both `ReadWritePaths`.
- `sudo -n ls -l /run/secrets/<secret>` is readable by `User=`.
- The probe above returns 0 with output, not just an exit code.
- Only then `task infra:deploy:host:<host>`, and read `journalctl -u <unit>` for
  the first run — activation success says nothing about whether the service ran.

Truth: `modules/services/immich-amazon-import.nix` (staging tree, `HOME`, sops
ownership), `hosts/frieren/configuration.nix` (the `/srv/data/media` rule).
