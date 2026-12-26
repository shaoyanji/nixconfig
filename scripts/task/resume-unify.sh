#!/usr/bin/env bash
# scripts/task/resume-unify.sh — one resume, one template: parity gate + planner.
# Spec: docs/resume-unification.md.
#
#   check (default)   read-only: report each leg ok/DRIFT; exit 1 on any drift
#   plan              print the gh api -X PATCH /gists/<id> payloads, no writes
#   apply             execute the plan; only with APPLY=1
#
# Env overrides (file: prefix reads a local fixture, no network):
#   CANONICAL VENDORED LEBENSLAUF CV_TYP MCP_CV_TYP RESUME_GIST
#   LEBENSLAUF_GIST CACHE_DIR MATT_GIST
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
canonical=${CANONICAL:-${APPFLOW_RESUME:-$HOME/.config/appflow/resume.json}}
vendored=${VENDORED:-$repo/lib/matt/resume.json}
lebenslauf=${LEBENSLAUF:-$repo/lib/matt/lebenslauf.json}
cv_typ=${CV_TYP:-$repo/lib/matt/cv.typ}
mcp_cv_typ=${MCP_CV_TYP:-https://raw.githubusercontent.com/shaoyanji/resume-mcp/main/cv.typ}
resume_gist=${RESUME_GIST:-b7b844737e6469c9160bf41aa8970068}
lebenslauf_gist=${LEBENSLAUF_GIST:-541b117a49173c4ba8c23b5d126b1fd1}
cache_dir=${CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/nixconfig/resume-unify}
matt_gist=${MATT_GIST:-$repo/scripts/task/matt-gist.sh}
cmd=${1:-check}

# The public projection: the five contact fields are the only lossy strip
# (same rule as matt-gist.sh sync).
project_jq='del(.basics.email, .basics.phone, .basics.location, .basics.image, .basics.signature)
  | .basics |= (if . == null then null else . end)'

die() { printf 'resume-unify: %s\n' "$*" >&2; exit 2; }

[ -r "$canonical" ] || die "canonical resume unreadable: $canonical"
[ -r "$vendored" ] || die "projection unreadable: $vendored"
[ -r "$lebenslauf" ] || die "German corpus unreadable: $lebenslauf"
[ -r "$cv_typ" ] || die "cv.typ unreadable: $cv_typ"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$cache_dir"

# resolve_gist <spec> <filename> <out>: file: reads a fixture; else gh, curl, then cache.
resolve_gist() {
  local spec=$1 file=$2 out=$3 cache="$cache_dir/$1-$2"
  if [[ $spec == file:* ]]; then
    cat "${spec#file:}" >"$out" || return 1
    return 0
  fi
  mkdir -p "$cache_dir"
  if command -v gh >/dev/null 2>&1 &&
    gh gist view "$spec" --raw >"$out.tmp" 2>/dev/null && [ -s "$out.tmp" ]; then
    mv "$out.tmp" "$out"
    cp "$out" "$cache" 2>/dev/null || true
    return 0
  fi
  rm -f "$out.tmp"
  if curl -fsSL "https://gist.githubusercontent.com/${GIST_OWNER:-shaoyanji}/$spec/raw/$file" \
    >"$out.tmp" 2>/dev/null && [ -s "$out.tmp" ]; then
    mv "$out.tmp" "$out"
    cp "$out" "$cache" 2>/dev/null || true
    return 0
  fi
  rm -f "$out.tmp"
  if [ -s "$cache" ]; then
    echo "resume-unify: gist $spec unreachable; using cached $cache" >&2
    cp "$cache" "$out"
    return 0
  fi
  echo "resume-unify: gist $spec unreachable and no cache at $cache" >&2
  return 1
}

# resolve_mcp_cv <out>: file: or a local path copies; else curl the raw URL, then cache.
resolve_mcp_cv() {
  local out=$1 cache="$cache_dir/mcp-cv.typ" spec=$mcp_cv_typ
  if [[ $spec == file:* ]]; then
    cat "${spec#file:}" >"$out" || return 1
    return 0
  fi
  if [ -f "$spec" ]; then
    cp "$spec" "$out"
    return 0
  fi
  if curl -fsSL "$spec" >"$out.tmp" 2>/dev/null && [ -s "$out.tmp" ]; then
    mv "$out.tmp" "$out"
    cp "$out" "$cache" 2>/dev/null || true
    return 0
  fi
  rm -f "$out.tmp"
  if [ -s "$cache" ]; then
    echo "resume-unify: resume-mcp cv.typ unreachable; using cached $cache" >&2
    cp "$cache" "$out"
    return 0
  fi
  return 1
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

json_equal() { # a.json b.json
  jq -e -n --slurpfile a "$1" --slurpfile b "$2" '($a[0] // null) == ($b[0] // null)' >/dev/null 2>&1
}

# differing_keys <a.json> <b.json> <label_a> <label_b>
# One line per differing top-level key, with its count on each side.
differing_keys() {
  jq -rn --slurpfile a "$1" --slurpfile b "$2" --arg la "$3" --arg lb "$4" '
    def cnt: if type == "array" then "\(length)" elif type == "object" then "object"
             elif . == null then "absent" else "scalar" end;
    ($a[0] // {}) as $x | ($b[0] // {}) as $y
    | (([$x | keys_unsorted] + [$y | keys_unsorted]) | flatten | unique) as $keys
    | $keys[] as $k
    | select(($x[$k] // null) != ($y[$k] // null))
    | "\($k): \($la) \($x[$k] | cnt), \($lb) \($y[$k] | cnt)"'
}

report_leg() { # name a.json b.json label_a label_b
  local name=$1 a=$2 b=$3 la=$4 lb=$5
  if json_equal "$a" "$b"; then
    echo "ok     $name"
    return 0
  fi
  echo "DRIFT  $name"
  differing_keys "$a" "$b" "$la" "$lb" | sed 's/^/       /'
  return 1
}

# expected_de <corpus> <current-gist> <canonical-en> <out>:
# carry the identity block from the current gist, then reconcile dates and
# language levels from the English canonical (same rules as matt-gist.sh push).
expected_de() {
  local corpus=$1 gist=$2 en=$3 out=$4 stage="$tmp/de-stage.json"
  jq --slurpfile old <(jq -c '.' "$gist") '
    ($old[0].basics // {}) as $b
    | .basics = ((.basics // {}) + {
        email: $b.email, location: $b.location,
        profiles: $b.profiles, image: $b.image, signature: $b.signature
      } | with_entries(select(.value != null)))
  ' "$corpus" >"$stage" || return 1
  jq --slurpfile en <(jq -c '.' "$en") '
    def canon: ascii_downcase
      | if . == "englisch" then "english" elif . == "deutsch" then "german" else . end;
    def de_level:
      ascii_downcase as $f
      | if ($f | test("^(native|muttersprache)")) then "Muttersprache" else . end;
    ($en[0]) as $e
    | ($e.work | map({key: .name, value: .}) | from_entries) as $byName
    | ($e.languages // []) as $langs
    | .work |= map(
        . as $w | ($byName[$w.name] // null) as $src
        | if $src == null then .
          else .startDate = $src.startDate | .endDate = ($src.endDate // "")
          end
      )
    | .languages |= [
        .[] as $l
        | ($langs[] | select((.language | canon) == ($l.language | canon)) | .fluency | de_level) as $level
        | {language: $l.language, fluency: $level}
      ]
  ' "$stage" >"$out" || return 1
  jq -S . "$out" >"$out.tmp" && mv "$out.tmp" "$out"
}

run_check() {
  local drift=0 local_sha mcp_sha

  # 1. canonical -> projection (contact block stripped from both sides)
  if jq -S "$project_jq" "$canonical" >"$tmp/canon-proj.json" 2>/dev/null &&
    jq -S . "$vendored" >"$tmp/vendored.json" 2>/dev/null; then
    report_leg "canonical -> projection ($vendored)" \
      "$tmp/canon-proj.json" "$tmp/vendored.json" canonical projection || drift=1
  else
    echo "DRIFT  canonical -> projection ($vendored): unreadable JSON"
    drift=1
  fi

  # 2. canonical -> English gist (public copy: phone removed, as matt-gist push)
  jq -S 'del(.basics.phone)' "$canonical" >"$tmp/canon-public.json" 2>/dev/null
  if resolve_gist "$resume_gist" resume.json "$tmp/gist-en.raw" &&
    jq -S . "$tmp/gist-en.raw" >"$tmp/gist-en.json" 2>/dev/null; then
    report_leg "canonical -> gist resume.json ($resume_gist)" \
      "$tmp/canon-public.json" "$tmp/gist-en.json" canonical gist || drift=1
  else
    echo "DRIFT  canonical -> gist resume.json ($resume_gist): gist unreadable"
    drift=1
  fi

  # 3. German corpus -> German gist (merged identity + reconciled facts)
  if resolve_gist "$lebenslauf_gist" lebenslauf.json "$tmp/gist-de.raw" &&
    jq -S . "$tmp/gist-de.raw" >"$tmp/gist-de.json" 2>/dev/null &&
    expected_de "$lebenslauf" "$tmp/gist-de.raw" "$canonical" "$tmp/expected-de.json" 2>/dev/null; then
    report_leg "German corpus -> gist lebenslauf.json ($lebenslauf_gist)" \
      "$tmp/expected-de.json" "$tmp/gist-de.json" expected gist || drift=1
  else
    echo "DRIFT  German corpus -> gist lebenslauf.json ($lebenslauf_gist): comparison failed"
    drift=1
  fi

  # 4. template parity by sha256
  local_sha=$(sha256_of "$cv_typ")
  if resolve_mcp_cv "$tmp/mcp-cv.typ"; then
    mcp_sha=$(sha256_of "$tmp/mcp-cv.typ")
    if [ "$local_sha" = "$mcp_sha" ]; then
      echo "ok     cv.typ sha256 parity ($local_sha)"
    else
      echo "DRIFT  cv.typ sha256: $cv_typ $local_sha, resume-mcp $mcp_sha"
      drift=1
    fi
  else
    echo "DRIFT  cv.typ: cannot fetch resume-mcp copy from $mcp_cv_typ"
    drift=1
  fi

  # 5. coverage is owned by matt-gist.sh drift — call it, do not duplicate it
  if bash "$matt_gist" drift >"$tmp/matt-gist.out" 2>&1; then
    echo "ok     coverage: matt-gist.sh drift"
  else
    echo "DRIFT  coverage: matt-gist.sh drift"
    sed 's/^/       /' "$tmp/matt-gist.out"
    drift=1
  fi

  return "$drift"
}

# build_plan <out.json>: expected gist contents and the PATCH payloads, no writes.
build_plan() {
  local out=$1 chg_en=false chg_de=false
  resolve_gist "$resume_gist" resume.json "$tmp/gist-en.raw" || return 1
  resolve_gist "$lebenslauf_gist" lebenslauf.json "$tmp/gist-de.raw" || return 1
  jq -S 'del(.basics.phone)' "$canonical" >"$tmp/expected-en.json" || return 1
  expected_de "$lebenslauf" "$tmp/gist-de.raw" "$canonical" "$tmp/expected-de.json" || return 1
  if ! (jq -S . "$tmp/gist-en.raw" >"$tmp/gist-en.json" 2>/dev/null &&
    json_equal "$tmp/expected-en.json" "$tmp/gist-en.json"); then
    chg_en=true
  fi
  if ! (jq -S . "$tmp/gist-de.raw" >"$tmp/gist-de.json" 2>/dev/null &&
    json_equal "$tmp/expected-de.json" "$tmp/gist-de.json"); then
    chg_de=true
  fi
  jq -n \
    --arg gist_en "$resume_gist" --arg file_en "resume.json" \
    --rawfile content_en "$tmp/expected-en.json" --argjson changed_en "$chg_en" \
    --arg gist_de "$lebenslauf_gist" --arg file_de "lebenslauf.json" \
    --rawfile content_de "$tmp/expected-de.json" --argjson changed_de "$chg_de" '
    [
      {
        gist: $gist_en, filename: $file_en, changed: $changed_en,
        command: "gh api -X PATCH /gists/\($gist_en) --input -",
        payload: {files: {($file_en): {content: $content_en}}}
      },
      {
        gist: $gist_de, filename: $file_de, changed: $changed_de,
        command: "gh api -X PATCH /gists/\($gist_de) --input -",
        payload: {files: {($file_de): {content: $content_de}}}
      }
    ]' >"$out"
}

run_plan() {
  build_plan "$tmp/plan.json" || die "cannot build the plan (gist or canonical unreadable)"
  jq . "$tmp/plan.json"
}

run_apply() {
  [ "${APPLY:-0}" = 1 ] || die "apply writes public gists; set APPLY=1 to run the plan"
  build_plan "$tmp/plan.json" || die "cannot build the plan (gist or canonical unreadable)"
  command -v gh >/dev/null 2>&1 || die "gh is needed to patch the gists"
  local n i gist file changed
  n=$(jq 'length' "$tmp/plan.json")
  for ((i = 0; i < n; i++)); do
    gist=$(jq -r ".[$i].gist" "$tmp/plan.json")
    file=$(jq -r ".[$i].filename" "$tmp/plan.json")
    changed=$(jq -r ".[$i].changed" "$tmp/plan.json")
    if [ "$changed" != true ]; then
      echo "skip   $file ($gist): already at parity"
      continue
    fi
    if jq -c ".[$i].payload" "$tmp/plan.json" | gh api -X PATCH "/gists/$gist" --input - >/dev/null; then
      echo "wrote  $file ($gist)"
    else
      echo "failed $file ($gist)" >&2
      exit 1
    fi
  done
}

case "$cmd" in
  check | "") run_check || exit 1 ;;
  plan) run_plan ;;
  apply) run_apply ;;
  *)
    echo "usage: resume-unify.sh [check|plan|apply]" >&2
    exit 2
    ;;
esac
