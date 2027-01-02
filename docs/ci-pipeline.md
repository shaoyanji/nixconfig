# CI pipeline

One workflow, `.github/workflows/nixcachix.yml`, builds the fleet on GitHub
runners and pushes to the `shaoyanji` cache. There is **no build matrix to
edit**: which hosts build is derived from `inventory.toml` on every push. A
second, build-free workflow (`.github/workflows/cv-links-live.yml`) checks the
published CV links in a browser on a schedule.

## What decides

`scripts/task/ci-affected-hosts.py` maps the changed paths to hosts, then to a
runner; the workflow dispatches one job per affected host. The script is the
whole step — dispatch input, strategy and `GITHUB_OUTPUT` — so
`task checks:ci:affected` proves what CI runs.

| Field in `inventory.toml` | Becomes                                                                |
| :------------------------ | :--------------------------------------------------------------------- |
| `arch`                    | runner OS: `x86_64-linux → ubuntu-latest`, `aarch64-linux → ubuntu-24.04-arm`, `aarch64-darwin → macos-latest` |
| `kind`                    | flake attribute: `nixosConfigurations.*`, `darwinConfigurations.*`, `homeConfigurations.*` |
| `ci = false`              | excluded (unfree NVIDIA on `stark`/`kellerbench`; `minyx`, whose expensive aarch64 closure is warmed only by deliberate dispatch) |
| `status = "preserved"`    | excluded (dormant hosts are not check targets)                          |

Path rules:

- Documentation and meta changes (`*.md`, `docs/`, `taskfiles/`) allocate **zero
  build** runners. The `hygiene` job is not in the matrix and runs anyway (advisory), so
  a doc-only push is still checked.
- `hosts/<host>/**` builds that host only, on its own architecture.
- Shared Nix (`modules/**`, `flake.lock`) anchors one host per runner shape
  `(kind, arch)` — `frieren` for x86_64 NixOS, `delphi` for aarch64, each
  standalone home config on its own — so a module fix cannot reach delphi with
  only frieren's graph proven. The manual dispatch input `shared_strategy`
  switches to `all` or `none`.

Commit-message overrides, checked before anything else: `[skip ci]` / `[ci skip]`
builds nothing, `[ci all]` builds every CI-eligible active host, `[ci h1,h2]`
builds the named hosts even if their inventory entry excludes them. The daily
lock-bump PR carries `[ci all]` (see Upstream breakage below).

## What it builds

Each affected host gets a closure build and a module-system gate. CI warms the
exact pushed GitHub ref so hosts request the same store paths; the gate uses
the checkout with submodules because it reads `modules/secrets`:

```bash
nix build -L "github:<owner>/<repo>/<sha>#<attr>"           # the closure
nix build -L .?submodules=1#hostChecks.<arch>.<host>        # the module-system gate
```

Manual dispatch with `drv_diagnostics` compares checkout and exact-ref
derivation paths. Normal builds skip those extra evaluations.

### Deploy refs: a host upgrades to what CI proved

A host's `system.autoUpgrade` follows `deploy-<host>`, not `main`. After every
`build-machines` leg has finished (the cachix post-job store scan included),
`publish-deploy-refs` reads each leg's conclusion from the run's jobs API
(legs are named `build-machines (<host>)`) and fast-forwards `deploy-<host>` to
the pushed commit for every NixOS host whose own leg is green. A red leg holds
its ref where it was and leaves the other hosts' refs free to move, so one
broken host never freezes the fleet and no host is handed a commit CI did not
build for it. A missing `CACHIX_AUTH_TOKEN` fails the job instead of advancing a
ref to an unwarmed closure. Refs are created on first use.

| Host | Follows | Notes |
| :--- | :--- | :--- |
| `delphi` | `deploy-delphi` | `max-jobs = 0`: a commit not yet cached fails closed instead of compiling on 2 OCPUs |
| `frieren` | `deploy-frieren` | 05:00 `nixos-upgrade`; the Sunday `fleet-warm-cache` still builds `main` for every host, as the early warning for hosts CI skips |

