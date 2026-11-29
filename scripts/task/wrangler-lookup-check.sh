#!/usr/bin/env bash
# wrangler-lookup-check.sh — the publish path can find a runnable wrangler by
# itself.
#
# `pages-deploy.sh` reaches Cloudflare only through wrangler.sh, so a lookup that
# fails is a publish that fails after its build has already succeeded. The case
# that happened (2026-11-28, CV ATS): the store held a working wrangler, the
# script asked nixpkgs instead, and that evaluation refused over the network. So
# the leg that matters here stubs `nix` to fail and requires the answer anyway.
#
# Hermetic since 2026-11-28. The gate used to seed nothing and instead read the
# host's store: with no realised wrangler it printed "skip nothing realised here"
# and still exited 0, so on a host where the lookup was most likely to break it
# proved only the last two legs. A stub binary on PATH is enough to ask the real
# question — is the order WRANGLER, PATH, store, nix? — on any host.
#
# The rules, each with a way to break it (fixture: tests/wrangler-lookup):
#   1. an executable on PATH is the answer, and `--version` on it works
#   2. `WRANGLER` is honoured, and a `WRANGLER` that does not exist is refused
#      rather than quietly replaced by another binary
#   3. `--which` reads no secret; a real run with sops refusing does not proceed
#   4. when the store holds a copy, it answers while `nix` refuses — asked only
#      where such a copy exists, because that is a property of the host
#
# Vars: SCRIPT= (the wrangler.sh under test; the fixture seeds broken copies)
# Exit 0 all legs held, 1 a leg failed.
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
script=${SCRIPT:-$repo/scripts/task/wrangler.sh}
bash_bin=${BASH:-$(command -v bash)}
work=$(mktemp -d "${TMPDIR:-/tmp}/wrangler-lookup.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/no-nix" "$work/no-sops" "$work/path-bin" "$work/override"
printf '#!/bin/sh\necho "nix: stubbed, refusing on purpose" >&2\nexit 1\n' >"$work/no-nix/nix"
printf '#!/bin/sh\necho "sops: stubbed, refusing on purpose" >&2\nexit 1\n' >"$work/no-sops/sops"
printf '#!/bin/sh\necho "4.156.0"\n' >"$work/path-bin/wrangler"
chmod +x "$work/no-nix/nix" "$work/no-sops/sops" "$work/path-bin/wrangler"
for stubbed in "$work/no-nix/nix" "$work/no-sops/sops" "$work/path-bin/wrangler"; do
  [ -x "$stubbed" ] || {
    echo "wrangler-lookup: could not materialise fixture stub $stubbed" >&2
    exit 2
  }
done

[ -f "$script" ] || {
  echo "wrangler-lookup: no script at $script" >&2
  exit 2
}

fails=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
stub="$work/path-bin/wrangler"

# 1. PATH answers, and the answer runs.
bin=$(env -u WRANGLER PATH="$work/path-bin:$PATH" "$bash_bin" "$script" --which 2>/dev/null || true)
if [ "$bin" = "$stub" ]; then
  ok "a wrangler on PATH is the answer"
else
  bad "--which did not resolve the PATH copy (got '${bin:-nothing}')"
fi
version=$("$stub" --version 2>/dev/null | tr -d '[:space:]' || true)
case "$version" in
  [0-9]*.[0-9]*) ok "the resolved binary runs: $version" ;;
  *) bad "the resolved binary printed no version (got '${version}')" ;;
esac
if [ "$(env -u WRANGLER PATH="$work/path-bin:$PATH" "$bash_bin" "$script" --which 2>/dev/null)" = "$bin" ]; then
  ok "two lookups agree"
else
  bad "two lookups disagreed"
fi

# 2. The override wins, and a wrong one is refused rather than replaced.
if [ "$(WRANGLER="$stub" "$bash_bin" "$script" --which 2>/dev/null)" = "$stub" ]; then
  ok "WRANGLER is honoured"
else
  bad "WRANGLER was not honoured"
fi
out=$(WRANGLER="$work/override/wrangler" PATH="$work/path-bin:$PATH" \
  "$bash_bin" "$script" --which 2>&1)
rc=$?
if [ "$rc" -ne 0 ] && [ "$out" != "$stub" ]; then
  ok "a WRANGLER that does not exist is refused, not quietly replaced"
else
  bad "a WRANGLER that does not exist was accepted or replaced (rc=$rc, out='$out')"
fi

# 3. Finding the binary costs no secret; running it needs one.
if PATH="$work/no-sops:$work/path-bin:$PATH" "$bash_bin" "$script" --which >/dev/null 2>&1; then
  ok "--which needs no sops"
else
  bad "--which refused when sops was unavailable"
fi
if out=$(PATH="$work/no-sops:$work/path-bin:$PATH" "$bash_bin" "$script" --version 2>&1); then
  bad "a real run proceeded with sops refusing"
else
  case "$out" in
    *stubbed*) ok "a real run stops when the token cannot be read" ;;
    *) bad "a real run failed for a reason other than the token: ${out}" ;;
  esac
fi

# 4. A realised store copy answers while nix refuses. Host property, not a rule
# about this script, so it is asked only where such a copy exists.
store_copy=$(ls -d /nix/store/*-wrangler-[0-9]*/bin/wrangler 2>/dev/null | sort -V | tail -1 || true)
if [ -n "$store_copy" ]; then
  if PATH="$work/no-nix:$PATH" env -u WRANGLER "$bash_bin" "$script" --which 2>/dev/null | grep -q .; then
    ok "a realised store copy resolves while nix refuses"
  else
    bad "a realised store copy was not enough when nix refused"
  fi
else
  printf 'skip no realised store copy here (realise one: nix shell nixpkgs#wrangler)\n'
fi

if [ "$fails" -gt 0 ]; then
  printf '\nwrangler-lookup-check: %d leg(s) failed\n' "$fails" >&2
  exit 1
fi
printf '\nwrangler-lookup-check: the publish path resolves wrangler on its own\n'
