---
name: paradrop
description: "Pick me when a large file must reach GitHub encrypted: gh paradrop chunks and encrypts it locally, uploads to a private repo, and keeps the key in a separate private repo."
version: 0.1.0
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['paradrop', 'github', 'encryption', 'files', 'gh-extension']
    related_skills: []
---

# paradrop — encrypted, chunked drops to GitHub

`gh paradrop` pushes a file straight to GitHub: it is **chunked and encrypted
locally** (AES-256-GCM, 1 MiB GCM segments, 500 MiB chunks by default), the
encrypted chunks are uploaded as release assets into the private
`gh-paradrop-encrypted` repository, and the AES-256 key plus a payload index
live in `keys.json` in the private `gh-paradrop-keys` repository. Nothing is uploaded in
plaintext and the key never leaves `keys.json`.

The binary is Nix-provided (`pkgs/gh-paradrop` in the `shaoyanji/nur-repo` flake input, wired into
`programs.gh.extensions` in `modules/env.nix`); there is nothing to install.

## When to use

- Move or park a large file through GitHub without committing it to a repo
  (artifacts, backups, exports, datasets) and get it back intact on another host.
- Anything you would otherwise send through a gist, a release upload by hand, or a
  big blob in a repo. Payloads are private and encrypted at rest in GitHub.
- Do not use it for small text you can commit; do not expect a shared team
  key — the key lives in `gh-paradrop-keys/keys.json` and only the repo owner reads it.

## Commands

```bash
gh paradrop init --create                 # create/check gh-paradrop-keys + gh-paradrop-encrypted (private), write keys.json + key
gh paradrop push ./big.iso                # encrypt locally, chunk, upload; prints id=pd-YYYYMMDD-xxxxxx
gh paradrop push ./big.iso --chunk-size 104857600 --dry-run   # plan only: no encryption, no upload
gh paradrop ls                            # list payloads (newest first)
gh paradrop ls --json                     # same, JSON array for scripts
gh paradrop pull pd-20261224-abc123 -o ./big.iso   # download, decrypt, verify sha256, reassemble atomically
gh paradrop pull big.iso -o ./copy.iso    # a unique file name also resolves; ambiguous names need an id
gh paradrop inspect pd-20261224-abc123    # metadata + per-chunk layout
gh paradrop inspect pd-20261224-abc123 --json
gh paradrop rm pd-20261224-abc123 --yes   # delete the release (all chunk assets) and its keys.json entry
gh paradrop rm pd-20261224-abc123 --dry-run
```

- `pull` refuses to overwrite an existing file unless you pass `--force`.
- `rm` refuses without `--yes`.
- `init`, `push` and `rm` accept `--dry-run`; `push --chunk-size` is plaintext
  bytes per chunk (default 500 MiB, accepted range 1 MiB to ~1.98 GiB — GitHub
  caps a release asset at 2 GB).
- Exit code 0 on success, 1 with an `error: ...` line on stderr on failure.
- Repo names: the two private repos default to `gh-paradrop-keys` and
  `gh-paradrop-encrypted` (kept apart from the paradrop.net app's `paradrop-keys` /
  `paradrop-encrypted`). Override per call with `--keys-repo <name>` /
  `--enc-repo <name>`, or globally with `PARADROP_KEYS_REPO` / `PARADROP_ENC_REPO`
  (the flag wins over the env var).

## Where things land

- `gh-paradrop-encrypted` (private repo): one prerelease per payload, tag =
  payload id, assets = `<id>-0000.pdp`, `<id>-0001.pdp`, … (encrypted chunks).
- `gh-paradrop-keys` (private repo): `keys.json` — base64 AES-256 key, and one
  entry per payload (name, size, sha256, chunk size, per-chunk metadata, release
  id, created-at). Updated through the GitHub Contents API with SHA-based
  optimistic locking (409 Conflict → re-read, re-apply, retry).
- `keys.json` is the source of truth for what exists: delete it (or lose the
  repo) and the payloads are undecryptable.

## Gotchas

- `gh-paradrop-keys` must stay private — `init` creates both repos private; if
  someone flips it public, the key is exposed.
- A payload id is a release tag in `gh-paradrop-encrypted`; `gh release list` there
  shows them as prereleases. Clean up with `gh paradrop rm`, not by deleting
  assets by hand (that leaves a dangling keys.json entry).
- `pull` verifies the whole-file sha256 and each chunk's sha256 before renaming
  the output into place; a mismatch is a hard failure and leaves no partial file.

Truth: `pkgs/gh-paradrop` in the `shaoyanji/nur-repo` input (the CLI package) and `modules/env.nix` (the `programs.gh.extensions` wiring); this page is the procedure.