Any other host that gains `system.autoUpgrade` points it at `deploy-<host>`; the
ref already exists once that host has had a green leg. A host with `ci = false`
(`minyx`) only gets a ref after a deliberate `task dev:ci:trigger:minyx`.

A ref lags `main` when no commit since touched that host's build inputs, which is
correct, and when its leg is red, which is the point. See how far it lags:

```bash
git fetch origin && git log --oneline origin/deploy-frieren..origin/main -- hosts/frieren modules lib flake flake.lock
```

### Upstream breakage: where it stops

The daily `auto-upgrade-pins.yml` run opens one PR (`chore/auto-upgrade-pins`)
with a new `flake.lock`. Its commit and title carry `[ci all]`, so that PR builds
every CI-eligible active host instead of one anchor per runner shape: an upstream
break that only reaches `fern` or `poseidon` fails there, with
`::error title=<host> build failed::` and the first `error:` line in the job
summary. It does not auto-merge. The merge to main rebuilds the same trees from
cache and advances `deploy-<host>` for each green host, so a host that stays red
stays on its previous proven commit while the others move on.

Case on record (nixpkgs `a70507a5`, `linux_latest` = 7.4): evdi 1.15.1 cannot
build against 7.4 (`drm/drm_fb_helper.h` moved). Hosts that import
`profiles.dell-dock` and follow `linuxPackages_latest` (`fern`, `poseidon`) fail
on it; `frieren` pins 6.12 and `minyx` runs the Raspberry Pi vendor kernel, and
neither imports the dock. `modules/profiles/dell-dock.nix` applies the two
upstream commits (DisplayLink/evdi `67dfbede6f`, `51748043f3`, vendored in
`modules/config/patches/`) to evdi 1.15.1 on kernel 7.4 and later only. It drops
out by itself when nixpkgs moves evdi past 1.15.1; if the new release lacks the
fix, the build fails again and says so.

### The fleet gate, and why there are two shapes of it

`hostChecks.<arch>.<host>` is what CI builds: one host per attribute, built with
that host's own architecture, so the store path is shared with the host machine.

Two further outputs make "every active host" a flake attribute instead of a shell
loop (`flake/fleet-checks.nix`):

| Output | Shape | Use |
| :--- | :--- | :--- |
| `fleetHostChecks.<system>.<host>` | one host, built with **the evaluator's** pkgs | the nightly drift gate: one systemd unit per host, each its own nix process |
| `fleetChecks.<system>` | every active host as ONE derivation | CI and operators, where the runner has the headroom |

Membership is the compiled inventory (`status = "active"`, kind not `external`),
so no host list exists to rot. Because the artifact is a three-line echo and the
host's configuration is only *evaluated*, `fleetHostChecks.x86_64-linux.delphi`
builds on an x86_64 machine even though `delphi` is `aarch64-linux` — measured
8.35 s / 793 MiB, against `hostChecks.aarch64-linux.delphi`, which needs an ARM
builder for the same echo.

The aggregate is the tidier expression but it is **not** what runs nightly:
resolving that one derivation forces every host's config in a single evaluator —
measured 2026-10-24 at **5122.9 MiB for twelve hosts**, against 2358.9 MiB for the
same twelve dispatched one attribute at a time. That is the fleet-in-one-process
shape that got `nix flake check` SIGKILLed, so the nightly gate uses
`fleetHostChecks` under `--max-jobs 1`, one unit at a time.

The runner is configured with `experimental-features = nix-command flakes
pipe-operators`: the tree uses `|>`, and a runner without it cannot parse the
flake at all. That is why the prefix is set in `install-nix-action` rather than
in a host config.

