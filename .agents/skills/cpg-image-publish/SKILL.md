---
name: cpg-image-publish
version: 0.3.0
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
platforms: [linux]
description: "Generate via cpg, upload to Cloudinary, deploy to pages."
metadata:
  hermes:
    tags: [cpg, image, publish, cloudinary, cloudflare-pages]
    related_skills: [cpg, image-generate, eisen-service-reachability]
---

# cpg-image-publish — image generation and publishing pipeline

Class of work: generate via the cpg chatplayground client, upload to Cloudinary,
rebuild `published/urls.tsv` + `manifest.json`, deploy to Cloudflare Pages
(bountystash-assets.pages.dev). The base `cpg` skill is the overview; this page is
the procedure and the gotchas that cost time on repeat runs.

## Where the tree lives — frieren, not eisen, not delphi

`IMAGES_ROOT` defaults to `/Volumes/data/pics/generated`. **That tree is on
frieren**, not eisen and not delphi. ssh to frieren is permitted; a stand-in is not.

- Generation and Cloudinary upload are host-independent: the batch script writes
  PNGs where told and uploads each one, so a run elsewhere still produces real
  assets. Staging on another host is fine for the render half only.
- **Never build the manifest from a staging tree.** `images:publish` has a shrink
  guard, but it compares against the LOCAL `published/manifest.json`, not the live
  one — an empty tree makes the previous count 0 and the guard waves a collapse
  through. Seed staging with the fetched live manifest or it protects nothing.
- Out of reach of the tree: fetch the live `manifest.json`, merge the new rows into
  it, and redeploy the **whole currently-served file set**. A Pages deploy replaces
  the deployment, so any file you omit is deleted: this site also serves
  `robots.txt`, `favicon.ico`, `404.html`, `_headers` and `_redirects`. Enumerate
  from the live site, upload all of it, then re-assert each pre-existing URL still
  returns 200 — a dropped file is a failed gate, not cosmetics.
- Tailscale ssh can demand an interactive browser check ("Tailscale SSH requires an
  additional check"): report that prerequisite, never substitute a local tree.

## Titles and tags — the filename IS the taxonomy

`images:publish` sets `title = titleCase(filename)` and builds `tags` by splitting
the asset path on `/`, `-` and `_`, keeping every token longer than two characters
(`tagsFor` in `tools/os/internal/image/main.go`). No separate metadata field exists:
the filename silently becomes both, so naming is the whole taxonomy.

- Name for the taxonomy, never the prompt: `<character>-<scene>-<palette>-<nn>` →
  "Rei Ayanami Neon Tokyo 01" from `rei-ayanami-neon-tokyo-01.png`, tags `rei,
  ayanami, neon, tokyo`. Prompt prose in a name yields tag soup — 1345 distinct tags.
- Three to five tokens, lowercase, ≤ 50 chars, character slug first so one chip finds
  a whole series. Reuse palette and franchise words verbatim or nothing clusters.
- Rename BEFORE upload: `cloudinary.sh upload <f> --public-id assets/<lane>/<day>/<slug>`
  sets the served path, so a late rename leaves URL and title disagreeing.

## Routing preference (standing rule)

cpg first. The eisen Qwen API (`image-generate`) is a backup only, gated on
`eisen-service-reachability` — do not power it on, do not assume it is up.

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

## Step 3 — rate limiting and the hard cap

A `429` can be the burst bucket, so wait `retryAfterMs` first — but the hard cap is
**100 images/day**, enforced as `429 QUOTA_EXCEEDED` at exactly 100 while `cpg usage`
still reports `images.limit: "unlimited"`. Trust `used`, not the limit field. It
resets 00:00 UTC and does not carry over.

## Step 4 — upload to Cloudinary

There is **no upload wrapper script**: `image-gen.sh --batch` reaches
`image_daily_cli gen-batch`, which uploads each render as it draws it and emits
`.url`. Credentials are sops `CLOUDINARY.{NAME,API.KEY,API.SECRET}`. A render whose
`.url` is empty was never uploaded. A hand upload means signing it yourself (sha1
over the params plus api_secret), and its URL must answer 200 before you count it.

## Step 5 — rebuild manifest (`task images:publish`)

Copies accepted plates into `published/`, uploads each, writes `urls.tsv`, rebuilds
`manifest.json`. Idempotent per pass (`DRY=1` counts, `FORCE=1` skips the shrink
guard, `REUPLOAD=1` re-sends). The manifest is derived every time — a hand-edited
one is overwritten by the next publish.

## Step 6 — deploy to Cloudflare Pages (wrangler PATH)

```bash
nix-shell -p wrangler --run "bash scripts/task/pages-deploy.sh <dir> \
  --project-name=bountystash-assets --branch=main"
```

`images-publish.sh` calls `pages-deploy.sh` bare and dies without wrangler on PATH;
wrap it as above. The script waits until pages.dev serves `/` — wrangler's "complete"
prints before the asset manifest attaches, so it is not proof. `wrangler login` is a
device grant that cannot refresh unattended: use `CLOUDFLARE.API.TOKEN` from sops.

## Verification

- New asset in `manifest.json` and `urls.tsv`, count grew and never fell; pages.dev
  serves it and every pre-existing path still answers 200.
- Titles prose-free, distinct-tag count flat, the series findable by one chip.
- Never commit the render — publish the Cloudinary delivery URL instead.

Related: `cpg` (overview), `image-generate` (eisen Qwen backup), `bountystash`
(Cloudflare Pages control), `prove-it-works` (verify against real artifact).

Truth: `scripts/task/images-publish.sh`, `scripts/task/pages-deploy.sh`,
`taskfiles/images.yml`, `tools/os/internal/image/main.go` — the publish lane and
the tagging rules; this page is the procedure.