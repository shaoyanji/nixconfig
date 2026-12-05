# delphi doc set audit — 2026-12-05

One read-only sweep of the delphi doc set, every claim checked against live
truth on delphi itself (hostname confirmed, aarch64, 100.123.145.53). The class
audited: dead unit names, retired-reality sections, stale schedule times,
levers attributed to files that moved. Ranked by how badly an operator who
followed the text would be misled. Nothing fixed here — the fixes are their own
lanes.

## Findings, ranked

1. **HIGH — `.agents/deploy/hosts/delphi.md` guest layer is retired reality presented as live.**
   The table tells the operator `ssh sandbox` or `task microvm:ssh NAME=sandbox` reaches
   the guest root shell, and that `/microvm/one/`, `/microvm/two/` serve on both hostnames
   with `/microvm/stirling/` tailnet-only. Measured live: zero `microvm*` units exist,
   `sandbox` does not resolve even on delphi itself, `/microvm/one/` answers **404**.
   The same file says "Removed at e8e87ea2 (OCI A1 exposes no KVM)" two paragraphs
   earlier — the doc contradicts itself, and the intro job list still names the
   `sandbox` guest as one of the host's four jobs.

2. **HIGH — same file, the slides revival lever points at options that no longer exist.**
   It claimed that two inventory options in `flake/host-inventory.nix` — one naming
   the deck user, one exposing its ssh port — would bring it back. Neither option
   identifier exists anywhere in the tree (grep over `*.nix`, `*.toml`: zero hits).
   An operator following it writes config that cannot eval. The honest lever is the
   one the next sentence already names: git history.

3. **LOW — `docs/delphi-install.md` intro misdirects where the live parts live.**
   "The live parts of delphi — guest layer, tailnet mounts, the two compiled surfaces,
   the traps — stay there [in the deploy runbook]" — but the deploy runbook's own
   "Runtime layer (moved)" section points at `docs/delphi-runtime.md` for the mounts
   and surfaces, and the guest layer is finding 1. A reader is bounced through one
   stale hop; the chain still terminates in the right place.

## Verified accurate — do not re-audit

- **`docs/delphi-runtime.md`** — fixed this shift (`f1fdc04a`); re-verified in the
  sweep: all 26 portal mounts match `tailscale serve status` exactly including the
  8448-free and 8462-non-mount rows, both molly-brown instances active on 1965/1966,
  offload trio bound (28981/8222/27701), `checks:delphi:endpoints` and
  `checks:site:path` exist, ingest cadence 10 min, push 02:15.
- **`docs/delphi-install.md`** — a dated procedure whose spot-checkable live claims
  all hold: `10.99.0.53/32` bound on lo, crab-hole active, fleet monitors `:8181`
  answers 200, hermes-gateway user service active, `dig @10.99.0.53 github.com`
  resolves, the ACME/security-list phase text matches the serving vhost shape.
- **`docs/service-offload.md`** — the one schedule claim checks out: frieren's
  restic-local last fired 03:30:14 against the documented "03:28/03:30" window,
  the push/ingest/migrate script paths all exist, the moved-services table matches
  the live port bindings.

## Adjacent, outside the doc set

`microvm:ssh`'s own task description still targets `sandbox|slides` — a task-surface
echo of finding 1, for whoever fixes it to sweep in the same pass.
