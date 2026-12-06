# Storage Hygiene

NAS storage hygiene, audit, and download-sorting operations over `/srv/data` (on `frieren`) or `/Volumes/data` (over SMB/NFS), complementing the directory layout in [storage-taxonomy.md](storage-taxonomy.md).

## Task Surface

Defined in [taskfiles/data.yml](../taskfiles/data.yml) and backed by [scripts/task/data-ops.sh](../scripts/task/data-ops.sh) and [scripts/task/sort-downloads.sh](../scripts/task/sort-downloads.sh):

| Task | Action | Notes |
| :--- | :--- | :--- |
| `task data:audit` / `task data:status` | Usage summary, permission/privacy checks, `arr/` non-media check | Read-only; checks `0700` on `security/`, `p/zhuomin`, `p/ppp`, plus `.nomedia`/`.plexignore` in `p/ppp` |
| `task data:clean:metadata` | Scan and remove macOS metadata noise (`._*`, `.DS_Store`, `@eaDir`) | Runs `data-ops.sh clean-metadata` |
| `task data:clean:downloads` | Audit `downloads/` staging and clean orphaned control files | Runs `data-ops.sh clean-downloads` |
| `task data:sort` | Sort finished downloads into the taxonomy | Dry-run by default; `--apply` executes, `--replace` overwrites, `--classify` uses `jev-decide` |
| `task data:protect:private` | Enforce `0700` permissions and `.nomedia`/`.plexignore` on private dirs | Runs `data-ops.sh protect-private` |

## Download Sorter Safety (`data:sort`)

`scripts/task/sort-downloads.sh` is dry-run by default (`--apply` required to move or delete):

- Refuses active `aria2` items (including seeding torrents), `.aria2` control files, and files modified within `QUIET_SECONDS` (default `120`).
- Drops byte-identical duplicates and reports unplaceable items rather than guessing media titles.
- Routes `.gguf` weights to `software/models/` rather than `software/`.
- Optional `JELLYFIN_TOKEN` / `PLEX_TOKEN` trigger media library scans after `--apply`.
