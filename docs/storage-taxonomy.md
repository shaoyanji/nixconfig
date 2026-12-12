# Storage taxonomy

The persistent pool is `/srv/data` on `frieren`, mounted fleet-wide at
`/Volumes/data` by [`modules/profiles/nas-client.nix`](../modules/profiles/nas-client.nix).
This page is the only place the path table lives; the manual points here. What
may be purged from it, and which caches are allowed to exist, is
[`docs/storage-hygiene.md`](./storage-hygiene.md).

## Layout

| Path (`/srv/data/`)                       | Holds                                                | Indexing & access                                                                                      |
| :---------------------------------------- | :--------------------------------------------------- | :----------------------------------------------------------------------------------------------------- |
| `arr/`                                    | Movies and TV series                                 | **Indexed by Jellyfin & Plex.** Video containers only (`.mkv`, `.mp4`, subs).                          |
| `media/`                                  | Primary media library mirror                         | Legacy direct media; indexed where a library points at it.                                            |
| `software/`                               | Installers, desktop utilities, fonts, tools, model weights, app configs (a ComfyUI workflow) | Unindexed. Torrented software lives in `software/torrents/`, shielded by sentinels; `.gguf` weights live in `software/models/` (never in the flat pile, never model-classified); router, VPN and app config exports live in `software/configs/`, never in `documents/`. |
| `books/`                                  | Books, papers, theses, comics                        | Unindexed by video servers; indexed by `qmd`. `programming/ philosophy/ ai/ science/ comics/`.         |
| `isos/`                                   | OS images and installers                             | Linux, appliances (`opnsense`, `openwrt`), Raspberry Pi images. Unindexed.                              |
| `german/`                                 | Language learning                                    | `books/ audio/ notes/`.                                                                                |
| `devices/`                                | Device firmware and recovery ROMs                    | Hardware payloads (e.g. OnePlus 6 recovery tools).                                                     |
| `projects/`                               | Git checkouts and source dumps                       | Working trees, not archives (`nixconfig`, `bountystash-web`, `gpt2099.nu`). Object stores migrate off-pool to `/var/lib/git`; a `.git` pointer file is fine. |
| `devcache/`                               | Shared fetch caches                                  | `go-mod/` (`GOMODCACHE`) and `cargo-registry/` (`CARGO_HOME`) only, `0770 devji:users`; build output never crosses NFS. |
| `bin-x86/ bin-aarch64/ bin-script/`       | Standalone binaries and scripts                      | Served across the fleet over NFS/HTTP without a Nix derivation. Release builds are one table, not a pile of commands [[flake/policies.nix#library-table-generated]]; every row pins its asset per arch [[flake/policies.nix#library-row-pins-its-arch]]. |
| `appimages/`                              | Portable Linux applications                         | Lazily served across the network. The one library dir that accepts a dynamic binary, since an AppImage carries its payload. |
| `downloads/`                              | aria2 + transmission staging                         | `0775 aria2:users`, ephemeral, never indexed; sorted out after each download.                           |
| `p/zhuomin`                               | Private archives                                    | `0700 devji:users`, sentinel-shielded, kept for private review.                                        |
| `p/ppp`                                   | Private stash                                       | `0700 devji:users`, sentinel-shielded, never scanned.                                                  |
| `security/`                               | Credentials, recovery keys, certificates            | `0700 devji:users` (`0600` files). Never exposed to a network guest.                                   |
| `p/web`, `storage/`                       | Backward-compatibility symlinks                      | `p/web → projects/bountystash-web`; `storage → .` so `/Volumes/data/storage/...` resolves.              |

### Bind mounts

Three library trees are bind mounts inside the pool, so the path a client uses
is not where the bytes live:

| Client path (`/srv/data/`) | On-disk home (subvol `data`) |
| :------------------------- | :--------------------------- |
| `books/`                   | `library/books`              |
| `isos/`                    | `software/isos`              |
| `appimages/`               | `software/appimages`         |

`library/` is the container those sources live in, not a second library. Its
other shelves held nothing but a duplicate home for a kind that already has one —
movies and tv to `arr/`, music to `music/`, photos to `pics/`, audiobooks to
`audiobooks/` — and were removed on 2026-12-05, because a directory that answers
to the same kind as a live tree is the second home
[[flake/policies.nix#taxonomy-one-home]] forbids. A bind source is never deleted
either: `rm -rf library/books` empties the book tree through the mount.

## Service and state trees

Applications own these paths and their units write them. They are not ingest
destinations and the sorter never places into them; a move breaks a unit instead
of sorting a file.

| Path                | Owner                     | Notes                                                                                                                                                                                                          |
| :------------------ | :------------------------ | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `audiobooks/`       | audiobookshelf            | `Books/` is the library, `.inprogress/` the staging the tmpfiles rule creates (`hosts/frieren/media-stack.nix`); Libation writes here across NFS.                                                               |
| `pics/`             | image and photo tooling   | `generated/` is `IMAGES_ROOT` for the image bank and media relay; also `cpg-stage/`, `archive/`, `bewerbungsfotos/`, `taste-test/`. `generated/.judge/` is hidden live staging for `image-daily` plate rounds. Loose files at the root are unsorted camera and generator output.           |
| `documents/`        | paperless, by hand        | Pre-archive holding area, one folder per kind of paper: `taxes/ tax2024/ finance/ contracts/ housing/ identity/ cv/ work/ hr/ build/ manuals/ notes/ reference/ hobby/ tickets/ calendar/ models/`, with `unsorted/` as the inbox. An office document the sorter sees goes to `paperless/consume` instead. |
| `paperless/`        | paperless-ngx             | Database and `media/documents/originals`; nothing else writes it, and originals are never edited in place.                                                                                                     |
| `media/amazon-photos/` | immich-amazon-import   | Transient `aphotos` download mirror and `immich-go` upload source. A clean upload releases the batch directories (`releaseUploadedBatches`), so nothing accumulates here: Immich is canonical and the node-id manifest under `/var/lib/immich-amazon-import` is the re-download record. |
| `ollama/`           | `ollama.service`          | The model store under `models/`; the unit chowns the tree at start (`hosts/frieren/infra-stack.nix`).                                                                                                          |
| `openclaw/`         | openclaw                  | Agent workspace and its project checkouts.                                                                                                                                                                     |
| `ai-services/`      | AI service defaults       | `defaults/shared.env` plus per-service state, `0770`.                                                                                                                                                          |
| `video/`            | yt suite                  | A git checkout with its own Taskfile; `yt/mp4` and `yt/mp3` are the `yt-frieren` and `yt-pod` targets (`modules/profiles/nas-media.nix`).                                                                      |
| `recipes/`          | recipe tooling            | The collection and `config/aisle.conf`.                                                                                                                                                                        |
| `backup/`           | backup seeds              | OS and disk payloads (chromebook, nixos, windows) staged before they leave the pool.                                                                                                                           |
| `store/`            | runtime caches            | `cacache/` (npm), `fjall/` (embedded KV store), `sock/` (a unix socket), `0770`.                                                                                                                                |
| `work/`             | personal                  | Career record (transcripts, diploma, certificates): read it, do not ingest it into paperless.                                                                                                                  |
| `archive/`          | retired material          | Dated retirement batches rather than an ingest destination: `projects-scratch-*`, `projects-pruned-*`, `legacy-scripts-*`, `hwdec-test-*`, plus one-file patch/bundle records. `legacy-root-files/` holds root files lifted out of the top level. |
| `scripts/`          | legacy                    | Ad-hoc user scripts older than `bin-script/`; the enforced copies live in `projects/nixconfig/scripts`.                                                                                                         |
| `test/`             | git fixtures              | A bare repository (`.git/` only, no worktree) left by a local git experiment.                                                                                                                                  |
| `index.html`, `manifest.json` | docs-browser    | The generated document index at the pool root (`task data:index`); the only sanctioned non-hidden root files.                                                                                                 |

## Media scanner rules

Jellyfin and Plex run `ffprobe` on every file inside an indexed tree; one ISO,
zip or `.deb` in `arr/` crashes the scanner with recurring probe exceptions. So:

1. Only video and subtitle files belong in `arr/`.
2. `software/torrents/`, `books/`, `isos/` and `downloads/` are never added to a
   media library.
3. A directory that must never be indexed carries **both** `.nomedia` and
   `.plexignore`; a missing half is still a scan.
   [[flake/policies.nix#media-tree-isolation]]

## Permissions and privacy

`p/zhuomin`, `p/ppp` and `security/` are `0700 devji:users`, and only
`security/` holds private key material at `0600`. `task data:protect:private` is
the writer, `task data:audit` the check, and neither is advisory: a widened mode
is a finding, not a preference. [[flake/policies.nix#private-trees-restricted]]

Secrets themselves are **not** stored in the taxonomy. `modules/secrets.yaml`
(SOPS) is canonical; TOTP lives under `.cloak` (the `dev:cloak:` tasks); the master
key is `id_ed25519` at `0600` in `security/`, published encrypted as
`id_ed25519.age` to the fleet age keys. `security/gist.nu` is the universal
NuShell fallback: it finds `apikeys.yaml` in the standard workspaces and decrypts
with whichever age identity exists (`~/.config/sops/age/keys.txt`,
`~/.ssh/id_ed25519`, a local security key). Rekeying is
[`sops-rekey.md`](./sops-rekey.md).

## Ingest and sorting

Clients stage into one quarantined directory; a human or the sort step moves each
finished item into the folder for its kind. Nothing downloads straight into an
indexed tree.

| Client                | Host                 | Staging                          | Notes                                                  |
| :-------------------- | :------------------- | :------------------------------- | :----------------------------------------------------- |
| `aria2` (RPC, AriaNg) | `frieren`            | `/srv/data/downloads`            | HTTP/FTP/magnet/metalink; AriaNg UI via nginx.          |
| `transmission-daemon` | `frieren`            | `/srv/data/downloads`            | Leech-only (`hosts/frieren/transmission.nix`).          |
| `transmission-daemon` | `BurgerNAS` (DS220j) | `/volume1/downloads/complete`    | Offloads bulk ISO/dataset torrents off frieren's SSD.   |
| `aria2` (RPC, AriaNg) | `BurgerNAS` (DS220j) | `/volume1/downloads/complete`    | RPC `:6800`, AriaNg at `/ariang/` (CORS for browser).   |

Both transmission instances are leech-only, never seedboxes: `ratio-limit = 0`
with `ratio-limit-enabled = true` stops at 100 %, upload is capped at the 1 kB/s
floor (`0` would mean unlimited), DHT/PEX/LPD and UPnP/NAT-PMP are off, and the
peer port is not forwarded. Intended material is open-access: Linux/BSD ISOs,
Internet Archive items, `academictorrents.com` datasets, Kiwix ZIMs, open
movie/audio releases.

## Automation

| Task                      | What                                                                   |
| :------------------------ | :--------------------------------------------------------------------- |
| `task data:audit`         | taxonomy, permissions, class-C bloat, loose roots, `arr/` hygiene, sentinels, metadata noise |
| `task data:git:audit`     | every embedded git object store, its size and canonical remote; duplicates across ssh/https spellings |
| `task data:git:separate`  | migrate one clean checkout's object store to `/var/lib/git/<name>.git` (dry-run unless `--apply`; scan skips `nixconfig`) |
| `task data:index`         | build the document browser's `manifest.json` and inline `index.html` at the pool root (`--with-archive` adds `archive/`) |
| `task data:sort`          | sort finished staging items into their kind's tree (dry-run unless `--apply`; `--classify` asks a model when the rules cannot place an item) |
| `task data:protect:private` | writes `0700` and plants `.nomedia` + `.plexignore`                  |
| `task data:clean:caches`  | reproducible Python/tool caches (dry-run unless `--apply`)            |
| `task data:dups`          | exact SHA256 duplicate report over the document trees from `manifest.json` (read-only) |
| `task data:clean:deps`    | per-checkout `node_modules`, virtualenvs, `.next/` and `target/` output under `projects/` and `p/` (dry-run unless `--apply`; private trees and USB copies excluded) |
| `task data:clean:downloads` | orphaned control files and empty staging directories                 |
| `task data:clean:metadata`  | `._*`, `.DS_Store`, `@eaDir`                                          |
| `task data:status`        | audit + index refresh summary                                          |

The scripts behind them (`scripts/task/data-ops.sh`) are the enforcement, so the
table above is a description, not a second source of truth:
[[flake/policies.nix#taxonomy-one-home]]. On frieren the weekly
`nas-hygiene.timer` (Monday 06:00, outside the backup window) runs cache,
download and metadata cleanup followed by the audit; [`storage-hygiene.md`](./storage-hygiene.md)
is the policy for what that unit may delete.
