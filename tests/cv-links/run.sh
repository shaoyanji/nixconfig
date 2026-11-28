#!/usr/bin/env bash
# Fixture for scripts/task/cv-links-check.sh — the browser half of a CV publish.
#
# The gate asks two questions the site build cannot: does every CV URL answer
# `application/pdf` with real bytes, and does a click on its anchor actually save a
# PDF. Both need the network and headless Chrome, so nothing here could run in CI
# and nothing tested a single failure path. This fixture stubs the three tools the
# gate shells out to — `curl` for the headers, `agent-browser` for the clicks,
# `pdfinfo` for the page count — and drives each refusal:
#
#   a wrong Content-Type, a header the server does not answer for at all, a click
#   that saves nothing, a click that saves HTML, a saved file pdfinfo cannot read,
#   a page that never opens, the 2026-11-21 stall the gate's retry exists for
#   (measured: the first `open` of a session times out, the next call works, and a
#   gate without the retry reported a failure that was not one), and a
#   garbage-collected out-link, which `-e` follows to nothing and calls absent, a
#   CV the build no longer carries but the site still serves, and an artifact path
#   that is not there at all — the last two skipped the comparison and passed.
#
# Every case before the last one runs with `ARTIFACT=` empty, so the reference
# half of the gate had no fixture at all; the GC case is what proves it is read.
#
# Coverage is asserted both ways among the cases that ran, as in tests/cv-letter.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/cv-links-check.sh"

[ -r "$gate" ] || {
  echo "fixture: $gate is missing" >&2
  exit 2
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

stub="$work/bin"
heads="$work/headers"
state="$work/state"
mkdir -p "$stub" "$heads" "$state"

base="https://proof.invalid"

# `curl -fsSI "$base/$f"` — the stub answers with the headers the case wrote for
# that filename, and exits 22 (what curl -f does) when it has none.
cat >"$stub/curl" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do url=$arg; done
name=${url##*/}
if [ -r "${CURL_DIR:?}/$name" ]; then
  cat "${CURL_DIR:?}/$name"
  exit 0
fi
exit 22
EOF

# `--download-path DIR open URL` and `download SELECTOR DEST`, plus `close`.
# OPEN_FAIL_URLS names URLs whose first OPEN_FAIL_TIMES opens fail; DOWNLOAD_MISSING
# saves nothing, DOWNLOAD_HTML saves a page instead of a PDF.
cat >"$stub/agent-browser" <<'EOF'
#!/usr/bin/env bash
set -u

case " $* " in
  *" close "*) exit 0 ;;
esac

dir=""
url=""
dest=""
while [ $# -gt 0 ]; do
  case $1 in
    --download-path)
      dir=$2
      shift 2
      ;;
    open)
      url=$2
      shift 2
      ;;
    download)
      dest=$3
      shift 3
      ;;
    *) shift ;;
  esac
done

if [ -n "$url" ]; then
  printf '%s\n' "$url" >>"${STUB_STATE:?}/opens"
  case " ${OPEN_FAIL_URLS:-} " in
    *" $url "*)
      seen=$(grep -cxF -- "$url" "${STUB_STATE:?}/opens")
      if [ "$seen" -le "${OPEN_FAIL_TIMES:-1}" ]; then
        echo "agent-browser: open timed out" >&2
        exit 3
      fi
      ;;
  esac
  exit 0
fi

if [ -n "$dest" ]; then
  # `download` names the destination itself and carries no --download-path, which
  # is exactly the trap the gate documents: a checker watching its own guess times
  # out while the file sits elsewhere.
  mkdir -p "$(dirname "$dest")"
  if [ "${DOWNLOAD_MISSING:-0}" = 1 ]; then
    exit 0
  fi
  if [ "${DOWNLOAD_HTML:-0}" = 1 ]; then
    printf '<html><body>not a CV</body></html>\n' >"$dest"
    exit 0
  fi
  printf '%%PDF-1.7\nfixture bytes\n' >"$dest"
  exit 0
fi

exit 0
EOF

# A saved file that is not a readable PDF: pdfinfo exits non-zero and prints
# nothing, which is what a truncated download looks like. PDFINFO_FAIL names the
# one file it rejects, so the case can assert that the rest of the sweep still
# reached a verdict.
cat >"$stub/pdfinfo" <<'EOF'
#!/usr/bin/env bash
if [ -n "${PDFINFO_FAIL:-}" ] && [ "${1##*/}" = "$PDFINFO_FAIL" ]; then
  echo "pdfinfo: syntax error in dict" >&2
  exit 1
