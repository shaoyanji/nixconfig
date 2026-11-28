#!/usr/bin/env bash
# Fixture for `checks:site:check` (scripts/task/site-check.sh) — the crawlable
# surface of a published site.
#
# The gate had no fixture at all, and it is nothing but parses: rel=canonical,
# og:image (then the image itself), name=robots, hreflang, robots.txt and
# sitemap.xml. It also hard-coded `https` and port 443, so nothing could stand in
# for the host — SCHEME/PORT/IP are the seams, and this serves a fixture site on
# loopback behind them.
#
# Two of the cases are robots.txt spellings the anchored greps got wrong, in
# opposite directions: `sitemap:` in lower case is a valid directive and failed as
# missing, while `Disallow:/` without the space blocks every crawler and passed as
# "does not block everything". A parse that is wrong in both directions is the
# reason this fixture exists.
#
# Three more cover what sits around that parse, each a false red on a healthy
# site: a directive in mixed case, a UTF-8 BOM before the first directive, and a
# sitemap written on one line instead of one `<loc>` per line. The last five are
# the advertisement tags themselves — the og:image card, rel=canonical,
# name=robots and hreflang: HTML gives attribute order and quote style no
# meaning, and the gate read the other spelling as a page that has none.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/site-check.sh"

[ -f "$gate" ] || {
  echo "fixture: no gate at $gate" >&2
  exit 2
}
for tool in python3 curl; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "fixture: $tool missing" >&2
    exit 2
  }
done

host=example.test
work="$(mktemp -d)"
server_pid=""
trap 'rm -rf "$work"; [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null' EXIT

port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
origin="http://$host:$port"

# A page carrying all four advertisement hooks, pointed at this fixture's origin.
page() { # DIR [OG-URL] [ROBOTS-CONTENT]
  local dir=$1 og=${2:-$origin} robots=${3:-index}
  cat >"$dir/index.html" <<HTML
<!doctype html><title>fixture</title>
<link rel="canonical" href="$og/">
<meta property="og:image" content="$og/og.png">
<meta name="robots" content="$robots, follow">
<link rel="alternate" hreflang="de" href="$og/de/">
HTML
  printf '\x89PNG\r\n\x1a\nfixture' >"$dir/og.png"
}

sitemap() { # DIR [LOCS]
  local dir=$1 locs=${2:-2} body="" n
  for n in $(seq 1 "$locs"); do
    body+="<url><loc>$origin/p$n</loc></url>"$'\n'
  done
  cat >"$dir/sitemap.xml" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
$body</urlset>
XML
}

robots() { # DIR DISALLOW-LINE SITEMAP-DIRECTIVE
  cat >"$1/robots.txt" <<TXT
User-agent: *
$2

$3: $origin/sitemap.xml
TXT
}

site() { # NAME -> DIR, healthy unless a case breaks it
  local dir="$work/$1"
  mkdir -p "$dir"
  page "$dir"
  sitemap "$dir"
  robots "$dir" "Allow: /" "Sitemap"
  printf '%s\n' "$dir"
}

