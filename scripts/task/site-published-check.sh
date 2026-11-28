#!/usr/bin/env bash
# site-published-check.sh — the live page must be the build origin/main makes.
#
# `checks:site:path` asks a vhost which store path it *says* it serves, which
# needs a header the server sets. A Pages deploy leaves no header, no
# generation, no journal and no socket: a deploy that finished, a deploy that
# kept yesterday's tree and a deploy of another branch all answer 200. So this
# asks the only question Pages can answer — whether the bytes are the build.
#
# Both references are exact, and no build budget is spent here:
#   * This tree's `.#ATTR.outPath` against the same attr evaluated at BASE
#     (`git+file://<repo>?rev=<sha>`). A tree that is not BASE's build fails
#     before any request, so a pass proves main and not just a copy.
#   * What BASE builds against what HOST serves, file for file: Pages' `.html`
#     -> trailing-slash 308 is followed, and the three deploy-time files
#     (`_headers`, `_redirects`, `_routes.json`) are skipped because Pages
#     consumes them rather than serving them — the orphan walk skips the same
#     three, and asking for one is a divergence no redeploy can clear.
#
# The DNS pin is `site-check.sh`'s: this fleet's local resolver keeps a cached
# NXDOMAIN for a hostname added to Cloudflare the same day, which makes a
# healthy site look dead.
#
# Usage: site-published-check.sh
#   HOST=matt.bountystash.com ATTR=sites.matt-site BASE=origin/main
#
# BUILD= compares a directory other than the build this tree evaluates — the
# fixture's seeded copy, or a read-back of a copy that is not in the store. The
# default is the build, and the tree leg above has already proved it is BASE's.
#
# EXIT
#   0  every file the build carries is served, byte for byte
#   1  divergence: this tree is not BASE's build, or a served file differs
#   2  cannot tell: no A record, no build here, an eval failed, no answer in
#      time, a request that never answered, or a build that carries nothing
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 2

HOST=${HOST:-matt.bountystash.com}
ATTR=${ATTR:-sites.matt-site}
BASE=${BASE:-origin/main}
TIMEOUT=${TIMEOUT:-25}
EVAL_TIMEOUT=${EVAL_TIMEOUT:-180}
DEPLOY=${DEPLOY:-task matt:deploy:prod}
# A deploy says none of these; the fixture serves a copy on loopback and has to:
# the scheme, the port and the pinned address are the three things a real host
# implies.
SCHEME=${SCHEME:-https}
PORT=${PORT:-}
IP=${IP:-}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "site-published: $*" >&2
  exit 2
}

repo=$(git rev-parse --show-toplevel 2>/dev/null) || fail "not inside a git checkout"
base_sha=$(git rev-parse --verify --quiet "$BASE^{commit}") || fail "$BASE does not name a commit"

eval_out() { # REF LABEL -> outPath on stdout
  timeout "$EVAL_TIMEOUT" nix eval --raw "$1#${ATTR}.outPath" 2>"$tmp/$2.err"
}

tree_out=$(eval_out . tree) || {
  sed 's/^/  /' "$tmp/tree.err" >&2
  fail "could not evaluate .#${ATTR}.outPath in this tree"
}
[ -n "$tree_out" ] || fail ".#${ATTR}.outPath evaluated to an empty string"

main_out=$(eval_out "git+file://$repo?rev=$base_sha" main) || {
  sed 's/^/  /' "$tmp/main.err" >&2
  fail "could not evaluate ${ATTR} at $(git rev-parse --short "$base_sha")"
}
[ -n "$main_out" ] || fail "${ATTR} at $(git rev-parse --short "$base_sha") evaluated to an empty string"

if [ "$tree_out" != "$main_out" ]; then
  echo "FAIL this tree is not what ${BASE} builds" >&2
  echo "     tree: $tree_out" >&2
  echo "     ${BASE} $(git rev-parse --short "$base_sha"): $main_out" >&2
  echo "     fix:  run this at ${BASE}, or publish the build of ${BASE}" >&2
  exit 1
