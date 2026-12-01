#!/usr/bin/env bash
# Reproducible-tree janitor for clanker. Job outputs are operator data and are
# removed only after clanker.sh marks the default output as fetched.
set -u

current="${1:-}"
jobs=/data/jobs
status=/data/job-status
srcroot=/data/src
now=$(date +%s)
shopt -s nullglob

warn() {
  printf 'clanker-janitor: %s\n' "$*" >&2
}

safe_job_path() {
  case "$1" in
    "$jobs"/*|"$srcroot"/*|"$status"/*) return 0 ;;
  esac
  warn "refusing path outside the job boundary: $1"
  return 1
}

remove_tree() {
  target="$1"
  [ -e "$target" ] || [ -L "$target" ] || return 0
  safe_job_path "$target" || return 1
  if [ -L "$target" ]; then
    warn "refusing symlink: $target"
    return 1
  fi
  rm -rf -- "$target" 2>/dev/null && return 0
  sudo -n rm -rf -- "$target" 2>/dev/null && return 0
  warn "could not remove $target"
  return 1
}

remove_file() {
  target="$1"
  [ -e "$target" ] || [ -L "$target" ] || return 0
  safe_job_path "$target" || return 1
  rm -f -- "$target" 2>/dev/null && return 0
  sudo -n rm -f -- "$target" 2>/dev/null && return 0
  warn "could not remove $target"
  return 1
}

# A preflight failure can leave only the reproducible git archive or extracted
# source tree behind, with no job directory ever created. Those artifacts are
# not operator results; after a one-hour grace period they are safe to remove.
for s in "$srcroot"/*/; do
  s="${s%/}"
  sid="${s##*/}"
  [ ! -d "$jobs/$sid" ] || continue
  [ -e "$s" ] || [ -L "$s" ] || continue
  mtime=$(stat -c %Y "$s" 2>/dev/null || printf '0')
  [ $((now - mtime)) -ge 3600 ] || continue
  remove_tree "$s" || true
  remove_file "$jobs/$sid.tree.tgz" || true
done
for archive in "$jobs"/*.tree.tgz; do
  sid="${archive##*/}"
  sid="${sid%.tree.tgz}"
  [ ! -d "$jobs/$sid" ] || continue
  mtime=$(stat -c %Y "$archive" 2>/dev/null || printf '0')
  [ $((now - mtime)) -ge 3600 ] || continue
  remove_file "$archive" || true
done

for job in "$jobs"/*/; do
  job="${job%/}"
  sid="${job##*/}"
  [ "$sid" != "$current" ] || continue
  s="$srcroot/$sid"
  sdir="$status/$sid"
  [ -d "$job" ] || continue
  if [ -e "$s" ] || [ -L "$s" ]; then
    [ ! -L "$s" ] || { warn "refusing symlink source tree: $s"; continue; }
  fi
  [ ! -L "$job" ] || { warn "refusing symlink job directory: $job"; continue; }

  if [ -f "$sdir/exit" ]; then
    :
  elif [ ! -f "$sdir/authoritative" ] && [ -f "$job/exit" ]; then
    :
  else
    continue
  fi

  active="$sdir/fetch.active"
  if [ -f "$active" ]; then
    mtime=$(stat -c %Y "$active" 2>/dev/null || printf '0')
    age=$((now - mtime))
    if [ "$age" -lt 10800 ]; then
      warn "skipping $sid: result post-processing is active"
      continue
    fi
    remove_file "$active" || true
  fi

  remove_tree "$s" || true
  remove_tree "$job/home" || true
  remove_tree "$job/xdg-cache" || true
  remove_tree "$job/tmp" || true
  remove_tree "$job/build" || true

  if [ -f "$sdir/out.fetched" ]; then
    remove_tree "$job/out" || true
    for f in "$job"/*.tgz; do
      remove_file "$f" || true
    done
  fi
  remove_file "$job/closure.nar.gz" || true
  remove_file "$jobs/$sid.tree.tgz" || true
done
