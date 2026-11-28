#!/usr/bin/env bash
# Regression fixture for `task checks:site:headers` — the gate must fire on the
# drift it was written for, off production.
#
# The real mistake: `_headers` pins every CV at `public, max-age=0,
# must-revalidate` because a CV is rewritten in place under a stable name, and
# Pages' four-hour default meant a fresh deploy could read old in the one place
# it matters. So the stale case is that default, served by a local stand-in for
# Pages, against a build that declares zero max-age — the gate must exit 1 and
# name the cache policy it found. `current` answers with the declared value and
# must pass. A `_headers` naming a file the build dropped must exit 2: the gate
# cannot resolve a URL for a rule it cannot expand, and guessing would be a
# silent pass.
#
# The wildcard case is the sampling hole: `/cv*.pdf` covers two CVs, the server
# applies the declared policy to both and serves only `/cv.pdf` as HTML, so a
# gate that reads a single sampled file reports the rule applied and stays green
# while the file a reader clicks is not a PDF.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/site-headers-check.sh"

for tool in curl python3; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "fixture: $tool missing" >&2
    exit 2
  }
done
[ -f "$gate" ] || {
  echo "fixture: no gate at $gate" >&2
  exit 2
}

tmp="$(mktemp -d)"
server_pid=""
cleanup() {
  [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

build="$tmp/build"
mkdir -p "$build"
printf '<!doctype html><title>fixture</title>\n' >"$build/index.html"
printf '%%PDF-1.4 fixture\n' >"$build/cv.pdf"
cat >"$build/_headers" <<'EOF'
/cv.pdf
  Cache-Control: public, max-age=0, must-revalidate
EOF

# Prints the port the stand-in bound, and leaves it running.
start_server() { # MODE
  : >"$tmp/port"
  MODE=$1 python3 "$here/server.py" >"$tmp/port" 2>"$tmp/server.err" &
  server_pid=$!
  for _ in $(seq 1 60); do
    [ -s "$tmp/port" ] && break
    sleep 0.1
  done
  head -1 "$tmp/port"
}

stop_server() {
  [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null
  wait "$server_pid" 2>/dev/null
  server_pid=""
}

fail=0

# 1. Pages' four-hour default against a build that declares zero max-age.
port="$(start_server stale)"
if [ -z "$port" ]; then
  echo "FAIL stale case: the stand-in never bound a port"
  sed 's/^/  /' "$tmp/server.err" >&2
  exit 2
fi
out="$(BUILD="$build" URL="http://127.0.0.1:$port" bash "$gate" 2>&1)"
rc=$?
stop_server
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'max-age=14400'; then
  echo "ok   four-hour cache refused, live policy named, exit 1"
else
  echo "FAIL stale case: rc=$rc — expected exit 1 naming max-age=14400"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

# 2. The server applies what the build declares.
port="$(start_server current)"
if [ -z "$port" ]; then
  echo "FAIL current case: the stand-in never bound a port"
  exit 2
fi
out="$(BUILD="$build" URL="http://127.0.0.1:$port" bash "$gate" 2>&1)"
rc=$?
stop_server
if [ "$rc" -eq 0 ]; then
  echo "ok   declared cache policy applied, exit 0"
else
  echo "FAIL current case: rc=$rc — expected exit 0"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

# 3. One wildcard rule over two CVs: judging one of them is not judging the set.
# `/cv*.pdf` covers both, the server applies the declared policy to both, and
# only `/cv.pdf` fails to download as a PDF — the file a reader actually clicks.
mkdir -p "$tmp/wildcard"
printf '<!doctype html><title>fixture</title>\n' >"$tmp/wildcard/index.html"
printf '%%PDF-1.4 fixture\n' >"$tmp/wildcard/cv-de.pdf"
printf '%%PDF-1.4 fixture\n' >"$tmp/wildcard/cv.pdf"
cat >"$tmp/wildcard/_headers" <<'EOF'
/cv*.pdf
  Cache-Control: public, max-age=0, must-revalidate
EOF
port="$(start_server partial)"
if [ -z "$port" ]; then
  echo "FAIL wildcard case: the stand-in never bound a port"
  exit 2
fi
out="$(BUILD="$tmp/wildcard" URL="http://127.0.0.1:$port" bash "$gate" 2>&1)"
rc=$?
stop_server
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q '/cv.pdf content-type'; then
  echo "ok   a second CV under one wildcard rule that is not a PDF fails"
else
  echo "FAIL wildcard case: rc=$rc — expected exit 1 naming /cv.pdf content-type"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

# 4. A declared directive is a token, not a substring: `max-age=600` inside
#    `max-age=6000` is a longer cache, and reading text let it pass.
mkdir -p "$tmp/prefix"
printf '<!doctype html><title>fixture</title>\n' >"$tmp/prefix/index.html"
printf '%%PDF-1.4 fixture\n' >"$tmp/prefix/cv.pdf"
cat >"$tmp/prefix/_headers" <<'EOF'
/cv.pdf
  Cache-Control: public, max-age=600
EOF
port="$(start_server prefix)"
if [ -z "$port" ]; then
  echo "FAIL prefix case: the stand-in never bound a port"
  exit 2
fi
out="$(BUILD="$tmp/prefix" URL="http://127.0.0.1:$port" bash "$gate" 2>&1)"
rc=$?
stop_server
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'max-age=6000'; then
  echo "ok   max-age=6000 does not satisfy a declared max-age=600"
else
  echo "FAIL prefix case: rc=$rc — expected exit 1 naming max-age=6000"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

# 5. A request that never answered is not a deployment that predates the build.
closed=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
out="$(BUILD="$build" URL="http://127.0.0.1:$closed" bash "$gate" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'never answered'; then
  echo "ok   a host that never answers cannot tell, exit 2"
else
  echo "FAIL dead-port case: rc=$rc — expected exit 2 saying the request never answered"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

# 6. A rule the build cannot expand is "cannot tell", never a pass.
mkdir -p "$tmp/dropped"
cp "$build/index.html" "$tmp/dropped/index.html"
cat >"$tmp/dropped/_headers" <<'EOF'
/cv-renamed-away.pdf
  Cache-Control: public, max-age=0, must-revalidate
EOF
out="$(BUILD="$tmp/dropped" URL="http://127.0.0.1:1" bash "$gate" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'does not carry it'; then
  echo "ok   rule naming a dropped file cannot tell, exit 2"
else
  echo "FAIL dropped-file case: rc=$rc — expected exit 2 naming the missing file"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

exit "$fail"
