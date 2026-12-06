#!/usr/bin/env bash
# scripts/task/data-ops.sh — NAS storage taxonomy hygiene, audit, and permission control
set -euo pipefail

# 1. Resolve Data Root
DATA_ROOT=""
if [ -d "/srv/data" ]; then
  DATA_ROOT="/srv/data"
elif [ -d "/Volumes/data" ]; then
  DATA_ROOT="/Volumes/data"
else
  echo "Error: Neither /srv/data nor /Volumes/data found." >&2
  exit 1
fi

ACTION="${1:-audit}"

# Per-checkout generated dependency/build output. The scan prunes embedded git
# stores first so a vendored fixture inside history does not look like live
# bloat. p/zhuomin and p/ppp are private and are never entered; USB copies are
# offline-transfer staging and only enter when explicitly requested.
iter_dep_dirs() {
  include_usb="$1"
  for root in "$DATA_ROOT/projects" "$DATA_ROOT/p"; do
    [ -d "$root" ] || continue
    while IFS= read -r -d '' top; do
      name=${top##*/}
      if [ "$root" = "$DATA_ROOT/p" ]; then
        case "$name" in zhuomin | ppp) continue ;; esac
        if [ "$include_usb" -ne 1 ]; then
          case "$name" in USB\ Copy*) continue ;; esac
        fi
      fi
      find "$top" \
        \( -name .git -prune \) -o \
        \( -type d \( -name node_modules -o -name .venv -o -name venv -o -name target -o -name .next \) -prune -print0 \) \
        2>/dev/null
    done < <(find "$root" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null)
  done
}

