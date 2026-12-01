#!/usr/bin/env bash
# Regression fixture for `checks:site:deploy` (scripts/task/site-deploy-check.sh).
#
# The gate stands between a directory and a remote. `pages-deploy.sh` and
# `site-target.sh` hand it whatever path the caller named, and a directory from
# yesterday's tree publishes exactly as successfully as today's: every path
# answers 200, no readiness wait fails, and the only evidence is the build it
# actually is. So the gate's answers are the whole safety property, and this
# fixture seeds every one of them.
#
# `nix` is a stub on PATH, because the subject is the comparison and the
# instruction it prints, not whether a store path exists on the machine running
# the fixture: the fixture decides what this tree "built" and where the surface
# points. What the gate must get right regardless of the host is the shape of
# each refusal and the ref it evals — `TARGET=docs` carries the
# `?submodules=1` query, and a surface no manifest target builds is named
# ungated rather than silently passed.
#
# Coverage is asserted both ways, so deleting a case cannot silently shrink it.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.

set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate=${GATE:-$repo/scripts/task/site-deploy-check.sh}

[ -f "$gate" ] || {
  echo "fixture: no gate at $gate" >&2
  exit 2
}

# One real build to stand in for "another build": the gate's store-path branch is
# a string prefix check, so any store directory reaches it and nothing is walked.
# `find -print -quit` and not `ls`: a real store here is large enough that sorting
# it for one name costs longer than the whole fixture.
store="$(find /nix/store -mindepth 1 -maxdepth 1 -type d -name '*-*' -print -quit 2>/dev/null)"
if [ -z "$store" ] || [ ! -d "$store" ]; then
  echo "fixture: no /nix/store directory to stand in for another build — cannot tell" >&2
  exit 2
fi

expected="a link to this tree's build passes
a link to another build fails naming both
a plain copy of this build passes
a hand copy that differs fails
a missing surface fails and names its build
a dangling link is refused
a build this tree does not have is refused
an attr that does not evaluate cannot tell
a malformed pair cannot tell
two failing surfaces are counted
TARGET=docs keeps the submodule query in its eval
an in-tree surface needs a root index.html
an in-tree surface with an index.html passes
a target that publishes elsewhere is named, not passed
an unknown target cannot tell
a surface no target builds is skipped, and all-skipped is not a pass
a stale build never reaches the uploader
a gate that cannot tell also stops the uploader
a trailing slash does not un-gate the surface
a trailing slash does not slip past the uploader
the console bundle missing its index.html is refused
console data that drifted from the corpus is refused
a console bundle older than its sources is refused
a console bundle built after its clean sources passes
an upload that names no deployment is not a success
a page still answering 404 is not a live deployment
a deployment answering every page is live
site-target deploy refuses a stale surface and delivers nothing
site-target deploy delivers this tree's build
a directory nested inside a surface is refused, naming the surface
a sibling sharing the surface's name is not nested"

tmp="$(mktemp -d)"
cleanup() { rm -rf "$tmp"; }
trap cleanup EXIT

script="$repo/scripts/task"
stub="$tmp/bin"
log="$tmp/nix.log"
mkdir -p "$stub" "$tmp/tree" "$tmp/hand" "$tmp/hand-diff" "$tmp/outside" \
  "$tmp/proof-index" "$tmp/proof-empty"
cat >"$stub/nix" <<'EOF'
#!/usr/bin/env bash
# Stand-in for `nix eval --raw <ref>.outPath`: the fixture decides what this tree
# built and records the ref it was asked for. STUB_RC simulates an attr that does
# not evaluate here.
printf '%s\n' "$*" >>"${STUB_LOG:-/dev/null}"
if [ "${STUB_RC:-0}" != 0 ]; then
  echo "error: attribute does not exist" >&2
  exit "${STUB_RC}"
fi
printf '%s\n' "$STUB_BUILT"
EOF
chmod +x "$stub/nix"

# A stub uploader: if a case ever reaches it, its marker fails the case and no
# request can leave the machine.
cat >"$stub/wrangler" <<'EOF'
#!/usr/bin/env bash
# Unreached by default: the marker exits 99 so a skipped gate fails the case
# loudly. STUB_URL turns it into an upload that reports one deployment, which is
# what the readiness cases below need; STUB_URL=none is an upload that names none.
case "${STUB_URL:-}" in
  "") echo "STUB-UPLOADER $*"; exit 99 ;;
  none) echo "Deployment complete!"; exit 0 ;;
  *) echo "Deployment complete! $(date -u +%FT%TZ)"; echo "  ${STUB_URL}"; exit 0 ;;
