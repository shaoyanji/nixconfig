# DESIGN.md — the design-system protocol

This directory is a repository of **complete design systems**: one file per
system, each written in the shape of a Google design doc. A web design does not
reason a system out of a seed; it picks one file whole, copies its token block,
and runs its template instruction.

**Read this file** to choose. **Read one `*/DESIGN.md`** to apply. Never read two
to blend them.

## 1. Context

A seeded design invents a palette, a type scale and a component set on every
run, so two runs never agree and the second page of a site costs the same as the
first. A repository inverts that: the tokens already exist, the type already
pairs, the component shapes are already decided, and the instruction to apply
them is already written. The cost of a new surface becomes *pick and edit*, not
*derive and defend*.

## 2. Goals and non-goals

**Goals.** Every system is self-contained and applies alone. Every file fits one
read. Every token is a value, never advice. The template instruction is short
enough to paste into a build. Swapping systems never requires editing layout
code, because layout reads only tokens.

**Non-goals.** This is not a component library, not a Figma file, not a build of
the fleet's own docs, and not a mood board. No page imports CSS from here: the
token block is copied out of a file into the page.

## 3. The protocol

Every `*/DESIGN.md` carries these sections, in this order, mapping onto the
Google design-doc shape — the one shape a design reviewer and a model both read
without a key.

| § | Section | Google protocol slot |
| :--- | :--- | :--- |
| 1 | Context | Background and scope |
| 2 | Goals / non-goals | Goals and non-goals |
| 3 | Colour roles | The design: tokens |
| 4 | Type | The design: typography |
| 5 | Components | The design: components |
| 6 | Layout | The design: grid and spacing |
| 7 | Depth, motion, media | The design: elevation and motion |
| 8 | Alternatives | Alternatives considered |
| 9 | Template instruction | Cross-cutting concerns and rollout |

Rules that hold across the repository:

- **A system applies whole.** Two token blocks on one page is not a blend, it is
  a bug. A page that needs a second voice needs a different system.
- **Tokens are flat and global.** `--paper`, `--ink*`, `--line*`, `--signal`,
  `--s1…--s8`, `--max`, `--radius`, and named font stacks. A component never
  defines a colour of its own.
- **One signal colour.** Exactly one saturated colour, spent on one element per
  view. A second accent is a different system. Status roles (`--notice`, and a
  status colour where a surface needs three states) are the only exception, and
  they are never decorative.
- **Provenance is marked.** A value observed from a live source is attributed; a
  rule that extends it is marked *(ported)*, so a reader can tell an
  observation from a decision.
- **Length is a token cost.** A file over 200 lines earns them in tokens, not
  prose; prose about a system lives in `README.md`, not in its file.
- **Accessibility is a floor.** Body text ≥ 4.5:1 on its background (≥ 3:1 for
  large text), a visible focus ring, `prefers-reduced-motion` honoured, and the
  page usable at 320 px.

## 4. Choosing

Pick by the surface's job, not by taste:

| The surface | System |
| :--- | :--- |
| A portfolio, a gallery, any page where the work is an image | `plate` |
| A long read — essay, documentation, changelog, CV | `folio` (light) or `ryoku` (dark) |
| A functional page in the Swiss tradition — index, spec, list | `grid` |
| A runbook, dashboard, log view or CLI reference | `signal` |
| A public-service page where a stranger must complete a task | `civic` |

Two surfaces that must sit together take the system of the more specific job and
one edition swap, never two systems.

## 5. Applying

1. Read one system file. Do not read a second "for contrast".
2. Copy §9's token block into the page's root stylesheet, unchanged.
3. Paste §9's template instruction into the agent doing the build, with the page
   described in one sentence.
4. Build the shell first (layout, rules, type), then the components the page
   actually uses, then the copy. Never re-tint a component by hand from §3.
5. Run the file's self-check. A page that fails it is not that system.

## 6. Adding a system

A new system is a directory with a `DESIGN.md` following §3, a row in
`README.md`, and one sentence naming the surface it serves that the other five
serve worse. It is accepted only when the surface cannot be expressed as an
edition of an existing file.