audit_storage() {
  echo "=== NAS Storage Taxonomy Audit ($DATA_ROOT) ==="
  echo ""
  
  echo "--- Category Usage Summary ---"
  for cat in media arr archive software books isos german devices projects appimages bin-x86 bin-aarch64 bin-script downloads p security; do
    if [ -e "$DATA_ROOT/$cat" ]; then
      du -sh "$DATA_ROOT/$cat" 2>/dev/null || true
    fi
  done
  echo ""

  # Class C is the only category hygiene touches, and the two ways it creeps in
  # are a clone (history belongs on the origin) and a python cache. Both are
  # reported here because they predict a full disk before anything else does.
  echo "--- Reproducible Bloat (class C) ---"
  # `|| true` inside the substitution: find exits 1 on a permission-denied dir
  # (openclaw, p/), and under pipefail that would end the whole audit here.
  git_stores=$( (find "$DATA_ROOT" -name .git -type d -prune 2>/dev/null || true) | wc -l | tr -d ' ')
  if [ "$git_stores" -gt 0 ]; then
    echo "  [WARNING] $git_stores git object store(s) in the pool; history belongs on the origin."
    echo "            Report: bash scripts/task/data-ops.sh git-audit  (docs/storage-hygiene.md)"
  else
    echo "  [OK] No git object stores in the pool."
  fi
  py_dirs=$( (find "$DATA_ROOT" -name __pycache__ -prune 2>/dev/null || true) | wc -l | tr -d ' ')
  if [ "$py_dirs" -gt 0 ]; then
    echo "  [WARNING] $py_dirs __pycache__ dir(s); run 'bash scripts/task/data-ops.sh clean-caches --apply'."
  else
    echo "  [OK] No python caches."
  fi
  dep_count=0
  dep_sample=""
  while IFS= read -r -d '' dep_dir; do
    dep_count=$((dep_count + 1))
    if [ "$dep_count" -le 5 ]; then dep_sample="$dep_sample            ${dep_dir#$DATA_ROOT/}\n"; fi
  done < <(iter_dep_dirs 0)
  if [ "$dep_count" -gt 0 ]; then
    echo "  [WARNING] $dep_count dependency/build output dir(s) under projects/ or p/; first entries:"
    printf '%b' "$dep_sample"
    [ "$dep_count" -gt 5 ] && echo "            ... and $((dep_count - 5)) more"
    echo "            Report: bash scripts/task/data-ops.sh clean-deps"
  else
    echo "  [OK] No per-checkout dependency/build output under projects/ or p/."
  fi
  echo ""

  echo "--- Permission & Privacy Sanity ---"
  # Check security
  if [ -d "$DATA_ROOT/security" ]; then
    sec_perm=$(stat -c "%a %U:%G" "$DATA_ROOT/security" 2>/dev/null || stat -f "%Op %Su:%Sg" "$DATA_ROOT/security" 2>/dev/null)
    echo "security/ permissions: $sec_perm"
    if [[ "$sec_perm" != *"700"* ]]; then
      echo "  [WARNING] security/ is not 0700! Run 'task data:protect:private' to fix."
    fi
  fi

  # Check p/zhuomin
  if [ -d "$DATA_ROOT/p/zhuomin" ]; then
    zm_perm=$(stat -c "%a %U:%G" "$DATA_ROOT/p/zhuomin" 2>/dev/null || stat -f "%Op %Su:%Sg" "$DATA_ROOT/p/zhuomin" 2>/dev/null)
    echo "p/zhuomin permissions: $zm_perm"
    if [[ "$zm_perm" != *"700"* ]]; then
      echo "  [WARNING] p/zhuomin is not 0700! Run 'task data:protect:private' to fix."
    fi
  fi

  # Check p/ppp
  if [ -d "$DATA_ROOT/p/ppp" ]; then
    ppp_perm=$(stat -c "%a %U:%G" "$DATA_ROOT/p/ppp" 2>/dev/null || stat -f "%Op %Su:%Sg" "$DATA_ROOT/p/ppp" 2>/dev/null)
    echo "p/ppp permissions: $ppp_perm"
    if [[ "$ppp_perm" != *"700"* ]]; then
      echo "  [WARNING] p/ppp is not 0700! Run 'task data:protect:private' to fix."
    fi
    if [ ! -f "$DATA_ROOT/p/ppp/.nomedia" ] || [ ! -f "$DATA_ROOT/p/ppp/.plexignore" ]; then
      echo "  [WARNING] p/ppp missing .nomedia or .plexignore! Run 'task data:protect:private' to fix."
    fi
  fi

  # Check downloads
  if [ -d "$DATA_ROOT/downloads" ]; then
    dl_perm=$(stat -c "%a %U:%G" "$DATA_ROOT/downloads" 2>/dev/null || stat -f "%Op %Su:%Sg" "$DATA_ROOT/downloads" 2>/dev/null)
    echo "downloads/ permissions: $dl_perm"
    dl_count=$(find "$DATA_ROOT/downloads" -maxdepth 2 \
      \( -path "$DATA_ROOT/downloads/.rejected" -o -path "$DATA_ROOT/downloads/.rejected/*" \) -prune -o \
      ! -path "$DATA_ROOT/downloads" \
      ! -name .nomedia ! -name .plexignore ! -name .rejected \
      -print 2>/dev/null | wc -l | tr -d ' ')
    echo "downloads/ active staging items count: $dl_count"
    if [ -d "$DATA_ROOT/downloads/.rejected" ]; then
      rejected_count=$(find "$DATA_ROOT/downloads/.rejected" -mindepth 1 -maxdepth 2 2>/dev/null | wc -l | tr -d ' ')
      echo "downloads/.rejected quarantined items count: $rejected_count"
      stale_rejected=$(find "$DATA_ROOT/downloads/.rejected" -mindepth 1 -maxdepth 2 -mtime +7 2>/dev/null | wc -l | tr -d ' ')
      if [ "$stale_rejected" -gt 0 ]; then
        echo "  [WARNING] $stale_rejected downloads/.rejected item(s) older than 7 days; quarantine is not storage."
      fi
    elif [ -e "$DATA_ROOT/downloads/.rejected" ]; then
      echo "downloads/.rejected present (not a directory); inspect before sorting"
    fi
  fi

  echo ""
  echo "--- Loose Root / Unsorted Surface ---"
  loose_issues=0
  for dir in "$DATA_ROOT" "$DATA_ROOT/pics" "$DATA_ROOT/software" "$DATA_ROOT/media"; do
    [ -d "$dir" ] || continue
    label="${dir#$DATA_ROOT/}"
    [ "$label" = "$dir" ] && label="."
    count=0
    sample=""
    while IFS= read -r -d '' f; do
      name=${f##*/}
      # Hidden files are policy sentinels or metadata; metadata has its own check below.
      case "$name" in .*) continue ;; esac
      # The document browser is the one deliberate root-level generated surface.
      if [ "$dir" = "$DATA_ROOT" ] && { [ "$name" = "index.html" ] || [ "$name" = "manifest.json" ]; }; then
        continue
      fi
      count=$((count + 1))
      if [ "$count" -le 8 ]; then sample="$sample    $name\n"; fi
    done < <(find "$dir" -maxdepth 1 -type f -print0 2>/dev/null)
    if [ "$count" -gt 0 ]; then
      loose_issues=$((loose_issues + 1))
      echo "  [WARNING] $count loose file(s) at $label/ root; first entries:"
      printf '%b' "$sample"
      [ "$count" -gt 8 ] && echo "    ... and $((count - 8)) more"
    fi
  done
  if [ -d "$DATA_ROOT/documents/unsorted" ]; then
    unsorted_count=$(find "$DATA_ROOT/documents/unsorted" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' ')
    if [ "$unsorted_count" -gt 0 ]; then
      loose_issues=$((loose_issues + 1))
      echo "  [WARNING] documents/unsorted/ holds $unsorted_count item(s)."
    fi
  fi
  if [ "$loose_issues" -eq 0 ]; then
    echo "  [OK] No loose root files; documents/unsorted/ is empty."
  fi

  # Check arr media hygiene
  echo ""
  echo "--- Media Server Hygiene (arr/) ---"
  if [ -d "$DATA_ROOT/arr" ]; then
    non_media=$(find "$DATA_ROOT/arr" -type f \( -iname "*.iso" -o -iname "*.exe" -o -iname "*.msi" -o -iname "*.dmg" -o -iname "*.zip" -o -iname "*.rar" -o -iname "*.tar.gz" -o -iname "*.epub" -o -iname "*.pdf" -o -iname "*.bin" \) 2>/dev/null | head -n 10 || true)
    if [ -n "$non_media" ]; then
      echo "  [WARNING] Found non-media files in arr/ that may cause Jellyfin/Plex probe failures:"
      echo "$non_media"
    else
      echo "  [OK] arr/ contains only media files (no stray installers, packages, or books)."
    fi
  fi

  # Check software torrents .nomedia
  if [ -d "$DATA_ROOT/software/torrents" ]; then
    if [ -f "$DATA_ROOT/software/torrents/.nomedia" ] && [ -f "$DATA_ROOT/software/torrents/.plexignore" ]; then
      echo "  [OK] software/torrents is shielded with .nomedia and .plexignore."
    else
      echo "  [WARNING] software/torrents is missing .nomedia or .plexignore."
    fi
  fi

  # Check macOS metadata
  echo ""
  echo "--- Metadata Hygiene ---"
  ds_count=$( (find "$DATA_ROOT" \( -name "._*" -o -name ".DS_Store" \) 2>/dev/null || true) | wc -l | tr -d ' ')
  if [ "$ds_count" -gt 0 ]; then
    echo "  [WARNING] Found $ds_count stray macOS metadata files (._* or .DS_Store). Run 'task data:clean:metadata' to clean."
  else
    echo "  [OK] No macOS metadata pollution found."
  fi
  echo ""
}

