#!/usr/bin/env bash
# appflow-gate.sh — the proof that the database can replace the files.
#
#   appflow-gate.sh roundtrip   read-only: export vs rows vs stored text
#   appflow-gate.sh packet ID   build a packet whose JD came from the database,
#                               in a scratch dir, and judge the live row
#
# The deletion rule: nothing is retired until both halves pass, because a file
# that is deleted before the workflow is verified is a file reconstructed from
# memory. `roundtrip` is the leaf check (API only, ~2 s). `packet` is a task, not
# a check, because building one is a nix build and a gate must not spend build
# budget (AGENTS.md).
#
# `roundtrip` asks three questions and fails on any of them:
#   1. the export and the row list describe the same set — same count, same ids;
#   2. a sample of rows has the same field values on both read paths;
#   3. every stored document is non-empty, carries a 64-hex digest, and for a
#      sample the digest matches the bytes the API returns.
set -euo pipefail

api=${APPFLOW_API:-https://delphi.cloudforest-kardashev.ts.net:8450}
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

for cmd in curl jq sha256sum; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "appflow-gate: $cmd is required" >&2
    exit 2
  }
done

# An application id is a slug people chose: `*`, `–` and `®` appear in the
# archive, so every id goes on the wire percent-encoded. Unencoded, the query
# string ends at the special character and the answer is an error page.
enc() {
  jq -rn --arg v "$1" '$v | @uri'
}

get() {
  local path=$1 body
  body=$(curl -sS --max-time 30 "$api$path") || {
    echo "appflow-gate: no answer from $api$path" >&2
    exit 2
  }
  case "$body" in
    '['* | '{'*) printf '%s' "$body" ;;
    *)
      echo "appflow-gate: $api$path did not answer JSON: $(printf '%s' "$body" | head -c 120)" >&2
      exit 2
      ;;
  esac
}

mode=${1:-}
case "$mode" in
  roundtrip | packet) ;;
  *)
    echo "usage: appflow-gate.sh roundtrip | packet ID" >&2
    exit 2
    ;;
