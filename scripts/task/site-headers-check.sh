#!/usr/bin/env bash
# site-headers-check.sh — the headers a Pages deploy is consumed for are the
# headers the build declares.
#
# `_headers` is the one file no byte gate can see. Pages reads it at deploy time
# and never serves it: `checks:site:published` skips it (its bytes are not a
# response) and `checks:site:orphans` lists it as consumed (it never answers
# 200). So a cache-rule edit can be committed and never deployed while all 28
# served files stay byte-identical, and every CV downloads under yesterday's
# policy indefinitely — the drift exists, and both gates are green.
#
# This asks the live server the only question left: what does it actually apply?
# The rules come from the build's `_headers`, every path a rule covers is resolved
# live (`*` expanded over every built file it matches, so a rule naming nothing is
# a "cannot tell" rather than a silent pass and one file passing cannot vouch for
# the rest), and each declared header must be present with the declared value. A
# PDF is additionally required to download as `application/pdf`: the CV a
# recruiter saves is that file.
#
# The custom domain, not the project name: `matt`'s Pages host is
# `matt.bountystash.com`. `URL=` points the same gate at a local server, which is
# how the fail-first fixture is seeded without touching production.
#
# Usage: site-headers-check.sh
#   HOST=matt.bountystash.com ATTR=sites.matt-site
#   BUILD=/tmp/fixture URL=http://127.0.0.1:8931
#
# EXIT
#   0  every header the build declares is applied, and every CV is a PDF
#   1  one is not applied, or a CV does not download as a PDF
#   2  cannot tell: no build here, no `_headers`, a rule that names no file, a
#      request that never answered, or no usable answer from the host
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 2

ATTR=${ATTR:-sites.matt-site}
HOST=${HOST:-matt.bountystash.com}
BUILD=${BUILD:-}
URL=${URL:-}
TIMEOUT=${TIMEOUT:-20}
EVAL_TIMEOUT=${EVAL_TIMEOUT:-180}

for tool in curl python3; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "site-headers: $tool missing" >&2
    exit 2
  }
done

if [ -z "$BUILD" ]; then
  command -v nix >/dev/null 2>&1 || {
    echo "site-headers: nix missing (it reads .#${ATTR}.outPath)" >&2
    exit 2
  }
  BUILD=$(timeout "$EVAL_TIMEOUT" nix eval --raw ".#${ATTR}.outPath" 2>/dev/null) || BUILD=""
fi
[ -n "$BUILD" ] || {
  echo "site-headers: .#${ATTR}.outPath does not evaluate here — cannot tell" >&2
  exit 2
}
[ -d "$BUILD" ] || {
  echo "site-headers: $BUILD is not built here — build ${ATTR} at the commit under test first" >&2
  exit 2
}
[ -f "$BUILD/_headers" ] || {
  echo "site-headers: $BUILD carries no _headers — the build declares no header, so there is nothing to compare" >&2
  exit 2
}

