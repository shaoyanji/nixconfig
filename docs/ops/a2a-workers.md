# A2A workers: runbook and design

One librarian (Hermes on frieren and delphi) hands coding tasks to many workers. A worker is a small A2A peer that starts a coding agent and returns the result as an xs turn (evidence in `docs/agent-turns.md`), never as an A2A reply. Component reference: `docs/a2a-worker.md`. Probe: `task agents:a2a:probe`.

## Upstream findings

Source: hermes-agent 1.1.1, rev `4f19896848cf7d09d934ec99c12f1c2e6c7de6ec` (pinned by llm-agents.nix `packages/hermes-agent/unwrapped.nix:300-309`). Paths below are inside that tree.

- No per-peer toolsets. `plugins/platforms/a2a/adapter.py:692` builds one `SessionSource` per inbound message. The only per-source toolset hook is `toolsets_for_source` (`gateway/platforms/base.py:4532`, resolved in `gateway/run_turn.py:389-412`), and only `gateway/platforms/webhook.py:508` overrides it. Inbound A2A turns therefore use `platform_toolsets.a2a` for every peer.
- `A2A_ADVERTISED_TOOLSETS` and `advertised_toolsets` (`adapter.py:302`, `:508-510`) only filter the skills on the Agent Card. They enforce nothing.
- Trust is a name allow-list. `security.py:126` (`authenticate`) turns `A2A_PEER_TOKENS` (`name:token`) into a peer name, and `security.py:149` (`is_trusted_peer`) checks it against `A2A_TRUSTED_PEERS`. `wrap_inbound` (`security.py:236`, prefix at `:218`) frames the text for the model. That is advice to the LLM, not a sandbox.
- Client side (`plugins/platforms/a2a/tools.py`): best-effort card GET at `:70-78`, JSON-RPC `SendMessage` with `A2A-Version` at `:143`, reply read from task artifacts, then status message, then bare message (`:165`). Default peer timeout 120 s (`:23`), per-peer `timeout` key (`:39`). The server also answers `message/send` and `tasks/get` (`adapter.py:49-51`), `/health` and `/metrics` (`:223-225`). The card GET is unauthenticated, a POST without a valid bearer is 401, an untrusted name is 403 (`ERR_UNTRUSTED_PEER`, `adapter.py:265`).

## Phase 1 decision

Option (b): `hoody-twin` is out of `peerName` on frieren (`hosts/frieren/configuration.nix`) and delphi (`hosts/delphi/configuration.nix`). Workers never call the librarian over A2A, so no inbound trust is needed, and dropping the name also drops the hoody token from `A2A_PEER_TOKENS` in `scripts/task/hermes-env-sync.sh`. The outbound `a2a_agents.hoody-twin` entry stays, with `timeout: 30`.

Trade-off: frieren and delphi keep the `hermes-cli` toolset for each other, so a holder of the pair token has a full shell there. A minimal `a2a` toolset would remove that, and it would also stop the librarian handing tasks to its partner. Residual risk accepted: the pair token is the fleet's trust root for those two hosts.

Why a purpose-built worker and not a locked-down Hermes: Hermes has no per-peer toolsets, an inbound turn is an LLM turn (nondeterministic ack, provider secrets, 3 GiB of RAM on hoody), and the client needs only a card GET and `SendMessage`. The worker holds one A2A bearer token and its own xs token.

## Probe scorecard

`task agents:a2a:probe PEER=<name> [FORMAT=json|toon] [HANDOFF=1]` prints one row per peer. Checks: `card`, `bad_token` (401 or 403, never 200), `ping` (200 under 5 s), `offline_fast`, and for workers `dedupe`, `handoff` (only with `HANDOFF=1`), `separation` (one advertised skill, no command output). Score is passes over applicable checks; SKIP does not count. Exit 0 all pass, 1 a FAIL, 2 cannot run.

Example row (format only):

```json
{"peer":"hoody-twin","role":"worker","score":"6/6","checks":{"card":"PASS","bad_token":"PASS","ping":"PASS","offline_fast":"PASS","dedupe":"PASS","separation":"PASS","handoff":"SKIP"}}
```

Pass looks like every applicable check PASS and exit 0. The probe's dedupe brief has no REQUIREMENTS LOCK, so a live worker refuses it and the check proves a stable xs link only. Launch dedupe is covered by `checks:a2a-worker:test`.

