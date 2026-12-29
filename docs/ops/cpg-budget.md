# cpg budget ledger and packet discipline

Two scripts keep chatplayground (cpg) spend visible and answers disciplined:
`scripts/task/cpg-ledger.sh` (read the pool, attribute spend, reserve quota) and
`scripts/task/cpg-packet.sh` (one bounded packet, dry run first, verdict
logged). Neither script changes auth, timers, the image queue or gateway state.

Truth: `scripts/task/cpg-ledger.sh`, `scripts/task/cpg-packet.sh`,
`scripts/task/cpg-review.sh`, `.agents/skills/cpg/SKILL.md`.

## Budget facts

| Lane | Daily quota | Reset | Unit |
| :--- | ---: | :--- | :--- |
| prompts | 350 queries | pool `periodEnd` (00:00 UTC) | one call moves `dailyQueries.used` by ~7 |
| images | 100 images | 00:00 UTC | one generation = 1 |

`cpg usage --json` is the authority. `unlimitedQueries: true` and
`remaining: "unlimited"` do not raise the per-day numbers; the ledger script
reads `entitlement.limits.imagesPerDay` and `usage.dailyQueries.limit` instead.
The ledger script only ever calls `cpg usage --json`; it never calls `cpg chat`
or `cpg image`, and it spends no credits.

## Ledger

Append-only JSONL at
`${CPG_LEDGER_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/cpg-budget}/ledger.jsonl`.

- `spend` row: `ts`, `day` (UTC), `resource` (`prompt` or `image`), `requester`
  (`matt`, `claude` or `quill`), `purpose`, `units`, `model`, `packet`, `chars`.
- `verdict` row: `ts`, `day`, `packet`, `requester`, `purpose`, `verdict`
  (`used`, `ignored` or `wrong`), `note`.

One packet earns one verdict. A verdict for an unknown packet, or a second
verdict for the same packet, is refused (exit 4).

```bash
bash scripts/task/cpg-ledger.sh read                 # pool counters + today's attribution
bash scripts/task/cpg-ledger.sh read --json          # machine form
bash scripts/task/cpg-ledger.sh ledger --day 2026-12-28 --json   # ledger only, no network
bash scripts/task/cpg-ledger.sh record --requester Claude \
  --purpose "adversarial review of cpg-budget.md" --kind prompt \
  --units 7 --model claude-haiku-5-5 --packet pkt-... --chars 8120
bash scripts/task/cpg-ledger.sh verdict pkt-... used --note "kept in PR"
```

## Reserve rules

`reserve` refuses a batch that the day cannot pay for, holds a reserve back for
later slots, and releases it near reset so leftover quota is not lost.

```
allow = min(remaining - held_reserve, floor(remaining / slots))
```

- `held_reserve` is `PROMPT_RESERVE_UNITS` (default 7 = one prompt call) or
  `IMAGE_RESERVE_UNITS` (default 10 images) outside the final window.
- Final window: `FINAL_WINDOW_MIN` (default 240) minutes before the pool's
  `periodEnd`; there `held_reserve` is 0, so the last slot can spend what is
  left instead of letting it expire.
- `--slots N` divides the remaining quota across the slots still to run. For
  the four image slots 01:10 / 07:00 / 13:20 / 21:20, pass the number of slots
  left (4, 3, 2, 1).
- `--want N` is the batch size in quota units (prompt: ~7 per call; image: 1
  per plate). `want > allow` exits 6 before any unit is spent.
- The prompt reserve defaults to one call, so an early batch leaves one call of
  headroom instead of draining the day mid-batch.

```bash
bash scripts/task/cpg-ledger.sh reserve --kind prompt --want 7 --requester Matt
bash scripts/task/cpg-ledger.sh reserve --kind image  --want 25 --slots 4 --json
```

## Packet discipline

`cpg-packet.sh` enforces the rules in `.agents/skills/cpg/references/packet.md`:

- packet is at most `MAX` characters (default 15000); over the cap is a refusal,
  never a silent cut;
- material is passed with `--material TEXT` or `--material-file FILE` (regular
  file only) and placed inside the prompt argument; `-`, `/dev/stdin` and piped
  stdin are refused, and `--send` closes stdin;
- one question, one answer: the question must contain exactly one `?`, at its
  end;
- output is bounded: the packet states `--max-lines` (default 12) and
  `--max-chars` (default 2000); a longer reply is saved whole under
  `$CPG_LEDGER_DIR/packets/<id>.reply.txt` and only an excerpt is printed;
- dry run is the default: without `--send` nothing is called and nothing is
  logged;
- `--send` checks the reserve gate for one call, calls the model with a fresh
  session, measures the query delta around the call, records a `spend` row with
  requester, purpose, model and packet id, and keeps the packet and reply.

```bash
# dry run: prints the packet, sends nothing
bash scripts/task/cpg-packet.sh send --requester Quill --purpose "naming" \
  --question "Which name is clearer for this script?" \
  --material-file /tmp/candidates.txt

# actual send (costs ~7 queries)
bash scripts/task/cpg-packet.sh send --send --requester Quill --purpose "naming" \
  --question "Which name is clearer for this script?" \
  --material-file /tmp/candidates.txt

# log what the requester did with the answer
bash scripts/task/cpg-packet.sh verdict pkt-... used
```

Requester is one of `Matt`, `Claude`, `Quill` (case-insensitive; stored
lowercase). Purpose is a short non-empty string; keep it the same across a batch
so the day's report groups by intent.

## Exit codes

Both scripts: `0` ok · `1` call or ledger write failed · `2` bad input, empty
packet or over cap · `3` usage unreadable · `4` unknown packet or duplicate
verdict · `6` reserve cannot cover the requested batch.

## Verify without spending

```bash
bash -n scripts/task/cpg-ledger.sh scripts/task/cpg-packet.sh
# read real counters (read-only):
bash scripts/task/cpg-ledger.sh read --json | jq '{prompts, images}'
# validate a packet without sending:
bash scripts/task/cpg-packet.sh check --requester Matt --purpose smoke \
  --question "Is this packet valid?" --material "example material"
```

Hermetic test seam: set `CPG_USAGE_FILE` to a saved `cpg usage --json` body and
`CPG_LEDGER_DIR` to a temporary directory; `cpg-ledger.sh` and `cpg-packet.sh`
never touch the pool counters in that mode. `CPG_NOW_EPOCH` overrides the clock
for reserve-window tests.

## Boundaries

- Do not spend from this lane: no `--send` in a test, no `cpg image`.
- Do not change the auth timer, the session runbook or the image slot queue;
  those are separate lanes (`cpg-session-touch*`, `references/reauth.md`,
  `hosts/frieren/infra-stack.nix`).
- Keep this file and the packet reference as procedure; skill body changes live
  in `.agents/skills/cpg/SKILL.md` and are owned elsewhere.
