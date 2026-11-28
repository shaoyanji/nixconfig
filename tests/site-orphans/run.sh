#!/usr/bin/env bash
# Fixture for scripts/task/site-orphans-check.sh — the gate that asks the live
# surface for a file the build no longer makes.
#
# No historical orphan artifact exists to replay: every older matt-site build in
# the store is a subset of the current one (the file set has only ever grown), so
# a past build served as the live surface cannot produce a 200 the build lacks.
# What the gate was written for is a deploy that left a file on the surface — a
# directory uploaded from the wrong tree, a console `dist/`, a page from another
# product. That is what this seeds, with real bytes: this tree's build served
# locally, plus one file taken from another real site build and linked from the
# index. The unmodified surface must pass.
#
# The gate compares `.#sites.matt-site` here with the same attr at BASE, so BASE
# is HEAD: the fixture proves the walk and the orphan rule, not a tree/main
# divergence another gate owns.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/site-orphans-check.sh"
work=$(mktemp -d)
server_pid=""
trap 'rm -rf "$work"; [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null' EXIT

[ -r "$gate" ] || {
  echo "fixture: $gate is missing" >&2
  exit 2
}
command -v python3 curl nix >/dev/null 2>&1 || {
  echo "fixture: python3, curl and nix are required" >&2
  exit 2
}

site=$( cd "$repo" && nix eval --raw .#sites.matt-site.outPath 2>"$work/eval.err" ) || {
  echo "fixture: could not evaluate .#sites.matt-site.outPath" >&2
  sed -n '1,3p' "$work/eval.err" >&2
  exit 2
}
[ -d "$site" ] || {
  echo "fixture: $site is not built — run task matt:build (a fixture spends no build budget)" >&2
  exit 2
}
foreign=$( cd "$repo" && nix eval --raw .#sites.cv-ats-site.outPath 2>/dev/null ) || foreign=""
if [ -z "$foreign" ] || [ ! -f "$foreign/index.html" ]; then
  echo "fixture: no second built site to take a leftover page from" >&2
  exit 2
fi

EXPECTED=(
  "the build's own surface passes"
  "a leftover page on the surface is an orphan"
  "the orphan is named in the failure"
  "an unreachable surface is cannot-tell"
)

ran=()
failed=0
code=0

start_server() { # DIR -> sets port
  port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
  ( cd "$1" && exec python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1 ) &
  server_pid=$!
  for _ in $(seq 1 40); do
    curl -fsS -o /dev/null "http://127.0.0.1:$port/" && return 0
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

run() { # CASE SURFACE_URL
  local case=$1
  shift
  ran+=("$case")
  code=0
  ( cd "$repo" && URL="$1" BASE=$(git rev-parse HEAD) bash "$gate" ) >"$work/out" 2>"$work/err" || code=$?
}

fail() {
  printf 'FAIL %s: %s\n' "$1" "$2" >&2
  [ -s "$work/out" ] && printf '  stdout: %s\n' "$(head -c 400 "$work/out")" >&2
  [ -s "$work/err" ] && printf '  stderr: %s\n' "$(head -c 400 "$work/err")" >&2
  failed=1
}

# The build's own bytes, served as Pages would serve them. A store path is
# read-only, so the copy is made writable before a leftover is added to it.
cp -R "$site/." "$work/clean"
chmod -R u+w "$work/clean"

start_server "$work/clean"
run "the build's own surface passes" "http://127.0.0.1:$port"
if [ "$code" != 0 ]; then
  fail "the build's own surface passes" "exit $code, expected 0"
fi
stop_server

# A deploy that left another product's page behind: the file is real, the path is
# not something this build makes.
cp -R "$site/." "$work/leftover"
chmod -R u+w "$work/leftover"
mkdir -p "$work/leftover/legacy"
cp "$foreign/index.html" "$work/leftover/legacy/index.html"
python3 - "$work/leftover/index.html" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    body = fh.read()
link = '<a href="/legacy/">legacy console</a>'
if "</body>" in body:
    body = body.replace("</body>", link + "</body>", 1)
else:
    body += link
with open(path, "w", encoding="utf-8") as fh:
    fh.write(body)
PY

start_server "$work/leftover"
run "a leftover page on the surface is an orphan" "http://127.0.0.1:$port"
if [ "$code" != 1 ]; then
  fail "a leftover page on the surface is an orphan" "exit $code, expected 1"
fi

run "the orphan is named in the failure" "http://127.0.0.1:$port"
if ! grep -qF '/legacy/' "$work/out" "$work/err"; then
  fail "the orphan is named in the failure" "nothing names /legacy/"
fi
stop_server

port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
run "an unreachable surface is cannot-tell" "http://127.0.0.1:$port"
if [ "$code" != 2 ]; then
  fail "an unreachable surface is cannot-tell" "exit $code, expected 2"
fi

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
  echo "site-orphans: fixture failed" >&2
  exit 1
fi
printf 'ok   site-orphans: %d cases\n' "${#EXPECTED[@]}"