esac
EOF
chmod +x "$stub/wrangler"

# Stands in for the readiness probe: pages-deploy asks curl for `%{http_code}` on
# every page and the last argument is the URL. STUB_CURL_404 names pages that stay
# 404, so a half-attached manifest is a case and not a wait.
cat >"$stub/curl" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do url=$arg; done
code=200
for bad in ${STUB_CURL_404:-}; do
  case "$url" in *"$bad") code=404 ;; esac
done
printf '%s' "$code"
EOF
chmod +x "$stub/curl"

cat >"$stub/sops" <<'EOF'
#!/usr/bin/env bash
printf 'stub-cf-token\n'
EOF
chmod +x "$stub/sops"

printf 'built\n' >"$tmp/tree/index.html"
cp -a "$tmp/tree/." "$tmp/hand/"
cp -a "$tmp/tree/." "$tmp/hand-diff/"
printf 'edited\n' >>"$tmp/hand-diff/index.html"
printf 'page\n' >"$tmp/proof-index/index.html"
ln -sfn "$tmp/tree" "$tmp/link"
ln -sfn "$tmp/gone" "$tmp/dangling"
ln -sfn "$store" "$tmp/other-build"
tree_real="$(readlink -f "$tmp/tree")"

fail=0
cases=0
ran=()
run() { # name want_rc needle|a|b [LOG_NEEDLE=x] [VAR=val ...]
  local name="$1" want="$2" needle="$3"
  shift 3
  cases=$((cases + 1))
  ran+=("$name")

  local want_log="${LOG_NEEDLE-}" out rc part missing=""
  unset LOG_NEEDLE
  : >"$log"

  out="$(env PATH="$stub:$PATH" STUB_LOG="$log" "$@" bash "$gate" 2>&1)"
  rc=$?

  if [ "$rc" != "$want" ]; then
    echo "FAIL ${name}: exit ${rc}, want ${want}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  while IFS= read -r part; do
    [ -n "$part" ] || continue
    grep -qF -- "$part" <<<"$out" || missing+=" '${part}'"
  done <<<"$(printf '%s' "$needle" | tr '|' '\n')"
  if [ -n "$missing" ]; then
    echo "FAIL ${name}: output lacks${missing}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  if [ -n "$want_log" ] && ! grep -qF -- "$want_log" "$log"; then
    echo "FAIL ${name}: eval did not carry '${want_log}'"
    printf '%s\n' "$(cat "$log")" | sed 's/^/     /'
    fail=1
    return
  fi
  echo "ok   ${name} (exit ${rc})"
}

run "a link to this tree's build passes" 0 \
  "-> ${tree_real}|surface(s) are this tree's build" \
  SURFACES="$tmp/link=.#sites.matt-site" STUB_BUILT="$tree_real"

run "a link to another build fails naming both" 1 \
  "is another build|this tree builds ${tree_real}" \
  SURFACES="$tmp/other-build=.#sites.matt-site" STUB_BUILT="$tree_real"

run "a plain copy of this build passes" 0 \
  "is a plain copy of .#sites.matt-site" \
  SURFACES="$tmp/hand=.#sites.matt-site" STUB_BUILT="$tree_real"

run "a hand copy that differs fails" 1 \
  "is a hand copy that differs from .#sites.matt-site|fix: task matt:build" \
  SURFACES="$tmp/hand-diff=.#sites.matt-site" STUB_BUILT="$tree_real"

run "a missing surface fails and names its build" 1 \
  "is missing — nothing to publish|fix: task matt:build" \
  SURFACES="$tmp/absent=.#sites.matt-site" STUB_BUILT="$tree_real"

run "a dangling link is refused" 1 \
  "is a link to nothing" \
  SURFACES="$tmp/dangling=.#sites.matt-site" STUB_BUILT="$tree_real"

run "a build this tree does not have is refused" 1 \
  "which is not built here|${tmp}/never-built is missing" \
  SURFACES="$tmp/link=.#sites.matt-site" STUB_BUILT="$tmp/never-built"

run "an attr that does not evaluate cannot tell" 2 \
  "does not evaluate here — cannot tell" \
  SURFACES="$tmp/link=.#sites.matt-site" STUB_BUILT="$tree_real" STUB_RC=1

run "a malformed pair cannot tell" 2 \
  "is not DIR=REF" \
  SURFACES="$tmp/tree" STUB_BUILT="$tree_real"