One `hygiene` job (the `sops-drift` and `docs-budget` jobs folded together
2026-11-24 — one checkout and one Nix install instead of two) runs on every
push. It is **advisory**: its single step runs
`HYGIENE_ADVISORY=1 scripts/task/hygiene.sh`, which executes every gate even
after a failure, prints a PASS/FAIL/SKIPPED table, emits each failure as a
`::warning::` annotation and into the step summary, and exits 0. The job is
green when a gate fails, so read the annotations. No other job `needs` it.

The gates are enforced strictly at **pre-push**: `.githooks/pre-push` runs the
same script without `HYGIENE_ADVISORY` and refuses the push on any FAIL.
Hooks are client-side and opt-in (`bash .git-hooks-setup.sh`), and
`--no-verify` pushes and agent or sandbox pushes skip them, so CI reports those
failures but cannot block them. `scripts/task/hygiene.sh` is the one gate list
(`HYGIENE_SKIP_NIX=1` skips the nix builds, `HYGIENE_REQUIRE_TOOLS=1` turns a
missing toolchain from SKIPPED into FAIL). The gates: AGENTS.nix byte ceiling,
sops recipient drift, `checks.x86_64-linux.docs-budget`, skills and notes
schema (`checks:notes` runs offline against the committed snapshot; the shim is
delphi-only), the task graph, nix-comments, module edges, `checks.policies`
and the docs-build/pane-watch fixtures (`prose-tells` failed CI and was dropped
2026-11-24; `checks:prose` still gates it locally).

The docs-budget step builds
`checks.x86_64-linux.docs-budget` — the same gate as `task ops:docs:budget` and
`nix flake check`, not a second implementation. It counts lines at eval time
(manual 1200, ledger 150, root stubs 10 and pointing at `AGENTS.nix`) and reports
a violation (advisory in CI, refused at pre-push), so documentation cannot grow past its `SCHEMA.md` §2
budget just because the change touched no host. The job carries no `if:` and no
path filter, which is why a `*.md`-only push is checked at all; `concurrency` is
per ref with `cancel-in-progress`, so a run superseded within seconds is
cancelled and the newest commit on the branch is the one whose report counts.

## The boot canary (`modules/services/**`)

Neither of the two builds above proves the system reaches userspace: a host can
evaluate, assert and build, then die in stage-1 (netbook generation 50 booted a
systemd-initrd that never handed off, with every gate green). The third gate
runs the config.

When a push touches `modules/services/**`, the `boot-canary` job boots each host
in `plan`'s matrix — the affected hosts, not the fleet — with:

```bash
nix build -L .?submodules=1#hostBootChecks.<arch>.<host>
```

That is a NixOS VM test (`flake/boot-checks.nix`) over the host's own module
list, asserting `multi-user.target` and PID 1 being systemd. It runs after
`build-machines`, so the closure is already substituted, and it needs `/dev/kvm`
(the job enables it). The job is therefore **x86_64-only**: GitHub's
`ubuntu-24.04-arm` runner has no `/dev/kvm` (measured 2026-10-30 — it advertises
`nixos-test` but not `kvm`, and the build fails with `a 'aarch64-linux' with
features {kvm, nixos-test} is required`), and TCG is not a gate. ARM hosts keep
their boot test on the host (`task checks:boot HOST=<host>`).

Every job has a `timeout-minutes` (60 for builds, 45 for boots, 15 for the
cheap gates) and the workflow has a per-ref `concurrency` group with
`cancel-in-progress`: a superseded push cancels its run instead of leaving a
build on a runner until GitHub's 6-hour hard cap. One did exactly that on
2026-10-30, which is what the cap is for and not a shape to rely on.

Locally the same gate is `task checks:boot HOST=<host>`: one host, under the OOM
watchdog, `--builders ""` so it can never spend nixbuild.net budget — and it
**refuses without `/dev/kvm`**, before its first eval or build. That refusal is
the point. A KVM boot is about a minute; under TCG it is a core for ~8 minutes,
and the machines that reach for this by hand are the fleet's always-on servers:
delphi answers `delphi.bountystash.com` and ssh on 2 OCPU, where a pegged core
is degraded traffic rather than a slow test. A boot is cheap where it belongs —
on a virtualised CI runner.

