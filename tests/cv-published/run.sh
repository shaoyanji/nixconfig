#!/usr/bin/env bash
# Fixture for the pre-flight lanes of `checks:cv:published`
# (scripts/task/cv-ats-check.sh --published).
#
# The gate's two *answers* — drift and a failing read-back — are driven by
# tests/cv-downloads. What nothing drove is everything that happens before the
# first fetch, and those are the lanes that decide whether the gate can tell at
# all: an unbuilt tree, an audit that does not evaluate, a records tree with no
# record in it, a read-back that cannot run. Each must be a cannot-tell (exit 2)
# rather than a silent pass, because a gate that reports "0 of 0" on a tree it
# never built is worse than no gate.
#
# The unrecorded-CV case (exit 1) is kept as the anchor: without a lane that
# expects something other than 2, a gate that had regressed to `exit 2` on every
# input would satisfy the fixture completely.
#
# `nix` and `pdftotext` are stubs on PATH, so no eval and no poppler are needed
# and the tree under test is whatever each case says it is. No build, no network
# beyond one loopback server for the read-back case.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/cv-ats-check.sh"

[ -f "$gate" ] || {
  echo "fixture: $gate missing" >&2
  exit 2
}
for tool in curl python3; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "fixture: $tool missing" >&2
    exit 2
  }
done

expected="--deployed and --published together are refused
an eval that cannot tell cannot tell
a build that is not built cannot tell
a records tree that does not evaluate cannot tell
a records tree with no record JSON cannot tell
a build CV with no record fails by name
a read-back that cannot run cannot tell"

