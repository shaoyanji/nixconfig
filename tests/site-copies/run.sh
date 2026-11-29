#!/usr/bin/env bash
# Regression fixture for `checks:site:copies` (scripts/task/site-copies-check.sh).
#
# The gate exists because the CV drift gates read copies, not the tree:
# `cv-links-check.sh`, `cv-blog-check.sh` and `cv-ats-check.sh --deployed` hash
# `/tmp/matt-site` and `/tmp/cv-ats`, which outlive a checkout. On 2026-11-28 that
# is exactly what happened — the store path moved with a tree edit, `/tmp/matt-site`
# still pointed at the old build, and a green drift gate proved yesterday. So the
# gate's answer is a comparison of the copy's real tree with `.#<site>.outPath`,
# and its failure is the one this fixture seeds: a copy that resolves to a build
# this tree no longer evaluates to.
#
# `nix` is a stub on PATH, because the subject is the comparison and the instruction
# it prints, not whether a store path exists here: the fixture decides what the tree
# "built" and where the copy points. The cases are every answer the gate has —
# current, stale, a stale ATS copy naming its own rebuild, a dangling out-link, an
# absent copy (CI has none), an eval that cannot tell, a malformed pair, and the
# aggregate count when two copies are read at once.
#
# Coverage is asserted both ways, so deleting a case cannot silently shrink it.
#
# Exit: 0 every case behaves, 2 the fixture cannot run.

set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate=${GATE:-$repo/scripts/task/site-copies-check.sh}

[ -f "$gate" ] || {
  echo "fixture: no gate at $gate" >&2
  exit 2
}

expected="a current copy passes
a stale copy fails and names its rebuild
a stale ATS copy names the ATS rebuild
a dangling out-link cannot tell
an absent copy is not stale
an eval that fails cannot tell
a malformed pair cannot tell
one stale of two present copies fails"

tmp="$(mktemp -d)"
cleanup() { rm -rf "$tmp"; }
trap cleanup EXIT

stub="$tmp/bin"
mkdir -p "$stub" "$tmp/tree" "$tmp/other" "$tmp/hand"
cat >"$stub/nix" <<'EOF'
#!/usr/bin/env bash
# Stand-in for `nix eval --raw <attr>.outPath`: the fixture decides what this
# tree built. STUB_RC simulates an attribute that does not evaluate here.
if [ "${STUB_RC:-0}" != 0 ]; then
  echo "error: attribute 'sites.missing' does not exist" >&2
  exit "${STUB_RC}"
fi
printf '%s\n' "$STUB_BUILT"
EOF
chmod +x "$stub/nix"

# The copy is an out-link: a symlink into a store-like tree, which is what the
# gate's `readlink -f` resolves.
copy="$tmp/matt-site"
ln -sfn "$tmp/tree" "$copy"
copy2="$tmp/cv-ats"
ln -sfn "$tmp/other" "$copy2"
current="$(readlink -f "$tmp/tree")"
other="$(readlink -f "$tmp/other")"

fail=0
cases=0
ran=()
run() { # name want_rc needle COPIES STUB_BUILT [STUB_RC]
  local name="$1" want="$2" needle="$3" copies="$4" built="$5" stub_rc="${6:-0}" out rc
  cases=$((cases + 1))
  ran+=("$name")
  out="$(PATH="$stub:$PATH" COPIES="$copies" STUB_BUILT="$built" STUB_RC="$stub_rc" \
    bash "$gate" 2>&1)"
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

run "a current copy passes" 0 "ok   $copy is this tree's build" \
  "$copy=.#sites.matt-site" "$current"

run "a stale copy fails and names its rebuild" 1 "fix:  task matt:build" \
  "$copy=.#sites.matt-site" "$other"

run "a stale ATS copy names the ATS rebuild" 1 "fix:  task dev:site:build:cv-ats" \
  "$copy=.#sites.cv-ats-site" "$other"

dangling="$tmp/dangling"
ln -sfn "$tmp/gone" "$dangling"
run "a dangling out-link cannot tell" 2 "does not resolve" \
  "$dangling=.#sites.matt-site" "$current"

run "an absent copy is not stale" 0 "nothing to check" \
  "$tmp/absent=.#sites.matt-site" "$current"

run "an eval that fails cannot tell" 2 "could not evaluate" \
  "$copy=.#sites.matt-site" "$current" 1

run "a malformed pair cannot tell" 2 "is not COPY=ATTR" \
  "$tmp/tree" "$current"

run "one stale of two present copies fails" 1 "1 of 2 present copy(ies) are stale" \
  "$copy=.#sites.matt-site $copy2=.#sites.cv-ats-site" "$other"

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

echo "site-copies fixture: ${cases} cases"
[ "$fail" = 0 ] || exit 1