Every run reports what it cost — the watchdog's elapsed time and process-group
peak RSS — and appends one line to `$XDG_STATE_HOME/nixconfig/boot-check.log`,
comparing against the last run for the same host. CI's job log carries the same
line, so "a boot is affordable" is a number rather than a claim.

The one boot worth emulating is the host you are about to switch. Nobody can
diagnose that initrd from outside, so `task checks:boot:self` (or `BOOT=1` on
`infra:switch:nixos`) boots exactly this machine under TCG when `/dev/kvm` is
absent: one vCPU, `nice -n 19`, the watchdog, and `--self` refuses any name but
`$(hostname)`. Emulation is the exception for a switch, never for hygiene, and
that is the whole distinction — hygiene runs kept on booting the same guest after
edits that could not change it, which is what this boundary now stops.
[[flake/policies.nix#boot-gate-needs-kvm]]

What it cannot see: hardware. QEMU has no eMMC, NVIDIA or TPM, so a regression
that only reproduces on the target's storage controller or GPU is out of reach —
that half of netbook gen 50 was never a VM bug. The gate is still the only one
that runs the configuration it is about to promote.

### Secrets in the boot VM

The boot test neutralises both sops planes. The VM has no TPM and no host SSH
keys, so sops would fail on a host that boots perfectly well. One plane is the
systemd unit (the sysusers path); the other is the activation snippet, which for
`neededForUsers` secrets runs from the initrd and fails with "0 successful
groups required" before the system is mounted. The override is guarded on the
option, so a host without sops-nix is untouched.

## The CV links

The gate has two halves, and they run in different places because they answer
different questions.

`site-links.sh` runs inside the `matt-site` derivation (`lib/matt-site.nix`):
`--gap` first, then the full pass, with that build's `cvFiles` as the required
list. The `site-cv-links` job builds that derivation on every push, so a CV the
site ships and no page links, a href that resolves nowhere, a PDF anchor that
lost `download`, or a required PDF the build forgot all fail the job — the same
assertion `matt:build` and both deploy tasks inherit. Before this job existed
the gate ran only when an operator remembered `task site:links`.

The browser half is `scripts/task/cv-links-check.sh` (`task matt:cv:check`). A
200 proves nothing here: Pages serves a PDF with no `Content-Disposition`, so an
anchor without `download` navigates instead of saving, and headless Chrome has
no PDF viewer, so a plain navigation renders blank and reads as a hang. The
script clicks the real anchors with a download directory set and judges the
saved bytes. It tests the published site, which is deployed by hand and
therefore trails the tree, so `cv-links-live.yml` runs it on a schedule and by
dispatch with `ARTIFACT` set empty — no sha comparison against an artifact that
is a deploy ahead. Immediately after a deploy, `task matt:cv:check` with
`/tmp/matt-site` present does compare, which is what proves the live bytes are
this tree's output.

## Operating it

| Task                        | What                                                              |
| :-------------------------- | :---------------------------------------------------------------- |
| `task dev:ci:plan`          | affected hosts for unpushed commits vs `origin/main`              |
| `task dev:ci:plan:worktree` | the same for the current working tree                             |
| `task dev:ci:trigger:<host>`| re-run the workflow for one host (`all`, `auto` accepted)          |

Making a host CI-eligible is an inventory edit (`ci = true`, `status = "active"`);
retiring it is `status = "preserved"` or removing the entry. Anything that edits a
matrix is editing a list this pipeline does not read:
[[flake/policies.nix#ci-matrix-is-inventory]]
[[flake/policies.nix#ci-dormant-hosts-excluded]]
[[flake/policies.nix#ci-builds-config-and-gate]]
[[flake/policies.nix#ci-doc-budget]]
[[flake/policies.nix#ci-task-graph]]
