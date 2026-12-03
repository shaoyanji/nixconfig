# DESIGN.md — Plate

**Version** `plate@1` · **Surface** an image-led page · **Pick when** the work
is an image.

## 1. Context

The image is the page. Colour comes from the photograph, so the system owns none:
near-white paper, near-black ink, one grotesk, plates bled to the gutter, and
captions set in mono. Surfaces: a portfolio index, a case study, a photo series,
a project page whose proof is the screenshot.

## 2. Goals / non-goals

Goals: get out of the image's way; give every plate the same stage; keep the
caption quieter than the work. Non-goals: no signal colour, no serif display, no
card chrome, no hover effects on the image, no carousel.

## 3. Colour roles

| Token | Role | Value |
| :--- | :--- | :--- |
| `--paper` | page | `#fbfaf9` |
| `--paper-raised` | caption band, plate well | `#f1efec` |
| `--ink` | headings, plate titles | `#121110` |
| `--ink-dim` | body | `#3c3935` |
| `--ink-muted` | captions | `#66625c` |
| `--ink-faint` | plate index, credits | `#8b867f` |
| `--line-soft` | row rule | 16 % ink |
| `--line` | border, plate edge | 30 % ink |
| `--line-strong` | section rule | 50 % ink |
| `--signal` | the one filled button | `#121110` |
| `--notice` | warning | `#963a20` |

`--signal` is the ink itself: the only emphasis this system owns is weight, so
the primary action is a filled ink block and an accent colour would fight the
photograph.

## 4. Type

| Role | Family | Fallback |
| :--- | :--- | :--- |
| Display / body | Archivo | `system-ui, sans-serif` |
| Captions, index | IBM Plex Mono | `ui-monospace, monospace` |

| Level | Size | Weight, tracking, line |
| :--- | :--- | :--- |
| Plate title | `clamp(2.4rem, 5vw, 4rem)` | 500, `-0.02em`, 1.05 |
| Project title | `1.75rem` | 500, `-0.01em`, 1.2 |
| Body | `1.0625rem` | 400, `0`, 1.6 |
| Caption | `0.75rem` | Plex Mono 400, `0.1em`, upper |
| Index | `0.6875rem` | Plex Mono 400, `0.14em`, upper |

Body measure caps at `58ch`; a caption never exceeds 90 characters.

## 5. Components

- **Plate**: the image, full width of its column, no radius, no shadow, no
  hover zoom. Its `1px --line` edge only when the image has a light edge of its
  own.
- **Caption**: mono, upper, `--ink-muted`, left-aligned under the plate, with
  the index on the right (`01 / 12`).
- **Plate grid**: 4 columns above 1024 px, 2 at 640–1024, 1 below; gaps equal the
  gutter, and every plate keeps its own aspect.
- **Case study head**: title, one-line premise in `--ink-dim`, meta rows.
- **Button**: `2px` radius, mono upper `0.7em 1.05em`; primary is an `--ink` fill
  with `--paper` text; quiet is a `1px --line` hairline.
- **Meta row**: `1fr auto` with `--line-soft`, mono label and ink value.

## 6. Layout

`--max: 1440px`, `--gutter: clamp(1rem, 5vw, 4rem)`, `--section-y: clamp(2.5rem, 6vw, 5rem)`,
`--s1…--s8` 4·8·12·16·24·32·48·64. Plates bleed to the gutter and never to the
viewport edge; one full-bleed plate per page is allowed as the opening move.

## 7. Depth, motion, media

One level: paper. No shadow, no tint, no blur, radius `2px`. A plate fades in at
`240ms` opacity on first paint and does nothing on hover. Images load `lazy` with
an explicit `width`/`height`; a light image sits on `--paper-raised` so its edge
is not lost.

## 8. Alternatives

`folio` when the page argues in text; `grid` when the images are a table of
contents rather than the work; `ryoku` when the plates are dark screenshots.

## 9. Template instruction

> Build this page in Plate: near-white `#fbfaf9` paper, `#121110` ink, Archivo
> display and body at 1.0625rem/1.6, IBM Plex Mono captions at 0.1em uppercase,
> plates full-column with no radius or shadow, captions under each plate with the
> index right-aligned, 1440 px shell, `#121110` filled primary button, no accent
> colour — the images carry it.

```css
:root{
  --paper:#fbfaf9; --paper-raised:#f1efec;
  --ink:#121110; --ink-dim:#3c3935; --ink-muted:#66625c; --ink-faint:#8b867f;
  --line-soft:color-mix(in srgb,var(--ink) 16%,transparent);
  --line:color-mix(in srgb,var(--ink) 30%,transparent);
  --line-strong:color-mix(in srgb,var(--ink) 50%,transparent);
  --signal:#121110; --notice:#963a20;
  --f-sans:"Archivo",system-ui,sans-serif;
  --f-mono:"IBM Plex Mono",ui-monospace,monospace;
  --radius:2px; --max:1440px; --measure:58ch;
  --gutter:clamp(1rem,5vw,4rem); --section-y:clamp(2.5rem,6vw,5rem);
  --s1:4px;--s2:8px;--s3:12px;--s4:16px;--s5:24px;--s6:32px;--s7:48px;--s8:64px;
  --swap:240ms;--ease-out:cubic-bezier(.215,.61,.355,1);
}
```

### Self-check

1. Is there any accent colour besides ink? (There must not be.)
2. Does every plate share one column width and keep its own aspect ratio?
3. Are captions mono, upper, and shorter than the plate is wide?
4. Does the grid fall to one column at 320 px without cropping a plate?
