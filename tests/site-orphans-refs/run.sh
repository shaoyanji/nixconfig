#!/usr/bin/env bash
# Fixture for the references `checks:site:orphans` walks. The gate can only
# enumerate a Pages surface the way a reader does, so every reference it cannot
# read is a file it cannot hold to the build — and an orphan behind one answers
# 200 forever while the gate reports the build's own pages.
#
# The real-build fixture (`tests/site-orphans/run.sh`) seeds one leftover linked
# from the index, which proves the orphan rule but not the reader: a walk that
# stopped after `/` would still pass it. This one carries each shape HTML allows
# and the surface answers:
#   - a relative reference on a page two directories deep, resolved against the
#     page that wrote it (`../../legacy/evil.pdf`)
#   - a single-quoted attribute
#   - a protocol-relative URL (`//host/path`), which is this host with no scheme
#   - a `srcset` candidate, which is a list of references, not one attribute,
#     including a candidate whose URL carries a comma
#
# `nix` is stubbed: the gate's only question of Nix is `eval --raw ATTR.outPath`,
# and a fixture that needed this revision's site built would be "cannot tell" on
# every machine that had not built it. The surface is a Pages-faithful local
# server (`x` answers from `x.html`, a directory 308s to its slash form), so the
# walk's own resolution rules are what is under test.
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
command -v python3 curl git >/dev/null 2>&1 || {
  echo "fixture: python3, curl and git are required" >&2
  exit 2
}

# What the gate is told the tree builds: a nested page, a stylesheet, a file that
# is not a page. No store, no eval.
build="$work/build"
mkdir -p "$build/de/work"
cat >"$build/index.html" <<'HTML'
<!doctype html><html><body><a href="de/">de</a><a href="cv.pdf">cv</a></body></html>
HTML
cat >"$build/de/index.html" <<'HTML'
<!doctype html><html><body><a href="work/bountystash">work</a></body></html>
HTML
cat >"$build/de/work/bountystash.html" <<'HTML'
<!doctype html><html><body><a href="../../cv.pdf">cv</a></body></html>
HTML
printf 'not a pdf\n' >"$build/cv.pdf"
printf 'body{color:#000}\n' >"$build/style.css"

mkdir -p "$work/bin"
cat >"$work/bin/nix" <<SH
#!/usr/bin/env bash
# The gate asks one question: the outPath for an attr. The fixture owns it.
printf '%s' "\${FIXTURE_SITE:?}"
SH
chmod +x "$work/bin/nix"

cat >"$work/serve.py" <<'PY'
import http.server
import os
import sys
import urllib.parse

root, port = sys.argv[1], int(sys.argv[2])


class Surface(http.server.SimpleHTTPRequestHandler):
    """Pages: `x` answers from `x.html`, `/dir/` from `dir/index.html`, a
    directory without its slash 308s, everything else 404s."""

    def __init__(self, *a, **k):
        super().__init__(*a, directory=root, **k)

    def _rel(self):
        return urllib.parse.unquote(urllib.parse.urlsplit(self.path).path)

    def _target(self):
        rel = self._rel().lstrip("/")
        full = os.path.join(self.directory, rel)
        if rel == "" or rel.endswith("/"):
            return os.path.join(full, "index.html")
        if os.path.isfile(full):
            return full
        if os.path.isfile(full + ".html"):
            return full + ".html"
        if os.path.isdir(full):
            return None
        return full

    def send_head(self):
        target = self._target()
        if target is None:
            body = b""
            self.send_response(308)
            self.send_header("Location", self._rel().rstrip("/") + "/")
        elif not os.path.isfile(target):
            self.send_error(404)
            return None
        else:
            with open(target, "rb") as fh:
                body = fh.read()
            self.send_response(200)
            self.send_header("Content-Type", self.guess_type(target))
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        return None if not body else __import__("io").BytesIO(body)

    def log_message(self, *a):
        pass


http.server.ThreadingHTTPServer(("127.0.0.1", port), Surface).serve_forever()
PY

port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')

start_server() { # DIR
  python3 "$work/serve.py" "$1" "$port" >"$work/server.err" 2>&1 &
  server_pid=$!
  for _ in $(seq 1 40); do
    curl -fsS -o /dev/null "http://127.0.0.1:$port/" 2>/dev/null && return 0
    sleep 0.1
  done
  echo "fixture: the surface never answered on $port" >&2
  sed -n '1,5p' "$work/server.err" >&2
  exit 2
}

