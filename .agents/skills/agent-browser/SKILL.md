---
name: agent-browser
description: "Headless Chrome automation via agent-browser CLI."
version: 0.2.1
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: [browser, chrome, automation, agent-browser, llm-agents]
    related_skills: ['nix-eval', 'agent-browser']
---

# `agent-browser` — headless browser automation for agents

Rust CLI over headless Chrome built for AI agents. Instead of CSS selectors,
it takes accessibility-tree **snapshots** and addresses elements by stable
refs (`e1`, `e2`, ...), producing compact text output that minimizes context
usage. Default is headless; switch to headed for debugging.

## 1. Getting the binary (it is usually NOT installed)

The package is `pkgs.llm-agents.agent-browser` from numtide's llm-agents.nix,
and it is installed only on the `full` AI tier (`modules/user/ai/default.nix`) —
its closure carries its own Chromium (~700 MiB), which is why light hosts leave
it out. Absence is not a blocker: the flake is prebuilt on `cache.numtide.com`,
so a cold `nix shell` is ~17 s and a warm one is instant.

```bash
nix shell --option builders "" github:numtide/llm-agents.nix#agent-browser \
  -c agent-browser open https://example.com
```

Inside this repo the same flake is an input (`flake.nix` → `llm-agents`, wired
as the `pkgs.llm-agents` overlay in `flake/module-sets.nix`), but the output set
is `packages.{artifacts,cli,servers,sites}` — there is no passthrough, so an
ad-hoc run still goes through `github:`. On a `full`-tier host it is simply
`agent-browser` on PATH.

`--option builders ""` keeps the invocation off nixbuild.net: a cache hit costs
nothing, a compile would bill the free tier.

### Offloading browser work from lumi

Do not install or run this browser on lumi. Use clanker's batch session surface:

```bash
task clanker:browser -- tests/clanker-browser/session.sh --wait
```

The task uploads one POSIX shell script, starts clanker's pinned Alpine
container with the browser-dedicated `/data/browser-overlay`, enters the root
flake's pinned numtide package with `nix shell
github:numtide/llm-agents.nix/<locked-rev>#agent-browser`, and runs the whole
browser session there. Chromium, its runtime memory, its crashpad processes and
its Nix store growth stay on clanker; lumi only uploads the script, polls the
job, and downloads `$CLANKER_OUT` into `.clanker-out/<job>/out`.

Write the entire open → act → snapshot/evaluate → capture → close sequence in
that one script. The runner mounts `/browser` as a 256 MiB tmpfs and sets
`HOME`, `XDG_CACHE_HOME` and `TMPDIR` inside it, so Chromium's default profile,
cache and temporary files disappear when the container exits. The persistent
`/job/tmp` bind is still present for ordinary job scratch, but it is not the
browser temp directory; do not override those three environment variables in a
session script. `tests/clanker-browser/session.sh` is the canonical proof: it
fills and clicks a deterministic local HTML form, verifies the DOM mutation,
and writes snapshot text plus a PNG screenshot. Scripts run under Alpine
`/bin/sh`; write POSIX shell, not bash-only shell, and put result files under
`$CLANKER_OUT`.

The container has two browser-specific traps. `task clanker:browser` handles
fontconfig and shared memory; the session script still owns the browser launch
flags:

- Alpine has no `/etc/fonts/fonts.conf`. Without `FONTCONFIG_FILE`, Nix
  Chromium aborts in Skia/fontconfig and `agent-browser open` degenerates into
  a 25-second load timeout followed by `CDP connection closed`. The runner
  selects the `fonts.conf` shipped in the Nix closure after `nix shell` has
  materialized it.
- The container runs as root, so Chromium needs `--no-sandbox`; that
  deliberately disables Chromium's own sandbox inside the ephemeral container.
  Treat the container as the exposure boundary and do not put high-value
  browser profiles or secrets there. Pass only `--args '--no-sandbox'` on the
  opening command as the proof script does. The container runs with
  `--shm-size=512m`; do not pass `--disable-dev-shm-usage`, because that moves
  Chromium shared-memory backing files out of `/dev/shm` and into persistent
  job `/tmp`.

The browser overlay is deliberately separate from `/data/nix-overlay`, the
trusted closure-build cache. Container jobs serialize on a per-overlay host
`flock`, so parallel jobs queue rather than sharing one overlayfs upper/work
pair. This isolation is not a sandbox escape proof — docker access is already
root-equivalent on clanker — but it prevents the normal browser lane from
writing the store cache later imported into lumi.

Measured proof on 2026-11-28, job `20261128T215756-ef2422`: `agent-browser
0.45.0` opened `file:///job/out/proof.html` with rc 0, waited for `#name`,
filled `clanker-proof`, clicked `#go`, evaluated `"Hello clanker-proof"`, and
saved an 8,717-byte PNG with the correct `89504e47` signature. The cold
browser-dedicated overlay grew to 526 MiB, the persistent job `/tmp` contained
no browser profile or Chromium backing files after exit, and no container
`agent-browser` or `/nix/store` Chromium process remained on clanker. During
the run lumi only waited on the API and downloaded the artifacts.

`scripts/task/clanker-browser.sh` is the older per-command adapter. It is kept
for legacy callers, but it assumes a browser already installed on clanker and
leaves browser processes/state outside the overlay container. New work should
use `task clanker:browser` instead.

