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

## Security boundary

A holder of a worker bearer token gets agent-level execution on the worker host as the worker user. The worker process itself runs no caller-chosen command: request fields pass strict patterns and reach `git`, `launch.sh` and the xs poster as argv lists. But the point of the product is that the brief is read by a coding agent started with `--trust-agents`, and that agent can run commands, read that user's files and credentials, and post xs turns with the worker's xs token. So the token is a shell-equivalent credential for the worker user. Treat it that way: tailnet-only bind, a dedicated unprivileged user, repos that hold nothing secret, and a token that is rotated if it leaks.

Mitigations in the worker, none of which is a sandbox:

- The brief is written to a 0600 file after control characters (ESC, CR, other C0 and C1 codes) are stripped. The pane receives one line, sent as a bracketed paste, that names the file. A brief cannot submit extra lines or inject terminal sequences into the TUI.
- A caller can name any ref in an allowlisted repo as `base`, including unmerged branches.
- The tmux server keeps the environment of its first launch, including `AGENT_TURNS_TOKEN`, until it restarts, so a rotated xs token reaches new tasks only after `tmux kill-server` for the `a2a` user.

The bearer `A2A_PAIR_TOKEN_HOODY` is the one in the shared Hermes env blob on delphi and frieren, so every Hermes agent turn there can call the worker. Phase 1 protects the librarians from hoody, not hoody from the librarians' agents.

## Worker behavior notes

- Task states: a new subject is stored as submitted (`state=launching`) and finalized to working once the agent is started, or to failed. A duplicate that arrives during the launch gets the submitted ack with the same task id. A failed subject can be retried; its worktree and branch are removed on failure, and a retry after a crash reuses a leftover worktree. A record left launching by a crash is marked failed at the next start.
- Launches in one lane run one after the other, so two first tasks in a lane cannot both create the tmux session.
- `GetTask` never leaves working. Completion arrives only as an xs turn through `report.sh`.
- A repeated subject returns the first task's ack even if the second envelope differs in repo, base or brief.
- `A2A_WORKER_LANES` set to a list with no valid lane name stops the worker at start. Invalid entries in a list that also has valid ones are dropped.

Why a purpose-built worker and not a locked-down Hermes: Hermes has no per-peer toolsets, an inbound turn is an LLM turn (nondeterministic ack, provider secrets, 3 GiB of RAM on hoody), and the client needs only a card GET and `SendMessage`. The worker holds one A2A bearer token and its own xs token.

## Probe scorecard

`task agents:a2a:probe PEER=<name> [FORMAT=json|toon] [HANDOFF=1]` prints one row per peer. Checks:

- `card`: 200 with a name and an interface url.
- `bad_token`: 401 or 403, never 200.
- `ping`: 200 under 5 s with a parseable JSON-RPC body that has `result` and no `error`. HTML or an empty 200 fails.
- `offline_fast`: the peer's own host on closed port 1 fails or answers non-200 within 10 s, one attempt per peer.
- Workers, `handoff`: with `HANDOFF=1` and a `probe_repo` in `scripts/task/a2a-peers.toml`, a valid envelope for that repo is acked with state working or submitted and an xs link. This starts a real coding agent on the worker, so use a throwaway repo. A refused or failed task fails the check.
- Workers, `dedupe`: the same envelope sent again must return the same task id and ack, not a refusal. From outside, the probe cannot see whether a second agent started; the worker fixture checks that.
- Workers, `envelope_guard`: the card advertises exactly one skill, and a message with no envelope gets a failed task or an error, never working. It guards the envelope check. It does not show that the worker cannot run commands (see "Security boundary").

Without `HANDOFF=1` or without `probe_repo`, `handoff` and `dedupe` are SKIP with the reason in `reasons`. Score is passes over applicable checks; SKIP does not count. Exit 0 all pass, 1 a FAIL, 2 cannot run.

Example row (format only):

```json
{"peer":"hoody-twin","role":"worker","card":"PASS","bad_token":"PASS","ping":"PASS","ping_ms":42,"offline_fast":"PASS","dedupe":"SKIP","handoff":"SKIP","envelope_guard":"PASS","score":"5/5","reasons":"dedupe=starts a real agent (pass --handoff); handoff=starts a real agent (pass --handoff)"}
```

The row is flat: one key per check plus `score` and `reasons`. Pass looks like every applicable check PASS and exit 0. A `5/5` row without `--handoff` says the worker answers, authenticates and refuses junk. It does not say a handoff works; run it once with `HANDOFF=1` for that. Launch behavior (one worktree, no second launch, cleanup after a failed launch) is covered by `checks:a2a-worker:test`.

## Operator steps

Order matters. Run them from delphi unless noted; never paste a token in chat or argv.

1. Create the xs token. `task infra:secrets:edit:secrets`, add key `agent-turns-token-hoody` with a fresh random value. Do not add the name to `services.agentTurns.additionalTokens` (`hosts/delphi/configuration.nix`, next to `agent-turns-token-vesper`) in the same change as anything else, and not before the encrypted key is committed: sops-nix fails activation for a key that does not exist. After the key is on the branch, the whole addition is one line: `"agent-turns-token-hoody"`. Then deploy delphi so the shim loads it.
2. Deliver the value to hoody over the tailnet with stdin, as in `docs/agent-turns.md`:
   `sops -d modules/secrets.yaml | yq -r '.["agent-turns-token-hoody"]' | task hoody:ssh -- 'umask 077; cat > /root/xs-token'`.
   `hoody:ssh` is documented to answer "permission denied" until 2027-01-01 (see its summary), so use the Hoody console if it does.
3. `A2A_PAIR_TOKEN_HOODY` already exists in the shared blob (commit `18416a72`). Read it from the rendered Hermes env on delphi and send it the same way, so hoody ends up holding `A2A_WORKER_TOKENS=librarian:<token>` and `AGENT_TURNS_TOKEN=<token>` in `/etc/a2a-worker/env` (root, mode 0600). `librarian` is the caller name the worker records.
4. On hoody, as root, from a nixconfig checkout: `bash scripts/a2a-worker/install.sh`, write the env file, then `systemctl daemon-reload && systemctl enable --now a2a-worker`. List the repos in `A2A_WORKER_REPOS` and their paths in `ReadWritePaths`, each with a `-` prefix (`ReadWritePaths=-/srv/repo`) so a missing path does not stop the unit.
5. Switch frieren and delphi so the `peerName` change applies. `hermes-env-sync` runs at activation; run `bash scripts/task/hermes-env-sync.sh` by hand if `~/.hermes/.env` still has a hoody entry, then restart the gateway.
6. `task agents:a2a:probe PEER=hoody-twin`. All applicable checks should PASS. Then add `probe_repo` (a throwaway repo in `A2A_WORKER_REPOS`) to the hoody row of `scripts/task/a2a-peers.toml` and run once with `HANDOFF=1`. That starts a real agent.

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
