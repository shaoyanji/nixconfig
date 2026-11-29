#!/usr/bin/env bash
# Regression fixture for `checks:site:routing` (scripts/task/site-routing-check.sh).
#
# The gate exists because routing is the one CV defect no other gate can see. A
# page whose CV anchor points at another subject's PDF resolves, downloads and
# carries `download` — `site-links.sh` is satisfied — and the reader gets the
# wrong document. `site-routing.sh` judges that, but it ran only inside the
# `matt-site` derivation: the build a deploy actually publishes had no
# standalone answer, and a copy of one had none at all.
#
# The fixture seeds a build that routes correctly, then one defect per case:
# a stale href, two anchors on a page, a page the build dropped, a CV the record
# names but the build does not ship, a German record that disagrees with its
# English twin, a record with no `cv`, an index pointing at a tailored CV, and an
# anchor with no href. The cannot-tell paths are the wrapper's: an attr that does
# not evaluate, a build this tree does not have, a record directory that is not
# there, and a DIR that is not a directory. The attr branch runs against a stub
# `nix`, so no build budget and no store path is required.
#
# Coverage is asserted both ways, so deleting a case cannot silently shrink it.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate=${GATE:-$repo/scripts/task/site-routing-check.sh}
judge=${JUDGE:-$repo/scripts/task/site-routing.sh}

for f in "$gate" "$judge"; do
  [ -f "$f" ] || {
    echo "fixture: no script at $f" >&2
    exit 2
  }
done

expected="a build that routes every page passes
a page that links the wrong CV fails
a page with two CV anchors fails
a page missing from the build fails
a CV the record names but the build omits fails
a German twin that disagrees with its record fails
a record that names no CV fails
an index pointing at a tailored CV fails
an anchor with no href fails
a single-quoted CV anchor counts
a class list still names the CV anchor
a second anchor in single quotes is not invisible
the attr resolving to a real build passes
a build this tree does not have cannot tell
an attr that does not evaluate cannot tell
a missing record directory cannot tell
a DIR that is not a directory cannot tell"

tmp="$(mktemp -d)"
cleanup() { rm -rf "$tmp"; }
trap cleanup EXIT

good="$tmp/good"
art="$good/art"
recs="$good/records"
mkdir -p "$art/work" "$art/de/work" "$art/brief" "$art/de/brief" "$recs"

anchor() { # $1 href, $2 path -> a page with one CV anchor
  printf '<html><body><a class="cv" href="%s">CV</a></body></html>\n' "$1" >"$2"
}

anchor "cv.pdf" "$art/index.html"
anchor "../cv-de.pdf" "$art/de/index.html"
anchor "../cv-software.pdf" "$art/work/platform.html"
anchor "../../cv-software-de.pdf" "$art/de/work/platform.html"
anchor "../cv-platform.pdf" "$art/brief/consulting.html"
anchor "../../cv-platform-de.pdf" "$art/de/brief/consulting.html"

for pdf in cv.pdf cv-de.pdf cv-software.pdf cv-software-de.pdf \
  cv-platform.pdf cv-platform-de.pdf; do
  : >"$art/$pdf"
done

printf '{"platform": {"cv": "software"}}\n' >"$recs/cases.json"
printf '{"platform": {"cv": "software"}}\n' >"$recs/cases.de.json"
printf '{"consulting": {"cv": "platform"}}\n' >"$recs/briefs.json"
printf '{"consulting": {"cv": "platform"}}\n' >"$recs/briefs.de.json"

stub="$tmp/bin"
mkdir -p "$stub"
cat >"$stub/nix" <<'EOF'
#!/usr/bin/env bash
# Stand-in for `nix eval --raw <ref>.outPath`: the fixture decides what this tree
# built. STUB_RC simulates an attribute that does not evaluate here.
if [ "${STUB_RC:-0}" != 0 ]; then
  echo "error: attribute does not exist" >&2
  exit "${STUB_RC}"
fi
printf '%s\n' "$STUB_BUILT"
EOF
chmod +x "$stub/nix"

sub() { # file old new
  python3 - "$1" "$2" "$3" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
path.write_text(path.read_text().replace(sys.argv[2], sys.argv[3]))
PY
}

fail=0
cases=0
ran=()

check_result() { # name want needle rc out
  local name=$1 want=$2 needle=$3 rc=$4 out=$5 part missing=""
  if [ "$rc" != "$want" ]; then
    echo "FAIL ${name}: exit ${rc}, want ${want}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  while IFS= read -r part; do
    [ -n "$part" ] || continue
    grep -qF -- "$part" <<<"$out" || missing+=" '${part}'"
  done <<<"$(printf '%s' "$needle" | tr '|' '\n')"
  if [ -n "$missing" ]; then
    echo "FAIL ${name}: output lacks${missing}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  echo "ok   ${name} (exit ${rc})"
}

prepare() { # dir -> a fresh copy of the good build and its records
  mkdir -p "$1"
  cp -a "$good/." "$1/"
}

run_dir() { # name want needle [prep]
  local name=$1 want=$2 needle=$3 prep=${4:-:}
  cases=$((cases + 1))
  ran+=("$name")
  local d="$tmp/c$cases" out rc
  prepare "$d"
  ( cd "$d" && eval "$prep" )
  out="$(DIR="$d/art" RECORDS="$d/records" EVAL_TIMEOUT=5 bash "$gate" 2>&1)"
  rc=$?
  check_result "$name" "$want" "$needle" "$rc" "$out"
}

