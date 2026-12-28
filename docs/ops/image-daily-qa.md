# image-daily QA checklist (bounded, weak-model safe)

Run this one command from the repo root:

```bash
bash scripts/task/image-daily-qa.sh
```

Every gate is **read-only** and **dry**: it spends no image allowance, calls
no generator, uploads nothing, deploys nothing, and prints one `PASS` or `FAIL`
line per gate. Read the final line:

- `QA PASS: all 5 gates passed (dry, nothing generated or published)` → exit 0.
- `QA FAIL: one or more gates failed; do not spend or publish` → exit 1.

Do not continue to generation or publish on any `FAIL`. Fix the named gate or
report the exact failing line.

## Gates (pass criteria, in order)

| # | Gate | Command behind it | PASS means | FAIL means |
| :- | :--- | :--- | :--- | :--- |
| 1 | `syntax` | `bash -n scripts/task/image-daily*.sh` | every image-daily shell script parses | a script has a syntax error; open the named file |
| 2 | `structure` | `bash scripts/task/image-daily.sh gate` | dispatch, judge fallback, unjudged breakers, shrink guard are present | one of those contracts was dropped; read the `gate FAIL:` line |
| 3 | `inventory` | `bash scripts/task/image-daily.sh inventory --check` | inventory schema valid; One Working Part defined; pacing 195s; batch 20x5; reserve `[0,0,0,10]` | edit `scripts/task/image-daily-inventory.json` only for the named field |
| 4 | `batch` | `bash scripts/task/image-daily.sh batch check` | planned batches ≤20 each, ≤5 batches, 195s spacing, reserve held, filler after primary | inspect `bash scripts/task/image-daily.sh batch plan`; do not spend |
| 5 | `verify` | `bash scripts/task/image-daily.sh verify` | gate passes; `urls.tsv` == local manifest == served `bountystash-assets` manifest; all URLs are Cloudinary delivery URLs; sampled URLs answer `200 image/*` | publish is not current or the asset tree is broken; do not publish until it passes |

## Optional read-only inspection

```bash
bash scripts/task/image-daily.sh inventory             # missing blog banners, repo assets, filler count
bash scripts/task/image-daily.sh inventory --json      # same data as JSON
bash scripts/task/image-daily.sh batch plan            # dry-run 20x5 schedule and reserve
bash scripts/task/image-daily.sh batch pace            # seconds until the next 195s slot
bash scripts/task/image-daily.sh verify                # detailed PASS/FAIL per publish check
```

## Hosts without the image tree

Gate 5 needs `IMAGES_ROOT` with `published/urls.tsv` and
`published/manifest.json`. On a host without that tree, run:

```bash
SKIP_SERVED=1 HEAD_SAMPLE=0 bash scripts/task/image-daily-qa.sh
```

This still fails gate 5 if the local tree is absent. Run the full QA on frieren
(`IMAGES_ROOT=/Volumes/data/pics/generated`), where the tree lives.

## Explicit must-not list

- No Seedream or cpg generation.
- No Cloudinary upload, publish, deploy, or account deletion.
- No secret values printed; QA reads no secrets.
- No host activation, reboot, gateway restart, or mail action.
