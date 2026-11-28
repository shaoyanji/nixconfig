#!/usr/bin/env bash
# Run one job script with clanker's host Nix store as a read-only overlay lower.
# The upper store, SQLite copy-up, /tmp and /build all live on /data, so builds
# do not consume the small root filesystem. Docker already implies root-equivalent
# control on this offload box; SYS_ADMIN is required only to mount the overlay.
set -euo pipefail

job_dir="${1:?job dir required}"
src_dir="${2:?source dir required}"
overlay="${3:?overlay dir required}"
image="${4:?image required}"
inner="${5:-inner.sh}"
case "$inner" in
  *[!A-Za-z0-9._-]*) echo "unsafe inner script name: $inner" >&2; exit 2 ;;
esac
case "$overlay" in
  /data/?*) ;;
  *) echo "unsafe overlay path: $overlay" >&2; exit 2 ;;
esac
case "$overlay" in
  *[!A-Za-z0-9._/-]*|*..*|*//*) echo "unsafe overlay path: $overlay" >&2; exit 2 ;;
esac

mkdir -p "$job_dir/tmp" "$job_dir/build"
chmod 1777 "$job_dir/tmp" "$job_dir/build"

# Linux does not define concurrent use of one overlayfs upper/work pair. Hold
# one host lock for the whole docker run so parallel jobs queue instead of
# corrupting the shared build cache.
lock="${overlay%/}.lock"
mkdir -p "$(dirname "$lock")"
exec 9>"$lock"
if ! flock -w 900 9; then
  echo "timed out waiting for overlay lock: $overlay" >&2
  exit 75
fi

exec docker run --rm --cap-add SYS_ADMIN --shm-size=512m \
  -v /nix:/host-nix:ro \
  -v "$overlay:/ovl" \
  -v "$src_dir:/src" \
  -v "$job_dir:/job" \
  --tmpfs /browser:rw,nosuid,nodev,size=256m \
  -v "$job_dir/tmp:/tmp" \
  -v "$job_dir/build:/build" \
  "$image" /bin/sh -c 'mkdir -p /nix; mount -t overlay overlay -o lowerdir=/host-nix,upperdir=/ovl/upper,workdir=/ovl/work /nix; exec /bin/sh /job/'"$inner"
