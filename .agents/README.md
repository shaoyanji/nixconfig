# Agent context — start here

This directory is the agent context plane: a router, a schema, deploy/design specs, and code-coupled skills. It is not executable truth.

| You need | Go to |
| :--- | :--- |
| Fleet facts (host, hardware, role, status) | `nix eval --json .#inventory.hosts.<host>` |
| Structure graph | `task ops:kg:host HOST=<host>` |
| Task contract | `task help`, `task find:<word>`, `task --list-all --json` |
| Fleet operation | `AGENTS.md`, `MANUAL.md` |
| Design record | `AGENTS.nix` via `task ops:notes:near Q="..."` |
| Turn log | `task agents:xs:list`, `docs/history/` |
| Visual design systems | `design/DESIGN.md`, `design/README.md` |
| Per-host deploy notes | `deploy/README.md`, `deploy/hosts/*.md` |
| Rules & budgets | [`SCHEMA.md`](SCHEMA.md) |

## Skills (compiled from `.agents/skills/` and `modules/user/ai/skills/`)

```bash
nix eval .#agentSkills.count                      # skill count (repo + runtime)
nix eval --json .#agentSkills | toon -e           # full compiled index
task ops:skills:check                            # schema and task mirror gate
```

`lib/skills.nix` indexes and validates every `SKILL.md` across both `.agents/skills/` (repo skills) and `modules/user/ai/skills/` (runtime skills materialized by `modules/user/ai/skills/default.nix`) against [`SCHEMA.md`](SCHEMA.md).
