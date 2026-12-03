# Design systems

Six complete systems, one file each, in the shape of a design doc. Read
[`DESIGN.md`](DESIGN.md) (the protocol) before choosing, then exactly one
system.

| System | Mood | Pick when | File |
| :--- | :--- | :--- | :--- |
| `ryoku` | dark editorial print | a long read at night, a deck, a TUI skin | `ryoku/DESIGN.md` |
| `folio` | light editorial print | a long read by day: essay, documentation, CV | `folio/DESIGN.md` |
| `grid` | Swiss functional | the page is operated: index, spec, list, sheet | `grid/DESIGN.md` |
| `signal` | terminal, data-dense | runbook, dashboard, log view, CLI reference | `signal/DESIGN.md` |
| `plate` | image-led gallery | the work is an image: portfolio, case study | `plate/DESIGN.md` |
| `civic` | public service (Material 3 roles) | a stranger must complete a task | `civic/DESIGN.md` |

A system applies whole: two token blocks on one page is a bug. The block is
copied out of §9 of the chosen file, and nothing imports from here.

`ryoku/` also carries `preview.html`, a static specimen of that system.
