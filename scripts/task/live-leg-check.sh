#!/usr/bin/env bash
# checks:live-leg — the live HM unit leg's coverage, judged against the fleet.
#
# What it proves: `.#liveLegCoverage` (flake/live-leg.nix) stamps `measured` or
# `unproven` on EVERY host in inventory.toml, and the two states partition the
# fleet exactly. A host with no recorded measurement therefore cannot read as
# passing: `proven` is the measurement set intersected with the inventory, and a
# measurement for an undeclared host throws before this script sees it.
#
# Why a gate at all: a green `checks:host` from another machine means nothing
# about that host's installed units (it prints SKIP and exits 0), so "the eval
# gate passed" was being read as "the live leg passed". This is the surface that
# tells the two apart, and `checks:quick` runs it so a stale table is loud.
#
# No host eval and no build: two leaf evals, ~1 s.
#
# Exit 0 = the surface agrees with the fleet table, 1 = it does not, 2 = it could
# not be read.
set -uo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo"

fail=0
bad() {
  printf '  FAIL  %s\n' "$*" >&2
  fail=1
}
ok() { printf '  ok    %s\n' "$*"; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

if ! nix eval --json .#liveLegCoverage >"$work/coverage.json" 2>"$work/coverage.err"; then
  echo "checks:live-leg: the coverage surface does not evaluate:" >&2
  sed 's/^/  /' "$work/coverage.err" >&2
  exit 2
fi
if ! nix eval --json .#inventory.hosts >"$work/inventory.json" 2>"$work/inventory.err"; then
  echo "checks:live-leg: inventory.toml does not evaluate:" >&2
  sed 's/^/  /' "$work/inventory.err" >&2
  exit 2
fi
command -v jq >/dev/null 2>&1 || {
  echo "checks:live-leg: jq is not on PATH" >&2
  exit 2
}

cov="$work/coverage.json"
inv="$work/inventory.json"

# 1. Every inventoried host has exactly one row, and no row invents a host.
if [ "$(jq -r '.hosts | keys | length' "$cov")" = "$(jq -r 'keys | length' "$inv")" ] &&
  [ -z "$(comm -3 <(jq -r '.hosts | keys[]' "$cov" | sort) <(jq -r 'keys[]' "$inv" | sort))" ]; then
  ok "one row per inventoried host ($(jq -r '.hosts | length' "$cov") hosts, none invented)"
else
  bad "the coverage rows are not the inventory host set"
  diff <(jq -r '.hosts | keys[]' "$cov" | sort) <(jq -r 'keys[]' "$inv" | sort) | sed 's/^/  /' >&2
fi

# 2. The states partition the fleet, and `measured` is the only passing one.
if jq -e '(.proven + .unproven | sort) == (.hosts | keys | sort) and (.proven - .unproven | length) == (.proven | length)' "$cov" >/dev/null; then
  ok "proven + unproven partition the fleet exactly"
else
  bad "proven/unproven do not partition the host set"
fi

# 3. A row is `measured` iff a measurement exists for it — the invariant that
#    keeps an absent measurement from ever reading as passing.
if jq -e '. as $c | [$c.hosts[] | .state] | unique | . - ["measured","unproven"] | length == 0' "$cov" >/dev/null &&
  jq -e '. as $c | ($c.measured | keys) == ($c.proven | sort)' "$cov" >/dev/null &&
  jq -e '. as $c | [($c.hosts | to_entries[] | select(.value.state == "measured") | .key)] | sort == ($c.measured | keys)' "$cov" >/dev/null; then
  ok "measured rows are exactly the recorded measurements; every other host is unproven"
else
  bad "a row's state does not follow its measurement"
fi

# 4. A measured row carries the facts that make it checkable; an unproven row
#    carries none, so it cannot borrow one.
if jq -e '[.hosts[] | select(.state == "measured") | (.units > 0 and (.date | length) > 0)] | all' "$cov" >/dev/null &&
  jq -e '[.hosts[] | select(.state == "unproven") | (.units == null and .date == null)] | all' "$cov" >/dev/null; then
  ok "measured rows carry units + date, unproven rows carry neither"
else
  bad "a row carries the wrong evidence for its state"
fi

# The reader's summary: which hosts still have no proof, by name.
printf '  --    %s of %s hosts measured, %s unproven\n' \
  "$(jq -r '.counts.proven' "$cov")" "$(jq -r '.counts.hosts' "$cov")" "$(jq -r '.counts.unproven' "$cov")"
unproven_list="$(jq -r '.unproven | join(" ")' "$cov")"
[ -n "$unproven_list" ] && printf '  --    unproven: %s\n' "$unproven_list"
jq -r '.proven[] as $h | "  --    measured: \($h) \(.hosts[$h].units) unit(s), \(.hosts[$h].date)"' "$cov" |
  head -20

if [ "$fail" -ne 0 ]; then
  echo "checks:live-leg: the coverage table disagrees with the fleet" >&2
  exit 1
fi
echo "live-leg: covered surface agrees with inventory.toml"
