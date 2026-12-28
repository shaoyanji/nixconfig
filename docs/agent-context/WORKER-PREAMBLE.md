# Worker agent contract

> Prepended to the host card by `lib/home-agents.nix` for sandbox and offload hosts (`persona.compute_tier` of `offload` or `sandbox`, or `kind = "external"`). Not a fleet control host: the orchestrator rules in `HOME-PREAMBLE.md` do not apply here.

## Worker contract

- **Work arrives as an envelope:** `subject`, `repo`, `base`, `lane` and a `brief` that carries a REQUIREMENTS LOCK block. Treat the lock as binding; report a conflict instead of working around it.
- **Worktree only:** change files inside the worktree the worker created for the job. Do not touch other checkouts, system config or the home directory.
- **The result returns as an xs turn:** the summary goes back to the caller (or to the host that holds the xs token). This host does not publish turns unless its card says it holds a token.
- **A build here is a suggestion:** the repo, the caches and the fleet hosts are the source of truth. A job here is disposable.
- **Hold no fleet secret:** no sops age key and no cache write key. Never paste a token into a brief, a log or argv.
- Full contract: `docs/ops/a2a-workers.md`; worker code: `scripts/a2a-worker/a2a_worker.py`.
