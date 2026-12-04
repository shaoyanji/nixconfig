#!/usr/bin/env bash
# epistemic-query.sh — O(1) epoch-quotient lookup and Kelly/Shannon-Hartley heartbeat fanout.
#
# Usage:
#   epistemic-query.sh query KEY [--index core|graph] [--epoch N] [--bucket]
#   epistemic-query.sh heartbeat KIND [--budget N] [--epoch N]
# Env: FORMAT=toon|json (default toon).
# Exit: 0 answered · 1 eval error · 2 usage or unknown kind · 3 key not in bucket
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"

# shellcheck source=lib/iets.sh
. scripts/task/lib/iets.sh
FORMAT="${FORMAT:-toon}"
# shellcheck source=toon-io.sh
. scripts/task/toon-io.sh

MODE="${1:-}"
[ -n "$MODE" ] && shift || {
  echo "epistemic-query: mode required (query|heartbeat)" >&2
  exit 2
}

compute_quotient() {
  local epoch="$1" key="$2"
  local hex fp q r
  hex="$(printf 'e%s:%s' "$epoch" "$key" | sha256sum | cut -c1-4)"
  fp="$((16#$hex))"
  q="$((fp / 256))"
  r="$((fp % 256))"
  printf '%s %s %s\n' "$q" "$r" "$fp"
}

case "$MODE" in
  query)
    KEY="${1:-}"
    [ -n "$KEY" ] && shift || {
      echo "epistemic-query: query requires KEY" >&2
      exit 2
    }
    INDEX="core"
    EPOCH="1"
    SHOW_BUCKET=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --index) INDEX="${2:-}"; shift 2 ;;
        --epoch) EPOCH="${2:-}"; shift 2 ;;
        --bucket) SHOW_BUCKET=1; shift ;;
        *) echo "epistemic-query: unknown option $1" >&2; exit 2 ;;
      esac
    done
    case "$INDEX" in
      core | graph) ;;
      *) echo "epistemic-query: --index must be core or graph (got '$INDEX')" >&2; exit 2 ;;
    esac
    case "$EPOCH" in
      '' | 0 | *[!0-9]*) echo "epistemic-query: --epoch must be a positive integer" >&2; exit 2 ;;
    esac

    read -r q r fp <<<"$(compute_quotient "$EPOCH" "$KEY")"
    if [ "$EPOCH" = "1" ]; then
      attr=".#epistemicIndex.${INDEX}.buckets.\"${q}\""
      err_file="$(mktemp)"
      if ! bucket="$(iets_eval_json "$attr" 2>"$err_file")"; then
        if grep -qE "does not provide attribute .*epistemicIndex\.${INDEX}\.buckets\.${q}|attribute '${q}' missing" "$err_file"; then
          bucket="[]"
        else
          cat "$err_file" >&2
          rm -f "$err_file"
          echo "epistemic-query: failed to evaluate $attr" >&2
          exit 1
        fi
      fi
      rm -f "$err_file"
    else
      if ! bucket="$(nix eval --json .#epistemicIndex.forEpoch \
        --apply "f: (f $EPOCH).${INDEX}.buckets.\"${q}\" or []")"; then
        echo "epistemic-query: failed to evaluate .#epistemicIndex.forEpoch for epoch $EPOCH" >&2
        exit 1
      fi
    fi

    if [ "$SHOW_BUCKET" = 1 ]; then
      jq -nc --arg key "$KEY" --arg index "$INDEX" --argjson epoch "$EPOCH" \
        --argjson quotient "$q" --argjson remainder "$r" --argjson fp "$fp" \
        --argjson items "$bucket" \
        '{key: $key, index: $index, epoch: $epoch, quotient: $quotient, remainder: $remainder, fp: $fp, bucketSize: ($items | length), items: $items}' \
        | toon_emit
      exit 0
    fi

    out="$(jq -nc --arg key "$KEY" --arg index "$INDEX" --argjson epoch "$EPOCH" \
      --argjson quotient "$q" --argjson remainder "$r" --argjson fp "$fp" \
      --argjson bucket "$bucket" \
      '($bucket | map(select(.id == $key))) as $hits
       | {key: $key, index: $index, epoch: $epoch, quotient: $quotient, remainder: $remainder,
          bucketSize: ($bucket | length), found: (($hits | length) > 0), hits: $hits}')"
    printf '%s\n' "$out" | toon_emit
    if ! jq -e '.found' >/dev/null <<<"$out"; then
      exit 3
    fi
    ;;

  heartbeat)
    KIND="${1:-}"
    [ -n "$KIND" ] && shift || {
      echo "epistemic-query: heartbeat requires KIND" >&2
      exit 2
    }
    BUDGET="400"
    EPOCH="1"
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --budget) BUDGET="${2:-}"; shift 2 ;;
        --epoch) EPOCH="${2:-}"; shift 2 ;;
        *) echo "epistemic-query: unknown option $1" >&2; exit 2 ;;
      esac
    done
    case "$BUDGET" in
      '' | *[!0-9]*) echo "epistemic-query: --budget must be a positive integer" >&2; exit 2 ;;
    esac
    case "$EPOCH" in
      '' | *[!0-9]*) echo "epistemic-query: --epoch must be a positive integer" >&2; exit 2 ;;
    esac

    if ! table="$(iets_eval_json .#epistemics.heartbeatTable)"; then
      echo "epistemic-query: failed to evaluate .#epistemics.heartbeatTable" >&2
      exit 1
    fi
    if ! jq -e --arg k "$KIND" 'has($k)' >/dev/null <<<"$table"; then
      jq -nc --arg k "$KIND" --argjson kinds "$(jq 'keys' <<<"$table")" \
        '{error: "no such claim kind", kind: $k, kinds: $kinds}' \
        | toon_emit >&2
      exit 2
    fi

    if [ "$BUDGET" = "400" ] && [ "$EPOCH" = "1" ]; then
      jq -c --arg k "$KIND" '.[$k]' <<<"$table" | toon_emit
    else
      if ! plan="$(nix eval --json .#epistemics.heartbeatFor \
        --apply "f: f { kind = \"$KIND\"; budget = $BUDGET; epoch = $EPOCH; }")"; then
        echo "epistemic-query: failed to evaluate heartbeatFor" >&2
        exit 1
      fi
      printf '%s\n' "$plan" | toon_emit
    fi
    ;;

  *)
    echo "epistemic-query: unknown mode '$MODE' (expected query|heartbeat)" >&2
    exit 2
    ;;
esac