run_env() { # name want needle VAR=value ...
  local name=$1 want=$2 needle=$3
  shift 3
  cases=$((cases + 1))
  ran+=("$name")
  local d="$tmp/c$cases" out rc
  prepare "$d"
  out="$(env "$@" bash "$gate" 2>&1)"
  rc=$?
  check_result "$name" "$want" "$needle" "$rc" "$out"
}

run_dir "a build that routes every page passes" 0 \
  "6 pages offer the CV their record names|2 variants: platform, software"

run_dir "a page that links the wrong CV fails" 1 \
  "record names cv-software.pdf, page links ../cv-platform.pdf" \
  "sub art/work/platform.html 'href=\"../cv-software.pdf\"' 'href=\"../cv-platform.pdf\"'"

run_dir "a page with two CV anchors fails" 1 \
  "2 CV anchors (want exactly one)" \
  "printf '<a class=\"cv\" href=\"../cv-software.pdf\">again</a>\n' >>art/work/platform.html"

run_dir "a page missing from the build fails" 1 \
  "work/platform.html: missing from the artifact" \
  "rm art/work/platform.html"

run_dir "a CV the record names but the build omits fails" 1 \
  "which the artifact does not ship" \
  "rm art/cv-software.pdf"

run_dir "a German twin that disagrees with its record fails" 1 \
  "German record names platform, English names software" \
  "jq '.[\"platform\"].cv = \"platform\"' records/cases.de.json >records/tmp && mv records/tmp records/cases.de.json"

run_dir "a record that names no CV fails" 1 \
  "the record names no CV" \
  "jq 'del(.[\"consulting\"].cv)' records/briefs.json >records/tmp && mv records/tmp records/briefs.json"

run_dir "an index pointing at a tailored CV fails" 1 \
  "record names cv.pdf, page links cv-software.pdf" \
  "sub art/index.html 'href=\"cv.pdf\"' 'href=\"cv-software.pdf\"'"

run_dir "an anchor with no href fails" 1 \
  "the CV anchor carries no href" \
  "sub art/work/platform.html '<a class=\"cv\" href=\"../cv-software.pdf\">' '<a class=\"cv\">'"

# The judge matched `class="cv"` and `href="..."` as literal text, so the other
# two quoting forms HTML allows made an anchor invisible. A page with one visible
# and one single-quoted anchor counted one and passed while it shipped two CVs —
# the exact defect the two-anchor rule exists for — and a page whose only anchor
# was single-quoted or carried a class list was refused as having none.
printf '%s\n' "<html><body><a class='cv' href='../cv-software.pdf'>CV</a></body></html>" \
  >"$tmp/alt-single.html"
printf '%s\n' "<html><body><a class='cv btn' href='../cv-software.pdf'>CV</a></body></html>" \
  >"$tmp/alt-class.html"
printf '%s\n' "<html><body><a class=\"cv\" href=\"../cv-software.pdf\">CV</a><a class='cv' href='../cv-platform.pdf'>x</a></body></html>" \
  >"$tmp/alt-two.html"

run_dir "a single-quoted CV anchor counts" 0 \
  "6 pages offer the CV their record names" \
  "cp \"$tmp/alt-single.html\" art/work/platform.html"

run_dir "a class list still names the CV anchor" 0 \
  "6 pages offer the CV their record names" \
  "cp \"$tmp/alt-class.html\" art/work/platform.html"

run_dir "a second anchor in single quotes is not invisible" 1 \
  "2 CV anchors (want exactly one)" \
  "cp \"$tmp/alt-two.html\" art/work/platform.html"

run_env "the attr resolving to a real build passes" 0 \
  "6 pages offer the CV their record names" \
  "PATH=$stub:$PATH" "STUB_BUILT=$art" "ATTR=sites.matt-site" "RECORDS=$recs"

run_env "a build this tree does not have cannot tell" 2 \
  "is not built here|task matt:build" \
  "PATH=$stub:$PATH" "STUB_BUILT=$tmp/never-built" "RECORDS=$recs"

run_env "an attr that does not evaluate cannot tell" 2 \
  "does not evaluate here" \
  "PATH=$stub:$PATH" "STUB_BUILT=$art" "STUB_RC=1" "RECORDS=$recs"

run_env "a missing record directory cannot tell" 2 \
  "no record at" \
  "DIR=$art" "RECORDS=$tmp/no-records"

run_env "a DIR that is not a directory cannot tell" 2 \
  "is not a directory" \
  "DIR=$tmp/not-a-dir" "RECORDS=$recs"

for name in "${ran[@]}"; do
  grep -qxF -- "$name" <<<"$expected" || {
    echo "FAIL unlisted case: ${name}"
    fail=1
  }
done
while IFS= read -r name; do
  [ -n "$name" ] || continue
  grep -qxF -- "$name" <<<"$(printf '%s\n' "${ran[@]}")" || {
    echo "FAIL case never ran: ${name}"
    fail=1
  }
done <<<"$expected"

echo "site-routing fixture: ${cases} cases"
[ "$fail" = 0 ] || exit 1