## Operator steps

Order matters. Run them from delphi unless noted; never paste a token in chat or argv.

1. Create the xs token. `task infra:secrets:edit:secrets`, add key `agent-turns-token-hoody` with a fresh random value. Do not add the name to `services.agentTurns.additionalTokens` (`hosts/delphi/configuration.nix`, next to `agent-turns-token-vesper`) in the same change as anything else, and not before the encrypted key is committed: sops-nix fails activation for a key that does not exist. After the key is on the branch, the whole addition is one line: `"agent-turns-token-hoody"`. Then deploy delphi so the shim loads it.
2. Deliver the value to hoody over the tailnet with stdin, as in `docs/agent-turns.md`:
   `sops -d modules/secrets.yaml | yq -r '.["agent-turns-token-hoody"]' | task hoody:ssh -- 'umask 077; cat > /root/xs-token'`.
   `hoody:ssh` is documented to answer "permission denied" until 2027-01-01 (see its summary), so use the Hoody console if it does.
3. `A2A_PAIR_TOKEN_HOODY` already exists in the shared blob (commit `18416a72`). Read it from the rendered Hermes env on delphi and send it the same way, so hoody ends up holding `A2A_WORKER_TOKENS=librarian:<token>` and `AGENT_TURNS_TOKEN=<token>` in `/etc/a2a-worker/env` (root, mode 0600). `librarian` is the caller name the worker records.
4. On hoody, as root, from a nixconfig checkout: `bash scripts/a2a-worker/install.sh`, write the env file, then `systemctl daemon-reload && systemctl enable --now a2a-worker`. List the repos in `A2A_WORKER_REPOS` and their paths in `ReadWritePaths`.
5. Switch frieren and delphi so the `peerName` change applies. `hermes-env-sync` runs at activation; run `bash scripts/task/hermes-env-sync.sh` by hand if `~/.hermes/.env` still has a hoody entry, then restart the gateway.
6. `task agents:a2a:probe PEER=hoody-twin`. Expect `6/6`. Then once with `HANDOFF=1` against a throwaway repo.

Follow-up: `inventory.toml` `[hosts.hoody.network]` says `tailscale = false`, but the node `hoody-twin` (100.103.100.122) is measured on the tailnet. Correct it in a later change, not in this branch.

### Rollback

- Worker: `systemctl disable --now a2a-worker` on hoody; remove `/etc/a2a-worker/env`.
- Tokens: delete the key from `modules/secrets.yaml` only after removing the name from `additionalTokens` and deploying delphi, in that order. Rotate `A2A_PAIR_TOKEN_HOODY` if the env file leaked.
- Librarian side: revert the `peerName` commit and switch both hosts.

## Vera and clanker

Both are rows in `scripts/task/a2a-peers.toml` with `planned = true` and an empty url; the probe skips them until a worker runs there.

- clanker (Instabox) suspends after 30 idle minutes. A handoff wakes it with `scripts/task/instabox.sh wake clanker`, which is ungated by design (`scripts/task/instabox.sh:610`). `scripts/task/a2a-wake-send.sh <name> <url> <envelope-file>` does wake, then one card check, then the send. Its budget: one `curl --max-time 5` with curl's own `--retry 5 --retry-delay 2`, so six attempts and about 40 s at most, no sleep and no loop in the script. Exit codes: 3 wake failed, 4 card never answered, 5 send refused. Token in `A2A_SEND_TOKEN`. Fixture: `checks:a2a-wake-send:test`.
- vera answers directly on the tailnet at 100.114.16.46. The credential plane (rbw through lumi) stays on ssh. Only coding tasks move to A2A, and the worker there follows `scripts/a2a-worker/install.sh`.
- lumi gets no worker (961 MiB). The lumi devin lane and the vera free-pi lane stay manual tmux lanes.

## Unverified

- Hoody firewall passing tailnet traffic to port 9900, systemd as init, and `freebuff` installed for user `a2a`.
- stdin passthrough of `task hoody:ssh`, and the xs poster under the `/opt` layout against the live shim.
- A real handoff end to end: freebuff pane delivery timing and the xs result turn.
- A live wake of clanker and the worker on vera or clanker (none installed).
- `nix eval` of `modules/user/ai/a2a-worker.nix` and the flake checks (no nix in the build sandbox).
