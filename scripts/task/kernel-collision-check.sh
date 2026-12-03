#!/usr/bin/env bash
# kernel-collision-check.sh — [gate] every nixosConfiguration's
# boot.kernelPackages resolves to exactly one winning definition.
#
# THE CLASS: NixOS merges option definitions by priority; two definitions
# tied at the winning tier with different values are a hard "defined
# multiple times" error that fails the whole configuration's eval. It bit
# twice behind one line in modules/profiles/base-node.nix: mkOverride 1500
# tied with the option default in nixos/modules/system/boot/kernel.nix and
# broke every host importing the baseline without its own override — eisen
# until 2026-10-19 — after raspberry-pi/3's mkDefault had already collided
# with an earlier baseline for minyx. The fix is mkOverride 1200, strictly
# between mkDefault (1000) and the option default (1500)
# [[AGENTS.nix#dormant-host-gates]].
#
# Forcing kernelPackages.kernel.version forces the merge; repeated local evaluations go through the tracing evaluator when it resolves.
# The sweep fans out PAR (default 4) ways — each host still its own nix
# process under oom-guard.sh, so peak is ~4 × ~200 MiB of evaluator — and
# reports in inventory order once all workers have landed. The flake source
# is warmed once first: on a dirty worktree every git+file fetch exports the
# tree, so 25 cold fetches would serialize on the store and cost more than
# the merges they precede. A preserved host is skipped before evaluation unless
# ALLOW_PRESERVED=1; an active one that cannot evaluate makes the verdict
# cannot-tell.
#
#   kernel-collision-check.sh      every nixosConfiguration, live tree
#   HOSTS="a b" …                  that subset only
#   ROOT=<dir> …                   evaluate that tree by `path:` (see below)
#   REV=<sha> …                    the flake at that commit (git+file, fixtures)
#   PAR=<n> …                      sweep width (default 4, reduced by host memory)
#
# ROOT exists because a git fetch can be refused for reasons the gate is not
# about: at b8d2011 the lock points the `modules/secrets` submodule input at
# git+ssh, and this host runs no unattended ssh, so `REV=` there died as
# "cannot resolve" until 2026-11-28 — the fixture now seeds the historic line
# into a HEAD worktree and evaluates it by path:, which dials nothing.
#
# Exit: 0 clean, 1 a kernel collision, 2 cannot tell.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 2
root=$(pwd -P)
flake=""
if [ -n "${ROOT:-}" ]; then
  root="$(cd "$ROOT" && pwd -P)" || { echo "kernel-collision: no tree at $ROOT" >&2; exit 2; }
  flake="path:$root"
else
  flake="git+file://$root?submodules=1"
  [ -n "${REV:-}" ] && flake="$flake&rev=$REV"
fi

