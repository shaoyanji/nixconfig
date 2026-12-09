#!/usr/bin/env bash
# warm-host.sh — make a host's closure substitutable, and prove it before a switch.
#
# Design rule (learned the hard way): this script performs NO ssh. A `nixos-rebuild`
# pre-hook that opens ssh can block on an interactive auth prompt (Tailscale SSH
# added a browser check on fern and hung an unattended run for 5 minutes). Every
# question this script asks is asked of the binary cache, which is a plain HTTP
# request with a timeout. Builds happen only where they are allowed to happen.
#
# Why warming matters
# -------------------
# `nixos-rebuild` on a 15 W dual-core host saturates it for as long as a full
# closure compile takes (measured: load ~9.4 on fern's 2c/4t, killed after
# 30 min). One build on a builder is served to every host — LAN or cloud — by
# cachix, so the client only substitutes. The fleet's builders are CI runners;
# this script's build mode (LOCAL=1) is the deliberate local exception.
#
# Modes
# -----
#   warm-host.sh --check [host …]   read-only gate (task checks:build:route).
#                                   Counts the derivations the CALLER would
#                                   compile. Exits 1 on any gap when the caller
#                                   is not the builder.
#   warm-host.sh --check --emit-path <host>
#                                   the same gate, but stdout is EXACTLY the
#                                   resolved toplevel path (the report moves to
#                                   stderr). infra:deploy:host:* uses this so the
#                                   path is resolved once and handed to
#                                   activate-host.sh via TOP= — no second
#                                   whole-toplevel evaluation.
#   warm-host.sh [host …]           build the closure HERE, then verify it is
#                                   substitutable. This is what `LOCAL=1` runs:
#                                   a real compile on the builder host. The
#                                   default warm path is CI (`infra:warm:host:*`
#                                   dispatches a runner and pushes to cachix),
#                                   because compiling on the NAS is exactly what
#                                   the fleet stopped doing. On any host that is
#                                   not the builder this reports the gap and
#                                   exits 1 rather than saturating the machine.
#   warm-host.sh --best-effort …    for switch hooks: never fails the switch.
#                                   Prints the gap as a loud warning and exits 0.
#
# Env
# ---
#   CACHE      check exactly this substituter; when unset the script asks
#              cachix (the canonical target) first and the LAN cache second.
#              A LAN-only answer is reported as such: it is invisible to a cloud
#              host, so it is not the same as "warmed".
#   WARM_LOCAL_TREE=1  check a cloud host against the local checkout, not its tarball
#   NO_VERIFY=1  skip the post-build substitution check
#
# Exit codes: 0 = the caller substitutes everything (or is the builder);
#             1 = derivations remain; 2 = usage or config error.
set -euo pipefail

usage() {
  sed -n '2,38p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

REPO="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
INVENTORY="$REPO/inventory.toml"

mode="warm"
best_effort=0
emit_path=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --check) mode="check"; shift ;;
    --emit-path) emit_path=1; shift ;;
    --best-effort) best_effort=1; shift ;;
    -h | --help) usage 0 ;;
    --*) echo "unknown option: $1" >&2; usage 2 ;;
    *) break ;;
  esac
done

[ -f "$INVENTORY" ] || {
  echo "inventory.toml not found at $INVENTORY" >&2
  exit 2
}
command -v yq >/dev/null 2>&1 || {
  echo "yq is required (reads the cache URL from inventory.toml)" >&2
  exit 2
}

# The host that is allowed to build: it is the one serving the cache.
builder="$(yq -r '.metadata.builder_host // "frieren"' "$INVENTORY")"
self="$(hostname)"

# Which caches may serve a host, and where its closure is warmed: both come from
# `.?submodules=1#inventory.cache.<host>`, the SAME projection modules/global/global.nix reads.
# Deciding it here as well is what produced the original bug — the deploy gated a
# cloud host on a LAN cache it cannot reach.
#
# `verifyStores` already encodes the design: a LAN host is asked of harmonia first
# (gigabit, one build serves the house), a cloud host is asked of cachix only
# (it is not behind this LAN, and relaying through the NAS costs 20 Mbit up).
policy() {
  nix eval --json "$REPO#inventory.cache.$1" 2>/dev/null
}
stores_for() {
  if [ -n "${CACHE:-}" ]; then
    printf '%s\n' "$CACHE"
    return
  fi
  local out
  out="$(policy "$1" | jq -r '.verifyStores[]' 2>/dev/null || true)"
  if [ -z "$out" ]; then
    echo "warm [$1] ERROR — $REPO#inventory.cache.$1 did not evaluate" >&2
    return 1
  fi
  printf '%s\n' "$out"
}

