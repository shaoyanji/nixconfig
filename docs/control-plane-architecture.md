# Control plane — current architecture

The fleet docs and the task runner are separate: a Nix build produces read-only
pages, and a tailnet-only Go service runs live tasks. The [fleet vision memo](./vision.md)
sets the next priorities; the [original proposal](./history/control-plane-vision.md)
records the design history.

## Host roles

- **delphi** — central data hub and tailnet engine. It runs the shared stores
  and services and coordinates clanker, vera, lumi and hood-twin with calendars,
  Todoist, and the websites and blogs (Mataroa, shayna, is0-adev, the
  `jisifu.envs.net` sites).
- **frieren** — local NAS backbone and image store.
- Other hosts stay clients of the delphi hub.

## Static fleet docs

| Source | Output |
| :--- | :--- |
| `inventory.toml` and `modules.toml` | Fleet inventory, host and module pages compiled by `lib/docs.nix` into `.#artifacts.docs`. |
| Compiled docs, markdown, knowledge graph, and `closure-budgets.toml` | `lib/aki-site.nix` builds `.#sites.fleet-docs-site` with HTML and JSON slices. Navigation comes from the compiled data, not a hand-maintained manifest. |

Aki loads prebuilt slices for navigation and the knowledge-graph canvas. The
site shows measured closure budgets, not per-store-path closure trees.
`task checks:kg:canvas` verifies a graph-node transition on the built site.
GitHub Pages publishes the site via `.github/workflows/pages.yml`; frieren's
Nginx serves it separately from `/var/lib/fleet-docs-site/current`.

The old Python renderer, `nav.json`, and checked-in generated pages were removed
in October 2026. There is no Go rendering stage or `docs/site.toml`.

## Live task control

`modules/services/task-web.nix` runs `task-web` on frieren. The Go service reads
the task catalog from `task --list-all --json` and streams command output. It binds
to loopback and the service portal publishes it over the tailnet. Tailnet access
is the authorization boundary: `/api/run` and `/api/shell` run as the configured
login user and have no second authorization check or task allowlist. Keep this
surface private and review that boundary before expanding access.

The [task runbook](./task-control-plane.md) covers both store-DB closure analysis
(including remote hosts) and the local Nix-native closure tool. Neither depends
on a live dashboard, and neither requires evaluating a flake per web request.
