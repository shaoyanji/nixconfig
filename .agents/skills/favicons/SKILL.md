---
name: favicons
description: "Pick me when a site, blog or project needs favicons, app icons or a profile avatar from one image: the crop rule, the six sizes, the .ico, the manifest markup, and the proof the browser got the new file."
version: 0.1.0
platforms: [linux, darwin]
metadata:
  hermes:
    tags: ['favicon', 'image', 'magick', 'web', 'avatar', 'branding']
    related_skills: ['cpg-image-publish', 'image-generate', 'prove-it-works']
---

# favicons — one image, every size, and the proof it shipped

Class of work: turn a single source image (a portrait, a logo, a render) into the
six PNGs, the `.ico`, the manifest and the head markup a site needs — then prove
the file the browser fetches is the new one.

## 0. Pick the route first

| Site shape | Route |
| :--- | :--- |
| a generated page that must ship no binary | inline `data:image/svg+xml` in the head (`lib/site/shell.html` is the working example) |
| a real site, a blog, a profile avatar | the raster pipeline below |

A flat vector logo is better as an `.svg` favicon; this page is the raster path.

## 1. The master

`task images:favicons SRC=<image> OUT=<site>/assets/img/favicons` runs the whole
pipeline (`scripts/task/favicons.sh`); the commands below are what it does, for
when the crop needs a hand.

Build one square 1024 px master, with the crop decision made exactly once:

```bash
SRC=~/Pictures/portrait.jpg      # source of truth, outside the site repo
OUT=assets/img/favicons
mkdir -p "$OUT"

magick "$SRC" -auto-orient -gravity north -crop 1:1 +repage \
  -resize 1024x1024 -background white -alpha remove -alpha off -strip \
  "$OUT/master-1024.png"
```

- `-gravity north` is the whole crop rule for a portrait: a head-and-shoulders
  photo keeps the face and drops the torso. Use `center` for a logo.
- `-alpha remove` on white: a transparent icon reads dark-on-dark in a tab bar.
- `-strip` drops EXIF/GPS/profile blobs the web never needs.
- Keep the 2 MB source out of the site repo. Commit the renders; record the
  source path where the crop must stay reproducible.

## 2. The sizes

Six PNGs under the canonical names every theme and scaffolding tool expects:

```bash
for pair in 16:favicon-16x16 32:favicon-32x32 150:mstile-150x150 \
            180:apple-touch-icon 192:android-chrome-192x192 \
            512:android-chrome-512x512; do
  size=${pair%%:*}; name=${pair#*:}
  magick "$OUT/master-1024.png" -filter Lanczos -resize "${size}x${size}" \
    -strip "$OUT/${name}.png"
done

# multi-resolution .ico: Windows, and the fallback crawlers try first
magick "$OUT/master-1024.png" -define icon:auto-resize=48,32,16 "$OUT/favicon.ico"
```

Downscale from the 1024 master every time. Never upscale a 16, never re-encode a
32 from a 64.

## 3. Look at 16 px before committing

A photograph at 16 px is a smudge, and that is the size in the tab bar:

```bash
nix shell nixpkgs#imagemagick -c magick "$OUT/favicon-16x16.png" -scale 400% /tmp/fav16.png
```

If it is illegible, the fix is a tighter crop so the head fills the square — not
a different filter. At 16 px the silhouette is the icon.

## 4. The markup

Head links (Jekyll chirpy, Hugo and most themes ship this set already — match the
theme instead of adding a second set):

```html
<link rel="apple-touch-icon" sizes="180x180" href="/assets/img/favicons/apple-touch-icon.png">
<link rel="icon" type="image/png" sizes="32x32" href="/assets/img/favicons/favicon-32x32.png">
<link rel="icon" type="image/png" sizes="16x16" href="/assets/img/favicons/favicon-16x16.png">
<link rel="manifest" href="/assets/img/favicons/site.webmanifest">
```

`site.webmanifest` lists the 192 and 512 PNGs with their `sizes`; `sizes` that do
not match the file make Android pick the wrong one. `browserconfig.xml` points at
`mstile-150x150.png`.

`safari-pinned-tab.svg` is a **monochrome mask** and cannot be derived from a photo:
author it separately or omit the link. Do not ship a colour photo under that name.

## 5. Verify

```bash
magick identify "$OUT"/*.png "$OUT"/favicon.ico
```

Every PNG must report the size in its name; the `.ico` must list three frames
(48, 32, 16). Then prove the live bytes, not the local page:

```bash
LOCAL=$(stat -c%s "$OUT/favicon-32x32.png")        # darwin: stat -f%z
curl -fsSL "https://example.com/assets/img/favicons/favicon-32x32.png" | wc -c
```

Equal counts mean the deploy served the new file. A stale tab is **not** evidence:
favicons cache hard and per-URL. Re-check in a fresh profile, or version the link
with `?v=2`.

## 6. A profile avatar is the same file

Where the theme exposes an avatar (Jekyll chirpy: `avatar:` in `_config.yml`),
point it at `android-chrome-512x512.png` instead of rendering a second image: one
file, two uses, one re-run updates both.

Truth: `scripts/task/favicons.sh`, `taskfiles/images.yml` — the pipeline and its
task; `lib/site/shell.html` — the inline-SVG route for a page that ships no binary.