if [ "$#" -gt 0 ]; then
  hosts=("$@")
else
  hosts=("$self")
fi

# `--emit-path` has an unambiguous stdout only for one host: a list would emit
# several paths and the caller could not tell which one to activate.
if [ "$emit_path" = 1 ]; then
  [ "$mode" = "check" ] || { echo "--emit-path requires --check" >&2; usage 2; }
  [ "${#hosts[@]}" -eq 1 ] || { echo "--emit-path takes exactly one host" >&2; usage 2; }
fi

# Human report. With --emit-path stdout is reserved for the path, so the report
# goes to stderr instead of being swallowed by the caller's command substitution.
report() {
  if [ "$emit_path" = 1 ]; then
    printf '%s\n' "$*" >&2
  else
    printf '%s\n' "$*"
  fi
}

# `?submodules=1` is not optional here: a git tree read without it has a
# different source hash, so the path this warms is NOT the path a switch
# evaluates (measured 2026-10-27: 34 derivations apart, and the switch then
# refused to substitute what the warm had served).
attr_for() { printf '%s#nixosConfigurations.%s.config.system.build.toplevel' "${2:-.?submodules=1}" "$1"; }

# The tree a CLOUD host will evaluate, which is not the local checkout. It upgrades from
# a `github:` tarball, and a tarball cannot carry submodule contents while determinate nix
# copies them into the local source path: measured 2026-12-09 at 7e57529c, one commit gave
# q7r2brjg from the checkout and r0cf5v4q from the tarball, with rev, shortRev and
# lastModified identical and only outPath different — so `--check` reported a gap no warm
# could ever fill. WARM_LOCAL_TREE=1 keeps the old comparison.
host_tree_ref() { # host warm_on
  [ "${WARM_LOCAL_TREE:-0}" = "1" ] && return 0
  [ "$2" = "cachix" ] || return 0
  local url slug rev
  url="$(git -C "$REPO" config --get remote.origin.url 2>/dev/null)" || return 0
  rev="$(git -C "$REPO" rev-parse HEAD 2>/dev/null)" || return 0
  case "$url" in
    *github.com[:/]*)
      slug="${url#*github.com}"
      slug="${slug#[:/]}"
      slug="${slug%.git}"
      printf 'github:%s/%s' "$slug" "$rev"
      ;;
    *) return 0 ;;
  esac
}

# Pin a store path as a fleet GC root. /nix/var/nix/gcroots/fleet is root-owned
# 0755, so `nix build --out-link` there fails for the operator account: measured
# 2026-10-23, the build succeeded and the run still exited 1 on "creating symlink
# ... Permission denied". Try the direct link, then passwordless sudo, and say
# plainly when neither can pin -- a warm that warmed must not report failure
# because of where its root lives.
pin_fleet_root() {
  local host="$1" path="$2" dir=/nix/var/nix/gcroots/fleet dest
  dest="$dir/$host"
  mkdir -p "$dir" 2>/dev/null || true
  if [ -w "$dir" ] && ln -sfn "$path" "$dest" 2>/dev/null; then
    return 0
  fi
  if sudo -n ln -sfn "$path" "$dest" 2>/dev/null; then
    report "warm [$host] GC root pinned as root: $dest"
    return 0
  fi
  report "warm [$host] WARNING -- $dest is not writable by $(id -un) and sudo is not passwordless." >&2
  report "         The closure is built and served; it is only unpinned until the next GC." >&2
  return 0
}

# Build routing only applies to hosts that are actually deployed. Probing a
# dormant/preserved host is pointless churn — and the inventory is the source of
# truth for which those are, so ask it rather than poking the host.
host_status() {
  # Quoted key interpolation, not `--arg` (that is jq syntax and mikefarah yq
  # rejects it — the first version of this silently returned "absent" for every
  # host, including the active ones).
  yq -r ".hosts.\"$1\".status // \"absent\"" "$INVENTORY" 2>/dev/null || echo absent
}