clean_metadata() {
  echo "Cleaning macOS metadata (._* and .DS_Store) in $DATA_ROOT..."
  find "$DATA_ROOT" -name "._*" -type f -delete 2>/dev/null || true
  find "$DATA_ROOT" -name ".DS_Store" -type f -delete 2>/dev/null || true
  find "$DATA_ROOT" -name "@eaDir" -type d -exec rm -rf {} + 2>/dev/null || true
  echo "Metadata cleanup complete."
}

clean_downloads() {
  echo "Checking downloads staging area in $DATA_ROOT/downloads..."
  if [ -d "$DATA_ROOT/downloads" ]; then
    # Remove empty subdirectories if any
    find "$DATA_ROOT/downloads" -mindepth 1 -type d -empty -delete 2>/dev/null || true
    # Remove orphaned .aria2 control files whose download no longer exists
    for f in "$DATA_ROOT/downloads"/*.aria2; do
      if [ -f "$f" ]; then
        target="${f%.aria2}"
        if [ ! -e "$target" ]; then
          rm -f "$f"
          echo "Removed orphaned control file: $f"
        fi
      fi
    done
    du -sh "$DATA_ROOT/downloads"
  fi
}

protect_private() {
  echo "Enforcing strict access permissions and unindexing on private data..."
  if [ -d "$DATA_ROOT/security" ]; then
    chmod 700 "$DATA_ROOT/security"
    chmod 600 "$DATA_ROOT/security"/* 2>/dev/null || true
    chmod 644 "$DATA_ROOT/security"/*.pub "$DATA_ROOT/security"/gist.nu "$DATA_ROOT/security"/README.md 2>/dev/null || true
    for subdir in secrets nasbackupsec "nixbuild keys" simplexdata "USB Copy_2024-11-24_131715"; do
      [ -d "$DATA_ROOT/security/$subdir" ] && chmod 700 "$DATA_ROOT/security/$subdir"
    done
    echo "security/ secured to 0700."
  fi

  if [ -d "$DATA_ROOT/p/zhuomin" ]; then
    chmod 700 "$DATA_ROOT/p/zhuomin"
    touch "$DATA_ROOT/p/zhuomin/.nomedia" "$DATA_ROOT/p/zhuomin/.plexignore"
    echo "p/zhuomin secured to 0700."
  fi

  if [ -d "$DATA_ROOT/p/ppp" ]; then
    chmod 700 "$DATA_ROOT/p/ppp"
    touch "$DATA_ROOT/p/ppp/.nomedia" "$DATA_ROOT/p/ppp/.plexignore"
    echo "p/ppp secured to 0700 and shielded with .nomedia / .plexignore."
  fi

  if [ -d "$DATA_ROOT/software/torrents" ]; then
    touch "$DATA_ROOT/software/torrents/.nomedia" "$DATA_ROOT/software/torrents/.plexignore"
    echo "software/torrents shielded with .nomedia / .plexignore."
  fi

  if [ -d "$DATA_ROOT/downloads" ]; then
    chmod 775 "$DATA_ROOT/downloads"
    echo "downloads/ set to 0775."
  fi
  echo "Privacy protection complete."
}

# The same GitHub repository has four common spellings (ssh/https, with or
# without .git). Duplicate detection has to compare the repository, not the
# transport string, or p/repo/foo and projects/foo look like two different remotes.
normalize_remote() {
  url="$1"
  url="${url%/}"
  url="${url%.git}"
  # Credentials are transport metadata, not repository identity — and must
  # never be carried into the duplicate report.
  case "$url" in
    *://*@*)
      scheme="${url%%://*}"
      after="${url#*://}"
      url="$scheme://${after#*@}"
      ;;
  esac
  case "$url" in
    git@github.com:*)
      rest="${url#git@github.com:}"
      ;;
    ssh://git@github.com/*)
      rest="${url#ssh://git@github.com/}"
      ;;
    https://github.com/* | https://*@github.com/* | http://github.com/* | http://*@github.com/* | git://github.com/*)
      rest="${url#*github.com/}"
      ;;
    *)
      printf '%s\n' "$url"
      return
      ;;
  esac
  rest="${rest%/}"
  rest="${rest%.git}"
  if [[ "$rest" =~ ^[^/[:space:]]+/[^/[:space:]]+$ ]]; then
    printf '%s\n' "$rest"
  else
    printf '%s\n' "$url"
  fi
}

# Display form of a remote: userinfo is replaced, because https remotes in the
# wild sometimes carry a token and an audit is routinely pasted into a log.
redact_remote() {
  url="$1"
  case "$url" in
    *://*@*)
      scheme="${url%%://*}"
      after="${url#*://}"
      printf '%s://***@%s\n' "$scheme" "${after#*@}"
      ;;
    *)
      printf '%s\n' "$url"
      ;;
  esac
}

# Every store, its size and its remote, then the canonical remotes that appear
# more than once. A duplicate remote is the finding that matters: the second
# copy cannot be the only one, so it is pure duplication of bytes the origin
# already holds. `.git` pointer files are worktree metadata, not object stores.
git_audit() {
  echo "=== Git object stores in $DATA_ROOT ==="
  tmp=$(mktemp)
  stores=0
  total=0
  declare -A tree_stores=()
  declare -A tree_kb=()
  while IFS= read -r -d '' g; do
    repo=$(dirname "$g")
    # `|| true` throughout: a root-owned store makes du exit 1, and pipefail
    # would end the report at the first one.
    size=$(du -sh "$g" 2>/dev/null | cut -f1 || true)
    kb=$(du -sk "$g" 2>/dev/null | cut -f1 || true)
    kb=${kb:-0}
    stores=$((stores + 1))
    total=$((total + kb))
    rel=${repo#$DATA_ROOT/}
    if [ "$rel" = "$repo" ]; then
      rel=.
    fi
    tree=${rel%%/*}
    tree_stores[$tree]=$(( ${tree_stores[$tree]:-0} + 1 ))
    tree_kb[$tree]=$(( ${tree_kb[$tree]:-0} + kb ))
    remote=$(git -c safe.directory='*' -C "$repo" config --get remote.origin.url 2>/dev/null || true)
    printf '  %6s  %s\n' "${size:-?}" "$rel"
    if [ -n "$remote" ]; then
      printf '          %s\n' "$(redact_remote "$remote")"
    else
      printf '          %s\n' "(no remote)"
    fi
    if [ -n "$remote" ]; then
      canonical=$(normalize_remote "$remote")
      printf '%s\t%s\n' "$canonical" "$rel" >> "$tmp"
    fi
  done < <(find "$DATA_ROOT" -name .git -type d -prune -print0 2>/dev/null)
  echo ""
  echo "  $stores stores, $((total / 1024)) MiB total"
  echo ""
  echo "--- Store breakdown by top-level tree ---"
  if [ "$stores" -gt 0 ]; then
    printf '%s\n' "${!tree_kb[@]}" | sort | while IFS= read -r tree; do
      printf '  %-18s %4d store(s) %7d MiB\n' "$tree" "${tree_stores[$tree]}" "$(( ${tree_kb[$tree]} / 1024 ))"
    done
  else
    echo "  none"
  fi
  echo ""
  echo "--- Duplicate remotes ---"
  dups=$(sort "$tmp" | awk -F'\t' '{c[$1]++; l[$1]=l[$1]"\n              "$2} END {for (k in c) if (c[k]>1) printf "  %dx %s%s\n", c[k], k, l[k]}')
  if [ -n "$dups" ]; then
    echo "$dups"
    echo ""
    echo "  One canonical checkout per remote; the rest are class C (docs/storage-hygiene.md)."
  else
    echo "  none"
  fi
  rm -f "$tmp"
}

# Move one clean checkout's object store off the pool and leave the standard
# `gitdir: ...` pointer file behind. Scan mode (no repository) is always a dry
# run and skips nixconfig; applying to nixconfig requires naming it explicitly.
separate_git() {
  apply=0
  target_arg=""
  for arg in "$@"; do
    case "$arg" in
      --apply) apply=1 ;;
      -h | --help)
        echo "usage: $0 separate-git [--apply] <repo-name-or-path>"
        echo "       $0 separate-git    # scan projects/ candidates (dry run)"
        return 0
        ;;
      *)
        if [ -n "$target_arg" ]; then
          echo "separate-git: one repository at a time" >&2
          exit 2
        fi
        target_arg="$arg"
        ;;
    esac
  done

  projects_root="$DATA_ROOT/projects"
  [ -d "$projects_root" ] || {
    echo "separate-git: no projects root at $projects_root" >&2
    exit 2
  }
  projects_root=$(cd "$projects_root" && pwd -P)

  if [ -z "$target_arg" ]; then
    echo "separate-git candidates under $projects_root (dry run)"
    found=0
    while IFS= read -r -d '' repo; do
      name=${repo##*/}
      case "$name" in nixconfig | .pruned) continue ;; esac
      if [ -f "$repo/.git" ]; then
        echo "  already separate: $name"
        continue
      fi
      [ -d "$repo/.git" ] || continue
      found=$((found + 1))
      if ! git -c safe.directory='*' -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        echo "  unreadable, skipped: $name"
      elif [ -n "$(git -c safe.directory='*' -C "$repo" status --porcelain 2>/dev/null)" ]; then
        echo "  dirty, skipped:   $name"
      else
        echo "  clean candidate:  $name -> /var/lib/git/$name.git"
      fi
    done < <(find "$projects_root" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null | sort -z)
    [ "$found" -gt 0 ] || echo "  no embedded .git directories found"
    echo "  run: $0 separate-git [--apply] <name>   (nixconfig is skipped unless named)"
    return 0
  fi

  case "$target_arg" in
    /*) input="$target_arg" ;;
    *) input="$projects_root/$target_arg" ;;
  esac
  repo=$(realpath -m "$input")
  case "$repo" in
    "$projects_root"/*) ;;
    *)
      echo "separate-git: repository must stay under $projects_root" >&2
      exit 2
      ;;
  esac
  [ -d "$repo" ] || {
    echo "separate-git: no such repository: $repo" >&2
    exit 2
  }
  name=${repo##*/}
  gitdir="/var/lib/git/$name.git"

  if [ -L "$repo/.git" ]; then
    echo "separate-git: $name has a .git symlink; refusing to guess its ownership" >&2
    return 1
  fi
  if [ -f "$repo/.git" ]; then
    echo "[OK] $name already uses a .git pointer file: $(cat "$repo/.git")"
    return 0
  fi
  if [ ! -d "$repo/.git" ]; then
    echo "separate-git: $repo is not a checkout with an embedded .git directory" >&2
    exit 2
  fi
  if [ -e "$gitdir" ]; then
    echo "separate-git: target already exists: $gitdir" >&2
    return 1
  fi
  if ! git -c safe.directory='*' -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "separate-git: git cannot read $repo as a worktree" >&2
    return 1
  fi
  if [ -n "$(git -c safe.directory='*' -C "$repo" status --porcelain 2>/dev/null)" ]; then
    echo "separate-git: $name is dirty; commit, stash or clean it first" >&2
    return 1
  fi

  if [ "$apply" -ne 1 ]; then
    echo "DRY RUN: would move $repo/.git -> $gitdir"
    echo "DRY RUN: would write $repo/.git as: gitdir: $gitdir"
    echo "pass --apply to migrate this clean checkout"
    return 0
  fi

  if ! mkdir -p /var/lib/git 2>/dev/null; then
    echo "separate-git: cannot create /var/lib/git; create it devji:users or run with sufficient rights" >&2
    return 1
  fi
  if [ ! -w /var/lib/git ]; then
    echo "separate-git: /var/lib/git is not writable by $(id -un)" >&2
    return 1
  fi

  staging="/var/lib/git/.${name}.git.migrating.$$"
  if [ -e "$staging" ]; then
    echo "separate-git: stale staging path exists: $staging" >&2
    return 1
  fi
  if ! mv -- "$repo/.git" "$staging"; then
    echo "separate-git: move to staging failed; source left in place where possible" >&2
    return 1
  fi
  if ! mv -- "$staging" "$gitdir"; then
    echo "separate-git: final rename failed; object store is at $staging" >&2
    return 1
  fi
  if ! printf 'gitdir: %s\n' "$gitdir" > "$repo/.git"; then
    echo "separate-git: pointer write failed; moving the store back" >&2
    rm -f "$repo/.git" 2>/dev/null || true
    mv -- "$gitdir" "$repo/.git" 2>/dev/null || echo "separate-git: rollback failed; store is $gitdir" >&2
    return 1
  fi

  actual=$(git -c safe.directory='*' -C "$repo" rev-parse --absolute-git-dir 2>/dev/null || true)
  if [ "$actual" != "$gitdir" ]; then
    echo "separate-git: verification failed: gitdir is ${actual:-unknown}, expected $gitdir" >&2
    return 1
  fi
  if [ -n "$(git -c safe.directory='*' -C "$repo" status --porcelain 2>/dev/null)" ]; then
    echo "separate-git: verification failed: worktree no longer reads clean" >&2
    return 1
  fi
  echo "[OK] $name object store moved to $gitdir; .git is now a pointer file"
}