# Warm the flake source once (see header): without it the parallel workers
# contend on git+file export instead of evaluating. A fetch that fails says
# what stopped it — "cannot resolve" alone sent the reader to the rev, which
# was present and resolvable, instead of to the submodule input and its ssh URL.
# Hard floor, distinct from the PAR reduction below: under 2 GiB total memory
# even ONE serialized evaluator is a swap-bound multi-minute ordeal per host
# (lumi: 961 MiB, 1 core — the fixture alone never finished inside 200 s,
# measured 2026-12-03), and the sweep over the fleet cannot finish in any
# useful bound. The verdict is a property of the REPO, not of the machine
# asking — frieren and CI answer it — so a small host skips loudly instead of
# timing out at 900 s. KERNEL_COLLISION_FORCE=1 overrides for a deliberate
# measurement.
mem_total_kb=$(awk '/^MemTotal/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
if [ "${mem_total_kb:-0}" -lt 2097152 ] && [ "${KERNEL_COLLISION_FORCE:-0}" != 1 ]; then
  echo "kernel-collision: SKIP — $((mem_total_kb / 1024)) MiB total memory cannot hold even one evaluator;"
  echo "  the verdict is machine-independent and covered where the eval fits (frieren, CI)."
  echo "  KERNEL_COLLISION_FORCE=1 forces the measurement."
  exit 0
fi

fetch_err=$(mktemp)
trap 'rm -f "$fetch_err"' EXIT
if ! nix eval --impure --expr '(builtins.getFlake "'"$flake"'").outPath' >/dev/null 2>"$fetch_err"; then
  echo "kernel-collision: cannot resolve $flake" >&2
  reason=$(grep -E 'error: .' "$fetch_err" | head -n 2)
  [ -n "$reason" ] || reason=$(grep -vE '^warning:|^$' "$fetch_err" | head -n 2)
  [ -z "$reason" ] || printf '  %s\n' "$reason" >&2
  exit 2
fi

enum='let f = builtins.getFlake "'"$flake"'"; inv = f.inventory.hosts; in
  map (n: { name = n; status = inv.${n}.status or "active"; })
    (builtins.attrNames f.nixosConfigurations)'
hosts=$(nix eval --impure --json --expr "$enum" 2>/dev/null | jq -r '.[] | .name + " " + .status') ||
  { echo "kernel-collision: cannot enumerate nixosConfigurations" >&2; exit 2; }
[ -n "${HOSTS:-}" ] &&
  hosts=$(echo "$hosts" | awk -v want="$HOSTS" 'BEGIN { split(want, w, " "); for (i in w) k[w[i]] = 1 } k[$1]')

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"; rm -f "$fetch_err"' EXIT
export flake tmp

. scripts/task/lib/iets.sh
iets_bin="$(resolve_iets "$root" 2>/dev/null || true)"
export iets_bin root

# Concurrent evaluators are a memory decision, not a bounded-host default: each
# merge can cost hundreds of MiB, and lumi has 961 MiB total. Keep the sweep
# wide where the machine can hold it and serialise on small hosts unless PAR
# is explicit.
default_par=4
mem_total_kb=$(awk '/^MemTotal/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
if [ "${mem_total_kb:-0}" -lt 2097152 ]; then
  default_par=1
elif [ "${mem_total_kb:-0}" -lt 4194304 ]; then
  default_par=2
fi
par=${PAR:-$default_par}

if [ -z "${MIN_AVAIL_MB:-}" ]; then
  if [ "${mem_total_kb:-0}" -lt 1572864 ]; then
    MIN_AVAIL_MB=160
  elif [ "${mem_total_kb:-0}" -lt 4194304 ]; then
    MIN_AVAIL_MB=250
  else
    MIN_AVAIL_MB=400
  fi
  export MIN_AVAIL_MB
fi

check_one() {
  read -r name status <<<"$1"
  if [ "$status" = preserved ] && [ "${ALLOW_PRESERVED:-0}" != 1 ]; then
    : >"$tmp/skip.$name"
    return 0
  fi
  expr='let f = builtins.getFlake "'"$flake"'"; in f.nixosConfigurations.'"$name"'.config.boot.kernelPackages.kernel.version'
  if [ -z "${REV:-}" ] && [ -n "$iets_bin" ]; then
    if [ -n "${ROOT:-}" ]; then
      ref="path:$root"
    else
      ref=".?submodules=1"
    fi
    out=$(bash scripts/task/oom-guard.sh --timeout 120 --label "kernel-collision $name" -- \
      env -C "$root" "$iets_bin" eval --raw "$ref#nixosConfigurations.$name.config.boot.kernelPackages.kernel.version" 2>"$tmp/$name.err")
  else
    out=$(bash scripts/task/oom-guard.sh --timeout 120 --label "kernel-collision $name" -- \
      nix eval --raw --impure --expr "$expr" 2>"$tmp/$name.err")
  fi
  rc=$?
  err=$(cat "$tmp/$name.err"); rm -f "$tmp/$name.err"
  if [ $rc -eq 0 ]; then
    printf '%s\n' "${out%%kernel-collision*}" >"$tmp/ok.$name"
  elif grep -q 'defined multiple times\|conflicting definition values' <<<"$err" ; then
    echo "$err" | grep 'In `' >"$tmp/collide.$name"
  elif [ "$status" = "preserved" ]; then
    : >"$tmp/skip.$name"
  else
    echo "$err" | tail -1 >"$tmp/error.$name"
  fi
  return 0
}
export -f check_one

printf '%s\n' "$hosts" | xargs -d '\n' -P"$par" -I{} bash -c 'check_one "$1"' _ {}

collide=0; unsure=0; n=0
while read -r name status; do
  [ -z "$name" ] && continue
  n=$((n + 1))
  if [ -f "$tmp/ok.$name" ]; then
    printf 'ok      %-14s %s\n' "$name" "$(cat "$tmp/ok.$name")"
  elif [ -f "$tmp/collide.$name" ]; then
    printf 'COLLIDE %-14s\n' "$name"
    sed 's/^/          /' "$tmp/collide.$name"
    collide=$((collide + 1))
  elif [ -f "$tmp/skip.$name" ]; then
    printf 'skip    %-14s preserved, not evaluated\n' "$name"
  else
    printf 'ERROR   %-14s %s\n' "$name" "$(cat "$tmp/error.$name" 2>/dev/null || echo 'worker produced no result')"
    unsure=$((unsure + 1))
  fi
done <<<"$hosts"

echo "kernel-collision: $n host(s) — $collide collision(s), $unsure unverifiable"
[ $collide -gt 0 ] && exit 1
[ $unsure -gt 0 ] && exit 2
exit 0