run "two failing surfaces are counted" 1 \
  "2 surface(s) cannot be published" \
  SURFACES="$tmp/absent-a=.#sites.matt-site $tmp/absent-b=.#sites.matt-site" \
  STUB_BUILT="$tree_real"

run "TARGET=docs keeps the submodule query in its eval" 0 \
  "surface(s) are this tree's build" \
  LOG_NEEDLE=".?submodules=1#sites.fleet-docs-site.outPath" \
  TARGET=docs DIR="$tmp/link" STUB_BUILT="$tree_real"

run "an in-tree surface needs a root index.html" 1 \
  "has no index.html|fix: bash scripts/task/neocities-push.sh --preflight" \
  TARGET=neocities DIR="$tmp/proof-empty" STUB_BUILT="$tree_real"

run "an in-tree surface with an index.html passes" 0 \
  "is an in-tree surface with a root index.html" \
  TARGET=neocities DIR="$tmp/proof-index" STUB_BUILT="$tree_real"

run "a target that publishes elsewhere is named, not passed" 0 \
  "dragoncourt has no outputPath in this tree — its own deploy task owns delivery" \
  TARGET=dragoncourt STUB_BUILT="$tree_real"

run "an unknown target cannot tell" 2 \
  "'nope' is not a target" \
  TARGET=nope STUB_BUILT="$tree_real"

run "a surface no target builds is skipped, and all-skipped is not a pass" 0 \
  "no manifest target builds it|no surface this flake builds is in scope" \
  SURFACES="$tmp/outside=-" STUB_BUILT="$tree_real"

# Two callers, both fixtures. `site-target.sh deploy` is what every manifest
# target ships through (`task dev:site:deploy:cv-ats` among them); `pages-deploy.sh`
# is the direct-caller path (`matt:deploy:prod`, the console). A gate nobody exits
# on is decorative, so each caller is held to its delivery being unreached.
#
# `pages-deploy.sh` is the caller that matters: it runs this gate as a subprocess
# and only then reaches wrangler. A gate whose exit code it ignored would be
# decorative, so these two cases go through it with a manifest of their own (its
# DIR form resolves the ref by path) and hold the uploader to unreached.
run_pages() { # name want needle dir manifest [VAR=val ...]
  local name=$1 want=$2 needle=$3 dir=$4 manifest=$5
  shift 5
  cases=$((cases + 1))
  ran+=("$name")

  local out rc part missing=""
  out="$(env PATH="$stub:$PATH" MANIFEST="$manifest" WRANGLER="$stub/wrangler" "$@" \
    bash "$script/pages-deploy.sh" "$dir" --project-name=proof --branch=main 2>&1)"
  rc=$?

  if [ "$rc" != "$want" ]; then
    echo "FAIL ${name}: exit ${rc}, want ${want}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  while IFS= read -r part; do
    [ -n "$part" ] || continue
    grep -qF -- "$part" <<<"$out" || missing+=" '${part}'"
  done <<<"$(printf '%s' "$needle" | tr '|' '\n')"
  if [ -n "$missing" ]; then
    echo "FAIL ${name}: output lacks${missing}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  # The uploader resolves a binary, reads a token and execs wrangler; none of its
  # output may appear when the gate said no. WRANGLER= points that resolution at a
  # stub, so a skipped gate fails here instead of reaching Cloudflare. A case that
  # sets STUB_URL means to reach it, and is judged by what the readiness half did.
  local expect_reached=1
  case " $* " in *" STUB_URL="*) expect_reached=0 ;; esac
  if [ "$expect_reached" = 1 ] && grep -qi 'wrangler\|STUB-UPLOADER' <<<"$out" ; then
    echo "FAIL ${name}: the uploader was reached after the gate refused"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  echo "ok   ${name} (exit ${rc})"
}

flake_manifest="$tmp/manifest-flake.json"
cat >"$flake_manifest" <<EOF
{"defaultTarget":"proof","targets":{"proof":{"buildCommand":"nix build --builders \"\" .#sites.matt-site","outputPath":"$tmp/hand-diff","deployMethod":"pages","deployTarget":"proof"}}}
EOF
run_pages "a stale build never reaches the uploader" 1 \
  "refusing to upload ${tmp}/hand-diff|build the surface first" \
  "$tmp/hand-diff" "$flake_manifest" STUB_BUILT="$tree_real"