fi
printf 'Pages:          2\n'
EOF
# `site-copies-check.sh` runs `nix eval --raw .#sites.matt-site.outPath`; the
# fixture decides what this tree built, as tests/site-copies does, so the ARTIFACT
# cases can name a reference the gate accepts as this build's.
cat >"$stub/nix" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${STUB_BUILT:?}"
EOF
chmod +x "$stub/curl" "$stub/agent-browser" "$stub/pdfinfo" "$stub/nix"

# The six CV files the gate asks for headers on, all good unless a case changes one.
for f in cv.pdf cv-de.pdf cv-energy.pdf cv-energy-de.pdf cv-software.pdf cv-software-de.pdf; do
  printf 'HTTP/1.1 200 OK\r\nContent-Type: application/pdf\r\nContent-Length: 20000\r\n' >"$heads/$f"
done

# An artifact this tree built, carrying five of the six CVs and the exact bytes the
# download stub saves, so only the absent file can fail the byte comparison.
artifact="$work/artifact"
mkdir -p "$artifact"
for f in cv.pdf cv-de.pdf cv-energy.pdf cv-energy-de.pdf cv-software.pdf; do
  printf '%%PDF-1.7\nfixture bytes\n' >"$artifact/$f"
done
artifact=$(readlink -f "$artifact")

EXPECTED=(
  "a clean site passes every header and every click"
  "a header that is not a PDF type is refused"
  "a click that saves nothing is refused"
  "a click that saves a page, not a PDF, is refused"
  "a header the server refuses is one FAIL, not the end of the sweep"
  "a PDF pdfinfo cannot read is one FAIL, not the end of the sweep"
  "a first open that stalls is retried, not reported"
  "a page that never opens is refused"
  "a garbage-collected out-link refuses before any request"
  "a CV this build does not carry is refused"
  "an artifact that is not there cannot tell"
)

ran=()
failed=0
code=0

# run <case> <env...> -- uses the gate with the stubs in front of PATH.
run_gate() {
  local case=$1
  shift
  ran+=("$case")
  code=0
  env "PATH=$stub:$PATH" "AGENT_BROWSER=$stub/agent-browser" "ARTIFACT=" \
    "CURL_DIR=$heads" "STUB_STATE=$state" "STUB_BUILT=${STUB_BUILT:-}" "$@" bash "$gate" "$base" \
    >"$work/out" 2>"$work/err" || code=$?
}

fail() {
  printf 'FAIL %s: %s\n' "$1" "$2" >&2
  [ -s "$work/out" ] && tail -3 "$work/out" | sed 's/^/  out: /' >&2
  [ -s "$work/err" ] && tail -3 "$work/err" | sed 's/^/  err: /' >&2
  failed=1
}

expect() { # case want needle
  local case=$1 want=$2 needle=$3
  if [ "$code" != "$want" ]; then
    fail "$case" "exit $code, expected $want"
  elif [ -n "$needle" ] && ! grep -qF -- "$needle" "$work/out" "$work/err"; then
    fail "$case" "nothing names \"$needle\""
  fi
}

# Reset the per-case state so an open counted in one case cannot excuse another.
reset_state() { : >"$state/opens"; }

reset_state
run_gate "a clean site passes every header and every click"
expect "a clean site passes every header and every click" 0 "14 ok, 0 failed"

# Full-sized on purpose: the size floor is a separate refusal, so a case for the
# type has to be large enough that only the type can fail it.
printf 'HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 20000\r\n' >"$heads/cv.pdf"
reset_state
run_gate "a header that is not a PDF type is refused"
expect "a header that is not a PDF type is refused" 1 "cv.pdf: code=200 type=text/html"
printf 'HTTP/1.1 200 OK\r\nContent-Type: application/pdf\r\nContent-Length: 20000\r\n' >"$heads/cv.pdf"

reset_state
run_gate "a click that saves nothing is refused" DOWNLOAD_MISSING=1
expect "a click that saves nothing is refused" 1 "nothing saved"

reset_state
run_gate "a click that saves a page, not a PDF, is refused" DOWNLOAD_HTML=1
expect "a click that saves a page, not a PDF, is refused" 1 "not a PDF"

