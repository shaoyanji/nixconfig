# storybook.py — the book lane in full

Referenced from `SKILL.md` § Lane 4. The script lives at
`.agents/skills/cpg/scripts/storybook.py`; it spends the image allowance on a book
directory that holds a manifest, one plate at a time, with a ledger so a killed run
resumes instead of re-spending.

```bash
cd ~/Documents/storybook/<book>
python3 …/storybook.py budget            # reads the counter on every call
python3 …/storybook.py status
python3 …/storybook.py gen --spread s01  # 3 candidates, paced
python3 …/storybook.py run --limit 4     # next four spreads
python3 …/storybook.py choose --spread s01 --candidate 2
python3 …/storybook.py finalize          # finals/ + book.md
```

`STORYBOOK_DIR` overrides the project directory when the script is not run from
inside it. The manifest is the contract:

```json
{"title": "…", "style": "children's picture book illustration, 1950s British ink-and-wash, …",
 "model": "gpt-image-2.5-sunburst", "size": "1536x1024", "candidates": 3,
 "spreads": [{"id": "s01", "page": 1, "text": "…", "scene": "one moment, no text", "candidates": 3}]}
```

`style` is prepended to every `scene`; keep character descriptions *in the style
block*, because every generation is stateless and a character not described is a
character reinvented.

- **`--min-interval` is seconds between images.** 145 for a supervised burn-in,
  300–330 for a steady run (82 images over ~7.5 h). The hourly window is the
  server's; a burst is a 429 plus a retry, not a faster book.
- **Three images of one scene before any bulk run**, then the **first four
  spreads, viewed**, looking for the same three failures: character drift, text
  baked into the art, a composition with no room for the prose.
- Re-roll every flagged spread while budget remains; a named defect (`Toad's
  waistcoat changed colour`) is re-rollable, "make it nicer" is not.
- Detached, the printer takes an exclusive `flock` on `state/printer.lock`, so a
  second one exits instead of racing:

```bash
systemd-run --user --unit storybook-steady --collect \
  -p WorkingDirectory=$HOME/Documents/storybook/<book> \
  /usr/bin/env python3 …/storybook.py run --min-interval 320
systemctl --user stop storybook-steady
pgrep -af 'storybook[.]py' || echo clear   # a stop returns before the child does
```

A spread counts as done when a plate exists on disk, not when the ledger says so:
a ledger row outlives an archived style, and resuming from it silently skips pages.

`publish.py` prefers `finals/`, falls back to the chosen candidate, re-encodes
1400 px JPEGs and writes `site/READY` only when every spread has a plate — the
exit status is the contract, the partial `index.html` is a preview. Serve it on
its own port bound to the Tailscale address; do not mount it on `tailscale serve`,
because `frieren.<tailnet>.ts.net:443` belongs to nginx and a serve mount takes the
whole listener. The hand-written `storybook-serve` (8899) and
`storybook-pips-serve` (8898) units pin the project path on the pool,
`/Volumes/data/projects/storybook/<book>` — see `docs/storage-taxonomy.md`; plates
are not home storage.

Adapting, narrating and mixing are a second pass over a finished book: `adapt.py`
(one `speculate.sh` round per chunk of spreads, resuming from
`state/adapt-<lang>.json`), `compare.py` (a hand edition against a round, page by
page), `media.py` and `sfx.py` (offline piper speech, CC0 cues, a mixed bed).
Voices, cue placement, ducking and every trap that cost a run are in
`docs/storybook-audio.md`; the probe numbers that bound the allowance are in
`references/measured.md`.
