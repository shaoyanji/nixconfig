# cpg image pipeline reference (image-daily, Phase 2C)

Read this before touching the image queue or its publish check. It is a
reference for the existing cpg image lane, not a second spend path.

## One Working Part visual system

Every plate shows **one working part**: one subject doing one thing, one focal
point, generous negative space, one restrained palette (warm off-white paper,
ink blue, vermilion, warm grey), soft studio light, one grounded shadow.
Banners and wallpapers are landscape; logos are square. Never include text,
lettering, numbers, signature, watermark, collage or split screen.

The rules live in `scripts/task/image-daily-inventory.json`; prompts from
`image-daily.sh inventory --json` already apply them.

## Pacing and batch shape

- **195 s** between plates (~18/hour) from the first plate. A 429 with images
  left is the burst bucket; back off, do not burst harder.
- **20 x 5**: at most 20 plates per batch, at most 5 batches per day.
- Reserves are slot-based **`[0, 0, 0, 10]`** with rolling share
  `ceil(left / slots_left)`; slot 4 holds 10 back. Wallpapers are filler only:
  they take leftover slots after every primary inventory item.
- Dry-run first: `bash scripts/task/image-daily.sh batch plan` and
  `bash scripts/task/image-daily.sh batch pace`. `WAIT=1` sleeps the wait.

## Inventory-driven queue

`bash scripts/task/image-daily.sh inventory` derives missing work from truth:

1. blog SEO banners (1200x630) from posts under the blog checkout with no
   `blog/` row in `published/urls.tsv`;
2. repo banners and logos from `inventory.toml` `[repos.*]`;
3. wallpapers as filler.

`inventory --json` emits prompts, targets, sizes and the dry schedule input.

## Publish verification and QA

```bash
bash scripts/task/image-daily.sh verify   # read-only Cloudinary + manifest check
bash scripts/task/image-daily-qa.sh       # 5 bounded PASS/FAIL gates
```

`verify` checks gate, `urls.tsv`/local manifest parity, the served
`bountystash-assets.pages.dev/manifest.json`, Cloudinary delivery URLs, and a
small `HEAD` sample. It uploads nothing and deploys nothing.

Never spend Seedream or cpg credits, rerun publish for real, or edit
`scripts/task/cpg-*`/the Go budget ledger from this lane without the owning
lane and explicit operator approval.

Truth: `scripts/task/image-daily-inventory.json`,
`scripts/task/image-daily-batch.sh`, `scripts/task/image-daily-verify.sh`,
`docs/ops/image-daily-qa.md`.
