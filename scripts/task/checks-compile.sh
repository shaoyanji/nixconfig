#!/usr/bin/env bash
# Materialise the small compiled-check derivations without letting a no-build
# host accidentally compile their dependencies. The validation in these checks
# happens while Nix evaluates them; the builder output is a witness. On lumi
# `max-jobs = 0` is the standing posture, so realisation is allowed only after
# a dry run proves the missing derivations are exactly the requested check
# witnesses — never a compiler, nodejs, or another dependency.
#
# Usage: checks-compile.sh CHECK [CHECK...]
# Exit: 0 materialised/present, 1 a check or build failed, 2 bad input or the
#       missing closure is not bounded to the requested check witnesses.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 2

allowed=' inventory-schema inventory-hosts inventory-chain-features inventory-modules knobs registry-schema site-assets skills-schema policies task-list '
[ "$#" -gt 0 ] || {
  echo "checks-compile: name at least one compiled check" >&2
  exit 2
}

command -v nix >/dev/null 2>&1 || {
  echo "checks-compile: nix is not on PATH" >&2
  exit 2
}
command -v nix-store >/dev/null 2>&1 || {
  echo "checks-compile: nix-store is not on PATH" >&2
  exit 2
}
command -v jq >/dev/null 2>&1 || {
  echo "checks-compile: jq is not on PATH" >&2
  exit 2
}

system=${SYSTEM:-}
if [ -z "$system" ]; then
  system=$(nix eval --impure --raw --expr builtins.currentSystem 2>/dev/null) || {
    echo "checks-compile: could not evaluate builtins.currentSystem" >&2
    exit 2
  }
fi

checks=()
names_expr=''
flake_ref='.?submodules=1'
[ "${SUBMODULES:-1}" != 0 ] || flake_ref='.'
for check in "$@"; do
  case $allowed in
    *" $check "*) ;;
    *)
      echo "checks-compile: '$check' is not one of the bounded compiled checks" >&2
      exit 2
      ;;
  esac
  checks+=("$check")
  names_expr+="\"$check\" "
done

# One evaluation resolves every requested derivation path. iets cannot project
# with --apply, but its tracing cache makes the per-drvPath reads cheap after
# the first; nix-store below still performs every realisation, so this stays an
# eval-only use. Without iets the single nix --apply eval remains the fallback:
# separate uncached nix evals multiply the same registry eval by the checks.
err=$(mktemp)
json=""
if . scripts/task/lib/iets.sh && iets_bin="$(resolve_iets "$PWD" 2>/dev/null)"; then
  rows=$(mktemp)
  eval_failed=0
  for check in ${checks[@]+"${checks[@]}"}; do
    if drv=$("$iets_bin" eval --json "$flake_ref#checks.$system.$check.drvPath" 2>"$err"); then
      printf '%s\t%s\n' "$check" "$drv" >>"$rows"
    else
      eval_failed=1
      break
    fi
  done
  if [ "$eval_failed" -eq 0 ]; then
    json=$(jq -Rn '[inputs | split("\t") | {key: .[0], value: (.[1] | fromjson)}] | from_entries' <"$rows")
  fi
  rm -f "$rows"
fi
# iets is an eval: a `.drvPath` it renders is not instantiated in the store, so a
# witness it resolved cannot be realised — `nix-store --realise` then plans a
# build for a path nobody can build ("don't know how to build these paths").
# A resolved path the store does not hold sends the whole read back through the
# nix eval below, which writes the .drv as it resolves.
if [ -n "$json" ]; then
  while IFS= read -r drv; do
    [ -n "$drv" ] || continue
    if [ ! -e "$drv" ]; then
      echo "checks-compile: iets rendered a derivation the store does not hold; resolving through nix eval" >&2
      json=""
      break
    fi
  done < <(printf '%s' "$json" | jq -r '.[]')
fi
if [ -z "$json" ]; then
  eval_expr='checks: builtins.listToAttrs (map (name: { inherit name; value = (builtins.getAttr name checks).drvPath; }) [ '"$names_expr"'])'
  if ! json=$(nix eval --json "$flake_ref#checks.$system" --apply "$eval_expr" 2>"$err"); then
    echo "checks-compile: a requested check failed during evaluation" >&2
    sed 's/^/  /' "$err" >&2
    rm -f "$err"
    exit 1
  fi
fi
rm -f "$err"

declare -A expected=()
expected_list=()
while IFS=$'\t' read -r _ drv; do
  [ -n "$drv" ] || continue
  expected[$drv]=1
  expected_list+=("$drv")
done < <(printf '%s' "$json" | jq -r 'to_entries[] | [.key, .value] | @tsv')

if [ "${#expected_list[@]}" -eq 0 ]; then
  echo "checks-compile: evaluation produced no derivation paths" >&2
  exit 1
fi

if ! plan=$(nix-store --realise --dry-run --option builders "" ${expected_list[@]+"${expected_list[@]}"} 2>&1); then
  echo "checks-compile: dry-run could not plan the compiled checks" >&2
  printf '%s\n' "$plan" | sed 's/^/  /' >&2
  exit 1
fi

missing=()
while IFS= read -r drv; do
  [ -n "$drv" ] || continue
  missing+=("$drv")
done < <(printf '%s\n' "$plan" | awk '/\/nix\/store\/[^/]+\.drv$/ {print $1}')

unbounded=()
for drv in ${missing[@]+"${missing[@]}"}; do
  if [ -z "${expected[$drv]+x}" ]; then
    unbounded+=("$drv")
  fi
done

if [ "${#unbounded[@]}" -gt 0 ]; then
  echo "checks-compile: refusing local materialisation; missing derivation(s) are not the requested check witnesses:" >&2
  printf '  %s\n' ${unbounded[@]+"${unbounded[@]}"} >&2
  echo "checks-compile: use an offload lane; this host must not compile the missing inputs" >&2
  exit 2
fi

if [ "${#missing[@]}" -eq 0 ]; then
  echo "checks-compile: every witness is already present or substitutable"
else
  echo "checks-compile: materialising ${#missing[@]} bounded check witness(es) with max-jobs=1"
fi

nix-store --realise --option builders "" --option max-jobs 1 --option cores 1 ${expected_list[@]+"${expected_list[@]}"}
