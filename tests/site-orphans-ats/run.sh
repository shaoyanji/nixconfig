#!/usr/bin/env bash
# Fixture for `checks:site:orphans:ats` — the audit surface must not serve a file
# the build origin/main makes. It drives the *task*, not the script, because the
# ATS wiring is the untested part: `ATTR=sites.cv-ats-site` over an audit project
# whose page links its own `records/*.json`, and a remediation that names the ATS
# deploy rather than matt's.
#
# The orphan this seeds is the ATS-specific one. The audit page names every
# record it publishes (`records/<cv>.json`), so a record renamed out of the build
# while the surface still serves the old name is reachable, answers 200, and no
# link gate has anything to say about it — the path is not in the build at all.
# The fixture serves the real `sites.cv-ats-site` build with one such record put
# back, and separately with another product's page linked from the index.
#
# go-task reports any failing script as exit 201, so the 1-orphan / 2-cannot-tell
# distinction does not survive the wrapper: this fixture asserts the diagnosis
# text instead, which is what a reader acts on.
#
# `URL=` is the gate's own local-surface switch; `BASE=HEAD` keeps the tree/main
# comparison out of this fixture, since that is a divergence
# `checks:site:published` owns. A closed port and a BASE that names nothing are
# the two ways the gate declines before it walks.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
work=$(mktemp -d)
server_pid=""
trap 'rm -rf "$work"; [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null' EXIT

command -v python3 curl nix task >/dev/null 2>&1 || {
  echo "fixture: python3, curl, nix and task are required" >&2
  exit 2
}

ats=$( cd "$repo" && nix eval --raw .#sites.cv-ats-site.outPath 2>"$work/eval.err" ) || {
  echo "fixture: could not evaluate .#sites.cv-ats-site.outPath" >&2
  sed -n '1,3p' "$work/eval.err" >&2
  exit 2
}
[ -d "$ats" ] && [ -f "$ats/index.html" ] || {
  echo "fixture: $ats is not built — run task dev:site:build:cv-ats (a fixture spends no build budget)" >&2
  exit 2
}
# The leftover page is another product's: what the case needs is a path the ATS
# build does not make, so the bytes are written here. Reading a second site's
# store path made the case depend on what this host had realised, and a sweep
# step that exits 2 on host state is a false red.
foreign="$work/foreign"
mkdir -p "$foreign"
printf '<!doctype html>\n<title>another product</title>\n<p>legacy</p>\n' >"$foreign/index.html"

EXPECTED=(
  "the ATS build's own surface passes"
  "a record renamed out of the build is an orphan"
  "the orphan names the ATS deploy"
  "a leftover page from another product is an orphan"
  "a closed surface cannot tell"
  "a BASE that names nothing cannot tell"
)

ran=()
code=0
failed=0

start_server() { # DIR -> sets port
  port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
  ( cd "$1" && exec python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1 ) &
  server_pid=$!
  for _ in $(seq 1 40); do
    curl -fsS -o /dev/null "http://127.0.0.1:$port/" 2>/dev/null && return 0
    sleep 0.1
  done
  echo "fixture: the local server never answered on $port" >&2
  exit 2
}

stop_server() {
  [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null
  wait "$server_pid" 2>/dev/null
  server_pid=""
}

run() { # CASE URL [BASE]
  local case=$1 url=$2 base=${3:-$(git -C "$repo" rev-parse HEAD)}
  ran+=("$case")
  code=0
  ( cd "$repo" && BASE="$base" task checks:site:orphans:ats URL="$url" ) >"$work/out" 2>"$work/err" || code=$?
}

fail() {
  printf 'FAIL %s: %s\n' "$1" "$2" >&2
  [ -s "$work/out" ] && printf '  stdout: %s\n' "$(head -c 600 "$work/out")" >&2
  [ -s "$work/err" ] && printf '  stderr: %s\n' "$(head -c 600 "$work/err")" >&2
  failed=1
}

want_pass() { # CASE
  [ "$code" = 0 ] || fail "$1" "task exit $code, expected 0"
}

want_fail() { # CASE NEEDLE...
  local case=$1 missing=""
  shift
  [ "$code" = 201 ] || fail "$case" "task exit $code, expected 201 (a failing task)"
  for needle in "$@"; do
    grep -qF -- "$needle" "$work/out" "$work/err" || missing+=" '$needle'"
  done
  [ -z "$missing" ] || fail "$case" "output lacks${missing}"
}

copy_surface() { # DIR -> a writable copy of the ATS build
  cp -R "$ats/." "$1"
  chmod -R u+w "$1"
}

link_into_index() { # DIR href text
  python3 - "$1/index.html" "$2" "$3" <<'PY'
import sys

path, href, text = sys.argv[1:4]
with open(path, encoding="utf-8") as fh:
    body = fh.read()
link = f'<a href="{href}">{text}</a>'
body = body.replace("</body>", link + "</body>", 1) if "</body>" in body else body + link
with open(path, "w", encoding="utf-8") as fh:
    fh.write(body)
PY
}

# 1. The build's own bytes, served the way Pages serves them.
copy_surface "$work/clean"
start_server "$work/clean"
run "the ATS build's own surface passes" "http://127.0.0.1:$port"
want_pass "the ATS build's own surface passes"
grep -qF "all " "$work/out" ||
  fail "the ATS build's own surface passes" "no walk summary in the output"
stop_server

# 2-3. A record renamed out of the build, still served and still linked: the path
# is not in the build, so this is an orphan rather than staleness.
copy_surface "$work/legacy"
cp "$work/legacy/records/cv.json" "$work/legacy/records/cv-legacy.json"
link_into_index "$work/legacy" "records/cv-legacy.json" "legacy"

start_server "$work/legacy"
run "a record renamed out of the build is an orphan" "http://127.0.0.1:$port"
want_fail "a record renamed out of the build is an orphan" \
  "records/cv-legacy.json" "orphan(s)"

run "the orphan names the ATS deploy" "http://127.0.0.1:$port"
want_fail "the orphan names the ATS deploy" "task dev:site:deploy:cv-ats"
if grep -qF "task matt:deploy:prod" "$work/err" "$work/out"; then
  fail "the orphan names the ATS deploy" "the remediation names matt's deploy"
fi
stop_server

# 4. Another product's page, left behind by a deploy from the wrong tree.
copy_surface "$work/leftover"
mkdir -p "$work/leftover/legacy"
cp "$foreign/index.html" "$work/leftover/legacy/index.html"
link_into_index "$work/leftover" "/legacy/" "legacy"

start_server "$work/leftover"
run "a leftover page from another product is an orphan" "http://127.0.0.1:$port"
want_fail "a leftover page from another product is an orphan" "/legacy/" "orphan(s)"
stop_server

# 5. Nothing is listening: a closed port is cannot-tell, never "all 0 paths".
closed=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
run "a closed surface cannot tell" "http://127.0.0.1:$closed"
want_fail "a closed surface cannot tell" "never answered" "cannot tell"

# 6. A BASE that names no commit declines before any walk.
run "a BASE that names nothing cannot tell" "http://127.0.0.1:$closed" "no-such-ref"
want_fail "a BASE that names nothing cannot tell" "does not name a commit"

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
  echo "site-orphans-ats: fixture failed" >&2
  exit 1
fi
printf 'ok   site-orphans-ats: %d cases\n' "${#EXPECTED[@]}"