# Exact-content document duplicates from the generated manifest. This is a
# report, never a deleter: some duplicates are deliberate application packets.
dup_docs() {
  manifest="$DATA_ROOT/manifest.json"
  if [ ! -f "$manifest" ]; then
    echo "dup-docs: missing $manifest" >&2
    echo "run: bash scripts/task/data-ops.sh index" >&2
    exit 2
  fi
  python3 - "$manifest" <<'PYDUPS'
import json
import sys
from collections import defaultdict
from itertools import combinations
from pathlib import Path

manifest_path = Path(sys.argv[1])
try:
    manifest = json.loads(manifest_path.read_text())
except (OSError, json.JSONDecodeError) as exc:
    print(f"dup-docs: cannot read {manifest_path}: {exc}", file=sys.stderr)
    print("run: bash scripts/task/data-ops.sh index", file=sys.stderr)
    sys.exit(2)

trees = {"documents", "books", "recipes", "german", "work"}
rows = []
skipped = 0
for row in manifest.get("files", []):
    path = str(row.get("path", "")).lstrip("/")
    if not path or path.split("/", 1)[0] not in trees:
        continue
    if row.get("sha256"):
        rows.append({**row, "path": path})
    else:
        skipped += 1

by_hash = defaultdict(list)
for row in rows:
    by_hash[row["sha256"]].append(row)
groups = sorted((g for g in by_hash.values() if len(g) > 1), key=lambda g: (-sum(int(x.get("size") or 0) for x in g), g[0]["path"]))


def company(path):
    parts = path.split("/")
    if len(parts) >= 4 and parts[0] == "documents" and parts[1] == "build":
        return parts[2]
    return None


def classify(group):
    dirs = [str(x.get("dir") or x["path"].rsplit("/", 1)[0]) for x in group]
    companies = {c for c in (company(x["path"]) for x in group) if c}
    if len(companies) > 1:
        return "distinct application folders"
    if len(set(dirs)) == 1:
        return "same directory"
    for left, right in combinations(sorted(set(dirs)), 2):
        if left.startswith(right + "/") or right.startswith(left + "/"):
            return "flat vs categorized"
    if len({x["path"].split("/", 1)[0] for x in group}) > 1:
        return "cross-tree"
    return "cross-directory"


order = ["same directory", "flat vs categorized", "distinct application folders", "cross-tree", "cross-directory"]
actions = {
    "same directory": "keep the clearer filename; remove or link the other only after checking references",
    "flat vs categorized": "keep the categorized copy; remove the flat duplicate only after checking references",
    "distinct application folders": "usually intentional per-application payloads; deduplicate only if these folders are generated",
    "cross-tree": "decide which taxonomy tree owns the document; do not delete personal files from this report alone",
    "cross-directory": "decide which folder owns the document; do not delete personal files from this report alone",
}
bucketed = {name: [] for name in order}
for group in groups:
    bucketed[classify(group)].append(group)

waste = sum((len(group) - 1) * int(group[0].get("size") or 0) for group in groups)
print(f"=== Exact document duplicates ({manifest_path}) ===")
print(f"generated: {manifest.get('generated') or 'unknown'}; hashed rows: {len(rows)}; skipped unhashed rows: {skipped}")
print(f"{len(groups)} duplicate group(s), {sum(len(g) for g in groups)} file(s), {waste / 1024 / 1024:.1f} MiB duplicated beyond one copy")
if skipped:
    print("note: rerun 'bash scripts/task/data-ops.sh index' without --no-hash or raise --hash-max-mb if coverage matters")
if not groups:
    print("\n  [OK] No exact SHA256 duplicates across documents/, books/, recipes/, german/, or work/.")
    sys.exit(0)

for name in order:
    entries = bucketed[name]
    if not entries:
        continue
    print(f"\n--- {name} ({len(entries)} group{'s' if len(entries) != 1 else ''}) ---")
    print(f"  action: {actions[name]}.")
    for group in entries:
        size = int(group[0].get("size") or 0)
        print(f"\n  {len(group)} copies, {size / 1024:.1f} KiB each, sha256 {group[0]['sha256'][:16]}…")
        for row in sorted(group, key=lambda x: x["path"]):
            print(f"    {row['path']}")
PYDUPS
}

