# Storage hygiene — the pool keeps only what cannot be regenerated

`/srv/data` holds 694 GiB. The device behind it is 1.9 TB and 79% full — the
remainder is sibling subvolumes on the same disk. Every byte in the pool should
be there because no command in the world can bring it back. This page is the rule
for what may be deleted, what must never enter, and where the things that *are*
allowed to be rebuilt should live. The path table itself is
[`docs/storage-taxonomy.md`](./storage-taxonomy.md); this page is the policy on
top of it.

## Three classes

| Class | Meaning | Examples | Policy |
| :--- | :--- | :--- | :--- |
| **A — irreplaceable** | Nothing regenerates it | documents, photos, the Obsidian vault, `books/`, `p/` | never purged; backed up (restic → burgernas) |
| **B — expensive but obtainable** | A re-download, not a data loss | `isos/`, `appimages/`, `arr/`, `media/`, model weights | kept; provenance recorded, not duplicated |
| **C — reproducible** | A command rebuilds it | `.git` object stores, `target/`, `node_modules`, `__pycache__` | **must not accumulate here**; this is the only class hygiene touches |

The mistake that fills a NAS is not class A. It is class C arriving one
`git clone` at a time, each with a private copy of history that already exists
on GitHub.

## Git: object stores do not live in the pool

**Rule: no `.git` directory under the pool root.** A `.git` *file* (a worktree
pointer) is fine — it is 100 bytes. The directory is not.

Why: history is the most duplicable thing on the disk. Measured 2026-12-06:
79 stores, 514 MiB, 10 of them inside `backup/chromebook-backup-apr-02-2026/`.
The first audit found nine remotes cloned more than once, including
`nixconfig`, `bountystash`, `jobby`, `fibtransponder`, `pancakes-harness`,
`deutsch-srs`, `athena`, `Obsidian-Git-Sync` and `toon-memory-backup`; after the
first separation pass the live report was down to three duplicated remotes.
Before grouping it canonicalizes GitHub
URLs — ssh or https, with or without `.git` — to `owner/repo`, so copies such as
`p/repo/nixconfig` and `projects/nixconfig` cannot hide behind a transport
spelling. None of these copies can be the only one: the origin is authoritative.

Comply by one of these, in order of preference:

1. **Develop in a Codespace.** GitHub origin means the dev environment is
   disposable and nothing lands on the NAS at all.
2. **Separate the object store**, if a checkout must exist on the NAS. New
   clones can use git directly; an existing clean checkout is migrated by the
   hygiene tool, which moves the store and writes the standard pointer file:
   ```sh
   git clone --separate-git-dir /var/lib/git/"$name".git "$url" "$DATA_ROOT/projects/$name"
   bash scripts/task/data-ops.sh separate-git "$name"          # dry run
   bash scripts/task/data-ops.sh separate-git "$name" --apply  # migrate
   ```
   `/` has 756 GB free, so history has room off the pool; the pool keeps only
   the working tree, which is class C and disposable. `/var/lib/git` is created
   on frieren as `0700 devji:users`, because private history stays private even
   when the checkout beside it is not. The scan form skips `nixconfig`; migrating
   it requires naming it explicitly.
3. **Scripts** that need a repo can point `GIT_DIR` at `/var/lib/git/…` and
   `GIT_WORK_TREE` at the pool path.

`projects/nixconfig` is the exception until it is moved: it is the fleet's
source of truth and the path every host and doc refers to. Relocating it is a
separate change with its own blast radius, not a hygiene sweep.

Backups count as stores too: 10 of the 79 sit inside
`backup/chromebook-backup-apr-02-2026/`, including several with no remote at
all. A home backup is for class A; restore the repos from GitHub instead.

## Caches: banned in place, shared in one place

Purge on sight anywhere in the pool:

`__pycache__/`, `*.pyc`, `.pytest_cache/`, `.mypy_cache/`, `.ruff_cache/`,
`.tox/`, `.next/`, `node_modules/`, `.venv/`, `venv/`, and per-checkout build
output (`target/`, `dist/`, `build/`).

All of it is class C, all of it is recreated by the tool that made it, and none
of it is version-stable enough to be worth a backup or a network round trip.

What is *kept* — the one deliberate exception — is a single shared cache tree,
because build caches are the one case where duplication is more expensive than
sharing:

```
$DATA_ROOT/devcache/
  go-mod/            # GOMODCACHE
  cargo-registry/    # CARGO_HOME (registry + index)
```

Nothing else in the pool is allowed to grow as a cache. `devcache/` holds only
fetch caches; it is not a second home for `target/`, `node_modules/` or any
per-checkout build output.

### What survives NFS and what does not

This is the part that decides whether LAN build caching helps or hurts. Sharing
the wrong directory is slower than no cache, and in cargo's case it can corrupt
an incremental build.

| Cache | Variable | Share over NFS | Why |
| :--- | :--- | :--- | :--- |
| Go module cache | `GOMODCACHE` | **yes** | immutable content-addressed trees, read-mostly after download |
| Go build cache | `GOCACHE` | **no** | thousands of small fsync'd files per build; correctness assumes local atomic renames |
| Cargo registry + index | `CARGO_HOME`/`registry` | **yes** (sparse protocol) | read-mostly once fetched |
| Cargo build output | `CARGO_TARGET_DIR` | **never** | hardlinks for incremental, advisory `.cargo-lock` locking, mmap of large rlibs across the wire |
| pip / uv wheels | `UV_CACHE_DIR` | yes, with a cap | append-only, but lock contention on cold starts |
| npm | `npm_config_cache` | marginal | content-addressed but very noisy; prefer a per-host cache |

