#!/usr/bin/env bash
# Regression fixture for checks:site:published:blog
# (scripts/task/blog-published-check.sh — the live is-a.dev site must be the
# build of blog main).
#
# The gate exists because Pages names no tree: a deploy that finished, one that
# kept yesterday's build and one from another branch all answer 200. It refuses a
# dirty checkout or a HEAD that is not origin/main, rebuilds the blog, then
# compares every file the build carries byte for byte.
#
# Three of those legs are the build environment, so the fixture supplies them:
# the checkout is a temp repo whose origin is a local bare remote (no network),
# the bundler is a stub (blog-build.sh validates it with `exec jekyll -v` before
# it builds), and the fetch goes to a loopback server. The served copy is a
# directory of its own on purpose — a mutation applied to the build reference too
# would move both sides and prove nothing.
#
# Costs no build budget and no network: four fixture files, no eval.
# Exit 0 every case behaves, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/blog-published-check.sh"

[ -f "$gate" ] || {
  echo "fixture: $gate missing" >&2
  exit 2
}
for tool in curl python3 git tar; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "fixture: $tool missing" >&2
    exit 2
  }
done

expected="a served copy of the build passes
one stale byte on the host fails by name
a file the build carries that is not served fails
a checkout with uncommitted changes fails before any request
the same file restored passes"

tmp="$(mktemp -d)"
pid=""
cleanup() {
  [ -n "$pid" ] && kill "$pid" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

# The blog checkout, with the remote the gate asks about: `git ls-remote origin
# refs/heads/main` answers from a bare repo on disk exactly as it does from
# GitHub, and HEAD equals it, so the gate's first two legs are the real ones.
blog="$tmp/blog"
git init -q --bare "$tmp/origin.git"
git init -q -b main "$blog"
mkdir -p "$blog/posts/hello" "$blog/assets"
printf '<html><body>home</body></html>\n' >"$blog/index.html"
printf '<html><body>post</body></html>\n' >"$blog/posts/hello/index.html"
printf 'body { margin: 0 }\n' >"$blog/assets/app.css"
printf '<rss><feed><updated>2026-11-28T00:00:00Z</updated></feed></rss>\n' >"$blog/feed.xml"
git -C "$blog" add -A
git -C "$blog" -c user.email=fixture@example.invalid -c user.name=fixture \
  commit -qm "the blog this fixture publishes"
git -C "$blog" remote add origin "$tmp/origin.git"
git -C "$blog" push -q origin main

# The bundler stub. blog-build.sh decides a candidate can build by running
# `exec jekyll -v` in the checkout, then builds with `exec jekyll b -d OUT`. The
# stub answers the probe and populates OUT on the build; jekyll creates the
# directory, so the stub does too.
cat >"$tmp/bundle" <<'EOS'
#!/usr/bin/env bash
out=""
while [ $# -gt 0 ]; do
  [ "$1" = "-d" ] && out=${2:-}
  shift
done
[ -n "$out" ] || exit 0
[ -n "${BLOG_REPO:-}" ] || exit 2
mkdir -p "$out"
tar -C "$BLOG_REPO" --exclude=./.git -cf - . | tar -C "$out" -xf -
EOS
chmod +x "$tmp/bundle"

# The host: a copy, not the checkout. Pages serves a build, and here the build is
# the checkout's content, so the two have to be able to disagree.
served="$tmp/served"
mkdir -p "$served"
tar -C "$blog" --exclude=./.git -cf - . | tar -C "$served" -xf -

port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
(cd "$served" && exec python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1) &
pid=$!
ready=""
for _ in $(seq 1 100); do
  if curl -fsS -o /dev/null --max-time 1 "http://127.0.0.1:$port/" 2>/dev/null; then
    ready=1
    break
  fi
  sleep 0.1
done
[ -n "$ready" ] || {
  echo "fixture: the loopback server never answered on $port" >&2
  exit 2
}

failed=0
cases=0
ran=()
run() { # name want_rc needle
  local name="$1" want="$2" needle="$3" out rc
  cases=$((cases + 1))
  ran+=("$name")
  out=$(BLOG_REPO="$blog" BUNDLE="$tmp/bundle" HOST=127.0.0.1 IP=127.0.0.1 \
    SCHEME=http PORT="$port" TIMEOUT=10 \
    bash "$gate" 2>&1)
  rc=$?
  if [ "$rc" != "$want" ]; then
    echo "FAIL ${name}: exit ${rc}, want ${want}"
    printf '%s\n' "$out" | sed 's/^/     /'
    failed=1
    return
  fi
  if [ -n "$needle" ] && ! grep -qF -- "$needle" <<<"$out"; then
    echo "FAIL ${name}: output lacks '${needle}'"
    printf '%s\n' "$out" | sed 's/^/     /'
    failed=1
    return
  fi
  echo "ok   ${name} (exit ${rc})"
}

run "a served copy of the build passes" 0 "4/4 file(s) at 127.0.0.1 match the build of"

# One byte behind: the only thing Pages can answer for a deploy that kept
# yesterday's tree, and the shape the gate was written for.
printf '\nstale\n' >>"$served/posts/hello/index.html"
run "one stale byte on the host fails by name" 1 "/posts/hello/ differs"

cp "$blog/posts/hello/index.html" "$served/posts/hello/index.html"
chmod u+w "$served/posts/hello/index.html"

# A file the build carries that the host does not: an asset a publish dropped
# still answers 404 while every other path answers 200.
rm -f "$served/assets/app.css"
run "a file the build carries that is not served fails" 1 "/assets/app.css answers 404, the build of"

cp "$blog/assets/app.css" "$served/assets/app.css"
chmod u+w "$served/assets/app.css"

# The checkout leg: uncommitted work is not a published commit, and the gate has
# to refuse it before it asks the host anything.
touch "$blog/notes-without-a-commit"
run "a checkout with uncommitted changes fails before any request" 1 "has uncommitted changes"
rm -f "$blog/notes-without-a-commit"

run "the same file restored passes" 0 "4/4 file(s) at 127.0.0.1 match the build of"

for name in "${ran[@]}"; do
  grep -qxF -- "$name" <<<"$expected" || {
    echo "FAIL unlisted case: ${name}"
    failed=1
  }
done
while IFS= read -r name; do
  [ -n "$name" ] || continue
  printf '%s\n' "${ran[@]}" | grep -qxF -- "$name" || {
    echo "FAIL case never ran: $name"
    failed=1
  }
done <<<"$expected"

echo "site-published-blog fixture: ${cases} cases"
[ "$failed" = 0 ] || exit 1
