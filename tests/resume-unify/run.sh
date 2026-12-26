#!/usr/bin/env bash
# Regression fixture for `checks:resume-unify:test` (scripts/task/resume-unify.sh).
#
# Seeded canonical, projection, both gists and cv.typ copies in a temp dir; no
# network, no gh. Proves: parity exits 0 (canonical carries the contact block,
# projection has it stripped), an extra gist project exits 1 naming the key and
# counts, a cv.typ sha256 mismatch exits 1, and plan prints valid JSON for both
# gist filenames without writing the gists.
#
# Exit: 0 every case behaves, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/resume-unify.sh"

[ -f "$gate" ] || { echo "fixture: $gate missing" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat >"$tmp/canonical.json" <<'JSON'
{
  "basics": {
    "name": "Test Person",
    "email": "test@example.com",
    "phone": "+49 1234",
    "location": {"city": "Freiburg"},
    "image": "https://example.com/img.png",
    "signature": "https://example.com/sig.png",
    "label": "Systems Engineer",
    "summary": "Test summary",
    "url": "https://example.com"
  },
  "work": [
    {"name": "Bountystash", "startDate": "2023-01-01", "endDate": ""},
    {"name": "O3 Energy", "startDate": "2019-01-01", "endDate": "2022-12-31"}
  ],
  "projects": [
    {"name": "nixconfig", "description": "fleet"},
    {"name": "Fluxgrid", "description": "energy band"}
  ],
  "education": [
    {"institution": "University of Freiburg", "area": "Renewable Energy Management"}
  ],
  "skills": [{"name": "NixOS"}],
  "languages": [
    {"language": "English", "fluency": "Native"},
    {"language": "German", "fluency": "C1"}
  ]
}
JSON

cat >"$tmp/lebenslauf.json" <<'JSON'
{
  "basics": {
    "name": "Test Person",
    "label": "Systemingenieur",
    "summary": "Testzusammenfassung",
    "url": "https://example.com"
  },
  "work": [
    {"name": "Bountystash", "startDate": "2023-01-01", "endDate": ""},
    {"name": "O3 Energy", "startDate": "2019-01-01", "endDate": "2022-12-31"}
  ],
  "projects": [
    {"resumeName": "nixconfig", "name": "nixconfig", "description": "Flotte"},
    {"resumeName": "Fluxgrid", "name": "Fluxgrid", "description": "Energieband"}
  ],
  "education": [
    {"institution": "Universität Freiburg", "area": "Erneuerbare Energien"}
  ],
  "skills": [{"name": "NixOS"}],
  "languages": [
    {"language": "Englisch", "fluency": "Muttersprache"},
    {"language": "Deutsch", "fluency": "C1"}
  ]
}
JSON

# Projection: canonical with the contact block stripped (the public shape).
jq -S 'del(.basics.email, .basics.phone, .basics.location, .basics.image, .basics.signature)
  | .basics |= (if . == null then null else . end)' \
  "$tmp/canonical.json" >"$tmp/projection.json"

# English gist: public copy, phone removed.
jq -S 'del(.basics.phone)' "$tmp/canonical.json" >"$tmp/gist-en.json"

# German gist: corpus with the identity block merged (what a push writes).
jq -S '.basics = ((.basics // {}) + {
    email: "test@example.com",
    location: {"city": "Freiburg"},
    image: "https://example.com/img.png",
    signature: "https://example.com/sig.png"
  })' "$tmp/lebenslauf.json" >"$tmp/gist-de.json"

printf '// cv.typ fixture\n' >"$tmp/cv.typ"
cp "$tmp/cv.typ" "$tmp/mcp-cv.typ"

cat >"$tmp/matt-gist.sh" <<'SH'
#!/usr/bin/env bash
echo "coverage: fixture stub"
exit 0
SH
chmod +x "$tmp/matt-gist.sh"

run_gate() {
  env CANONICAL="$tmp/canonical.json" VENDORED="$tmp/projection.json" \
    LEBENSLAUF="$tmp/lebenslauf.json" CV_TYP="$tmp/cv.typ" \
    MCP_CV_TYP="file:$tmp/mcp-cv.typ" \
    RESUME_GIST="file:$tmp/gist-en.json" \
    LEBENSLAUF_GIST="file:$tmp/gist-de.json" \
    CACHE_DIR="$tmp/cache" MATT_GIST="$tmp/matt-gist.sh" \
    bash "$gate" "$@"
}

fail=0
cases=0
check_case() { # name want_rc needle -- args...
  local name="$1" want="$2" needle="$3"
  shift 3
  [ "${1:-}" = -- ] && shift
  cases=$((cases + 1))
  local out rc
  out="$(run_gate "$@" 2>&1)"
  rc=$?
  if [ "$rc" != "$want" ]; then
    echo "FAIL ${name}: exit ${rc}, want ${want}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  if [ -n "$needle" ] && ! grep -qF -- "$needle" <<<"$out"; then
    echo "FAIL ${name}: output lacks '${needle}'"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  echo "ok   ${name} (exit ${rc})"
}