index_docs() {
  script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
  repo_root=$(cd -- "$script_dir/../.." && pwd)
  builder="${repo_root%/}/lib/docs-browser/build.py"
  if [ ! -f "$builder" ]; then
    echo "index: docs-browser builder is not beside this copy of data-ops.sh: $builder" >&2
    exit 2
  fi
  python3 "$builder" "$@"
}

# Dry run unless --apply: a cache sweep that guesses is a data loss.
clean_caches() {
  apply="${1:-}"
  echo "Python and tool caches under $DATA_ROOT ($([ "$apply" = "--apply" ] && echo applying || echo dry run))"
  found=0
  for name in __pycache__ .pytest_cache .mypy_cache .ruff_cache .tox .next; do
    count=0
    bytes=0
    while IFS= read -r -d '' d; do
      count=$((count + 1))
      kb=$(du -sk "$d" 2>/dev/null | cut -f1 || true)
      bytes=$((bytes + ${kb:-0}))
      if [ "$apply" = "--apply" ]; then rm -rf "$d" 2>/dev/null || true; fi
    done < <(find "$DATA_ROOT" -name "$name" -prune -print0 2>/dev/null)
    if [ "$count" -gt 0 ]; then
      found=$((found + 1))
      printf '  %-16s %6d dir(s)  %5d MiB\n' "$name" "$count" "$((bytes / 1024))"
    fi
    :
  done
  if [ "$found" -eq 0 ]; then echo "  nothing to clean"; fi
  [ "$apply" = "--apply" ] || echo "  pass --apply to remove"
}

