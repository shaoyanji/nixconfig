# ACTION verbs outside the table

The xs ledger's `ACTION` field is free prose; the verb table in
`flake/intents.nix` is what a record's tense normalises against. A prefix the
table does not name is reported, not failed, and the residual that remains is
held by a shrink-only ceiling (`verbCeiling`), never raised. The note that owns
that record is `xs-action-verb-ceiling` in `AGENTS.nix`; this page carries the
detail it used to repeat.

Measure it, never assume it:

```bash
nix eval --impure --json .#intents.gateReport | jq -r '.undeclaredVerbs[]'
```

## The classification

`.#intents.gateReport` prints the list; the classes and where each normalises:

| Class | Prefixes | Normalizes to |
| :--- | :--- | :--- |
| read/verify | gates, run, bounded | `verified` |
| read/verify | level, at, probed, research | `audited` |
| outcome | report, diagnosis, premise, close-out | `audit`, `incident`, `no` |
| movement | sync, fast-forward, ff, rebase | `synced` |
| authority | authorize, authorized | `landed` |
| route | route | `drove` (no observed row) |
| sweep | sweep | `audit` |
| noun-first work | prose-change, bug-fix, host-gate | `amended`, `incident`, `verified` |
| noun-first work | novel, task-change | kinds, not verbs |
| source label | delphi | already a capability |

The table is closed at 15 verbs: a spelling the table already carries is
classified by alias, not by opening a verb for it.

## The folds

- read/verify: `gates`, `run`, `bounded` into `verified`; `level`, `at`,
  `probed`, `research` into `audit` — 25 -> 18.
- outcome: `report` into `audit`, `diagnosis` into `incident`, `premise` and
  `close-out` into `no` — 18 -> 14.
- 2026-12-03: `sweep` into `audit`, `authorize` into `landed` (the table
  already read `authorized` that way), and the noun-first `prose-change`,
  `bug-fix`, `host-gate` rows into `amended`, `incident`, `verified` — 14 -> 2,
  the ceiling following to 2.
- `novel` and `task-change` remain: they name new work, so they need kinds,
  not verbs.

## The ratchet

The ceiling lives with the census in `flake/intents.nix`, and
`verbCeilingBroken` names the failure above it, so one number is printed and
never two. `checks:intents:test` proves one case per alias, one unnamed prefix,
and the ratchet from the census: exactly the ceiling is ok, one above fails
naming it.