run_pages "a gate that cannot tell also stops the uploader" 1 \
  "refusing to upload|build the surface first" \
  "$tmp/hand-diff" "$flake_manifest" STUB_BUILT="$tree_real" STUB_RC=1

# A trailing slash is the same directory. The ref comes from matching the manifest
# path, so a caller that types one used to fall out of the manifest, out of the
# flake, and out of the gate: the surface was named "not gated" and the uploader
# received a stale build with exit 0.
run "a trailing slash does not un-gate the surface" 1 \
  "is a hand copy that differs from .#sites.matt-site|fix: task matt:build" \
  MANIFEST="$flake_manifest" DIR="${tmp}/hand-diff/" STUB_BUILT="$tree_real"

run_pages "a trailing slash does not slip past the uploader" 1 \
  "refusing to upload ${tmp}/hand-diff|build the surface first" \
  "${tmp}/hand-diff/" "$flake_manifest" STUB_BUILT="$tree_real"

# The console is built in its own checkout, so the gate proves that checkout's
# bundle against its own sources and this repo's corpus. A fake checkout is all it
# looks at: a build script, a .git, a dist/ and a data/ copy of lib/bountystash.
make_console() { # root
  local root=$1
  mkdir -p "$root/scripts" "$root/src" "$root/data" "$root/dist"
  printf '// proof build\n' >"$root/scripts/build.js"
  printf 'proof source\n' >"$root/src/app.js"
  printf '{"name":"proof"}\n' >"$root/package.json"
  cp "$repo/lib/bountystash/portfolio.json" "$repo/lib/bountystash/portfolio.de.json" "$root/data/"
  git -C "$root" init -q 2>/dev/null
  git -C "$root" -c user.email=proof@example.invalid -c user.name=proof add -A
  git -C "$root" -c user.email=proof@example.invalid -c user.name=proof commit -qm "console bundle"
  # The bundle is the newest thing in the checkout, so "older than its sources"
  # means what it says and not just the order these files were written in.
  sleep 1
  printf 'built\n' >"$root/dist/index.html"
}
console_clean="$tmp/console-clean"
make_console "$console_clean"

cp -a "$console_clean" "$tmp/console-nobundle"
rm -f "$tmp/console-nobundle/dist/index.html"
run "the console bundle missing its index.html is refused" 1 \
  "never built|fix: task bountystash:build" \
  SURFACES="$tmp/console-nobundle/dist=-"

cp -a "$console_clean" "$tmp/console-drift"
printf '{"drift":true}\n' >"$tmp/console-drift/data/portfolio.json"
run "console data that drifted from the corpus is refused" 1 \
  "data is not this repo's corpus|differs from lib/bountystash/portfolio.json" \
  SURFACES="$tmp/console-drift/dist=-"

cp -a "$console_clean" "$tmp/console-older"
touch -d '1 hour ago' "$tmp/console-older/dist/index.html"
printf 'edited\n' >>"$tmp/console-older/src/app.js"
run "a console bundle older than its sources is refused" 1 \
  "predates its sources|fix: task bountystash:build" \
  SURFACES="$tmp/console-older/dist=-"

run "a console bundle built after its clean sources passes" 0 \
  "is the console checkout's build (pages deploy)" \
  SURFACES="$tmp/console-clean/dist=-"
# `site-target.sh deploy` builds, then runs the gate by target name, then hands
# the directory to its method. The fixture gives it a manifest of its own (the
# script honours MANIFEST=) whose `proof` target builds through the stubbed nix and
# publishes by symlink, so delivery is a local link that either appears or does
# not. Removing the gate call makes the refusal case link the stale surface and
# fail here, instead of shipping it.
run_target() { # name want needle|a|b output_path [VAR=val ...]
  local name=$1 want=$2 needle=$3 outpath=$4
  shift 4
  cases=$((cases + 1))
  ran+=("$name")

  local manifest="$tmp/manifest-target.json" served="$tmp/served/current"
  cat >"$manifest" <<EOF
{"defaultTarget":"proof","targets":{"proof":{"buildCommand":"nix build --builders \"\" .#sites.proof","outputPath":"$outpath","deployMethod":"symlink","deployTarget":"$served"}}}
EOF
  rm -rf "$tmp/served"

  local out rc part missing=""
  out="$(env PATH="$stub:$PATH" MANIFEST="$manifest" "$@" \
    bash "$script/site-target.sh" deploy proof 2>&1)"
  rc=$?

  if [ "$rc" != "$want" ]; then
    echo "FAIL ${name}: exit ${rc}, want ${want}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  while IFS= read -r part; do
    [ -n "$part" ] || continue
    grep -qF -- "$part" <<<"$out" || missing+=" '${part}'"
  done <<<"$(printf '%s' "$needle" | tr '|' '\n')"
  if [ -n "$missing" ]; then
    echo "FAIL ${name}: output lacks${missing}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  # A refusal has to leave the published link untouched; a pass has to move it to
  # the build the gate approved. Either way the link is the evidence, not the log.
  if [ "$want" = 0 ]; then
    if [ "$(readlink -f "$served" 2>/dev/null)" != "$(readlink -f "$tmp/tree")" ]; then
      echo "FAIL ${name}: nothing was published at ${served}"
      printf '%s\n' "$out" | sed 's/^/     /'
      fail=1
      return
    fi
  elif [ -e "$served" ] || [ -L "$served" ]; then
    echo "FAIL ${name}: the surface was published (${served} -> $(readlink -f "$served")) after the gate refused"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  echo "ok   ${name} (exit ${rc})"
}

