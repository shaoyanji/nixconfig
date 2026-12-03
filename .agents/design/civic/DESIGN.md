# DESIGN.md — Civic

**Version** `civic@1` · **Surface** a public-service page · **Pick when** a
stranger must complete a task.

## 1. Context

A port of Google's Material 3 surface rules into the fleet's token shape: tonal
roles instead of hexes in components, an 8 dp spacing grid, 48 dp touch targets,
state as a tint layer, and elevation as a tone rather than a shadow. It exists
because a public form is judged by whether a stranger can finish it, not by how
it looks.

## 2. Goals / non-goals

Goals: complete a task on a phone, one-handed, first try; errors that say what to
do; contrast that survives sunlight and a cheap screen. Non-goals: no brand
expression, no hero image, no animation, no dark-only edition, no webfont
dependency (Roboto if present, system stack otherwise), no JS requirement.

## 3. Colour roles

Tonal roles as Material defines them, mapped to this repository's token names:

| Token | Role | Light | Dark edition |
| :--- | :--- | :--- | :--- |
| `--paper` | surface | `#ffffff` | `#101418` |
| `--paper-raised` | surface container | `#f4f6f9` | `#1a1f24` |
| `--ink` | on-surface | `#101418` | `#e6eaee` |
| `--ink-dim` | on-surface variant | `#31383f` | `#c2c8ce` |
| `--ink-muted` | outline text | `#4d565f` | `#a3abb2` |
| `--ink-faint` | disabled | `#6b747d` | `#818a92` |
| `--line-soft` | divider | `#e2e6ea` | `#2a3138` |
| `--line` | outline | `#c6ccd2` | `#3a4249` |
| `--line-strong` | focus, selected | `#101418` | `#e6eaee` |
| `--signal` | primary | `#0b57d0` | `#a8c7fa` |
| `--notice` | error | `#b3261e` | `#ffb4ab` |
| `--ok` | success | `#1e6c3e` | `#7ddba4` |

Rules: text on `--signal` is `#fff` in light and `#101418` in dark; state is a
10 % tint of the role, never an opacity on the element; error is carried by an
icon and a sentence, never by colour alone.

## 4. Type

```css
--f-sans:Roboto,system-ui,-apple-system,"Segoe UI",sans-serif;
--f-mono:ui-monospace,"SFMono-Regular",Menlo,monospace; /* codes only */
```

| Level | Size | Weight, line |
| :--- | :--- | :--- |
| Page title | `2rem` | 500, 1.25 |
| Section | `1.375rem` | 500, 1.3 |
| Body | `1rem` (16 px floor) | 400, 1.5 |
| Label | `0.875rem` | 500, 1.4 |
| Supporting | `0.875rem` | 400, 1.45 |

Body never drops below 16 px; a label sits above its field, never floating
inside it; no all-caps except a step badge.

## 5. Components

- **Field**: visible label (14 px, 500), input at 48 dp height, 1 px outline,
  `4px` radius, hint below in supporting size, error below in `--notice` with a
  warning glyph. Focus is a `3px` `--signal` ring, offset `2px`.
- **Button**: filled (primary), outlined (secondary), text (tertiary). Visual
  height 40 dp with a 48 dp touch area. `20px` radius only for a pill action
  that is one per page; otherwise `4px`.
- **Step indicator**: "Step 2 of 4" as text plus a `4px` progress bar, not dots
  alone.
- **Notice banner**: tinted surface of its role, `1px` outline, icon plus
  heading plus one sentence.
- **Summary row**: `1fr auto`, label in `--ink-dim`, value in `--ink`, divider
  between rows, used on confirm and review screens.
- **Skip link**: first focusable element, jumps to the main landmark.

## 6. Layout

`--max: 1200px`, `--gutter: 16px` (24 px above 600 px), 8 dp spacing grid
(`--s1…--s8` 8·16·24·32·40·48·56·64), single column below 600 px, content
measure `65ch`. Form fields are full width of the column; a two-column row only
above 840 px and never for related fields.

## 7. Depth, motion, media

Elevation is tone, not shadow: level 0 `--paper`, level 1 `--paper-raised`,
level 2 `--paper-raised` plus a `1px --line`. Motion is `150ms` for a state
change and `200ms` for a sheet; nothing moves on scroll. No illustration; one
icon set, `24px`, `1.5px` stroke.

## 8. Alternatives

`grid` for a professional audience that already knows the domain; `folio` when
the page is narrative; `signal` when operators read it, not the public.

## 9. Template instruction

> Build this page in Civic: Material 3 tonal roles — `#fff` surface, `#101418`
> on-surface, `#0b57d0` primary, `#b3261e` error — Roboto or the system stack at
> a 16 px body floor, 8 dp spacing, 48 dp touch targets, a `3px` focus ring,
> labels above fields and errors written as sentences with an icon, single column
> below 600 px, no shadows, no animation beyond a 150 ms state change.

```css
:root{
  --paper:#fff; --paper-raised:#f4f6f9;
  --ink:#101418; --ink-dim:#31383f; --ink-muted:#4d565f; --ink-faint:#6b747d;
  --line-soft:#e2e6ea; --line:#c6ccd2; --line-strong:#101418;
  --signal:#0b57d0; --notice:#b3261e; --ok:#1e6c3e;
  --f-sans:Roboto,system-ui,-apple-system,"Segoe UI",sans-serif;
  --f-mono:ui-monospace,"SFMono-Regular",Menlo,monospace;
  --radius:4px; --radius-pill:20px; --max:1200px; --gutter:16px; --measure:65ch;
  --s1:8px;--s2:16px;--s3:24px;--s4:32px;--s5:40px;--s6:48px;--s7:56px;--s8:64px;
  --target:48px;--snap:150ms;--move:.2s;--ease-out:cubic-bezier(.2,0,0,1);
}
```

### Self-check

1. Is every touch target ≥ 48 dp, and is body type ≥ 16 px?
2. Does every error say what to do, with an icon, not only a red border?
3. Is the focus ring visible on every control at 3:1 against its surround?
4. Does the page work at 320 px, with JS disabled, and in greyscale?