esac

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [ "$mode" = "packet" ]; then
  id=${2:-}
  [ -n "$id" ] || {
    echo "appflow-gate: packet needs an application id" >&2
    exit 2
  }

  mkdir -p "$work/jd"

  # The corpus stays the corpus: pinned by its own file until it moves to the
  # database (then this copy becomes a query too). Everything the packet knows
  # about *this* application comes from the row and its text.
  #
  # `pii.json` belongs in the set: it is the phone number and street address the
  # real packet carries, and staged without it the build proves an address-less
  # CV that no row holds (measured 2026-11-27 on the HiSolutions packet).
  for f in resume.json lebenslauf.json pii.json; do
    [ -f "$HOME/.config/appflow/$f" ] && cp "$HOME/.config/appflow/$f" "$work/$f"
  done
  [ -f "$work/resume.json" ] || {
    echo "appflow-gate: no ~/.config/appflow/resume.json to build from" >&2
    exit 2
  }

  # The letter is still a file (`letters/<id>.json`), and it is read from
  # APPFLOW_CONFIG, which this script points at $work. Without the copy a
  # packet here silently builds the CV only — the packet builder defaults to
  # the CV when no letter resolves.
  mkdir -p "$work/letters"
  [ -f "$HOME/.config/appflow/letters/$id.json" ] &&
    cp "$HOME/.config/appflow/letters/$id.json" "$work/letters/$id.json"

  get "/api/application-document?applicationId=$(enc "$id")" |
    jq -j '[.[] | select(.kind == "jd") | .body][0] // empty' >"$work/jd/$id.txt"
  [ -s "$work/jd/$id.txt" ] || {
    echo "appflow-gate: application $id has no stored jd text" >&2
    exit 1
  }

  # `--out` into the scratch dir: the gate proves a build, it does not install
  # one. Writing the default target replaced the live packet with the gate's own
  # build (and the file list the applicant sends with it).
  out=$(APPFLOW_CONFIG="$work" bash "$repo/scripts/task/appflow-packet.sh" --id "$id" \
    --out "$work/packet" 2>&1) || {
    echo "$out" >&2
    echo "appflow-gate: the packet build failed" >&2
    exit 1
  }
  printf '%s\n' "$out"
  # The build prints `artifact  <store path>`; a nix log line is not proof that
  # anything was produced, and the path is checked to exist as well.
  store=$(printf '%s\n' "$out" | sed -n 's/^artifact  *\(\/nix\/store\/[^ ]*\)$/\1/p' | head -1)
  if [ -z "$store" ]; then
    echo "appflow-gate: the build printed no artifact path" >&2
    exit 1
  fi
  if [ ! -e "$store" ]; then
    echo "appflow-gate: $store is not in the local store" >&2
    exit 1
  fi
  # The row a send attaches is judged here, and only for the shape that makes a
  # packet disappear: `ln -sfn <store path>` rows die by the hundred to one
  # garbage collection (123 of 314 rows in the live store on 2026-11-27 were
  # dead links). A directory is accepted whatever it holds — older rows carry
  # `.typ` sources and a submission sheet, newer ones `selection.json` — so this
  # widens the gate instead of pinning one file list.
  packets=${APPFLOW_PACKETS:-${XDG_STATE_HOME:-$HOME/.local/state}/appflow/submissions}
  live="$packets/$id"
  if [ -L "$live" ] && [ ! -d "$live" ]; then
    echo "appflow-gate: $live is a link whose artifact is gone — the row holds no packet" >&2
    echo "  materialize it: bash scripts/task/appflow-packet.sh --repair" >&2
    exit 1
  fi
  if [ -d "$live" ]; then
    echo "appflow-gate: live packet at $live ($(find "$live" -maxdepth 1 -type f | wc -l) files)"
  else
    echo "appflow-gate: no live packet for $id — the build above is not installed"
  fi
  # The addressee check. A letter written for another employer passes every
  # check above — measured 2026-12-04, when the Eficode packet shipped the
  # generic fallback's Baseten letter through this gate unread. A positive
  # check (the letter must name the company) cannot work: the German corpus
  # opens "Sehr geehrte Damen und Herren" and never names the employer at
  # all. What copy-paste reuse always does is name the *wrong* one, so the
  # check is negative: no other tracked employer's core name may appear.
  addr_fail=0
  row=$(get "/api/application-get?id=$(enc "$id")")
  own=$(jq -r '.[0].company // empty' <<<"$row")
  if [ -f "$work/letters/$id.json" ]; then
    letter_text=$(jq -r '[.salutation, .subject, (.paragraphs // [] | join(" "))] | join(" ")' \
      "$work/letters/$id.json")
    suffixes='s/ *\(GmbH\|AG\|SE\|KGaA\|KG\|UG\|gGmbH\|mbH\|Inc\.\?\|Ltd\.\?\|LLC\|plc\|SA\|SAS\|s\.r\.o\.\|oHG\|e\.V\.\|& Co\. KG\)\b.*//'
    own_core=$(printf '%s' "$own" | sed "s/ *([^)]*)//g; $suffixes")
    jq -r '.[].company // empty' <<<"$(get /api/applications-export)" |
      sed "s/ *([^)]*)//g; $suffixes" |
      awk 'length($0) >= 4' | sort -u >"$work/companies"
    while IFS= read -r other; do
      [ -n "$other" ] || continue
      [ "$other" = "$own_core" ] && continue
      esc=$(printf '%s' "$other" | sed 's/[][\.^$*+?{}|()]/\\&/g')
      if printf '%s' "$letter_text" | grep -qE "(^|[^A-Za-z0-9])$esc([^A-Za-z0-9]|\$)"; then
        echo "appflow-gate: FAIL the letter for $id names $other — written for another employer" >&2
        addr_fail=1
      fi
    done <"$work/companies"
  fi
  [ "$addr_fail" -eq 0 ] && echo "appflow-gate: addressee ok — no other employer named in the letter"
  echo "appflow-gate: packet built from the database for $id ($store)"
  [ "$addr_fail" -ne 0 ] && exit 1
  exit 0
