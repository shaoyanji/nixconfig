#!/usr/bin/env bash
# Build `.#artifacts.docs` under a bound and a name.
#
# WHY THIS EXISTS (measured on frieren, 2026-12-02)
#   `task docs:build` was a bare `nix build`, so a host that cannot build failed
#   with nix's own line and nothing else:
#     error: Cannot build '/nix/store/...-nixconfig-docs.drv'.
#            Reason: local builds are disabled (max-jobs = 0)
#   and go-task collapses every failure to exit 201, so the operator sees a
#   number with no subject. The docs derivation is a runCommand over writeText —
#   the build itself is trivial, and `.#artifacts.docs` is substitutable — but a
#   constrained host (lumi runs `max-jobs = 0`) has no local capacity and, with
#   no builder configured, cannot produce it at all. The failure is a capability
#   answer, not a broken tree, and it should read like one.
#
# WHAT THIS DOES
#   * passes the configured builders through explicitly (`--builders`), so a host
#     with `nixbuild-client` set offloads the derivation instead of asking its
#     own cores for it; builders offload the BUILD, never the evaluation;
#   * runs the build under `oom-guard.sh`, so a memory-tight host is bounded by
#     the watchdog rather than by the kernel;
#   * names the failure: no build capacity, watchdog abort, timeout, or a plain
#     nix error with its tail.
#
# USAGE
#   docs-build.sh [extra nix build flags]     # `task docs:build -- --rebuild`
#
#   DOCS_BUILD_BUILDERS  builder spec to pass to `--builders`. Unset keeps the
#                        machine's own config (the normal case); empty means
#                        "this host has no builders" and is passed as such.
#   DOCS_BUILD_TIMEOUT   wall-clock bound in seconds (default 300).
#
# EXIT (go-task still reports any non-zero as 201 — read the message)
#   0  built or already valid; the store path is printed
#   2  this host cannot build it: no local jobs and no builder answered
#   3  the watchdog or the timeout stopped the run
#   4  nix failed for another reason (its tail is printed)
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 4

# `task docs:build -- --rebuild` reaches go-task's {{.CLI_ARGS}} with the separator
# still attached; nix would read it as an attr name.
[ "${1:-}" = "--" ] && shift

ATTR=.?submodules=1#artifacts.docs
TIMEOUT=${DOCS_BUILD_TIMEOUT:-300}

# `nix show-config builders` answers `@/etc/nix/machines` on this fleet, so the
# reference has to be resolved before it can be shown to a reader.
resolve_builders() {
  case "$1" in
    @*)
      local f="${1#@}"
      if [ -r "$f" ]; then
        printf '%s: %s' "$f" "$(awk '!/^#/ && NF {print $1}' "$f" | paste -sd, -)"
      else
        printf '%s (unreadable)' "$f"
      fi
      ;;
    *) printf '%s' "$1" ;;
  esac
}

if [ -n "${DOCS_BUILD_BUILDERS+set}" ]; then
  BUILDERS_ARGS=(--builders "$DOCS_BUILD_BUILDERS")
  builders_note="${DOCS_BUILD_BUILDERS:-(none: this host has no builders)}"
else
  BUILDERS_ARGS=()
  raw_builders="$(nix config show builders 2>/dev/null)"
  builders_note="$(resolve_builders "${raw_builders#builders = }")"
  builders_note="${builders_note:-(none: this host has no builders)}"
fi

out="$(mktemp)"
trap 'rm -f "$out"' EXIT

bash scripts/task/oom-guard.sh --timeout "$TIMEOUT" --label "docs-build" -- \
  bash -c 'nix build --no-link --print-out-paths "$@"' _ "$ATTR" "${BUILDERS_ARGS[@]}" "$@" \
  >"$out" 2>&1
rc=$?
grep -v '^warning: ignoring untrusted flake configuration setting' "$out"

case "$rc" in
  0)
    exit 0
    ;;
  2 | 124)
    echo "docs-build: stopped by the bound, not by a broken tree (guard rc=${rc}, ${TIMEOUT}s budget)" >&2
    echo "docs-build: the guard's reason above names what it hit; the docs build evaluates the compiled registry locally, which no builder can take over" >&2
    echo "docs-build: re-run on a host with headroom, or raise DOCS_BUILD_TIMEOUT=${TIMEOUT}" >&2
    exit 3
    ;;
esac

if grep -qE "local builds are disabled|unable to start any build|build of .* on .* failed" "$out"; then
  echo "docs-build: this host cannot build .#artifacts.docs — nix refused the build and no builder produced it" >&2
  echo "docs-build: builders in effect: ${builders_note}" >&2
  echo "docs-build: the artifact is a runCommand over writeText and is substitutable; either build it where max-jobs > 0 (frieren), or name a builder with DOCS_BUILD_BUILDERS=ssh://host, or fetch the path from the fleet cache" >&2
  exit 2
fi

echo "docs-build: nix build failed (rc=${rc}); its output is above" >&2
exit 4
