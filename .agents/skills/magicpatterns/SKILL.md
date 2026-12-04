---
name: magicpatterns
description: "Pick me when a Magic Patterns design has to land in this repo or a local screen has to reach the canvas: the fleet's one MCP dump on vera, the sops key behind it, and the two directions a design roundtrips."
version: 0.1.0
author: Shaoyan Ji (shaoyanji), Devin
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['magicpatterns', 'mcp', 'design', 'vera', 'sops']
    related_skills: ['vera', 'vera-devtools', 'agent-browser', 'mail-alias']
---

# magicpatterns — one MCP dump, on vera

| | |
| :--- | :--- |
| Dump | `~/.config/mcp/servers.json` on vera, mode 0600 |
| Server | `magic-patterns` — `https://mcp.magicpatterns.com/mcp` (streamable HTTP) |
| Auth | `Authorization: Bearer …` plus `x-mp-agent-name` |
| Key | `magicpatterns-api-key` in `modules/secrets.yaml` |
| Tasks | `task vera:mcp:sync` · `task vera:mcp:show` |
| Lane | `scripts/task/vera-lane.sh mcp` — reached through lumi, like every other vera call |

Magic Patterns is a design canvas an agent can read and write: a design comes
back as code for a repo, and a repo, a PRD or a set of specs goes onto the
canvas. The MCP server is the connection, and both directions run through it.

## Why the dump is on one host

The fleet keeps exactly one MCP client file, on vera, because the alternative is
a file per agent host that disagrees with the others within a month — the same
defect `checks:zed-mcp:chain` watches for on the Zed side, where a fragment with
no consumer sat installed on every AI chain. **delphi, frieren and lumi carry no
Magic Patterns entry, and adding one there is the regression this dump
replaces.** They read it through vera instead:

```bash
task vera:ssh -- 'cat ~/.config/mcp/servers.json'   # the file itself, from any fleet host
```

The key is in sops, so a rotation is one write and one sync rather than a
per-host edit. Vera holds no fleet age key, which is why the sync runs sops on
the calling host and only the finished file crosses the hop.

## Write it, then read it back

```bash
task vera:mcp:sync     # decrypts the key here, writes the file on vera over stdin
task vera:mcp:show     # servers, endpoints, bearer-set or none, file and mode
```

`sync` prints the path and mode it wrote, and refuses when sops is absent here,
when the key is missing or empty, or when the assembled file fails its own shape
check — in which case the previous dump stays in place, because the new file is
renamed into the target only after it passes.

`show` prints one block per server:

```
server	magic-patterns
url	https://mcp.magicpatterns.com/mcp
agent	vera
auth	bearer-set
file	/home/dev/.config/mcp/servers.json
mode	600
```

`auth	none` means the header is missing or lacks the `Bearer ` prefix, which the
client will answer with a 401 — re-run `sync`. The value is never printed, and
neither task echoes it: `task vera:mcp:show` is safe to paste into a turn.

## Rotate the key

One row in sops, then a sync. The key is created at
`magicpatterns.com/settings/api-keys`, and it is shown once.

```bash
sops set modules/secrets/secrets.yaml '["magicpatterns-api-key"]' --value-stdin
task infra:secrets:sync
task checks:sops:drift
task vera:mcp:sync
task vera:mcp:show
```

The canonical file is `modules/secrets/secrets.yaml` in the secrets submodule and
`modules/secrets.yaml` is the tracked mirror; `infra:secrets:sync` copies one to
the other, and `sops set` on the mirror alone is undone by the next sync
(`docs/sops-rekey.md`).

## Use a design in either direction

A design's link is the one from **Share**, and a single-file share points the
agent at that file. Paste it with the direction you want:

| Direction | Ask for | What comes back |
| :--- | :--- | :--- |
| Design → code | "Integrate this design `<link>` into my codebase" | the design read and built with the repo's own components |
| Code → canvas | "From my codebase, add context to my Magic Patterns project at `<link>`" | real components, layouts and screens onto the project |
| Docs → canvas | "Add the PRD and specs for this feature to the canvas of `<link>`" | docs and specs placed on the canvas |

The agent doing this runs where the client config is, and its own login is the
authority: `x-mp-agent-name` only tags the request. A read-only pass is the same
dump pointed at `https://mcp.magicpatterns.com/mcp/readonly`, which registers
the read tools and no write tool — create, write and publish are absent there,
so a design cannot be changed through it.

## Cost and proof

`sync` is one sops decrypt plus one hop (~5 s); `show` is one hop. Neither
proves the handshake: the proof is a client on vera listing the fleet's designs
and a design link roundtripping into a branch that builds. A file that parses is
a config, not a working connection.

Truth: `scripts/task/vera-lane.sh`, `taskfiles/vera.yml`, `modules/secrets.yaml`,
`inventory.toml` (`hosts.vera.notes`).
