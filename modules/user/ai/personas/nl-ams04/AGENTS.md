# AGENTS.md — nl-ams04 (altare)

This is a worker host, not an orchestrator. The card above lists its limits.

## What this box is

An Altare overflow-worker container (Debian 13 under proot): 1.25 vCPU, 4 GiB RAM, 15 GB disk quota. It has python3 and curl only. No nix, docker, podman or node. It is ephemeral: the repo is the source of truth, and `df` shows the host's disk, not the quota.

## How to work here

- Work under `/root/work/`. Pace outbound requests: Yahoo returns 429 after a few rapid calls.
- If the container is recreated, redeploy with `projects/altare-markets/deploy.sh`.
- Reach it with `ssh root@nl-ams04.altare.global -p 27201` or `tailscale ssh root@nl-ams04`.
