#!/usr/bin/env bash
# Reset reproducible clanker overlay caches. Every cache is serialized on the
# same lock used by clanker-container.sh before its upper/work pair is removed.
set -eu

seen=' '
for overlay in "$@"; do
  case "$seen" in
    *" $overlay "*) continue ;;
  esac
  seen="$seen$overlay "

  case "$overlay" in
    /data/?*) ;;
    *) echo "clanker-clean-overlay: unsafe overlay path: $overlay" >&2; exit 2 ;;
  esac
  case "$overlay" in
    *[!A-Za-z0-9._/-]*|*..*|*//*) echo "clanker-clean-overlay: unsafe overlay path: $overlay" >&2; exit 2 ;;
  esac
  if [ -L "$overlay" ]; then
    echo "clanker-clean-overlay: refusing symlink: $overlay" >&2
    exit 1
  fi
  canon="$(realpath -m -- "$overlay")"
  if [ "$canon" != "$overlay" ]; then
    echo "clanker-clean-overlay: non-canonical path $overlay resolves to $canon" >&2
    exit 1
  fi
  if [ -e "$overlay" ] && mountpoint -q "$overlay"; then
    echo "clanker-clean-overlay: refusing mountpoint: $overlay" >&2
    exit 1
  fi

  lock="${overlay%/}.lock"
  mkdir -p "$(dirname "$lock")"
  (
    exec 9>"$lock"
    if ! flock -w 10 9; then
      echo "clanker-clean-overlay: overlay is busy: $overlay" >&2
      exit 1
    fi
    # A docker that cannot answer used to read as "no container mounts this",
    # and the reset then deleted a live container's upper dir. Ask, and treat
    # anything other than a clean no as a refusal.
    if ! running="$(docker ps -q)"; then
      echo "clanker-clean-overlay: docker could not list containers; refusing to reset $overlay" >&2
      exit 1
    fi
    if [ -n "$running" ]; then
      if ! mounts="$(xargs -r docker inspect --format '{{json .Mounts}}' <<<"$running")"; then
        echo "clanker-clean-overlay: docker inspect failed; refusing to reset $overlay" >&2
        exit 1
      fi
      if grep -Fq -- "$overlay" <<<"$mounts"; then
        echo "clanker-clean-overlay: a container is using $overlay" >&2
        exit 1
      fi
    fi
    if ! rm -rf -- "$overlay" 2>/dev/null; then
      if ! sudo -n rm -rf -- "$overlay" 2>/dev/null; then
        echo "clanker-clean-overlay: could not remove $overlay" >&2
        exit 1
      fi
    fi
    mkdir -p "$overlay/upper" "$overlay/work"
    chmod 755 "$overlay" "$overlay/upper" "$overlay/work"
    printf 'reset %s\n' "$overlay"
  )
done
df -h /data | tail -1
