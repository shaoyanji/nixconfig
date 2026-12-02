---
name: cpg-image-publish
version: 0.2.0
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
description: "Generate via cpg, upload to Cloudinary, deploy to pages."
metadata:
  hermes:
    tags: [cpg, image, publish, cloudinary, cloudflare-pages]
    related_skills: [cpg, image-generate, eisen-service-reachability]
---

# cpg-image-publish — image generation and publishing pipeline

Class of work: generate images via the cpg chatplayground client, upload them to
Cloudinary, rebuild `published/urls.tsv` + `manifest.json`, and deploy to
Cloudflare Pages (bountystash-assets.pages.dev) — nightly slots, wallpapers,
plates. The base `cpg` skill covers Lane 2 and the publish lane at overview level;
this page carries the procedures and the gotchas that cost time on repeat runs.

## Where the tree lives — frieren, not eisen, not delphi

`IMAGES_ROOT` defaults to `/Volumes/data/pics/generated`. **That tree is on
frieren**; it does not exist on eisen or delphi. ssh to frieren is permitted, a
local stand-in path is not.

- Generation and Cloudinary upload are host-independent: the batch script writes
  PNGs where told and uploads each one, so a run elsewhere still produces real
  assets. Staging on another host is fine for the render half only.
- **Never rebuild or deploy `manifest.json` from a staging tree.** `images:publish`
  derives the manifest from whatever tree it finds and the live gallery carries
  1000+ assets, so a manifest built from an empty directory publishes an empty
  gallery and drops every row. This is the one unrecoverable mistake here.
- Out of reach of the tree: fetch the live `manifest.json`, merge the new rows into
  it, and redeploy the **whole currently-served file set**. A Pages deploy replaces
  the deployment, so any file you omit is deleted: this site also serves
  `robots.txt`, `favicon.ico`, `404.html`, `_headers` and `_redirects`. Enumerate
  from the live site, upload all of it, then re-assert each pre-existing URL still
  returns 200 — a dropped file is a failed gate, not cosmetics.
- Tailscale ssh can demand an interactive browser check ("Tailscale SSH requires an
  additional check"): report that prerequisite, never substitute a local tree.

## Routing preference (standing rule)

cpg first. The eisen Qwen API (`image-generate`) is a backup only, and only when
`eisen-service-reachability` verifies eisen online — do not power it on, do not
assume it is up.

## Step 1 — authenticate

```bash
cpg status --json | jq -e '.authenticated'
cpg usage  --json | jq '{prompts: .usage.dailyQueries, images: .usage.images}'
cpg refresh   # once, if not authenticated
```

The Clerk token lives 60 seconds. A 401 / `UNAUTHENTICATED` gets one `cpg refresh`
and one retry; a failed refresh needs browser login (`chatplayground-go login`).

## Step 2 — generate (Lane 2)

```bash
cpg image --json -o "<out.png>" "<concrete subject and style prompt>"
```

- Omit `-m`; the CLI resolves the first free image model
  (`cpg models --json | jq -r '.[] | select(.group == "image") | .id'`).
- Sizes `1024x1024`, `1536x1024`, `1024x1536`, `auto`; 1024² takes 13–16 s.
- `-o` is the only way to get a file. The returned URL is session-gated (401 on
  bare fetch), so upload to Cloudinary before reporting it.
- Not editable, not typographic, not reproducible — same prompt, different pixels.

## Step 3 — rate limiting (429)

A `429 RATE_LIMITED` can arrive with allowance left: that is the burst bucket or
the ten-minute window, not the day.

- Wait `retryAfterMs` from the error body; fixed backoffs are only a fallback.
- A fourth failure is a spent window — stop and read `cpg usage`.
- `daily limit of 100` means the day is gone; `lookup … no such host` is a different
  fault and both are visible before anything leaves the machine.

## Step 4 — upload to Cloudinary

```bash
bash scripts/task/cloudinary.sh upload <file> --public-id assets/<rel>
```

Credentials come from sops `CLOUDINARY.{NAME,API.KEY,API.SECRET}` via the script —
no login, same rights unattended. The delivery URL carries the resize (card,
thumbnail, retina hero). A failed upload is reported, not fatal: the PNG stays on
disk and a later publish sends it.

## Step 5 — rebuild manifest (`task images:publish`)

```bash
task images:publish
```

Copies accepted plates into `published/`, uploads each, writes `urls.tsv`, rebuilds
`manifest.json`. Idempotent per pass (`DRY=1` counts, `FORCE=1` skips merges,
`REUPLOAD=1` re-sends). The manifest is the contract — a hand-edited one is
overwritten by the next publish.

## Step 6 — deploy to Cloudflare Pages (wrangler PATH)

```bash
nix-shell -p wrangler --run "bash scripts/task/pages-deploy.sh <dir> \
  --project-name=bountystash-assets --branch=main"
```

`images-publish.sh` calls `pages-deploy.sh` bare and dies with "wrangler is not on
PATH and nix could not resolve it"; wrap it as above. `pages-deploy.sh` waits until
the deployment's own pages.dev serves `/` — wrangler's "complete" prints before the
asset manifest attaches and is not proof. `wrangler login` is a five-minute OAuth
device grant that cannot refresh unattended; use `CLOUDFLARE.API.TOKEN` from sops
via `scripts/task/wrangler.sh`.

## Verification

- New asset present in `published/manifest.json` and `urls.tsv`.
- pages.dev serves the image (HTTP 200).
- Never commit the render — publish the Cloudinary delivery URL instead; a PNG in
  the repo is bytes nobody can resize.

Related: `cpg` (overview), `image-generate` (eisen Qwen backup), `bountystash`
(Cloudflare Pages control), `prove-it-works` (verify against real artifact).

Truth: `scripts/task/images-publish.sh`, `scripts/task/pages-deploy.sh`,
`taskfiles/images.yml` — the publish lane; this page is the procedure.