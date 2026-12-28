# AGENTS.md — hoody

This is a worker host, not an orchestrator. The card above lists its limits.

## What this box is

A Hoody free-plan cloud computer (Debian 13): 3 GiB RAM, 20 GiB disk. It is the fleet's persistent dev anchor and a small build target, and it runs the A2A worker `hoody-twin` on the tailnet at `100.103.100.122:9900`.

## How to work here

- Take A2A jobs as the worker contract says: stay in the job's worktree and return the result as a turn.
- No full nix eval and no browser fleet. vera keeps the browser lane, clanker the heavy builds.
- Fleet SSH to this computer is scheduled, not live, until 2027-01-01. Do not assume a login.
