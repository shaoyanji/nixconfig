#!/usr/bin/env bash
# Regression fixture for checks:site:published:ats
# (scripts/task/site-published-check.sh with HOST=cv-ats-8lh.pages.dev and
# ATTR=sites.cv-ats-site — the live audit must be the build origin/main makes).
#
# The audit is published by hand, which is why it trails: the nine-file tree from
# before `records/` landed reads as drift, and a record dropped from a build while
# its page still links it reads as an orphan rather than as a publish. Its records
# are the file set most likely to be another build, so this proves the gate says no
# to exactly that — a stale record byte, and a record the build carries that the
# host does not serve — off a loopback copy of the real audit, never production.
#
# Two cases drive the task, not the script: `ATTR` and `DEPLOY` live in
# `taskfiles/checks.yml`, and a copy-paste from the sibling gate would byte-compare
# matt's build and point a reader at matt's deploy while every script-level case
# still passed. Only the task can be asked what it actually names.
#
# Costs no build budget: the artifact is the build this commit already has. Exit 0
# every case behaves, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/site-published-check.sh"

[ -f "$gate" ] || {
  echo "fixture: $gate missing" >&2
  exit 2
}
for tool in curl python3 nix git task; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "fixture: $tool missing" >&2
    exit 2
  }
done

expected="a served copy of the audit passes
the task names the audit attr and passes
a stale record byte fails by name
the remediation names the ATS deploy
a record the build carries that is not served fails"

tmp="$(mktemp -d)"
pid=""
worktree=""
cleanup() {
  [ -n "$pid" ] && kill "$pid" 2>/dev/null
  [ -n "$worktree" ] && git -C "$repo" worktree remove --force "$worktree" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

base_sha=$(git -C "$repo" rev-parse HEAD)
worktree="$tmp/wt"
git -C "$repo" worktree add --detach "$worktree" "$base_sha" >/dev/null 2>&1 || {
  echo "fixture: could not add a worktree at $(git -C "$repo" rev-parse --short "$base_sha")" >&2
  exit 2
}
cp "$gate" "$worktree/scripts/task/site-published-check.sh"

build=$(nix eval --raw "$worktree#sites.cv-ats-site.outPath" 2>/dev/null) || build=""
[ -n "$build" ] || {
  echo "fixture: .#sites.cv-ats-site does not evaluate at $base_sha" >&2
  exit 2
}
[ -d "$build" ] || {
  echo "fixture: $build is not built here — run task dev:site:build:cv-ats first" >&2
  exit 2
}
compgen -G "$build/records/*.json" >/dev/null || {
  echo "fixture: $build carries no records" >&2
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
judge() { # name want_rc out rc needle
  local name="$1" want="$2" out="$3" rc="$4" needle="$5"
  cases=$((cases + 1))
  ran+=("$name")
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

run() { # name want_rc needle — the script, with the audit attr named here
  local name="$1" want="$2" needle="$3" out rc
  out=$(cd "$worktree" && HOST=127.0.0.1 SCHEME=http PORT="$port" IP=127.0.0.1 \
    ATTR=sites.cv-ats-site BASE="$(git -C "$repo" rev-parse --short "$base_sha")" \
    TIMEOUT=10 bash "$worktree/scripts/task/site-published-check.sh" 2>&1)
  rc=$?
  judge "$name" "$want" "$out" "$rc" "$needle"
}

run_task() { # name want_rc needle — the task, so ATTR and DEPLOY are what lands
  local name="$1" want="$2" needle="$3" out rc
  out=$(cd "$repo" && HOST=127.0.0.1 SCHEME=http PORT="$port" IP=127.0.0.1 \
    BASE="$(git -C "$repo" rev-parse --short "$base_sha")" TIMEOUT=10 \
    task checks:site:published:ats 2>&1)
  rc=$?
  printf '%s\n' "$out" >"$tmp/task.out"
  judge "$name" "$want" "$out" "$rc" "$needle"
}

run "a served copy of the audit passes" 0 "file(s) at 127.0.0.1"

# The task's own `ATTR`: if it drifted to another surface, the tree still equals
# origin/main and the gate passes that leg, but the served audit no longer matches
# the build it compares against — which is the whole check.
run_task "the task names the audit attr and passes" 0 "file(s) at 127.0.0.1 match"

# The record set is the half that a by-hand publish gets wrong: the page rebuilds,
# the record does not.
record=$(find "$served/records" -maxdepth 1 -name '*.json' | sort | sed -n 1p)
rel=${record#"$served"/}
printf '\n' >>"$record"
run "a stale record byte fails by name" 1 "$rel differs"

# A divergence has to name the ATS deploy: the sibling gate's remediation is one
# copy-paste away and would send the operator to publish matt's site instead.
run_task "the remediation names the ATS deploy" 201 "redeploy it: task dev:site:deploy:cv-ats"
if grep -qF -- "task matt:deploy:prod" "$tmp/task.out"; then
  echo "FAIL the remediation names the ATS deploy: the remediation names matt's deploy"
  fail=1
fi

cp "$build/$rel" "$served/$rel"
chmod u+w "$served/$rel"
rm -f "$record"
run "a record the build carries that is not served fails" 1 "$rel answers 404"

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

echo "site-published-ats fixture: ${cases} cases"
[ "$fail" = 0 ] || exit 1