# sanity: canonical has the contact block, projection does not
jq -e '.basics.phone and .basics.email' "$tmp/canonical.json" >/dev/null ||
  { echo "fixture: canonical lacks the seeded contact block" >&2; exit 2; }
jq -e '(.basics | has("phone") or has("email")) | not' "$tmp/projection.json" >/dev/null ||
  { echo "fixture: projection retains contact fields" >&2; exit 2; }

# 1. parity: contact block in canonical is stripped before comparison
out="$(run_gate check 2>&1)"
rc=$?
cases=$((cases + 1))
if [ "$rc" != 0 ]; then
  echo "FAIL parity exits 0: exit ${rc}"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
elif ! grep -qF "ok     canonical -> projection" <<<"$out"; then
  echo "FAIL parity names the projection leg ok"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
elif ! grep -qF "ok     canonical -> gist resume.json" <<<"$out" ||
  ! grep -qF "ok     German corpus -> gist lebenslauf.json" <<<"$out" ||
  ! grep -qF "ok     cv.typ sha256 parity" <<<"$out"; then
  echo "FAIL parity reports every leg ok"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
else
  echo "ok   parity exits 0 and strips contact fields from the projection"
fi

# 2. extra project in the English gist -> exit 1, names key and counts
cp "$tmp/gist-en.json" "$tmp/gist-en.bak"
jq '.projects += [{"name": "Extra Project", "description": "stale gist"}]' \
  "$tmp/gist-en.bak" >"$tmp/gist-en.json"
out="$(run_gate check 2>&1)"
rc=$?
cases=$((cases + 1))
if [ "$rc" != 1 ]; then
  echo "FAIL extra gist project exits 1: exit ${rc}"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
elif ! grep -qF "DRIFT  canonical -> gist resume.json" <<<"$out" ||
  ! grep -q "projects: canonical 2, gist 3" <<<"$out"; then
  echo "FAIL extra gist project reports DRIFT with keys and counts"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
else
  echo "ok   extra gist project exits 1 (DRIFT, projects 2 vs 3)"
fi
cp "$tmp/gist-en.bak" "$tmp/gist-en.json"

# 3. cv.typ mismatch -> exit 1
printf '// different template\n' >>"$tmp/mcp-cv.typ"
out="$(run_gate check 2>&1)"
rc=$?
cases=$((cases + 1))
if [ "$rc" != 1 ]; then
  echo "FAIL cv.typ mismatch exits 1: exit ${rc}"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
elif ! grep -qF "DRIFT  cv.typ sha256" <<<"$out"; then
  echo "FAIL cv.typ mismatch reports DRIFT"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
else
  echo "ok   cv.typ mismatch exits 1"
fi
cp "$tmp/cv.typ" "$tmp/mcp-cv.typ"

# 4. plan: valid JSON for both gist filenames, strips phone from the public copy,
#    and writes nothing
before="$(sha256sum "$tmp/gist-en.json" "$tmp/gist-de.json" | sha256sum | awk '{print $1}')"
jq '.projects += [{"name": "Extra Project"}]' "$tmp/gist-en.json" >"$tmp/gist-en.drift"
mv "$tmp/gist-en.drift" "$tmp/gist-en.json"
before="$(sha256sum "$tmp/gist-en.json" "$tmp/gist-de.json" | sha256sum | awk '{print $1}')"
out="$(run_gate plan 2>&1)"
rc=$?
after="$(sha256sum "$tmp/gist-en.json" "$tmp/gist-de.json" | sha256sum | awk '{print $1}')"
cases=$((cases + 1))
if [ "$rc" != 0 ]; then
  echo "FAIL plan exits 0: exit ${rc}"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
elif ! jq -e 'type == "array" and length == 2' <<<"$out" >/dev/null 2>&1; then
  echo "FAIL plan output is not a JSON array of two payloads"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
elif ! jq -e 'map(.filename) | sort == ["lebenslauf.json", "resume.json"]' <<<"$out" >/dev/null 2>&1; then
  echo "FAIL plan does not carry both gist filenames"
  fail=1
elif ! jq -e '.[0].payload.files["resume.json"].content | fromjson | (.basics | has("phone")) | not' \
  <<<"$out" >/dev/null 2>&1; then
  echo "FAIL plan's resume.json content keeps the phone field"
  fail=1
elif ! jq -e '.[0].changed == true and (.[0].command | contains("gh api -X PATCH /gists/"))' \
  <<<"$out" >/dev/null 2>&1; then
  echo "FAIL plan does not mark the drifted gist changed with a gh api PATCH command"
  fail=1
elif [ "$before" != "$after" ]; then
  echo "FAIL plan wrote to a gist fixture"
  fail=1
else
  echo "ok   plan emits valid JSON for both gist filenames and writes nothing"
fi

if [ "$fail" != 0 ]; then
  echo
  echo "resume-unify fixture: ${cases} case(s), FAILED"
  exit 1
fi
echo
echo "resume-unify fixture: ${cases} case(s), all ok"