fi

fail=0
note() {
  printf '%s\n' "$*"
}
bad() {
  printf 'FAIL %s\n' "$*" >&2
  fail=1
}

export_json=$(get /api/applications-export)
list_json=$(get '/api/applications?lim=5000')

export_n=$(jq 'length' <<<"$export_json")
list_n=$(jq 'length' <<<"$list_json")
if [ "$export_n" != "$list_n" ]; then
  bad "export has $export_n records, the row list has $list_n"
else
  note "ok   $export_n applications on both read paths"
fi

ids_export=$(jq -r '[.[].id] | sort | join(",")' <<<"$export_json")
ids_list=$(jq -r '[.[].id] | sort | join(",")' <<<"$list_json")
if [ "$ids_export" != "$ids_list" ]; then
  bad "the export and the row list name different applications"
else
  note "ok   the two lists name the same ids"
fi

# Timestamps are compared as seconds: the two serializers may disagree on the
# fractional part, which is not a data difference.
cat >"$work/compare.jq" <<'JQ'
def n: if type == "string" then sub("\\.[0-9]+"; "") else . end;
[$e | keys[] | select(. != "id") | . as $k
  | select(($e[$k] | n) != ($r[$k] | n))
  | {field: $k, export: $e[$k], row: ($r[$k] // null)}]
| select(length > 0)
JQ

sample=$(jq -r '[.[].id] | (.[0:8] + .[-8:]) | unique | .[]' <<<"$list_json")
checked=0
while IFS= read -r id; do
  [ -n "$id" ] || continue
  rec=$(jq -c --arg id "$id" '.[] | select(.id == $id)' <<<"$export_json")
  rows=$(get "/api/application-get?id=$(enc "$id")")
  row=$(jq -c '.[0] // empty' <<<"$rows")
  if [ -z "$row" ]; then
    bad "$id is in the export but application-get returns nothing"
    continue
  fi
  diff=$(jq -c --argjson e "$rec" --argjson r "$row" -f "$work/compare.jq" <<<null)
  if [ -n "$diff" ] && [ "$diff" != "null" ]; then
    bad "$id differs between export and row: $diff"
  fi
  checked=$((checked + 1))
done <<<"$sample"
note "ok   $checked sampled rows agree field for field"

docs=$(get /api/application-documents)
doc_n=$(jq 'length' <<<"$docs")
if [ "$doc_n" -eq 0 ]; then
  note "ok   no documents stored yet (nothing to verify, nothing to delete)"
else
  empty=$(jq '[.[] | select(.chars == 0 or (.sha256 | length) != 64)] | length' <<<"$docs")
  if [ "$empty" -ne 0 ]; then
    bad "$empty stored documents are empty or carry no digest"
  else
    note "ok   $doc_n documents, each non-empty with a digest"
  fi

  verified=0
  while IFS=$'\t' read -r app kind want; do
    [ -n "$app" ] || continue
    tmp=$(mktemp)
    get "/api/application-document?applicationId=$(enc "$app")" |
      jq -j --arg k "$kind" '[.[] | select(.kind == $k) | .body][0] // empty' >"$tmp"
    have=$(sha256sum "$tmp" | cut -d' ' -f1)
    rm -f "$tmp"
    if [ "$have" != "$want" ]; then
      bad "$app/$kind: stored digest does not match the text the API returns"
    fi
    verified=$((verified + 1))
    [ "$verified" -ge 5 ] && break
  done < <(jq -r '.[] | select(.kind == "jd") | [.applicationId, .kind, .sha256] | @tsv' <<<"$docs")
  note "ok   $verified document digests match their bytes"
fi

if [ "$fail" -ne 0 ]; then
  echo "FAIL: the database is not yet the only copy — do not delete a file." >&2
  exit 1
fi
echo "PASS: rows, export and text agree; packet proof is separate (task apps:gate:packet -- <id>)."