tmp="$(mktemp -d)"
pid=""
cleanup() {
  [ -n "$pid" ] && kill "$pid" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

bin="$tmp/bin"
mkdir -p "$bin"

# `nix` answers whatever the case asked for; NIX_RC=1 is an eval that fails here.
cat >"$bin/nix" <<'EOF'
#!/usr/bin/env bash
[ "${NIX_RC:-0}" = 0 ] || exit 1
printf '%s\n' "${NIX_OUT:-}"
EOF

# `pdftotext` answers 0 or fails, which is how the read-back sub-call is made to
# exit 2 without needing poppler in the fixture's own environment.
cat >"$bin/pdftotext" <<'EOF'
#!/usr/bin/env bash
exit "${PDFTOTEXT_RC:-0}"
EOF
chmod +x "$bin/nix" "$bin/pdftotext"

fail=0
cases=0
ran=()
judge() { # name want_rc out rc needle...
  local name="$1" want="$2" out="$3" rc="$4" needle missing=""
  shift 4
  cases=$((cases + 1))
  ran+=("$name")
  if [ "$rc" != "$want" ]; then
    echo "FAIL ${name}: exit ${rc}, want ${want}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  for needle in "$@"; do
    grep -qF -- "$needle" <<<"$out" || missing+=" '$needle'"
  done
  if [ -n "$missing" ]; then
    echo "FAIL ${name}: output lacks${missing}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  echo "ok   ${name} (exit ${rc})"
}

# 1. Two surfaces in one call: the byte sets differ, so neither answer is the one
# asked for. Refused before any tool runs.
out=$(bash "$gate" --published --deployed 2>&1)
rc=$?
judge "--deployed and --published together are refused" 2 "$out" "$rc" \
  "ask two different surfaces; pick one"

# 2. BUILD unset and `.#sites.matt-site.outPath` does not evaluate: the gate has
# no tree, and a tree it never built is not a pass.
out=$(env -u BUILD NIX_RC=1 PATH="$bin:$PATH" bash "$gate" --published 2>&1)
rc=$?
judge "an eval that cannot tell cannot tell" 2 "$out" "$rc" \
  "does not evaluate here — cannot tell"

# 3. A path this host does not have (a build from another machine, or a GC'd
# one). It names the task that makes it rather than comparing nothing.
out=$(BUILD="$tmp/never-built" PATH="$bin:$PATH" bash "$gate" --published 2>&1)
rc=$?
judge "a build that is not built cannot tell" 2 "$out" "$rc" \
  "is not built here" "task matt:build"

# 4. No RECORDS and no audit artifact: the set the gate walks is unknown, so the
# only honest answer is the cannot-tell that names the audit's build task.
mkdir -p "$tmp/build0"
out=$(env -u RECORDS NIX_RC=1 PATH="$bin:$PATH" BUILD="$tmp/build0" bash "$gate" --published 2>&1)
rc=$?
judge "a records tree that does not evaluate cannot tell" 2 "$out" "$rc" \
  "no records for the six CVs" "task dev:site:build:cv-ats"

# 5. An empty records tree and a build with no PDFs: the loop sees nothing, and
# "nothing" must not read as "every CV is fine".
mkdir -p "$tmp/records-empty"
out=$(BUILD="$tmp/build0" RECORDS="$tmp/records-empty" URL="https://proof.invalid" \
  PATH="$bin:$PATH" bash "$gate" --published 2>&1)
rc=$?
judge "a records tree with no record JSON cannot tell" 2 "$out" "$rc" \
  "carries no record JSON"

# 6. The anchor. A PDF this build publishes with no record is never fetched, so
# the audit would report six of six while a document ships unaudited.
mkdir -p "$tmp/build1" "$tmp/records-clean"
printf '%%PDF-1.7\nfixture extra\n' >"$tmp/build1/cv-extra.pdf"
out=$(BUILD="$tmp/build1" RECORDS="$tmp/records-clean" URL="https://proof.invalid" \
  PATH="$bin:$PATH" bash "$gate" --published 2>&1)
rc=$?
judge "a build CV with no record fails by name" 1 "$out" "$rc" \
  "cv-extra.pdf is published by this build and has no record" \
  "every published CV needs one"

# 7. The bytes match and the record exists, but the read-back itself exits 2 —
# poppler gone, or an extractor that fails on the file. That is not a defect in
# the CV, so it must not be reported as one: cannot tell, exit 2.
served="$tmp/served"
mkdir -p "$served" "$tmp/build2" "$tmp/records-ok"
printf '%%PDF-1.7\nfixture cv\n' >"$tmp/build2/cv.pdf"
cp "$tmp/build2/cv.pdf" "$served/cv.pdf"
printf '{"profile":{"name":"Claude Fixture","handle":"fixture.test","location":"Berlin"},"labels":{"experience":"Experience","projects":"Projects","education":"Education","skills":"Skills","languages":"Languages"}}\n' \
  >"$tmp/records-ok/cv.json"

port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
(cd "$served" && exec python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1) &
pid=$!
base="http://127.0.0.1:$port"
ready=""
for _ in $(seq 1 100); do
  if curl -fsS -o /dev/null --max-time 1 "$base/cv.pdf" 2>/dev/null; then
    ready=1
    break
  fi
  sleep 0.1
done
[ -n "$ready" ] || {
  echo "fixture: the loopback server never answered on $port" >&2
  exit 2
}

out=$(BUILD="$tmp/build2" RECORDS="$tmp/records-ok" URL="$base" PDFTOTEXT_RC=1 \
  PATH="$bin:$PATH" bash "$gate" --published 2>&1)
rc=$?
judge "a read-back that cannot run cannot tell" 2 "$out" "$rc" \
  "the read-back could not run on cv.pdf — cannot tell"

for name in "${ran[@]}"; do
  grep -qxF -- "$name" <<<"$expected" || {
    echo "FAIL unlisted case: ${name}"
    fail=1
  }
done
while IFS= read -r name; do
  [ -n "$name" ] || continue
  grep -qxF -- "$name" <<<"$(printf '%s\n' "${ran[@]}")" || {
    echo "FAIL case never ran: $name"
    fail=1
  }
done <<<"$expected"

echo "cv-published fixture: ${cases} cases"
[ "$fail" = 0 ] || exit 1
