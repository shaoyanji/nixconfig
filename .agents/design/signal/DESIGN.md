# DESIGN.md — Signal

**Version** `signal@1` · **Surface** a runbook, dashboard, log view or CLI doc ·
**Pick when** the data is the page.

## 1. Context

A terminal surface a reader scans rather than reads: near-black ground, mono
type at 13–14 px, hairlines at 12/24/40 % ink, one green for good, one amber for
warn. Surfaces: a runbook, a status page, a log view, a metrics panel, a CLI
reference.

## 2. Goals / non-goals

Goals: dense rows that stay legible; alignment that carries meaning; state
readable at a glance; commands that copy cleanly. Non-goals: no serif, no
display size, no imagery, no cards, no decoration, no light edition.

## 3. Colour roles

| Token | Role | Value |
| :--- | :--- | :--- |
| `--paper` | page | `#0b0d0e` |
| `--paper-raised` | console block, table header | `#12161a` |
| `--ink` | values, headings | `#d8dcdd` |
| `--ink-dim` | prose, descriptions | `#a7adaf` |
| `--ink-muted` | labels, units | `#7f878a` |
| `--ink-faint` | disabled, separators | `#646c70` |
| `--line-soft` | row rule | 12 % ink |
| `--line` | border | 24 % ink |
| `--line-strong` | panel top | 40 % ink |
| `--signal` | ok, live | `#6fd08c` |
| `--notice` | warning, degraded | `#e0a33e` |
| `--fail` | failing, down | `#e0654f` |

Three status colours are the documented exception to the one-signal rule: they
encode state, never emphasis. Text on `--signal` is `#07120b`.

## 4. Type

One family, mono throughout:

```css
--f-mono:"JetBrains Mono",ui-monospace,"SFMono-Regular",Menlo,monospace;
```

| Level | Size | Weight, tracking, line |
| :--- | :--- | :--- |
| Title | `1.625rem` | 500, `-0.01em`, 1.2 |
| Section | `1.125rem` | 500, `0`, 1.3 |
| Body | `0.875rem` | 400, `0`, 1.55 |
| Dense row | `0.8125rem` | 400, `0`, 1.45 |
| Column head | `0.6875rem` | 500, `0.08em`, upper |
| Code | `0.8125rem` | 400, `0`, 1.5 |

Tabular figures everywhere. Uppercase only for column heads and status words.
No italics; a comment is `--ink-faint`, not italic.

## 5. Components

- **Key/value row**: mono label left at `--ink-muted`, value right in `--ink`,
  `--line-soft` between, 6 px vertical. The signature component.
- **Table**: header row uppercase `0.6875rem` on `--paper-raised`, hairlines,
  right-aligned numerics, hover row at 4 % ink.
- **Console block**: `--paper-raised`, `1px --line`, prompt glyph in `--ink-faint`,
  command in `--ink`, output in `--ink-dim`, no syntax rainbow.
- **Status**: a 6 px dot at 50 % plus a word — `● ok`, `◆ warn`, `✕ fail`.
- **Callout**: left `2px` rule in the state colour, label in mono, body `--ink-dim`.
- **Command**: `--ink` on `--paper-raised` with a `1px --line` edge, `2px` radius.

## 6. Layout

`--max: 1180px`, 8-column field, `--gutter: 20px`, 4 px spacing grid
(`--s1…--s8` 4·8·12·16·24·32·48·64), rows `min-height: 2.5rem`. A side rail of
`16rem` may hold navigation; the content column never narrows below 40ch.

## 7. Depth, motion, media

Two levels: `--paper` and `--paper-raised`. No shadow, no blur, radius `2px`.
Motion is `60ms` colour only; no transform, no reveal. Media: a sparkline or
chart is inline SVG, `1px` stroke, `--signal` for the series and `--ink-faint`
for the axis; no gradient fills.

## 8. Alternatives

`grid` when the page must also be printed or read by a stranger; `civic` when the
audience is the public; `folio`/`ryoku` when the page is an essay about the data.

## 9. Template instruction

> Build this page in Signal: near-black `#0b0d0e` ground, `#d8dcdd` values,
> JetBrains Mono only at 0.875rem/1.55, hairlines at 12/24/40 % ink, `#6fd08c`
> for ok, `#e0a33e` for warn, `#e0654f` for fail, key/value rows as the
> signature component, 8-column field over 1180 px, no shadows.

```css
:root{
  --paper:#0b0d0e; --paper-raised:#12161a;
  --ink:#d8dcdd; --ink-dim:#a7adaf; --ink-muted:#7f878a; --ink-faint:#646c70;
  --line-soft:color-mix(in srgb,var(--ink) 12%,transparent);
  --line:color-mix(in srgb,var(--ink) 24%,transparent);
  --line-strong:color-mix(in srgb,var(--ink) 40%,transparent);
  --signal:#6fd08c; --notice:#e0a33e; --fail:#e0654f;
  --f-mono:"JetBrains Mono",ui-monospace,"SFMono-Regular",Menlo,monospace;
  --radius:2px; --max:1180px; --rail:16rem;
  --gutter:20px; --row:2.5rem;
  --s1:4px;--s2:8px;--s3:12px;--s4:16px;--s5:24px;--s6:32px;--s7:48px;--s8:64px;
  --snap:60ms;
}
```

### Self-check

1. Is every value monospace and tabular, with no serif or sans anywhere?
2. Do the three status colours encode state only — is no status colour decorative?
3. Are rules on the 12/24/40 % ladder, radius ≤ 2 px, no shadow?
4. Does a dense row still read at 320 px with the value under the label?
