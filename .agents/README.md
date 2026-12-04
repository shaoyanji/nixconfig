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

## Skills (compiled from `.agents/skills/*/SKILL.md`)

```bash
nix eval .#agentSkills.count                      # skill count
nix eval --json .#agentSkills | toon -e           # full compiled index
nix build .#checks.x86_64-linux.skills-schema -L  # schema gate
```

`lib/skills.nix` parses each `SKILL.md` frontmatter and enforces [`SCHEMA.md`](SCHEMA.md). Only skills coupled to executable scripts, policies, or tests remain in `.agents/skills/`; runtime skills live in `modules/user/ai/skills/` and are materialized by `modules/user/ai/skills/default.nix`.