fi
echo "ok   ${ATTR} is the same build here and at ${BASE} $(git rev-parse --short "$base_sha")"

# The eval resolves a path without building it, so an unbuilt tree is a "cannot
# tell" and not a divergence — and this gate never compiles to find out.
BUILD=${BUILD:-}
[ -n "$BUILD" ] && main_out=$BUILD

[ -d "$main_out" ] || fail "$main_out is not built here — build ${ATTR} first (a gate spends no build budget)"

if [ -n "$IP" ]; then
  ip=$IP
else
  ip=$(dig +short @1.1.1.1 "$HOST" | grep -E '^[0-9]' | sed -n 1p)
  [ -n "$ip" ] || fail "1.1.1.1 returns no A record for $HOST"
fi
base="$SCHEME://$HOST${PORT:+:$PORT}"

# A build filename is not a URL path: a space, an umlaut or a percent sign in it
# is a byte a request line cannot carry raw, so the walk asked for a malformed URL
# and reported a published tree as unreachable. Percent-encode per segment,
# leaving `/` as the separator it is.
url_enc() {
  python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe="/"))' "$1"
}

ok=0
bad=0
unknown=0
total=0
while IFS= read -r rel; do
  # Pages reads these at deploy time and never serves them. `_headers` was the
  # only one skipped here while the orphan walk already knew all three, so a
  # build that grew a `_redirects` failed as a missing page and the printed fix
  # (redeploy) could not clear it.
  case $rel in _headers | _redirects | _routes.json) continue ;; esac
  total=$((total + 1))
  case $rel in
    index.html) url=/ ;;
    */index.html) url="/$(url_enc "${rel%/index.html}")/" ;;
    *) url="/$(url_enc "$rel")" ;;
  esac
  code=$(curl -sSL --max-time "$TIMEOUT" --resolve "$HOST:${PORT:-443}:$ip" \
    -o "$tmp/body" -w '%{http_code}' "$base$url")
  curl_rc=$?
  # No answer is not evidence the host is behind: a closed port, a timeout or a
  # TLS failure used to land in the divergence count and the gate printed
  # "redeploy it" at a tree that was never read.
  if [ "$curl_rc" -ne 0 ] || [ -z "$code" ] || [ "$code" = 000 ]; then
    printf 'UNKNOWN %s%s  no answer (curl %s) — cannot tell\n' "$base" "$url" "$curl_rc"
    unknown=$((unknown + 1))
    continue
  fi
  if [ "$code" != 200 ]; then
    printf 'FAIL %s%s answers %s, the build carries it\n' "$base" "$url" "$code"
    bad=$((bad + 1))
    continue
  fi
  if cmp -s "$tmp/body" "$main_out/$rel"; then
    printf 'ok   %s%s\n' "$base" "$url"
    ok=$((ok + 1))
  else
    printf 'FAIL %s%s differs  live %s %sB  build %s %sB\n' "$base" "$url" \
      "$(sha256sum <"$tmp/body" | cut -c1-12)" "$(wc -c <"$tmp/body")" \
      "$(sha256sum <"$main_out/$rel" | cut -c1-12)" "$(wc -c <"$main_out/$rel")"
    bad=$((bad + 1))
  fi
done < <(cd "$main_out" && find . -type f | sed 's|^\./||' | sort)

if [ "$bad" -ne 0 ]; then
  echo "site-published: $bad of $total file(s) at $HOST differ from $main_out" >&2
  echo "site-published: the published tree is not ${BASE} — redeploy it: ${DEPLOY}" >&2
  exit 1
fi

if [ "$unknown" -ne 0 ]; then
  echo "site-published: $unknown of $total file(s) at $HOST never answered — cannot tell, retry: ${DEPLOY}" >&2
  exit 2
fi

# A walk that compared no file proved nothing, and 0/0 used to print as a pass.
if [ "$total" -eq 0 ]; then
  echo "site-published: ${main_out} carries no servable file — nothing was compared, cannot tell" >&2
  exit 2
fi

echo "site-published: $ok/$total file(s) at $HOST match $main_out"
exit 0
