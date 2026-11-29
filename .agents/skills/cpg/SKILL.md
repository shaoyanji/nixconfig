---
name: cpg
description: "chatplayground through one client, four lanes: one prompt to another model, one image, a four-lane graded round, or a whole picture book — and the two budgets they draw on."
version: 3.0.2
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
platforms: [linux, macos]
metadata:
  hermes:
    tags: [ai, chatplayground, images, advice, sampling, storybook, budget]
    related_skills: [jevdecide, image-generate]
---

# cpg — one client, four lanes, two budgets

`cpg` is the fleet's chatplayground client (`modules/user/ai/hermes-user.nix`):
one call, one answer, no server and no daemon. It is a CLI call, not a provider:
the endpoint takes one message of at most 15,000 characters and refuses history,
while a hermes turn's prompt plus tool schemas is ~29,000, so `--provider
chatplayground` always falls through.

| Budget | Number | Read |
| :--- | :--- | :--- |
| prompts | 350/day, 4 concurrent compare slots | `cpg usage --json \| jq .usage.dailyQueries` |
| images | 100/day, reset 00:00 UTC | `entitlement.limits.imagesPerDay` − `usage.images.used` |

`unlimitedQueries: true` and `usage.images.remaining: "unlimited"` are the plan's
name, not the day; `cpg usage` is the authority, the catalog is not.

## Before any lane: session and counter

```bash
cpg status --json | jq -e '.authenticated'
cpg usage  --json | jq '{prompts: .usage.dailyQueries, images: .usage.images}'
cpg refresh     # prints "Successfully refreshed Clerk token!" on success
```

The session token lives 60 s, minted from `__client` in
`~/.chatplayground/auth.json` (0600). The hourly `chatplayground-refresh` timer
keeps a live session warm and cannot resurrect a dead one. A 401 or `Sign in to
continue` is `cpg refresh` once, retry once; only a failed refresh needs
`chatplayground-go login`.

## Re-auth when the session is dead (measured 2026-11-29, frieren then delphi)

A dead session means clerk answers 401 to the touch, the mint and `cpg usage` —
the keepalive cannot resurrect it, and neither can `cpg refresh`. `chatplayground-go
login` is not required: its stealth runner is Windows-only and absent here, and
the harvest below is what the login does anyway. The account password is in sops
(`apikeys.yaml` `CHATPLAYGROUND.PASSWORD`); never print it.

1. `nix shell nixpkgs#chromium` is unnecessary — `agent-browser` (full AI tier)
   is enough. `agent-browser open https://web.chatplayground.ai`.
2. Sign in with the email (`jisifu@gmail.com`) and the sops password. If it ever
   fails, the reset lane needs no credential: `Forgot password?` → clerk emails
   a six-digit code whose subject IS the code → `himalaya envelope list -a
   jisifu -s 2` reads it → set a new password (24 random chars) and store it
   with `sops set …apikeys.yaml '["CHATPLAYGROUND"]' '{"PASSWORD": "…"}'`.
3. Signed in, harvest the durable cookie. `__client` is not on the page domain —
   `agent-browser open https://clerk.chatplayground.ai/v1/client`, then
   `agent-browser cookies get`: take `__client` (518 chars) and `__client_uat`.
   The session id is the `sid` claim of the `__session` JWT (or the
   `clerk_active_context` cookie on the page domain, `sess_…`). That cookie
   carries a trailing colon: strip it, or the mint below answers 404.
4. Prove the mint: POST `…/v1/client/sessions/<sid>/tokens`, body `{}`, header
   `Cookie: __client=<cc>; __client_uat=<uat>` — 200 with a `jwt` means the
   session is real; a 404 is the trailing colon, not a dead session. The
   `__session` browser cookie alone does NOT mint: it is itself the 60 s token
   and expires mid-harvest (measured).