The shell profile points every host at the shared trees only when the
`devcache` directory exists — `/srv/data/devcache` on frieren or
`/Volumes/data/devcache` on a client — exporting `GOMODCACHE` and `CARGO_HOME`.
The client branch first confirms `/Volumes/data` is already an NFS mount in
`/proc/mounts`, so opening a shell on an offline laptop never triggers the
automounter's multi-second wait. `GOCACHE` and `CARGO_TARGET_DIR` are always
local under `~/.cache`. That is the
split that makes "rely on NFS for LAN build caching" a good idea instead of a
mystery-slowness generator.

## Archive and live staging boundaries

`archive/` is dated retirement material, not active storage and not a purge
candidate for the weekly unit. Batch names carry their source and date —
`projects-scratch-*` for scratch checkouts, `projects-pruned-*` for pruned
project material, `legacy-scripts-*` for superseded user scripts, and
`hwdec-test-*` for the hardware decoder experiment; single-file patch or bundle
records keep the same date suffix. The audit reports the tree's size so growth
is visible, but a human decides whether retirement material leaves the pool.

One live staging tree is service state even when its name looks like content:
`pics/generated/.judge/` is the hidden `image-daily` plate-round stage. It is
neither an ingest destination nor loose root output.

`media/amazon-photos/` is *not* a staging tree to keep. The `aphotos` mirror is
released batch by batch as soon as `immich-go` reports a clean upload of it,
because Immich is canonical and `/var/lib/immich-amazon-import/seen.txt` plus
`manifest/<year>.ids` record every node id, so any original can be downloaded
again with `aphotos download -- <id>`. Keeping the mirror as a stand-in for the
photographs inside Immich cost 133 GiB of pool for no extra safety; measured
2026-12-12, 52,970 of 52,976 staged files were byte-identical to an Immich
asset, and the six exceptions were truncated downloads kept at
`/srv/amazon-photos-remainder/`.

## Document browser index

`lib/docs-browser/` is the generator and template for the document index at the
pool root. `build.py` writes two artifacts through a sibling-temp atomic
replace; when the output directory refuses a temp file but the existing artifact
itself is writable, it deliberately falls back to an in-place overwrite rather
than leaving the index stale:

| Artifact | Shape |
| :--- | :--- |
| `manifest.json` | the media-library `.index.json` schema: `generated`, `count`, `bytes`, and one row per file |
| `index.html` | the same manifest inlined into the browser page, so opening it over `file://` needs no server |

Run it with `task data:index` or `bash scripts/task/data-ops.sh index`. The
default trees are `documents/`, `books/`, `recipes/`, `german/` and `work/`;
`--with-archive` adds `archive/` without weakening that default. The page's
`duplicates` chip filters files whose SHA256 appears more than once, and the
detail view names the other copies. `task data:dups` is the shell report over
the same manifest: it separates same-directory and flat-vs-categorized copies
from deliberate per-application folders such as `documents/build/<Company>/`.
The two root files are deliberate generated surfaces, not loose-root
violations; they are the only non-hidden files the loose-root audit accepts at
the pool root.

## Enforcement

`scripts/task/data-ops.sh` owns the operations; the `data:*` tasks are thin
names over it:

```sh
bash scripts/task/data-ops.sh audit                 # taxonomy, bloat, loose roots, sentinels
bash scripts/task/data-ops.sh git-audit             # stores by tree, size, canonical remote, duplicates
bash scripts/task/data-ops.sh separate-git          # scan projects/ candidates (dry run)
bash scripts/task/data-ops.sh index                 # write manifest.json + index.html
bash scripts/task/data-ops.sh dup-docs              # exact duplicate report (read-only)
bash scripts/task/data-ops.sh clean-caches --apply  # python/tool caches
bash scripts/task/data-ops.sh clean-deps   --apply  # node_modules/.venv/target/.next under projects/ + p/
```

`clean-caches` and `clean-deps` are dry runs unless `--apply` is passed, because
a cache sweep that guesses is indistinguishable from a data loss. The audit
warns on the conditions that predict a full disk or scanner pain: a git store in
the pool, python caches, dependency/build output under `projects/` or `p/`,
active files in `downloads/` (excluding `.nomedia`, `.plexignore` and the
separately reported `.rejected` quarantine), `.rejected` items older than seven
days, loose files at the pool/`pics/`/`software/`/`media/` roots, and a
non-empty `documents/unsorted/`. `archive/` appears in the usage summary so its
growth is visible without treating retirement material as an error.

On frieren, `nas-hygiene.timer` runs `nas-hygiene.service` every Monday at
06:00 (randomized ten minutes), outside the 03:00–05:30 backup/upgrade window
and clear of Sunday's 06:30 restic drill. The store-baked unit runs as
`devji:users` with idle I/O and executes, in order: `clean-caches --apply`,
`clean-downloads`, `clean-metadata`, then `audit`; the audit is the journal
record of what the sweep left behind. `fleetSentinel` watches the unit.

## Measured 2026-12-06

| Item | Size |
| :--- | ---: |
| pool used (`du`) | 694 GiB before the first sweep (device is 79% full overall) |
| git object stores | 79, 514 MiB, 9 duplicated remotes before separation; 61, 440 MiB, 3 duplicated remotes after the first pass |
| `__pycache__` | 517 dirs, 57 MB — **purged** |
| `projects/proofline-yek/target` | 3.4 GB before cleanup (Rust build output) |
| `node_modules` + `.venv` | ~71 MB before cleanup; none under `projects/` or `p/` at verification |
| btrfs snapshots of the pool | none (purges free space immediately) |

Checked and deliberately **not** touched: `projects/storybook` (1.4 GB) is
content — `book.md`, `audio/`, `candidates/`, `finals/`, `manifest.json` — not
build output, and a name-based sweep would have eaten it.