stop_server() {
  [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null
  wait "$server_pid" 2>/dev/null
  server_pid=""
}

EXPECTED=(
  "the build's own surface passes"
  "a relative reference two directories deep is followed"
  "a single-quoted reference is followed"
  "a protocol-relative reference is followed"
  "a srcset candidate is followed"
  "a srcset candidate whose URL holds a comma is followed"
)

ran=()
code=0
failed=0

run() { # CASE
  ran+=("$1")
  code=0
  ( cd "$repo" && PATH="$work/bin:$PATH" FIXTURE_SITE="$build" \
      URL="http://127.0.0.1:$port" BASE=$(git rev-parse HEAD) \
      ATTR=sites.matt-site bash "$gate" ) >"$work/out" 2>"$work/err" || code=$?
}

fail() {
  printf 'FAIL %s: %s\n' "$1" "$2" >&2
  [ -s "$work/out" ] && printf '  stdout: %s\n' "$(head -c 400 "$work/out")" >&2
  [ -s "$work/err" ] && printf '  stderr: %s\n' "$(head -c 400 "$work/err")" >&2
  failed=1
}

link() { # FILE SNIPPET
  python3 - "$1" "$2" <<'PY'
import sys

path, snippet = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as fh:
    body = fh.read()
body = body.replace("</body>", snippet + "</body>", 1) if "</body>" in body else body + snippet
with open(path, "w", encoding="utf-8") as fh:
    fh.write(body)
PY
}

seed() { # NAME -> a writable copy of the build at $work/NAME
  cp -R "$build/." "$work/$1"
  mkdir -p "$work/$1/legacy"
  cp "$build/cv.pdf" "$work/$1/legacy/evil.pdf"
}

# 1. The build's own bytes, served the way Pages serves them.
cp -R "$build/." "$work/clean"
start_server "$work/clean"
run "the build's own surface passes"
[ "$code" = 0 ] || fail "the build's own surface passes" "exit $code, expected 0"
grep -qF "all " "$work/out" || fail "the build's own surface passes" "no walk summary"
stop_server

# 2. A relative reference on a page two directories deep. Only `/` and `/de/`
# are roots here; the orphan is reachable only through the page's own base.
seed nested
link "$work/nested/de/work/bountystash.html" '<a href="../../legacy/evil.pdf">old</a>'
start_server "$work/nested"
run "a relative reference two directories deep is followed"
[ "$code" = 1 ] || fail "a relative reference two directories deep is followed" "exit $code, expected 1"
grep -qF "/legacy/evil.pdf" "$work/out" "$work/err" ||
  fail "a relative reference two directories deep is followed" "nothing names /legacy/evil.pdf"
stop_server

# 3. Single quotes are a valid attribute value and the walk must read them.
seed single
link "$work/single/index.html" "<a href='/legacy/evil.pdf'>old</a>"
start_server "$work/single"
run "a single-quoted reference is followed"
[ "$code" = 1 ] || fail "a single-quoted reference is followed" "exit $code, expected 1"
grep -qF "/legacy/evil.pdf" "$work/out" "$work/err" ||
  fail "a single-quoted reference is followed" "nothing names /legacy/evil.pdf"
stop_server

# 4. A protocol-relative URL names this host with no scheme.
seed schemeless
link "$work/schemeless/index.html" "<a href='//127.0.0.1:$port/legacy/evil.pdf'>old</a>"
start_server "$work/schemeless"
run "a protocol-relative reference is followed"
[ "$code" = 1 ] || fail "a protocol-relative reference is followed" "exit $code, expected 1"
grep -qF "/legacy/evil.pdf" "$work/out" "$work/err" ||
  fail "a protocol-relative reference is followed" "nothing names /legacy/evil.pdf"
stop_server

# 5. `srcset` carries a list of references; a leftover image reaches the surface
# through it and through nothing else.
seed srcset
link "$work/srcset/index.html" '<img srcset="/legacy/evil.pdf 1x" alt="">'
start_server "$work/srcset"
run "a srcset candidate is followed"
[ "$code" = 1 ] || fail "a srcset candidate is followed" "exit $code, expected 1"
grep -qF "/legacy/evil.pdf" "$work/out" "$work/err" ||
  fail "a srcset candidate is followed" "nothing names /legacy/evil.pdf"
stop_server

# 6. A comma separates candidates only at a candidate's end or after its
# descriptor; a URL may carry one (`/w_100,h_100/x.jpg` is an ordinary CDN path),
# and splitting on every comma turns that URL into two paths that both 404.
seed comma-url
mkdir -p "$work/comma-url/legacy/a,b"
cp "$build/cv.pdf" "$work/comma-url/legacy/a,b/evil.pdf"
link "$work/comma-url/index.html" '<img srcset="/legacy/a,b/evil.pdf 1x" alt="">'
start_server "$work/comma-url"
run "a srcset candidate whose URL holds a comma is followed"
[ "$code" = 1 ] || fail "a srcset candidate whose URL holds a comma is followed" "exit $code, expected 1"
grep -qF "/legacy/a,b/evil.pdf" "$work/out" "$work/err" ||
  fail "a srcset candidate whose URL holds a comma is followed" "nothing names /legacy/a,b/evil.pdf"
stop_server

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
  echo "site-orphans-refs: fixture failed" >&2
  exit 1
fi
printf 'ok   site-orphans-refs: %d cases\n' "${#EXPECTED[@]}"
