# Sloppiness audit: knowledge with two homes and no enforcement

Archived from the `AGENTS.nix` note `sloppiness-audit-2026-10` (kind experiment, status DELIVERED, dated 2026-10-20), moved here on 2026-11-28 to bring the notes file under its shrink-only ceiling. The note keeps its summary and this pointer.

**Finding.** Slop here is not ugly code. It is knowledge with two homes and
no enforcement: a fact typed into prose while the compiler that knows it sits
unused, a rule that fails only if a human reads it, a check that cannot return
non-zero.

Measured 2026-10-20 (the numbers drift; the command is the durable part):

- Hand-typed counts: `task-plane` claimed 373 tasks across 17 shards (430 / 18);
  `.agents/README.md` claimed 43 skills (45); `AGENTS.md` claimed ~25 hosts (34).
- 17 `checks:decision:*` tasks wrap `ensemble.py`, which had no `sys.exit`.
- 39 checkout-path occurrences in 15 tracked files, on a fleet of 34.
- 91 broken doc links (88 absolute `file:///`); 5,220 comment lines in 236 `.nix`
  files (17%), 66 banner rules, 86 dated narratives outside the turn log.

**Landed.** `checks:repo:paths` fails on a hardcoded checkout path and runs in
`checks:quick`; the paths it named now resolve from `git rev-parse`, `../..`, or
`Path(__file__)`. The pstack method skills (`correct`, `no-comments`, `unslop`,
`prove-it-works`) are installed under `.agents/skills/`.

Every `checks:decision:*` task accepts `--fail-on-alert` and exits 1 on a
non-nominal status, category, safety flag or error; proved on
`checks:decision:smart` and the `sops-rekey`/`disk-smart`/`vuln-proposer` simulate
paths. Tasks probe the flag before using the installed binary, so a stale closure
falls back to the repo source.

**Delivered.** `checks:docs:links` (in `checks:quick`) gates absolute and broken
links; `checks:counts` holds registry counts to the compiled source, fixture proven.

**Exit.** Met for the count and link gates; `refs.tasks` names both. The
`no-comments` and `unslop` passes stay open work on their own notes.
