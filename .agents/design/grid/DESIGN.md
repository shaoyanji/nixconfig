# DESIGN.md — Grid

**Version** `grid@1` · **Surface** a functional page · **Pick when** the page is
operated, not read.

## 1. Context

Swiss-functional: black type, white paper, one red, a twelve-column field, and
nothing decorative. The typography carries the hierarchy, the grid carries the
structure, and the page makes no claim it cannot show. Surfaces: an index, a
specification, a list, a table of contents, a printed sheet.

## 2. Goals / non-goals

Goals: scan in seconds; one request and zero assets; a hierarchy a reader can
name out loud. Non-goals: no display serif, no webfont download, no
illustration, no transition, no dark edition, no cards.

## 3. Colour roles

| Token | Role | Value |
| :--- | :--- | :--- |
| `--paper` | page | `#ffffff` |
| `--paper-raised` | table header band, code | `#f2f2f2` |
| `--ink` | headings, rules | `#111111` |
| `--ink-dim` | body | `#333333` |
| `--ink-muted` | metadata | `#5c5c5c` |
| `--ink-faint` | disabled | `#8a8a8a` |
| `--line-soft` | row rule | `#e5e5e5` |
| `--line` | border | `#111111` |
| `--line-strong` | section rule, `2px` | `#111111` |
| `--signal` | current item, error | `#d9231b` |
| `--notice` | warning | `#d9231b` |

Rules are **black hairlines**, not grey ones: a Swiss rule is a drawn line, and
a grey line reads as a mistake. `--signal` marks one element per view.

## 4. Type

One family and no download:

```css
--f-sans:"Helvetica Neue",Helvetica,Arial,system-ui,sans-serif;
--f-mono:ui-monospace,"SFMono-Regular",Menlo,monospace; /* figures only */
```

| Level | Size | Weight, tracking, line |
| :--- | :--- | :--- |
| Headline | `clamp(2.4rem, 5vw, 4rem)` | 500, `-0.03em`, 1.05 |
| Section | `1.5rem` | 500, `-0.01em`, 1.2 |
| Sub-head | `1.125rem` | 500, `0`, 1.35 |
| Body | `1rem` | 400, `0`, 1.5 |
| Small | `0.875rem` | 400, `0`, 1.4 |
| Label | `0.75rem` | 500, `0.04em`, upper |

Left-aligned, ragged right. No centred text, no uppercase headings, no italics
except a title of a work.

## 5. Components

- **Rule**: `1px --ink` under a header, `2px --ink` above a section. Never a box.
- **Table**: black rules, header band `--paper-raised`, numerics right with
  tabular figures, 8 px cells, no zebra.
- **Definition list**: term 500, definition `--ink-dim`, one `--line-soft` between.
- **Link**: `--ink` plus underline; hover removes the underline; visited stays ink.
- **Button**: `0` radius, `1px --ink` border, `--paper` fill, `0.5em 1em`; the one
  primary fills `--ink` with `--paper` text. No hover animation.
- **List index**: mono number column `3ch`, title, `--line-soft` between rows.

## 6. Layout

`--max: 1280px`, 12 columns, `--gutter: 24px` (16 px under 640 px),
`--baseline: 8px`, `--s1…--s8` 4·8·12·16·24·32·48·64. Blocks span 4, 6, 8 or 12
columns; a text column caps at `--measure: 66ch` and is never centred.

## 7. Depth, motion, media

One level: paper. No shadow, no tint, no `backdrop-filter`, no radius.
Transitions `0ms`: a hover is an instant colour change. A diagram is inline SVG
at `1px` stroke in `--ink`; no photographs.

## 8. Alternatives

`folio` or `ryoku` when the page is read; `signal` when the data is the page;
`civic` when the audience is the public.

## 9. Template instruction

> Build this page in Grid: white paper, `#111` type, Helvetica Neue with no
> webfont request, 12 columns over 1280 px with 24 px gutters, black `1px` rules
> as the only structure, one `#d9231b` marker for the current item, 66ch
> measure, headline at `clamp(2.4rem,5vw,4rem)`/500/`-0.03em`. No shadows, no
> radii, no transitions.

```css
:root{
  --paper:#fff; --paper-raised:#f2f2f2;
  --ink:#111; --ink-dim:#333; --ink-muted:#5c5c5c; --ink-faint:#8a8a8a;
  --line-soft:#e5e5e5; --line:#111; --line-strong:#111;
  --signal:#d9231b; --notice:#d9231b;
  --f-sans:"Helvetica Neue",Helvetica,Arial,system-ui,sans-serif;
  --f-mono:ui-monospace,"SFMono-Regular",Menlo,monospace;
  --radius:0; --max:1280px; --gutter:24px; --measure:66ch; --baseline:8px;
  --s1:4px;--s2:8px;--s3:12px;--s4:16px;--s5:24px;--s6:32px;--s7:48px;--s8:64px;
  --snap:0ms;--move:0ms;
}
```

### Self-check

1. Is every rule black and `1px` — no grey border, no box, no card?
2. One family, no webfont request, no shadow, radius `0`?
3. Exactly one `--signal` element; the rest black on white?
4. Does the grid collapse to one column at 320 px with a 16 px gutter?
