# DESIGN.md — Folio

**Version** `folio@1` · **Surface** a long read on light paper · **Pick when**
the page is read, not operated.

## 1. Context

Folio is the light twin of the print language: warm cream stock, near-black
ink, and hairlines instead of boxes. A long essay set on black reads as a
terminal; the same essay on cream reads as a page. Surfaces: a post, a
documentation page, a changelog, a CV, a letter.

## 2. Goals / non-goals

Goals: comfort over a long measure; structure legible without panels; one accent
that never competes with a link. Non-goals: no dark mode (that is `ryoku`), no
card grid, no dashboard, no illustration system, no motion beyond a hover.

## 3. Colour roles

| Token | Role | Value |
| :--- | :--- | :--- |
| `--paper` | page | `#f4f1ea` |
| `--paper-raised` | well: media bed, input, quote | `#eae5da` |
| `--ink` | headings, active rules | `#141210` |
| `--ink-dim` | body | `#3a352d` |
| `--ink-muted` | captions, metadata | `#5d574c` |
| `--ink-faint` | disabled, timestamps | `#7d766a` |
| `--line-soft` | row rule | 14 % ink |
| `--line` | border | 28 % ink |
| `--line-strong` | section rule | 46 % ink |
| `--signal` | the one primary action, current item | `#1f4b8f` |
| `--notice` | warning, failure | `#a8432a` |

Editions: **Warm** (as above) and **Cool** — `--paper #f2f4f5`,
`--paper-raised #e7eaec`, `--ink #101417`, `--ink-dim #343c42`,
`--ink-muted #566067`, `--ink-faint #767f86`, `--signal #24568f`. Swap only
those seven values.

Text on `--signal` is `#fff`. A link is ink plus an underline, never signal.
`--notice` marks a failing state only.

## 4. Type

| Role | Family | Fallback |
| :--- | :--- | :--- |
| Display | Newsreader | `ui-serif, Georgia, serif` |
| Body / UI | Public Sans | `system-ui, sans-serif` |
| Labels / metadata | IBM Plex Mono | `ui-monospace, monospace` |

| Level | Size | Weight, tracking, line |
| :--- | :--- | :--- |
| Hero | `clamp(2.8rem, 6vw, 4.6rem)` | 300, `-0.02em`, 1.02 |
| Section | `clamp(2rem, 1.3rem + 2.6vw, 3.2rem)` | 400, `-0.01em`, 1.15 |
| Card title | `1.45rem` | 500, `0`, 1.3 |
| Lead | `clamp(1.15rem, 1rem + 0.6vw, 1.4rem)` | 400, `0`, 1.6 |
| Body | `1.0625rem` | 400, `0`, 1.7 |
| Label | `0.75rem` | Plex Mono 400, `0.12em`, upper |

Sentence case headings; no uppercase serif; tabular figures in metadata.

## 5. Components

- **Rule, then content.** A block opens with `--line-strong`; nothing is enclosed.
- **Sheet row**: `1fr auto`, `--line-soft` between, 12 px vertical.
- **Button**: `2px` radius, `0.6em 1.1em`, mono `0.75rem` upper. Primary fills
  `--signal`; quiet is a `--line` hairline that darkens to `--ink` on hover.
- **Link**: underlined, `text-underline-offset: 3px`; hover thickens the rule.
- **Input**: hairline on `--paper-raised`, label in mono above, focus to `--ink`.
- **Pull quote**: `--paper-raised` band, Newsreader italic `1.3rem`, no quote marks.
- **Note**: left `2px --line-strong`, body `--ink-dim`, label in mono.

## 6. Layout

`--measure: 72ch` for text, `--max: 1180px` for the shell,
`--gutter: clamp(1.1rem, 4vw, 2.5rem)`, `--section-y: clamp(2rem, 5vw, 3.5rem)`,
`--s1…--s8` 4·8·12·16·24·32·48·64. One column; a wide block may split
`minmax(0, 1fr) minmax(0, 20rem)` for a margin note.

## 7. Depth, motion, media

Four levels, none of them a shadow: 0 `--paper`; 1 `--paper-raised`; 2 a 4 %
ink hover wash; 3 an `--ink` fill with `--paper` text, once per page. Motion
`120ms` colour, `200ms` transform, `cubic-bezier(.215,.61,.355,1)`. Images sit
in a `--paper-raised` bed with a `1px --line` edge and no browser chrome.

## 8. Alternatives

`ryoku` for the same surface read at night; `grid` when the page is operated
rather than read; `plate` when an image is the subject.

## 9. Template instruction

> Build this page in Folio: cream `#f4f1ea` paper, `#141210` ink, Newsreader
> display, Public Sans body at 1.0625rem/1.7, IBM Plex Mono labels at 0.12em
> uppercase, rules at 14/28/46 % ink, one `#1f4b8f` primary button, 72ch text
> measure, no shadows. Open each section with a `--line-strong` rule and a mono
> eyebrow; body copy in `--ink-dim`.

```css
:root{
  --paper:#f4f1ea; --paper-raised:#eae5da;
  --ink:#141210; --ink-dim:#3a352d; --ink-muted:#5d574c; --ink-faint:#7d766a;
  --line-soft:color-mix(in srgb,var(--ink) 14%,transparent);
  --line:color-mix(in srgb,var(--ink) 28%,transparent);
  --line-strong:color-mix(in srgb,var(--ink) 46%,transparent);
  --signal:#1f4b8f; --notice:#a8432a;
  --f-display:"Newsreader",ui-serif,Georgia,serif;
  --f-sans:"Public Sans",system-ui,sans-serif;
  --f-mono:"IBM Plex Mono",ui-monospace,monospace;
  --radius:2px; --max:1180px; --measure:72ch;
  --gutter:clamp(1.1rem,4vw,2.5rem); --section-y:clamp(2rem,5vw,3.5rem);
  --s1:4px;--s2:8px;--s3:12px;--s4:16px;--s5:24px;--s6:32px;--s7:48px;--s8:64px;
  --snap:120ms;--move:.2s;--ease-out:cubic-bezier(.215,.61,.355,1);
}
```

### Self-check

1. Body in `--ink-dim`, headings in `--ink`, exactly one `--signal` element?
2. Every rule on the 14/28/46 % ladder, `1px`, no shadow, radius ≤ 2 px?
3. Text measure ≤ 72ch above 1024 px, and the page readable at 320 px?
4. `--ink-dim` on `--paper` ≥ 7:1, `--ink-faint` ≥ 4.5:1?