run_target "site-target deploy refuses a stale surface and delivers nothing" 1 \
  "is a hand copy that differs|refusing to deploy 'proof'" \
  "$tmp/hand-diff" STUB_BUILT="$tree_real"

run_target "site-target deploy delivers this tree's build" 0 \
  "Publishing 'proof'|Serving " \
  "$tmp/link" STUB_BUILT="$tree_real"

# The readiness half of a CV publish: wrangler saying "complete" is not the
# signal, the deployment's own hostname answering every page the artifact carries
# is. A page that stays 404 must fail the task, or the run ships a site with a
# hole in it.
live_manifest="$tmp/manifest-live.json"
mkdir -p "$tmp/live/contact/thanks"
printf 'built\n' >"$tmp/live/index.html"
printf 'thanks\n' >"$tmp/live/contact/thanks/index.html"
cat >"$live_manifest" <<EOF
{"defaultTarget":"proof","targets":{"proof":{"buildCommand":"nix build --builders \"\" .#sites.matt-site","outputPath":"$tmp/live","deployMethod":"pages","deployTarget":"proof"}}}
EOF
live_dir="$(readlink -f "$tmp/live")"

run_pages "an upload that names no deployment is not a success" 1 \
  "no deployment URL" \
  "$live_dir" "$live_manifest" STUB_BUILT="$live_dir" STUB_URL=none

run_pages "a page still answering 404 is not a live deployment" 1 \
  "still answers|do not ship this" \
  "$live_dir" "$live_manifest" STUB_BUILT="$live_dir" \
  STUB_URL=https://abc123.proof.pages.dev STUB_CURL_404=/contact/thanks/ PAGES_WAIT_SECONDS=1

run_pages "a deployment answering every page is live" 0 \
  "is live (200 on 2 path(s))" \
  "$live_dir" "$live_manifest" STUB_BUILT="$live_dir" \
  STUB_URL=https://abc123.proof.pages.dev PAGES_WAIT_SECONDS=1

# A directory *inside* a gated surface resolves to no ref by exact path, which
# used to fall through to "not gated" and publish: a stale `brief/` subtree left
# the machine with exit 0 while the gate's own surface sat beside it. Nested is
# not the same as a name that merely shares a prefix, so both sides are seeded.
mkdir -p "$tmp/surface/part" "$tmp/surface-extra"
printf 'built\n' >"$tmp/surface/index.html"
printf 'page\n' >"$tmp/surface/part/page.html"
printf 'other\n' >"$tmp/surface-extra/index.html"
nested_manifest="$tmp/manifest-nested.json"
cat >"$nested_manifest" <<EOF
{"defaultTarget":"proof","targets":{"proof":{"buildCommand":"nix build --builders \"\" .#sites.matt-site","outputPath":"$tmp/surface","deployMethod":"pages","deployTarget":"proof"}}}
EOF
run "a directory nested inside a surface is refused, naming the surface" 1 \
  "is inside the proof surface|"$tmp"/surface|publish the surface root" \
  MANIFEST="$nested_manifest" DIR="$tmp/surface/part" STUB_BUILT="$tree_real"

run "a sibling sharing the surface's name is not nested" 0 \
  "not gated" \
  MANIFEST="$nested_manifest" DIR="$tmp/surface-extra" STUB_BUILT="$tree_real"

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

echo "site-deploy fixture: ${cases} cases"
[ "$fail" = 0 ] || exit 1