# A path is substitutable when the cache can hand it out. Query with nix's own
# store protocol rather than curl: harmonia answers a raw <hash>.narinfo request
# with 404 even for paths it serves (measured 2026-10-15), so a curl-based gate
# reports false failures. No ssh, no daemon, no auth involved either way.
answer_cache=""
served_by_cache() {
  local path="$1" store
  shift
  answer_cache=""
  for store in "$@"; do
    [ -n "$store" ] || continue
    # narinfo-cache-negative-ttl 0: nix caches 404 narinfo answers for 1h, so a
    # path queried before it was built would keep "missing" after the build —
    # the verify step must always ask the cache fresh.
    if nix path-info --store "$store" --option narinfo-cache-negative-ttl 0 "$path" >/dev/null 2>&1; then
      answer_cache="$store"
      return 0
    fi
  done
  return 1
}

# Derivations no substituter can serve, i.e. what would be COMPILED.
#
# `--builders ""` is not decoration: frieren has eu.nixbuild.net configured as a
# distributed builder (/etc/nix/machines) and nixbuild.net bills PER BUILD-SECOND
# against a 25 h/month free tier. A gate that could dispatch a build is a gate
# that can spend that budget — which is exactly what happened on 2026-10-15, when
# a `--check` that called `nix build --print-out-paths` (instead of --dry-run)
# dispatched full closures to the remote builder. With builders disabled here, a
# check CANNOT build even if a future edit drops the --dry-run.
#
# The host's own `nixos-system-<host>` toplevel is excluded, and that exclusion is
# the difference between a useful gate and a permanent false alarm: the toplevel is
# a generated script + symlink tree that NOTHING caches — not cachix, not
# cache.nixos.org, not harmonia — so it is built by the switch in milliseconds on
# every host, every time. Counting it reported "GAP 1" for a perfectly
# substitutable host, which is how a gate gets ignored.
# ONE dry run per host: it instantiates the whole graph, so asking twice (once
# for a count, once for names) doubled a 90 s eval into a timeout. The no-build
# posture is the envelope's `none` render (max-jobs 0 + empty machine list),
# not an inline spelling.
pending_list() {
  # `--json` reports only the root plan entry; the full build set is the human
  # dry-run stderr. Parse that, or a missing dependency is reported as READY
  # and the target compiles it during activation.
  local dry_log
  dry_log="$(mktemp)"
  read -r -a dry_flags <<< "$(bash "$REPO/scripts/task/rebuild-flags.sh" --builders none)"
  if nix build "$1" --dry-run "${dry_flags[@]}" --option narinfo-cache-negative-ttl 0 >/dev/null 2>"$dry_log"; then
    awk '
      /will be built/ {f=1; next}
      /will be (copied|fetched)|this path will be/ {f=0}
      f && $1 ~ /^\/nix\/store\/.*\.drv$/ {print $1}
    ' "$dry_log"
  else
    echo "__dry-run-failed__.drv"
  fi | grep -vE -- '-nixos-system-[^/]+\.drv$' |
    sed 's|.*/||; s|\.drv$||' || true
  rm -f "$dry_log"
}

is_builder=0
[ "$self" = "$builder" ] && is_builder=1

fail=0