### Authenticated pages (basic auth)

The clanker browser lane is for public pages or deliberately low-value,
short-lived test credentials. Do not put high-value cookies, bearer tokens or
basic-auth passwords in the uploaded session script or in `--headers` argv:
argv is visible while the process runs, and job scripts/logs are operator-only
but deliberately retained as audit state. If a page needs a real credential,
use a narrower authenticated API lane instead of a browser.

For a disposable test credential on a non-clanker host, Chrome drops credentials
embedded in a URL, so the header has to be supplied explicitly and scoped to
that origin for the session. That mechanism is named here only to explain the
boundary; it is not approval to place production secrets in command arguments.

### When `open` appears to hang

Observed 2026-10-30: on some runs `open` spawns the wrapped chromium and then
sits with no output for minutes. Bound every call (`timeout 60 agent-browser
open …`), and clear the daemon between attempts because a stale one makes the
next launch queue behind it. A plain `agent-browser open https://example.com` is
the control that separates "the tool is wedged" from "that site is slow".

### Clearing the daemon: `-x`, never `-f`

`pkill -f agent-browser` kills the calling script. `-f` matches the whole
command line, and a wrapper script that names the tool — in an `ab() { …
agent-browser "$@"; }` helper, a `pkill` line, even a comment-free variable
assignment — carries that string in its own `/proc/<pid>/cmdline`, so `pkill`
selects its own parent. The whole run then exits 0 with no output, which reads
exactly like "the tool produced nothing". Two consecutive browser sweeps were
lost this way on 2026-11-20 before the cause was obvious.

```bash
pkill -x agent-browser   # matches the process NAME only, so a shell is never a target
```

Verified 2026-11-20: run from a script whose body contains the literal string,
`pkill -x` returned 1 (no daemon up) and the shell printed its next line. Note
`-x` stops the Rust CLI but not its chromium children — `close` is the clean
shutdown; `pkill -x chromium` is the blunt one.

### Downloads: a PDF link is two traps, not one

Verified 2026-11-20 against the CV links on `matt.bountystash.com` (headless
Chrome 157):

- The primitive is `agent-browser download <sel> <path>` — 34,886 B saved in
  0 s. Set `--download-path <dir>` (or `AGENT_BROWSER_DOWNLOAD_PATH`) as well: a
  bare `click` on a download link saves into `~/Downloads` under the server's
  filename, which looks like a timeout to any checker watching its own path.
- `open <pdf-url>` is the real hang. Headless Chrome has no PDF viewer, so the
  tab is blank — empty `document.title`, `bodyLength 0`, zero embeds — and a
  `snapshot` or `wait` after it has nothing to settle on. Never judge a PDF by
  navigating to it.
- The save happens only because the anchor carries `download=""`: Cloudflare
  Pages serves `Content-Type: application/pdf` with no `Content-Disposition`, so
the URL on its own displays rather than downloads. A link that loses its
`download` attribute still answers 200 and still looks fine to a link checker.

```bash
agent-browser --download-path /tmp/dl open https://host/page
agent-browser download 'a[download][href="cv.pdf"]' /tmp/dl/cv.pdf
head -c 4 /tmp/dl/cv.pdf        # %PDF, not an HTML error page
```

`scripts/task/cv-links-check.sh [base-url]` is that loop over the live site:
headers, a click per anchor, a `%PDF` magic byte test, `pdfinfo`, and a sha256
comparison against a built artifact (`ARTIFACT=/tmp/matt-site`).

## 2. Core loop (snapshot → act by ref)

```bash
agent-browser open https://example.com       # launch + navigate
agent-browser snapshot                        # a11y snapshot with element refs
agent-browser click @e12                      # act on a ref from the snapshot
agent-browser fill @e4 "search terms"         # type into a field
agent-browser screenshot /tmp/shot.png        # visual evidence
agent-browser get text @e7                    # read element text
agent-browser close
```

Headed for debugging: `agent-browser open --headed <url>`.

## 3. Agent patterns

- Always `snapshot` immediately after navigation or actions — refs are
  stable within a snapshot generation and re-printed on change.
- Prefer `get text` over screenshots for data; use screenshots only when
  layout/visuals matter (then read them with a vision-capable model).
- For PDFs found while browsing, hand off to `pdfvision --remote`.
- Persist a browse session's findings into `ai-memory` when the task is
  research-shaped.
- When a site blocks automation or needs login, prefer `extract` from
  `parallel-cli` (clean markdown, no browser) before fighting the browser.
- **Google account sign-in refuses headless, not automation as such.** Verified
  2026-11-15 with 0.43.0 on aarch64: `chromium --headless=new` gets as far as the
  email field and then answers `Couldn't sign you in — This browser or app may not
  be secure`; a desktop user-agent changes nothing. The same Chromium binary under
  `xvfb-run` is accepted, driven by CDP over `node`'s built-in `WebSocket`
  (`--remote-debugging-port`, then `Runtime.evaluate` + `Input.insertText`).
  `agent-browser` exposes no `--user-data-dir`, so anything needing a persistent
  login profile has to launch Chromium directly.

Truth: `modules/user/ai/default.nix` — what installs the CLI; this page is the procedure.
