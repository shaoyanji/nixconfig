#!/usr/bin/env bash
# Regression fixture for checks:site:published
# (scripts/task/site-published-check.sh — the live page must be the build
# origin/main makes).
#
# The gate was written because a Pages deploy leaves no header, no generation and
# no socket: a deploy that finished, one that kept yesterday's tree and one from
# another branch all answer 200. The drift it exists for arrived on 2026-11-28,
# when the published tree trailed the build and only a byte comparison said so.
#
# So the fixture serves the real build over loopback and seeds the shapes a host
# can give: every file matches, one served copy is a byte behind, a file the build
# carries is not served at all, and a content page that leaves a deploy and comes
# back — the last as a red/green pair, because a page that is only ever shown
# missing is a gate nobody has watched pass. The tree must be BASE's build
# first, so each case runs in a throwaway worktree at HEAD — a dirty checkout
# cannot pass that check and must not be able to skip it.
#
# Costs no build budget: the artifact is the build this commit already has. Exit
# 0 every case behaves, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/site-published-check.sh"

[ -f "$gate" ] || {
  echo "fixture: $gate missing" >&2
  exit 2
}
for tool in curl python3 nix git; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "fixture: $tool missing" >&2
    exit 2
  }
done

expected="a served copy of the build passes
one stale byte on the host fails by name
a file the build carries that is not served fails
a content page missing from the host fails by name
the same content page restored passes
a build file whose name needs encoding is requested encoded
a redirects file the host consumes is not asked for
a build that serves nothing cannot tell
a request that never answers cannot tell
a tree that is not the base build fails before any request"