base=${URL:-https://$HOST}
base=${base%/}
host=${base#*://}

# Pattern expansion belongs to fnmatch, not to the shell: a rule is `/cv.pdf`
# or `/*`, and only Python's matcher answers both without a hand-written glob.
rules=$(python3 - "$BUILD" <<'PY'
import fnmatch
import os
import sys

build = sys.argv[1]
rules, cur = {}, None
with open(os.path.join(build, "_headers"), encoding="utf-8") as fh:
    for line in fh:
        line = line.rstrip("\n")
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if line[0] in " \t":
            if cur is None:
                sys.exit("site-headers: _headers carries a header before any path")
            name, _, value = line.strip().partition(":")
            rules[cur].append((name.strip(), value.strip()))
        else:
            cur = line.strip()
            rules[cur] = []

paths = []
for root, _dirs, files in os.walk(build):
    for name in files:
        paths.append(os.path.relpath(os.path.join(root, name), build))
paths.sort()

for pattern, headers in rules.items():
    if not headers:
        continue
    if "*" not in pattern:
        rel = "index.html" if pattern == "/" else pattern.lstrip("/")
        if rel not in paths:
            sys.exit(f"site-headers: _headers names {pattern!r} and the build does not carry it")
        targets = [pattern]
    else:
        # Every file the rule covers, not one sample of them: `/cv*.pdf` over six
        # CVs that judged a single file would let the other five download as HTML
        # and still report the policy applied, which is the failure the
        # content-type leg exists to catch. `_headers` itself is skipped — Pages
        # consumes it at deploy and never serves it, so it cannot witness anything.
        targets = [
            "/" + rel
            for rel in paths
            if rel != "_headers" and fnmatch.fnmatch("/" + rel, pattern)
        ]
        if not targets:
            sys.exit(f"site-headers: _headers names {pattern!r} and no built file matches it")
    for target in targets:
        for name, value in headers:
            print(f"{target}\t{name}\t{value}")
PY
) || exit 2

[ -n "$rules" ] || {
  echo "site-headers: $BUILD/_headers declares no header — nothing to compare" >&2
  exit 2
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The final response block of a redirect chain: Pages answers `.html` with a 308
# to the clean path, and the header that matters is the one on the page served.
field() { # FILE NAME -> last value on stdout
  awk -v n="$1" '
    index(tolower($0), tolower(n) ":") == 1 {
      sub(/^[^:]*:[ \t]*/, ""); sub(/\r$/, ""); v = $0
    }
    END { print v }
  ' "$2"
}

# A declared header value is a comma-separated list of directives, and a
# directive is a token, not text: `max-age=600` inside `max-age=6000` is a longer
# cache read as the shorter one, so a policy six times over what the build
# declares reported as applied. Every declared token must appear as a whole live
# token; a value with no comma is still one token and compares exactly.
tokens() {
  tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]' |
    grep -v '^$'
}

applies() { # live want -> 0 every declared directive is live
  local t live
  live=$(tokens <<<"$1")
  while IFS= read -r t; do
    grep -qxF -- "$t" <<<"$live" || return 1
  done < <(tokens <<<"$2")
  return 0
}

checks=0
bad=0
unknown=0
while IFS=$'\t' read -r path name want; do
  [ -n "$path" ] || continue
  checks=$((checks + 1))
  code=$(curl -sSL --max-time "$TIMEOUT" -D "$work/hdr" -o /dev/null \
    -w '%{http_code}' "$base$path" 2>/dev/null)
  curl_rc=$?
  # No answer is not a stale deployment: a closed port or a timeout used to land
  # in the divergence count and the gate told the operator to republish, which
  # can never clear a host nobody reached.
  if [ "$curl_rc" -ne 0 ] || [ -z "$code" ] || [ "$code" = 000 ]; then
    printf 'UNKNOWN %s%s never answered (curl %s) — cannot tell\n' "$host" "$path" "$curl_rc"
    unknown=$((unknown + 1))
    continue
  fi
  if [ "$code" != 200 ]; then
    printf 'FAIL %s%s answers %s, the build declares a header for it\n' \
      "$host" "$path" "${code:-nothing}"
    bad=$((bad + 1))
    continue
  fi
  got=$(field "$name" "$work/hdr")
  if [ -n "$got" ] && applies "$got" "$want"; then
    printf 'ok   %s %s: %s\n' "$path" "$name" "$got"
  else
    printf 'FAIL %s %s: live %s, build %s\n' \
      "$path" "$name" "${got:-<absent>}" "$want"
    bad=$((bad + 1))
  fi
  case $path in
    *.pdf)
      checks=$((checks + 1))
      type=$(field content-type "$work/hdr")
      if [[ "${type,,}" == application/pdf* ]]; then
        printf 'ok   %s downloads as %s\n' "$path" "$type"
      else
        printf 'FAIL %s content-type: live %s, a CV must download as application/pdf\n' \
          "$path" "${type:-<absent>}"
        bad=$((bad + 1))
      fi
      ;;
  esac
done <<<"$rules"

echo
if [ "$unknown" -ne 0 ] && [ "$bad" -eq 0 ]; then
  printf 'site-headers: %s of %s declared check(s) never answered at %s — cannot tell, retry\n' \
    "$unknown" "$checks" "$host"
  exit 2
fi

if [ "$bad" -ne 0 ]; then
  printf 'site-headers: %s of %s declared check(s) are not what %s applies\n' \
    "$bad" "$checks" "$host"
  echo "site-headers: the deployment predates ${BUILD} — republish it, or deploy the build that declares these headers"
  exit 1
fi

printf 'site-headers: %s check(s) from %s/_headers are applied at %s\n' \
  "$checks" "$BUILD" "$host"
exit 0