5. Write `~/.chatplayground/auth.json` (0600): `{sessionId, clientCookie,
   sessionCookie: <jwt>, token: <jwt>, updatedAt: <ms epoch>, user: {sub}}`.
   `cpg status --json` must read `authenticated: true` and `cpg usage --json`
   must answer the counters; status-true with usage-401 is not yet a verdict —
   one `cpg refresh` settles it (delphi's mint was 200 while usage waited).
6. `agent-browser close`. Delete every scratch file that touched the cookie or
   password; none of them belongs in /tmp longer than the harvest.

Trap measured the same day: `chatplayground-go login --help` treats `--help` as
a literal token and overwrites `token`/`sessionCookie` with it — never probe
this CLI's login with flags.

## Lane 1 — text: one prompt, one answer

For an answer you will read once: a review, a second opinion, a draft you can check.

```bash
cpg chat -m gpt-6-luna -s advice-nix "A NixOS module sets services.foo.enable = true
but the unit starts before network-online.target. What breaks first?"
```

- `-s NAME` is a server-side thread mirrored to `~/.chatplayground/sessions/NAME.json`
  (0600); reuse a name to continue. Output is ANSI-coloured — strip it with
  `| sed -e $'s/\x1b\[[0-9;]*m//g'`; without a TTY a one-shot writes bare text.
- **The material goes in the prompt, not on stdin.** Piped stdin is read only
  when no prompt argument is given, so `git diff | cpg "review this"` sends the
  instruction alone. Inline it: `cpg -m deepseek-v4.1-flash "Review this diff for
  bugs. Ten lines max, no preamble. $(git diff)"`.
- **15,000 characters is a wall, not a target**: the model reads no file, fetches
  no URL or runs no command. Summarise or split, never truncate silently.
- **Pick a different vendor from the model you are running on.** `premium_only` is
  a global flag: 10 of 11 premium ids answer `403 only available to active
  subscribers` on the lifetime pool, `gemini-3.8-flash` the exception. Exercised:
  `gpt-6-luna`, `claude-haiku-5-5`, `deepseek-v4.1-flash`, `kimi-k2.6`,
  `qwen3.7-plus`, `glm-5.3-flash`, `grok-4.7`.

**The agent owns facts, the lane owns voice.** A path, a version, a count — the
agent verifies it; the lane gets "write this" and the shape you will consume.
`scripts/task/cpg-review.sh` (`task agents:review:*`) wraps the six lanes that
earn a prompt (`gate`, `plate`, `plan`, `schema`, `adversary`, `draft`); `DRY=1`
prints the packet, refusing past 15,000 rather than truncating.

## Lane 2 — image: one call, one PNG

```bash
cpg image --json -o "$HOME/Pictures/cpg/icon.png" \
  "a flat red panda icon, 2px outline, white background, 1024x1024"
```

Returns `{id,url,prompt,model,size,path}`; a failure prints a JSON `error` and
exits 1, so a script branches on status. 1024² takes 13–16 s.

- Omit `-m`: the CLI resolves the first free image model from the live catalog,
  and a retired id is `400 The model is not supported` (`gpt-image-2` answers
  that). Re-read it with `cpg models --json | jq -r '.[] | select(.group ==
  "image") | .id'`. Sizes: `1024x1024` (default), `1536x1024`, `1024x1536`, `auto`.
- **`-o` is the only way to get a file**: the URL is session-gated and a bare
  fetch answers 401. `~/Pictures/cpg/` for anything a human will look at — a
  platform send takes a path — and `/tmp` for an image that is only input.
- **Spend generations only on what a model can do.** Crop, resize, grade and
  overlay locally; one composed prompt beats three variations, and a re-roll needs
  a named defect ("the cube is off-centre"), never a better idea.
- Pace a batch at **one plate per ~195 s (~18/h) from the first plate**:
  26 plates in 30 minutes answered `RATE_LIMITED` with 74 images unspent, and
  on the eastern-mythic 100 batch (2026-11-29) the tripped bucket stayed shut
  ~52 minutes — probes at +30 and +40 min still 429 with a static
  `retryAfterMs: 600000` (a floor hint, not a countdown) — while the 195 s
  cadence then flowed without another 429. The burst bucket is not in the
  payload — a 429 with images left is that bucket, not the day.
- Not editing (chat `-i` is vision input), not typographic, not reproducible: the
  same prompt returns different pixels, so a diff means nothing.

An asset for a site is unfinished when the PNG exists: upload to Cloudinary
(`scripts/task/cloudinary.sh`), rebuild the manifest (`task images:publish`),
deploy the pages (`scripts/task/pages-deploy.sh` through
`scripts/task/wrangler.sh`). A committed PNG is bytes nobody can resize; a
hand-edited manifest is overwritten by the next publish.

## Lane 3 — speculate: four lanes, one graded winner

`.agents/skills/cpg/scripts/speculate.sh` asks N cheap models the same question
in parallel, has Jev pick, and prints one answer, so context goes to the winner
instead of four drafts.

```bash
.agents/skills/cpg/scripts/speculate.sh \
  "In two sentences: when should a NixOS module use mkDefault instead of mkForce?"
# → the winning answer, nothing else
# stderr: speculate: 4 lanes, Jev chose c0 (gpt-6-luna) p=0.94 m=0.88 [selected]
```

- `--json` → `{question,candidates,decision,winner:{label,model,text}}`; `--all`
  adds every lane plus `chosen`, for a close verdict the reader wants to revisit.
- **A lane has no tools**: no filesystem, clock, repo or memory. `--context FILE`
  prepends the packet, which is its whole world — under 1,500 characters, facts
  only, the date and host when the question turns on them, what it cannot see.
- **The ledger answers "which model writes this?"** Every round appends to
  `~/.local/state/cpg-speculate/winners.jsonl` (`--ledger PATH`, `--no-ledger`):
  `jq -r '[.label,.winner_model,.probability,.status]|@tsv' … | sort | uniq -c | sort -rn`.
- Jev grading is a Typesafe call of ~1 s over the candidates (2,000 characters
  each); `needs_review` is a draft signal, not a veto — read `p=`/`m=` first.
- Default lanes `gpt-6-luna`, `mimo-v2.6-pro`, `gemini-3.8-flash-l`,
  `deepseek-v4-pro` — different vendors on purpose; a lane that 403s or times out
  is dropped and the round continues. Rounds are the unit: 350/day ÷ 4 = 87,
  ~75/h, and twelve exhaust the ten-minute window.
- Run one where a confident wrong answer is expensive (a trade-off, a diagnosis
  with several causes, naming) — not for tools, files, or a long document.

## Lane 4 — book: the image allowance, paced and resumable

`.agents/skills/cpg/scripts/storybook.py` spends generations on a book directory
that holds a manifest, one at a time, with a ledger so a killed run resumes. The
manifest, the `--min-interval` pacing, the `flock` on the detached printer, the
publish steps and the plate-not-ledger resume rule are in
`references/storybook.md`.

Plan the day, not the artefact — 100 generations, no carry-over — and describe
characters in the `style` block: every generation is stateless, and a wrong style
block is in all 84 plates the allowance cannot redo. Three images of one scene
before any bulk run, then view the first four spreads for character drift, text
baked into the art, and no room for the prose.

## The loop: a validated command per turn

`scripts/task/cpg-loop.sh` (`task agents:loop:run`) makes these models an
executor: one command per turn in one YAML contract, refused against a deny list
(delete, push, service restart, decrypt, sudo, a pipe into a shell), run under
`timeout` in a scratch directory — inside `bwrap` when installed — with exit
status and output tail fed to the next turn.
```bash
task agents:loop:run GOAL=/tmp/goal.md STEPS=6 VERIFY='test -s out.txt'
task agents:loop:run GOAL=/tmp/goal.md DRY=1               # first packet, no cost
bash scripts/task/cpg-loop.sh --check-command 'rm -rf /'   # deny list, no cost
```

`stop: true` is a request, not a result: the run exits 0 only when `VERIFY=`
exits 0, and 4 with the goal unverified. One answered call costs ~7 of the 350
queries and exits 6 rather than begin a turn the counter cannot pay for; ledger
and actions land in `~/.cache/cpg-loop/<goal-slug>/` beside a run lock. A
scheduled goal is a deploy (`services.agentScheduler.jobs`, `frieren-offload`);
until it earns a job, run it in a `tmux` session.

## Ask for YAML in a shape you name

`scripts/task/llm-yaml.sh` cleans the reply (fence lines, a leading "here it is"
sentence, CRLF, a wrapping backtick) and parses it, with `--map` rejecting a bare
scalar. A `schema` or `adversary` answer that does not parse, or parses into the
wrong shape, exits 1: the shape is the contract, so "it looked right" is not a
result. The reply is text and `jev-decide` reads text, so one model can write and
the classifier can score it — criteria about the *answer* (`actionable`, `hedged`,
`off_topic`), and a low probability means "read it yourself".

## When it fails, by lane

| Symptom | Cause | Move |
| :--- | :--- | :--- |
| `401`, `UNAUTHENTICATED`, `Sign in to continue` | 60 s session died | `cpg refresh`, retry once; then browser login |
| `522` / timeout on every call | `app.chatplayground.ai` is retired | the build, not the account |
| `400 … The model is not supported` | the id was retired | re-read `cpg models --json`; never retry the id |
| `429`, `remaining` above zero | burst bucket or the ten-minute window | back off 60 s, 120 s, 240 s; a fourth is a spent window |
| `429 … daily limit of 100` | the day's images are gone | `cpg usage` says when it resets; there is no queue |
| `Message cannot exceed 15,000 characters` | prompt too large | shrink or split; do not retry |
| `403 only available to active subscribers` | a premium-only id | pick a free one |

A spent allowance answers `429 … reached your daily limit`; an unreachable host
answers `lookup … no such host`. Do not plan a DNS outage as tomorrow's budget.

## Use it for, and not for

For: a 60/40 design choice, adversarial review of your own diff, naming and
wording, one image or a book, a diagnosis differential, a shape to fill.

Not for: anything needing tools, the filesystem, the web or live host state;
secrets, tokens, private mail or personal data (the prompt reaches a third-party
web chat); a task you can do, or an answer already in this repo; authorization — a
second model agreeing is not permission.

Related: `jevdecide` (grader and router), `image-generate` (local Qwen when the
allowance is spent), `tmux` (a run that outlives the shell).

Truth: `scripts/task/images-check.sh`, `taskfiles/images.yml` — the publish lane; this page is the procedure.