start_server() { # DIR
  ( cd "$1" && exec python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1 ) &
  server_pid=$!
  local _
  for _ in $(seq 1 60); do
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

cases=0
fail=0
ran=()
run() { # CASE PATH
  local case=$1 path=${2:-/}
  cases=$((cases + 1))
  ran+=("$case")
  code=0
  ( SCHEME=http PORT="$port" IP=127.0.0.1 bash "$gate" "$host" "$path" ) >"$work/out" 2>"$work/err" || code=$?
}

expect() { # CASE WANT-RC [NEEDLE...]
  local case=$1 want=$2
  shift 2
  if [ "$code" != "$want" ]; then
    printf 'FAIL %s: exit %s, want %s\n' "$case" "$code" "$want" >&2
    tail -4 "$work/out" | sed 's/^/     /' >&2
    fail=1
    return
  fi
  local needle
  for needle in "$@"; do
    grep -qF -- "$needle" "$work/out" "$work/err" || {
      printf 'FAIL %s: output lacks %s\n' "$case" "$needle" >&2
      tail -4 "$work/out" | sed 's/^/     /' >&2
      fail=1
      return
    }
  done
}

# 1. A site that satisfies every check.
start_server "$(site healthy)"
run "a healthy site passes every crawlable check"
expect "a healthy site passes every crawlable check" 0 "0 failed"
stop_server

# 2. The one advertisement a crawler needs to canonicalise the page.
dir=$(site no-canonical)
python3 - "$dir/index.html" <<'PY'
import sys
path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    body = fh.read()
with open(path, "w", encoding="utf-8") as fh:
    fh.write(body.replace('<link rel="canonical" href="', '<link rel="canonical-disabled" href="'))
PY
start_server "$dir"
run "a page without rel=canonical fails by name"
expect "a page without rel=canonical fails by name" 1 "has rel=canonical"
stop_server

# 3. `Disallow:/` — no space after the colon — blocks every crawler just as
# `Disallow: /` does. Passing it is the direction that matters: the site is
# unindexable and the gate says the opposite.
dir=$(site blocks-all)
robots "$dir" "Disallow:/" "Sitemap"
start_server "$dir"
run "a crawler-blocking Disallow:/ fails"
expect "a crawler-blocking Disallow:/ fails" 1 "blocks everything"
stop_server

# 4. Directive names are case-insensitive: a lower-case `sitemap:` names one.
dir=$(site lower-sitemap)
robots "$dir" "Allow: /" "sitemap"
start_server "$dir"
run "a lower-case sitemap: directive passes"
expect "a lower-case sitemap: directive passes" 0 "0 failed"
stop_server

# 5. An og:image served from somewhere else is a different site's card.
dir=$(site foreign-og)
page "$dir" "http://elsewhere.test"
start_server "$dir"
run "an og:image on another host fails"
expect "an og:image on another host fails" 1 "is not served from $host"
stop_server

# 6. A path that does not answer 200.
start_server "$(site not-found)"
run "a path that answers 404 fails" "/no-such-page"
expect "a path that answers 404 fails" 1 "returns 200 (got 404)"
stop_server

# 7. A sitemap listing one URL is not a sitemap.
dir=$(site thin-sitemap)
sitemap "$dir" 1
start_server "$dir"
run "a sitemap with one URL fails"
expect "a sitemap with one URL fails" 1 "want at least 2"
stop_server

# 8. Directive names are case-insensitive in any spelling, not just lower case.
dir=$(site mixed-case-sitemap)
robots "$dir" "Allow: /" "SiteMap"
start_server "$dir"
run "a mixed-case SiteMap: directive passes"
expect "a mixed-case SiteMap: directive passes" 0 "0 failed"
stop_server

# 9. A UTF-8 BOM at the start of robots.txt is common from Windows editors and
# must not hide the directive on the first line.
dir=$(site bom-sitemap)
printf '\xef\xbb\xbfSitemap: %s/sitemap.xml\nUser-agent: *\nAllow: /\n' "$origin" >"$dir/robots.txt"
start_server "$dir"
run "a BOM before the first directive passes"
expect "a BOM before the first directive passes" 0 "0 failed"
stop_server

# 10. Generators emit the whole sitemap on one line; counting `<loc>` per line
# reads that as one URL and fails a healthy site.
dir=$(site one-line-sitemap)
printf '%s' "<?xml version=\"1.0\" encoding=\"UTF-8\"?><urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\"><url><loc>$origin/a</loc></url><url><loc>$origin/b</loc></url></urlset>" >"$dir/sitemap.xml"
start_server "$dir"
run "a sitemap written on one line passes"
expect "a sitemap written on one line passes" 0 "0 failed"
stop_server

# 11. Attribute order carries no meaning: `content` before `property` is the same
# card, and the gate's anchored grep read it as no og:image at all.
dir=$(site content-first-og)
python3 - "$dir/index.html" "$origin/og.png" <<'PY'
import sys
path, og = sys.argv[1:3]
with open(path, encoding="utf-8") as fh:
    body = fh.read()
old = '<meta property="og:image" content="%s">' % og
new = '<meta content="%s" property="og:image">' % og
assert old in body, "page helper changed shape"
with open(path, "w", encoding="utf-8") as fh:
    fh.write(body.replace(old, new))
PY
start_server "$dir"
run "an og:image written content-first passes"
expect "an og:image written content-first passes" 0 "0 failed"
stop_server

# 12. Single-quoted attribute values are the same markup; the double-quoted grep
# saw neither the tag nor its URL.
dir=$(site single-quoted-og)
python3 - "$dir/index.html" "$origin/og.png" <<'PY'
import sys
path, og = sys.argv[1:3]
with open(path, encoding="utf-8") as fh:
    body = fh.read()
old = '<meta property="og:image" content="%s">' % og
new = "<meta property='og:image' content='%s'>" % og
assert old in body, "page helper changed shape"
with open(path, "w", encoding="utf-8") as fh:
    fh.write(body.replace(old, new))
PY
start_server "$dir"
run "a single-quoted og:image passes"
expect "a single-quoted og:image passes" 0 "0 failed"
stop_server

# 13. `rel=canonical` in single quotes is the same link; the gate asked for the
# double-quoted spelling of it.
dir=$(site single-quoted-canonical)
python3 - "$dir/index.html" "$origin/" <<'PY'
import sys
path, url = sys.argv[1:3]
with open(path, encoding="utf-8") as fh:
    body = fh.read()
old = '<link rel="canonical" href="%s">' % url
new = "<link rel='canonical' href='%s'>" % url
assert old in body, "page helper changed shape"
with open(path, "w", encoding="utf-8") as fh:
    fh.write(body.replace(old, new))
PY
start_server "$dir"
run "a single-quoted rel=canonical passes"
expect "a single-quoted rel=canonical passes" 0 "0 failed"
stop_server

# 14. `name=robots` with `content` written first asks for the same indexing.
dir=$(site content-first-robots)
python3 - "$dir/index.html" <<'PY'
import sys
path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    body = fh.read()
old = '<meta name="robots" content="index, follow">'
new = '<meta content="index, follow" name="robots">'
assert old in body, "page helper changed shape"
with open(path, "w", encoding="utf-8") as fh:
    fh.write(body.replace(old, new))
PY
start_server "$dir"
run "a content-first name=robots tag passes"
expect "a content-first name=robots tag passes" 0 "0 failed"
stop_server

# 15. `hreflang` single-quoted is the same alternate.
dir=$(site single-quoted-hreflang)
python3 - "$dir/index.html" "$origin/" <<'PY'
import sys
path, url = sys.argv[1:3]
with open(path, encoding="utf-8") as fh:
    body = fh.read()
old = '<link rel="alternate" hreflang="de" href="%sde/">' % url
new = "<link rel=\"alternate\" hreflang='de' href='%sde/'>" % url
assert old in body, "page helper changed shape"
with open(path, "w", encoding="utf-8") as fh:
    fh.write(body.replace(old, new))
PY
start_server "$dir"
run "a single-quoted hreflang passes"
expect "a single-quoted hreflang passes" 0 "0 failed"
stop_server

if [ "$fail" != 0 ]; then
  echo "site-check: fixture failed" >&2
  exit 1
fi
printf 'ok   site-check: %d cases (loopback, no network, no hostname)\n' "$cases"