tmp="$(mktemp -d)"
pid=""
worktree=""
cleanup() {
  [ -n "$pid" ] && kill "$pid" 2>/dev/null
  [ -n "$worktree" ] && git -C "$repo" worktree remove --force "$worktree" 2>/dev/null
  git -C "$repo" worktree remove --force "$tmp/wt2" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

# The gate compares this tree against BASE before it asks a host anything, and a
# checkout with other lanes' edits in it is not BASE's build. A detached worktree
# at HEAD is, and it is also where the gate's own `cd` lands.
base_sha=$(git -C "$repo" rev-parse HEAD)
worktree="$tmp/wt"
git -C "$repo" worktree add --detach "$worktree" "$base_sha" >/dev/null 2>&1 || {
  echo "fixture: could not add a worktree at $(git -C "$repo" rev-parse --short "$base_sha")" >&2
  exit 2
}

# The gate under test is the working tree's, not the commit's: a fixture that
# only runs after a commit cannot fail before it.
cp "$gate" "$worktree/scripts/task/site-published-check.sh"

build=$(nix eval --raw "$worktree#sites.matt-site.outPath" 2>/dev/null) || build=""
[ -n "$build" ] || {
  echo "fixture: .#sites.matt-site does not evaluate at $base_sha" >&2
  exit 2
}
[ -d "$build" ] || {
  echo "fixture: $build is not built here — run task matt:build once" >&2
  exit 2
}

served="$tmp/served"
cp -R "$build" "$served"
chmod -R u+w "$served"

port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
(cd "$served" && exec python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1) &
pid=$!
base="http://127.0.0.1:$port"
ready=""
for _ in $(seq 1 100); do
  if curl -fsS -o /dev/null --max-time 1 "$base/" 2>/dev/null; then
    ready=1
    break
  fi
  sleep 0.1
done
[ -n "$ready" ] || {
  echo "fixture: the loopback server never answered on $port" >&2
  exit 2
}

fail=0
cases=0
ran=()
run() { # name want_rc needle [build] [port]
  local name="$1" want="$2" needle="$3" build_override="${4:-}" port_override="${5:-$port}" out rc
  local -a build_env=()
  [ -n "$build_override" ] && build_env=(BUILD="$build_override")
  cases=$((cases + 1))
  ran+=("$name")
  out=$(cd "$worktree" && env HOST=127.0.0.1 SCHEME=http PORT="$port_override" IP=127.0.0.1 \
    BASE="$(git -C "$repo" rev-parse --short "$base_sha")" TIMEOUT=10 "${build_env[@]}" \
    bash "$worktree/scripts/task/site-published-check.sh" 2>&1)
  rc=$?
  if [ "$rc" != "$want" ]; then
    echo "FAIL ${name}: exit ${rc}, want ${want}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  if [ -n "$needle" ] && ! grep -qF -- "$needle" <<<"$out" ; then
    echo "FAIL ${name}: output lacks '${needle}'"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  echo "ok   ${name} (exit ${rc})"
}

run "a served copy of the build passes" 0 "file(s) at 127.0.0.1"

# One byte behind: the 2026-11-28 shape, and the only thing Pages can answer.
printf '\nstale\n' >>"$served/index.html"
run "one stale byte on the host fails by name" 1 "differs"

cp "$build/index.html" "$served/index.html"
chmod u+w "$served/index.html"

rm -f "$served/cv.pdf"
run "a file the build carries that is not served fails" 1 "answers 404, the build carries it"

# The page that goes missing and comes back. A deploy that drops one content page
# and serves everything else still answers 200 for the rest of the tree, so the
# file set is the only thing that names it — this is what a post disappearing from
# a publish looks like from outside. matt-site carries no `blog/` tree (its content
# pages live under `brief/` and `work/`), so the page is the first one the build
# actually carries rather than a name written down here; a build that carries none
# is a fixture that cannot run. Red first, then the same page restored, so the
# passing half is watched and not assumed.
rm -f "$served/cv.pdf"
cp "$build/cv.pdf" "$served/cv.pdf"
page=$(cd "$build" && find brief work -type f -name '*.html' 2>/dev/null | sort | sed -n 1p)
[ -n "$page" ] || {
  echo "fixture: the build carries no content page under brief/ or work/" >&2
  exit 2
}
kept="$tmp/page.keep"
cp "$served/$page" "$kept"
rm -f "$served/$page"
run "a content page missing from the host fails by name" 1 "/$page answers 404, the build carries it"

cp "$kept" "$served/$page"
chmod u+w "$served/$page"
run "the same content page restored passes" 0 "file(s) at 127.0.0.1"

# A build filename is not a URL path: a space, an umlaut or a percent sign in it is
# a byte a request line cannot carry raw. Pages serves such a file perfectly, and
# the walk used to ask for `/cv Müller 100%.pdf`, which curl refuses to send — so a
# published tree read as one that never answered. Seeded into a copy of the build,
# because a store path is read-only and today's site carries no such name, and
# served from the same loopback copy on the same port.
enc="$tmp/encoded"
cp -R "$build" "$enc"
chmod -R u+w "$enc"
enc_name="cv Müller 100%.pdf"
printf 'Bewerbung — one byte a raw URL cannot carry\n' >"$enc/$enc_name"
cp "$enc/$enc_name" "$served/$enc_name"
run "a build file whose name needs encoding is requested encoded" 0 "file(s) at 127.0.0.1" "$enc"
rm -f "$served/$enc_name"

# Pages consumes `_redirects` (and `_routes.json`) at deploy time exactly as it
# consumes `_headers`, so a build that carries one is never served it. A gate
# that asks anyway reports a divergence no redeploy can clear — the orphan walk
# already skips all three. Seeded into a copy of the build, because a store path
# is read-only and the real site carries only `_headers` today.
seeded="$tmp/seeded"
cp -R "$build" "$seeded"
chmod -R u+w "$seeded"
printf '/old / 301\n' >"$seeded/_redirects"
run "a redirects file the host consumes is not asked for" 0 "file(s) at 127.0.0.1" "$seeded"

# A comparison that walked no file proves nothing: 0/0 is not a pass.
empty="$tmp/empty"
mkdir -p "$empty"
run "a build that serves nothing cannot tell" 2 "no servable file" "$empty"

# A request that never answered is not evidence the host is behind: a closed
# port must land in "cannot tell", never in "redeploy it".
closed=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
run "a request that never answers cannot tell" 2 "never answered" "" "$closed"

# The tree leg: a checkout whose site inputs changed is not the base build, and
# the gate has to refuse it before it asks a host anything.
wt2="$tmp/wt2"
git -C "$repo" worktree add --detach "$wt2" "$base_sha" >/dev/null 2>&1
cp "$gate" "$wt2/scripts/task/site-published-check.sh"
# A rendered value, not trailing whitespace: the site build hashes what it
# prints, and an edit it would normalise away is not a different build.
sed -i 's/"Python"/"Python3X"/' "$wt2/lib/matt/profile.json"
name="a tree that is not the base build fails before any request"
cases=$((cases + 1))
ran+=("$name")
out=$(cd "$wt2" && HOST=127.0.0.1 SCHEME=http PORT="$port" IP=127.0.0.1 TIMEOUT=10 \
  bash "$wt2/scripts/task/site-published-check.sh" 2>&1)
rc=$?
if [ "$rc" != 1 ]; then
  echo "FAIL ${name}: exit ${rc}, want 1 (an edited site input is not the base build)"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
elif ! grep -qF -- "is not what" <<<"$out" ; then
  echo "FAIL ${name}: the tree leg did not fire"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
else
  echo "ok   ${name} (exit ${rc})"
fi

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

echo "site-published fixture: ${cases} cases"
[ "$fail" = 0 ] || exit 1