# Build output kept per checkout: regenerable, and 3.4 GB of it in one Rust
# target. Reported always, removed only on request. The scan covers projects/
# and p/, never enters private p/zhuomin or p/ppp, and leaves offline USB copy
# staging alone unless --include-usb is explicit.
clean_deps() {
  apply=0
  include_usb=0
  for arg in "$@"; do
    case "$arg" in
      --apply) apply=1 ;;
      --include-usb) include_usb=1 ;;
      -h | --help)
        echo "usage: $0 clean-deps [--apply] [--include-usb]"
        echo "scans projects/ and p/ for node_modules, .venv, venv, target, and .next"
        echo "p/zhuomin and p/ppp are always excluded; p/USB Copy* needs --include-usb"
        return 0
        ;;
      *)
        echo "clean-deps: unknown argument: $arg" >&2
        exit 2
        ;;
    esac
  done
  mode="dry run"
  [ "$apply" -eq 1 ] && mode="applying"
  usb_mode="excluded"
  [ "$include_usb" -eq 1 ] && usb_mode="included"
  echo "Per-checkout build output under $DATA_ROOT/projects and $DATA_ROOT/p ($mode; USB copies $usb_mode)"
  count=0
  bytes=0
  while IFS= read -r -d '' d; do
    count=$((count + 1))
    kb=$(du -sk "$d" 2>/dev/null | cut -f1 || true)
    bytes=$((bytes + ${kb:-0}))
    printf '  %-14s %s\n' "${d##*/}" "${d#$DATA_ROOT/}"
    if [ "$apply" -eq 1 ]; then rm -rf "$d" 2>/dev/null || true; fi
  done < <(iter_dep_dirs "$include_usb")
  printf '  -> %d dir(s), %d MiB\n' "$count" "$((bytes / 1024))"
  echo "  rebuild with the tool that made it; keep GOCACHE and CARGO_TARGET_DIR off NFS"
  [ "$apply" -eq 1 ] || echo "  pass --apply to remove"
}

case "$ACTION" in
  audit)
    audit_storage
    ;;
  git-audit)
    git_audit
    ;;
  separate-git)
    shift
    separate_git "$@"
    ;;
  index)
    shift
    index_docs "$@"
    ;;
  clean-caches)
    clean_caches "${2:-}"
    ;;
  clean-deps)
    shift
    clean_deps "$@"
    ;;
  dup-docs)
    dup_docs
    ;;
  clean-metadata)
    clean_metadata
    ;;
  clean-downloads)
    clean_downloads
    ;;
  protect-private)
    protect_private
    ;;
  *)
    echo "Unknown action: $ACTION. Supported: audit, git-audit, separate-git, index, dup-docs, clean-caches, clean-deps, clean-metadata, clean-downloads, protect-private" >&2
    exit 1
    ;;
esac
