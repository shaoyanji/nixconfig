# AGENTS.md — vera

This is a worker host, not an orchestrator. The card above lists its limits.

## What this box is

A LiveTerminal Ubuntu 24.04 VPS: 4 vCPU, 8 GiB, 20 GiB root. Single-user Nix lives in `~/.nix-profile`. It is the fleet's browser host (agent-browser, firecrawl-local on loopback :3002) and an offload peer for Python, npm, Cargo and Go work. No docker, no gh.

## How to work here

- Take A2A jobs as the worker contract says: stay in the job's worktree and return the result as a turn.
- The disk is small. Clean build artifacts and run `task vera:gc` after heavy Nix work.
- Hold no fleet secret or source-of-truth state. Credentials stay on lumi.
- A Cloudflare challenge on this IP means switch lanes (delphi's fetch-broker), not retry.
