# image-daily pipeline (Phase 2C budgeted utility)

The image pipeline is an inventory-driven, budgeted utility. It plans from
truth, shows the exact dry-run schedule, and verifies the existing publish path
without spending or deploying.

## Owned paths

- `scripts/task/image-daily*`
- `scripts/task/warm*` (not changed by this phase)
- `docs/ops/image-daily*`
- `.agents/skills/cpg/image*.md`

Auth and budget-ledger paths (`scripts/task/cpg-*`, `tools/os/internal/image/`,
`hosts/frieren/infra-stack.nix`) are owned by other lanes and are not edited
here.

## Inventory-driven queue

Truth and queue live in `scripts/task/image-daily-inventory.json`, fed by:

- **Blog SEO banners** (priority 1, lane `blog`, 1200x630): posts in
  `~/Documents/shaoyanji.is-a.dev/_posts` that have no `blog/` row in
  `published/urls.tsv`.
- **Repo banners** (priority 2, lane `site`, 1536x1024) and **repo logos**
  (priority 3, lane `site`, 1024x1024): every `[repos.*]` entry in
  `inventory.toml`, ordered active first.
- **Wallpapers** (priority 4, lane `wall`, 1536x1024): filler only. They take
  leftover slots after every primary item in the day's cap; they never displace
  a primary item.

Read the queue with:

```bash
bash scripts/task/image-daily.sh inventory
bash scripts/task/image-daily.sh inventory --json
bash scripts/task/image-daily.sh inventory --check
```

The planner never calls cpg, Cloudinary, Seedream, or a model. Missing rows are
computed from `published/urls.tsv` (override `URLS_TSV=`), so a published
asset leaves the queue automatically.

## One Working Part visual system

Every prompt is built from the shared system in the inventory JSON:

- one subject, one action, one focal point;
- the subject isolated with generous negative space;
- one restrained palette (warm off-white paper, ink blue, vermilion, warm grey);
- soft studio light and one grounded shadow;
- landscape for banners and wallpapers, square for logos;
- no text, lettering, numbers, watermark, signature, collage, or split screen.

Prompts for each planned item are emitted in `inventory --json` and follow
this system; a manual prompt must not bypass it.

## Pacing, batch shape, reserve

| Rule | Value |
| :--- | :--- |
| Burst pacing | one plate per **195 s** (~18/hour) from the first plate |
| Batch shape | **20 x 5**: ≤20 plates per batch, ≤5 batches per day (100 ceiling) |
| Slot reserves | 4 slots, slot reserves **`[0, 0, 0, 10]`** |
| Share rule | rolling share `ceil(left / slots_left)`, clamped to the 20-plate batch |
| Filler rule | wallpapers only after primary items; reserve is never spent |

With a 100-image allowance the dry-run plan is:

- slot 1 (01:10): 20 plates, 1 batch, ends 02:15;
- slot 2 (07:00): 20 plates, 1 batch, ends 08:05;
- slot 3 (13:20): 20 plates, 1 batch, ends 14:25;
- slot 4 (21:20): 30 plates, 2 batches (20 + 10), ends 22:57, **10 reserved**.

That is 90 planned + 10 reserved = 100. The 195 s cadence inside a batch and
across the two slot-4 batches keeps every plate ~195 s apart.

```bash
bash scripts/task/image-daily.sh batch plan     # dry-run schedule, nothing generated
bash scripts/task/image-daily.sh batch check    # pass/fail shape + reserve gate
bash scripts/task/image-daily.sh batch pace     # seconds until next plate is allowed
WAIT=1 bash scripts/task/image-daily.sh batch pace
```

`batch pace` reads the last ledger timestamp (`LAST_TS=` or `LEDGER=`) and
prints the remaining wait; `WAIT=1` sleeps it. Slot wrapper wiring stays in
`hosts/frieren/infra-stack.nix` (other lane); the planner is the contract the
wrapper must call.

## Stale queue note correction

The old `image-daily-queue` note claimed reserves `20/15/10/0` and caps
`20/20/20/40`. The code and this inventory use rolling share with slot reserves
**`0/0/0/10`** (slot 4 holds 10), 195 s pacing, and the 20x5 batch shape. The
note is corrected on the xs `agent.notes` bus under the same note id.

## Publish verification (Cloudinary + bountystash-assets)

```bash
bash scripts/task/image-daily.sh verify
```

Read-only gates:

1. `image-daily.sh gate` — structural ability to ship.
2. `images-check.sh` — `urls.tsv` rows equal `manifest.json` assets; URLs match
   the Cloudinary public id derived from the path.
3. Go `manifest --root` projection of `urls.tsv` equals the published local
   `manifest.json` (count, paths, URLs).
4. `https://bountystash-assets.pages.dev/manifest.json` serves the same count,
   paths and URLs as the local manifest.
5. Every URL is a `res.cloudinary.com/.../image/upload/...` delivery URL, never
   a session-gated render URL.
6. A sample of delivery URLs (`HEAD_SAMPLE`, default 2) answers `200 image/*`.

Nothing is uploaded, deployed, generated, or paid for. `SKIP_SERVED=1` and
`HEAD_SAMPLE=0` exist only for offline inspection; the full QA requires them
unset.

## Deploy path

Slot wrappers bake the checkout scripts into the store, so a script change
goes live only after `task infra:deploy:host:frieren`. This phase changes no
host configuration and runs no deploy.

## QA

The weak-model checklist is `docs/ops/image-daily-qa.md`; one command:

```bash
bash scripts/task/image-daily-qa.sh
```
