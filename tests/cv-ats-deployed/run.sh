#!/usr/bin/env bash
# Regression fixture for `checks:cv:ats` — cv-ats-check.sh --deployed, the leg that
# compares the hand-published audit artifact with the host, file for file.
#
# The audit is deployed by hand (`task dev:site:deploy:cv-ats`), so the host is the
# one surface where production can be a build behind while every local gate is
# green. The leg had no fixture of its own: `tests/site-copies` drives the helper it
# calls before its walk, `tests/cv-downloads` drives `--bytes` and `--published`, and
# `tests/cv-ats` drives `--record`. Nothing had ever watched the walk itself refuse a
# byte, or the cannot-tell lanes refuse to be a pass.
#
# So the artifact and the served tree are two directories here, and every mutation
# lands on the served copy: a fixture that edited the artifact too would compare it
# with itself and read the drift as a pass. `nix` is a stub on PATH for the same
# reason as in `tests/site-copies` — the question is what this tree built and where
# the copy points, not whether a store path exists on this machine.
#
# The cases are: a served file one byte behind, a record the host does not serve, an
# index that is not the audit page (which gets the host trap named), a stale artifact
# and an absent one as cannot-tell, and the restored tree passing — index.html read as
# `/`, because Pages redirects that path and `/` is what a reader gets.
#
# Coverage is asserted both ways, so deleting a case cannot silently shrink it.
#
# Usage: tests/cv-ats-deployed/run.sh    (GATE= points at a mutated copy)
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate=${GATE:-$repo/scripts/task/cv-ats-check.sh}
helper="$repo/scripts/task/site-copies-check.sh"

for f in "$gate" "$helper"; do
  [ -f "$f" ] || {
    echo "fixture: $f missing" >&2
    exit 2
  }
done
for tool in curl python3 sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "fixture: $tool missing" >&2
    exit 2
  }
done

expected="a served file one byte behind fails by name
a file the host does not serve fails by name
an index that is not the audit page names the host trap
a stale artifact cannot tell
an absent artifact cannot tell
the restored tree passes"

tmp="$(mktemp -d)"
pid=""
cleanup() {
  [ -n "$pid" ] && kill "$pid" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

artifact="$tmp/artifact"
served="$tmp/served"
mkdir -p "$artifact/records" "$served/records"

# The audit page has to say what the gate looks for, or the host trap fires on the
# clean case; the record sits in a subdirectory so the walk's nested path is driven
# too, and not only the three top-level files.
printf '<!doctype html><title>CV ATS audit</title><h1>CV ATS audit</h1>\n' >"$artifact/index.html"
printf 'body{font-family:system-ui;margin:0}\n' >"$artifact/style.css"
printf '{"doc":"cv","headings":5}\n' >"$artifact/records/cv.json"
cp -R "$artifact/." "$served/"

port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
(cd "$served" && exec python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1) &
pid=$!
base="http://127.0.0.1:$port"
ready=""
for _ in $(seq 1 100); do
  if curl -fsS -o /dev/null --max-time 1 "$base/index.html" 2>/dev/null; then
    ready=1
    break
  fi
  sleep 0.1
done
[ -n "$ready" ] || {
  echo "fixture: the loopback server never answered on $port" >&2
  exit 2
}

# The stub answers the one `nix eval --raw .#sites.cv-ats-site.outPath` the gate's
# copy check makes before the walk.
stub="$tmp/bin"
mkdir -p "$stub"
cat >"$stub/nix" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${STUB_BUILT:?}"
EOF
chmod +x "$stub/nix"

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

cur_artifact="$artifact"
cur_built="$artifact"
run() { # name want_rc needle... — the deployed leg against the loopback host
  local name="$1" want="$2" out rc
  shift 2
  out="$(PATH="$stub:$PATH" STUB_BUILT="$cur_built" ARTIFACT="$cur_artifact" \
    bash "$gate" --deployed "$base" 2>&1)"
  rc=$?
  judge "$name" "$want" "$out" "$rc" "$@"
}

# One byte on the served copy: the shape of a deploy that ran a build behind the
# artifact, which is the drift this gate exists for.
printf 'stale\n' >>"$served/style.css"
run "a served file one byte behind fails by name" 1 \
  "FAIL style.css: live" \
  "1 of 3 deployed file(s) diverge from $artifact"
cp "$artifact/style.css" "$served/style.css"

rm -f "$served/records/cv.json"
run "a file the host does not serve fails by name" 1 \
  "FAIL records/cv.json is not served at $base/records/cv.json" \
  "1 of 3 deployed file(s) diverge"
cp "$artifact/records/cv.json" "$served/records/cv.json"

# The Pages trap: `cv-ats.pages.dev` is a stranger's site, so an index that differs
# and is not the audit page is named as the host being wrong, not as a stale byte.
printf '<!doctype html><title>Something else</title>\n' >"$served/index.html"
run "an index that is not the audit page names the host trap" 1 \
  "FAIL index.html: live" \
  "and it is not the audit page: the project is cv-ats"
cp "$artifact/index.html" "$served/index.html"

# A copy that is not this tree's build is a cannot-tell, not a pass: the walk would
# be comparing the host with another build and calling the difference drift.
mkdir -p "$tmp/other-build"
cur_built="$tmp/other-build"
run "a stale artifact cannot tell" 2 \
  "is not this tree's build" \
  "task dev:site:build:cv-ats"
cur_built="$artifact"

cur_artifact="$tmp/no-audit"
run "an absent artifact cannot tell" 2 \
  "no built audit at $tmp/no-audit" \
  "task dev:site:build:cv-ats"
cur_artifact="$artifact"

run "the restored tree passes" 0 \
  "ok   /style.css" \
  "ok   /records/cv.json" \
  "3 file(s) at $base match $artifact"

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

echo "cv-ats-deployed fixture: ${cases} cases"
[ "$fail" = 0 ] || exit 1