for h in "${hosts[@]}"; do
  warm_on="$(policy "$h" | jq -r '.warmOn' 2>/dev/null || echo harmonia)"
  attr="$(attr_for "$h" "$(host_tree_ref "$h" "$warm_on")")"
  mapfile -t stores < <(stores_for "$h")

  # Only active hosts. A preserved/dormant/WIP host is not deployed, so there is
  # nothing to route for it and nothing to check.
  status="$(host_status "$h")"
  # A preserved host is NOT a check target: its config may be known-broken and
  # evaluating it would report someone else's dormant failure as this run's
  # regression. Warning only (fail stays 0), and we return before `drvPath`,
  # `outPath` or the dry-run, so nothing is evaluated at all.
  if [ "$status" != "active" ]; then
    report "warm [$h] WARNING — inventory status is '$status', not 'active'; not checking a preserved host"
    continue
  fi

  # Not a NixOS flake host (home/darwin configurations, unregistered hosts):
  # nothing to warm, and not an error.
  #
  # Asked of the COMPILED inventory (0.15 s), not of `nix eval <attr>.drvPath`:
  # that probe instantiates a host's entire derivation graph to answer a question
  # about the host's kind, which is the whole-toplevel eval AGENTS.md forbids —
  # it is why `--check` silently sat past two minutes before printing anything.
  if [ "$(yq -r ".hosts.\"$h\".kind // \"\"" "$INVENTORY" 2>/dev/null || true)" != "nixos" ]; then
    report "warm [$h] SKIP — not a NixOS host (home/darwin or unregistered)"
    continue
  fi

  # `nix eval ... .outPath` forces the derivation's OUTPUT PATH without building
  # it. `nix build --print-out-paths` would silently START a build — which is how
  # a read-only "--check" once launched a full closure compile (caught when it
  # hung for 400 s on stark's NVIDIA closure). Never build in a check.
  top="$(nix eval --raw "$attr.outPath" 2>/dev/null || true)"

  if [ "$mode" = "check" ]; then
    mapfile -t gaps < <(pending_list "$attr")
    n="${#gaps[@]}"
    if [ "${n:-0}" -eq 0 ]; then
      # The toplevel is excluded from the count above on purpose, and saying
      # READY without naming it is what made this gate and activate-host.sh
      # disagree: measured 2026-11-18, `--check` said READY while the deploy
      # refused the same host, because the toplevel is in no cache and never
      # will be. Name it, so READY means what the deploy will then do.
      if [ -n "$top" ] && served_by_cache "$top" "${stores[@]}"; then
        report "warm [$h] READY — this host substitutes everything; toplevel served by $answer_cache"
      else
        report "warm [$h] READY — this host substitutes everything"
        report "         toplevel $top is in no store (normal); activate builds that tree on the target"
      fi
    else
      report "warm [$h] GAP — this host would COMPILE $n derivations:"
      printf '%s\n' "${gaps[@]:0:5}" | sed 's/^/           /' | while IFS= read -r line; do report "$line"; done
      if [ "$warm_on" = "cachix" ]; then
        report "         → fix: warm it on GitHub's matching-arch runner: task infra:warm:host:$h"
        fail=1
      elif [ "$h" = "$builder" ] || [ "$is_builder" = 1 ]; then
        report "         (allowed here: $self is the builder — the closures are supposed to be built here)"
      else
        report "         → fix: build on $builder: task infra:warm:host:$h"
        fail=1
      fi
    fi
    # The single toplevel resolution the caller may reuse (TOP= in
    # activate-host.sh). Emitted even on a GAP so a failing deploy still names
    # the path it was about to switch to.
    if [ "$emit_path" = 1 ]; then
      printf '%s\n' "$top"
    fi
    continue
  fi

  # ---- warm ----------------------------------------------------------------
  if [ "$is_builder" != 1 ]; then
    # Building here is exactly what the policy forbids. Report instead of
    # saturating the machine; --best-effort keeps a switch unblocked.
    mapfile -t gaps < <(pending_list "$attr")
    n="${#gaps[@]}"
    report "warm [$h] REFUSED — $self is not the builder ($builder); this host would compile $n derivations"
    report "         → default warm path: task infra:warm:host:$h  (CI → cachix)"
    fail=1
    continue
  fi

  report "warm [$h] building on $builder (the builder; allowed) and pinning fleet GC root"
  built_top="$(nix build "$attr" -L --max-jobs "${MAX_JOBS:-2}" --no-link --print-out-paths | tail -n1)"
  pin_fleet_root "$h" "$built_top"

  if [ "${NO_VERIFY:-0}" = "1" ]; then
    continue
  fi

  # ---- verify the closure is actually substitutable -------------------------
  if [ -n "$top" ] && served_by_cache "$top" "${stores[@]}"; then
    report "warm [$h] OK — $answer_cache serves $top; a switch will substitute, not compile"
  else
    # Harmonia answers narinfo only for paths in its store; a miss here while
    # the build succeeded means the path is present but not being advertised,
    # which is a real cache-side fault worth failing on.
    report "warm [$h] WARNING — built, but no substituter for this host serves $top:" >&2
    for store in "${stores[@]}"; do
      report "         $store" >&2
    done
    report "         check: nix path-info --store <url> $top" >&2
    fail=1
  fi
done

if [ "$fail" -ne 0 ] && [ "$best_effort" = 1 ]; then
  cat >&2 <<-EOF
	WARNING: $self could not be prepared from ${stores[*]} — a switch would
	         compile the closure HERE. Warm it first: task infra:warm:host:<host>
	EOF
  exit 0
fi

exit "$fail"
