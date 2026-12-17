# Fleet device & host inventory

> **Moved — this page is generated now.**
>
> The fleet catalog, hardware profiles, per-host pages and the agent persona
> tables are built from `inventory.toml` by `lib/docs.nix`:
>
> - source of truth: `inventory.toml` (compiled once by `lib/inventory.nix`)
> - build: `nix build --no-link --print-out-paths '.?submodules=1#artifacts.docs'`
>   (or `task docs:build`) prints the store path; open
>   `<store>/docs/generated/fleet-inventory.md`
> - HTML: `task docs:site` builds the rendered site from the same inventory
> - per-host pages: `<store>/docs/generated/hosts/`
>
> The generated pages are not checked in. This file is a pointer for old links.
> Change `inventory.toml` for fleet data or `lib/docs.nix` for the Markdown layout.
