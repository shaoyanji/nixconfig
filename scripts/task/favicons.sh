#!/usr/bin/env bash
# favicons.sh — one source image to the six favicon PNGs and a multi-size .ico.
#
#   bash scripts/task/favicons.sh <source-image> <site>/assets/img/favicons
#   GRAVITY=center ...   a logo: crop the middle instead of the top
#   BG='#101010' ...     match a dark page, so no light halo in the tab
#
# The 1024 master is temporary on purpose: the source stays the reproducible
# input, and a site repo commits seven small renders, never a 1.5 MB intermediate.
set -euo pipefail

if [ $# -ne 2 ]; then
  echo "usage: favicons.sh <source-image> <out-dir>" >&2
  exit 2
fi

src=$1
out=$2
gravity=${GRAVITY:-north}
bg=${BG:-white}

[ -r "$src" ] || {
  echo "favicons: cannot read source: $src" >&2
  exit 1
}

if ! command -v magick >/dev/null 2>&1; then
  self=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")
  exec nix shell nixpkgs#imagemagick -c bash "$self" "$@"
fi

# `identify -format` writes no trailing newline, and `read` fails at EOF without
# one — a here-string supplies it, so `set -e` does not take the exit as an error.
read -r width height <<< "$(magick identify -format '%w %h' "${src}[0]")"
if [ "$width" -lt 512 ] || [ "$height" -lt 512 ]; then
  echo "favicons: warning: ${width}x${height} source, the 512 icon will be soft" >&2
fi

mkdir -p "$out"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

magick "$src" -auto-orient -gravity "$gravity" -crop 1:1 +repage \
  -resize 1024x1024 -background "$bg" -alpha remove -alpha off -strip \
  "$work/master-1024.png"

while IFS=: read -r size name; do
  magick "$work/master-1024.png" -filter Lanczos -resize "${size}x${size}" \
    -strip "$out/${name}.png"
done <<'SIZES'
16:favicon-16x16
32:favicon-32x32
150:mstile-150x150
180:apple-touch-icon
192:android-chrome-192x192
512:android-chrome-512x512
SIZES

magick "$work/master-1024.png" -define icon:auto-resize=48,32,16 "$out/favicon.ico"

echo "favicons: $out"
magick identify "$out"/*.png "$out/favicon.ico"