# `curl -fsSI` exits non-zero when the server answers 404 or not at all, and a
# bare command substitution under `set -e` took that status out of the script:
# the five headers after this file and the whole click leg went unread, and the
# only sign of it was exit 22 with no FAIL line. One absent file costs one FAIL.
rm -f "$heads/cv-software-de.pdf"
reset_state
run_gate "a header the server refuses is one FAIL, not the end of the sweep"
expect "a header the server refuses is one FAIL, not the end of the sweep" 1 \
  "cv-software-de.pdf: no response (curl -f status 22)"
if ! grep -qF -- "13 ok, 1 failed" "$work/out"; then
  fail "a header the server refuses is one FAIL, not the end of the sweep" \
    "the sweep stopped early or the clicks were skipped"
fi
printf 'HTTP/1.1 200 OK\r\nContent-Type: application/pdf\r\nContent-Length: 20000\r\n' >"$heads/cv-software-de.pdf"

# The same shape one step later: `pdfinfo` on a file that is not a readable PDF
# exits 1, and `pages=$(...)` ended the run there instead of counting a FAIL.
reset_state
run_gate "a PDF pdfinfo cannot read is one FAIL, not the end of the sweep" PDFINFO_FAIL=cv-energy-de.pdf
expect "a PDF pdfinfo cannot read is one FAIL, not the end of the sweep" 1 \
  "cv-energy-de.pdf: not a readable PDF (pdfinfo status 1)"
if ! grep -qF -- "13 ok, 1 failed" "$work/out"; then
  fail "a PDF pdfinfo cannot read is one FAIL, not the end of the sweep" \
    "the click leg stopped early"
fi

# The 2026-11-21 stall: the first open of the page fails, the retry works, and the
# gate must not call that a broken link.
reset_state
run_gate "a first open that stalls is retried, not reported" \
  "OPEN_FAIL_URLS=$base/work/nixos-fleet" "OPEN_FAIL_TIMES=1"
expect "a first open that stalls is retried, not reported" 0 "14 ok, 0 failed"

reset_state
run_gate "a page that never opens is refused" \
  "OPEN_FAIL_URLS=$base/brief/platform" "OPEN_FAIL_TIMES=99"
expect "a page that never opens is refused" 1 "/brief/platform: could not open"

# A GC'd out-link is still an out-link: `-e` follows it to nothing and calls the
# copy absent, which skips both the guard and the byte comparison below, so the
# gate goes green against no reference at all. The shape is real — `/tmp/matt-site`
# stops resolving the first time a store collection runs (`-L` true, `-e` false).
ln -sfn "$work/gone" "$work/matt-site"
reset_state
run_gate "a garbage-collected out-link refuses before any request" "ARTIFACT=$work/matt-site"
expect "a garbage-collected out-link refuses before any request" 2 "is not this tree's build"
if grep -qF -- "== headers" "$work/out"; then
  fail "a garbage-collected out-link refuses before any request" "reached the header sweep"
fi

# The artifact guard proves the copy is this tree's build; it says nothing about
# which CVs that build makes. A CV the site still serves and this build no longer
# carries has no artifact to hash against, and the gate used to report it as ok —
# a retired CV kept alive by the deployment, green in every local gate.
reset_state
run_gate "a CV this build does not carry is refused" "ARTIFACT=$artifact" "STUB_BUILT=$artifact"
expect "a CV this build does not carry is refused" 1 "cv-software-de.pdf: $artifact carries no such file"

# A non-empty ARTIFACT is the caller asking for a comparison; a path that is not
# there cannot answer it, and skipping the comparison silently is how this gate
# went green against no reference at all.
reset_state
run_gate "an artifact that is not there cannot tell" "ARTIFACT=$work/no-such-artifact"
expect "an artifact that is not there cannot tell" 2 "cannot tell"

for case in "${EXPECTED[@]}"; do
  seen=0
  for ran_case in "${ran[@]}"; do
    [ "$ran_case" = "$case" ] && seen=1
  done
  [ "$seen" = 1 ] || fail "$case" "listed in EXPECTED but never ran"
done
for ran_case in "${ran[@]}"; do
  seen=0
  for case in "${EXPECTED[@]}"; do
    [ "$ran_case" = "$case" ] && seen=1
  done
  [ "$seen" = 1 ] || fail "$ran_case" "ran but is not in EXPECTED"
done

if [ "$failed" != 0 ]; then
  echo "cv-links: fixture failed" >&2
  exit 1
fi
printf 'ok   cv-links: %d cases, every tool stubbed (no network, no Chrome)\n' "${#EXPECTED[@]}"
