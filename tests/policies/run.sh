#!/usr/bin/env bash
# Regression fixture for the policy predicates: `ci-substituter-keys` and
# `secrets-path-is-resolved-in-one-place` (corrected 2026-11-23), and
# `shell-script-budget` (removed — was the 100-line shell ceiling
# script and a grown one must fail; a shrunk or small one must pass).
#
# The failing inputs are checked out of history, not retyped — a fixture that
# paraphrases a bug proves the fixture. `4831b449^` is the workflow that declared
# the substituter keys and never repeated them on the build command (the
# 2722-path rebuild); `ddb19d1c^` is a script that decrypted before the resolver
# existed.
#
# `eddcd110` is the tree whose prose budget disagreed with its own bodies: its
# agent-browser record said 187 while the page carried 201 with no reason, and
# instabox said 167 while the page carried 200. `agent-prose-budget` fails there
# and holds at HEAD, and the probe reads the past record and measures the past
# skills, so the red is the one that shipped rather than a retyped number.
#
# `9d768615^` is the tree that still decided a toolchain tier, a GPU class and a
# TPM identity by comparing `hostName` in shared modules — the mistake
# `capabilities-are-traits-not-names` was written for. The probe scans that
# checked-out tree and the gate tree, so the red is the commit that shipped the
# lists rather than a retyped line.
#
# Those cases drive the predicates. The last section drives the GATE: a
# `git archive HEAD` copy with `ddb19d1c^`'s script put back must make
# `checks.<system>.policies` exit nonzero and name the rule; a root markdown
# file outside the living/pointer list, one application-material file replayed
# from the tree `b5f50fac` deleted, the retired generated-site directory, a
# citation to an id the corpus lacks, a
# rule stripped of its only citation, one wrong line count in
# `flake/prose-budget.nix`, an override naming no policy and a class table that
# disagrees with the gates must each fail by name; and the restored tree must
# pass. A predicate that can fail is not a gate that does: the throw, the
# citation checks and the exit status are what CI refuses on, so each gets its
# own red.
#
# Exit: 0 every case behaves, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# pwd -P, not pwd: `builtins.getFlake` refuses a path that is a symlink, and
# this checkout is reached through one on several hosts.
repo="$(cd "$here/../.." && pwd -P)"
cd "$repo" || exit 2

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

git show 4831b449^:.github/workflows/nixcachix.yml >"$tmp/wf-past.yml" 2>/dev/null || {
  echo "fixture: cannot read the past workflow from history" >&2
  exit 2
}
git show ddb19d1c^:scripts/task/alwaysdata.sh >"$tmp/spells.sh" 2>/dev/null || {
  echo "fixture: cannot read the past script from history" >&2
  exit 2
}
mkdir -p "$tmp/past"
git archive eddcd110 -- AGENTS.md .agents modules/user/ai flake/prose-budget.nix |
  tar -x -C "$tmp/past" 2>/dev/null || {
  echo "fixture: cannot read the past prose tree from history" >&2
  exit 2
}

# The head half reads the committed tree, not the checkout: it is also the tree
# the gate is built on. A neighbour's dirty file cannot decide a result, and a
# worktree another process creates and deletes mid-eval (`wt23` did) cannot break
# the `.git` walk that `builtins.getFlake <checkout>` performs.
system="$(nix eval --impure --raw --expr builtins.currentSystem)"
tree="$tmp/gate-tree"
mkdir -p "$tree"
git archive HEAD | tar -x -C "$tree" 2>/dev/null || {
  echo "fixture: cannot archive HEAD for the gate tree" >&2
  exit 2
}
# The clone is HEAD's tree plus the policy file the author is editing: judging
# a rule with the copy HEAD records would pass a change to the rule itself.
cp "$repo/flake/policies.nix" "$tree/flake/policies.nix"
# The submodule carries no git archive content; the predicates guard on its
# presence, so an absent copy is fine and a present one keeps the tree whole.
mkdir -p "$tmp/past-hostname"
git archive 9d768615^ -- modules | tar -x -C "$tmp/past-hostname" 2>/dev/null || {
  echo "fixture: cannot read the past modules from history" >&2
  exit 2
}

mkdir -p "$tree/modules/secrets"
cp -a "$repo/modules/secrets/." "$tree/modules/secrets/" 2>/dev/null

cp .github/workflows/nixcachix.yml "$tmp/wf-head.yml"
# The same command with the flags behind the quoted attribute: the key set is
# still repeated, so the rule holds and the position must not matter.
sed 's|--option trusted-public-keys "\$keys" "\.#\${attr}"|"\.#\${attr}" --option trusted-public-keys "$keys"|' \
  "$tmp/wf-head.yml" >"$tmp/wf-flags-after.yml"
# The key option parked on a line that builds nothing: a whole-file match passes
# here, and the command that builds the attribute is the thing that matters.
sed 's|--option trusted-public-keys "\$keys" ||' "$tmp/wf-head.yml" >"$tmp/wf-elsewhere.yml"
printf '%s\n' '# --option trusted-public-keys "$keys"' >>"$tmp/wf-elsewhere.yml"
# A reader that neither spells the path nor resolves one: the gap the
# spelling-only half left open.
printf '%s\n' '#!/usr/bin/env bash' 'secret=$(sops -d --extract "[\"k\"]" "$1")' >"$tmp/reader.sh"

cat >"$tmp/probe.nix" <<EOF
let
  f = builtins.getFlake (toString $tree);
  c = import $tree/flake/policies.nix {lib = f.inputs.nixpkgs.lib;};
  p = c.probes;
in {
  budgetPast = p.budget $tmp/past;
  budgetHead = p.budget (toString $tree);
  hostnamePast = p.hostnameGates $tmp/past-hostname;
  hostnameHead = p.hostnameGates (toString $tree);
  ciPast = p.ciKeys (builtins.readFile $tmp/wf-past.yml);
  ciHead = p.ciKeys (builtins.readFile $tmp/wf-head.yml);
  ciFlagsAfter = p.ciKeys (builtins.readFile $tmp/wf-flags-after.yml);
  ciKeyElsewhere = p.ciKeys (builtins.readFile $tmp/wf-elsewhere.yml);
  secretsPast = p.secretsScript "scripts/task/alwaysdata.sh" (builtins.readFile $tmp/spells.sh);
  secretsHead = p.secretsScript "scripts/task/alwaysdata.sh" (builtins.readFile $tree/scripts/task/alwaysdata.sh);
  secretsReader = p.secretsScript "scripts/task/reader.sh" (builtins.readFile $tmp/reader.sh);
  secretsHelper = p.secretsScript "scripts/task/lib/paths.sh" (builtins.readFile $tree/scripts/task/lib/paths.sh);
}
EOF

(
  if nix eval --impure --json --file "$tmp/probe.nix" >"$tmp/probe.out" 2>"$tmp/eval.err"; then
    echo 0 >"$tmp/probe.rc"
  else
    echo 2 >"$tmp/probe.rc"
  fi
) &

fail=0
check() { # name want(fails|passes) key
  local name="$1" want="$2" key="$3" n
  n="$(jq -r --arg k "$key" '.[$k] | length' <<<"$out")"
  if [ "$want" = "fails" ] && [ "${n:-0}" -gt 0 ]; then
    echo "ok   ${name} — ${n} violation(s)"
    return
  fi
  if [ "$want" = "passes" ] && [ "${n:-1}" -eq 0 ]; then
    echo "ok   ${name}"
    return
  fi
  echo "FAIL ${name}: want '${want}', got ${n} for ${key}"
  jq -r --arg k "$key" '.[$k][]' <<<"$out" | sed 's/^/     /'
  fail=1
}

probe_assertions() {
echo "== ci-substituter-keys"
check "the past workflow (keys declared, never repeated) fails" fails ciPast
check "the current workflow passes" passes ciHead
check "flags behind the quoted attribute still pass" passes ciFlagsAfter
check "the key set on a command that builds nothing fails" fails ciKeyElsewhere

echo "== secrets-path"
check "a pre-resolver script fails" fails secretsPast
check "the current script passes" passes secretsHead
check "a reader with neither a literal nor the resolver fails" fails secretsReader
check "the resolver itself is exempt" passes secretsHelper

echo "== agent-prose-budget"
past_bad="$(jq -r '[.budgetPast.missing, .budgetPast.stale, .budgetPast.drift, .budgetPast.unargued] | map(length) | add' <<<"$out")"
if [ "${past_bad:-0}" -gt 0 ]; then
  echo "ok   the past tree fails the budget (${past_bad} finding(s))"
else
  echo "FAIL the past tree passes the budget — the fixture is not reproducing the red"
  fail=1
fi
for skill in agent-browser instabox; do
  if jq -e --arg p ".agents/skills/$skill/SKILL.md" '.budgetPast.drift | index($p)' <<<"$out" >/dev/null; then
    echo "ok   the past record drifts on $skill"
  else
    echo "FAIL $skill is recorded correctly in the past tree — the drift this fixture exists for is gone"
    fail=1
  fi
done
if jq -e --arg p ".agents/skills/agent-browser/SKILL.md" '.budgetPast.unargued | index($p)' <<<"$out" >/dev/null; then
  echo "ok   the past tree has a page over the argue line with no reason"
else
  echo "FAIL the past tree argues its long pages — nothing is being caught"
  fail=1
fi
head_bad="$(jq -r '[.budgetHead.missing, .budgetHead.stale, .budgetHead.drift, .budgetHead.unargued] | map(length) | add' <<<"$out")"
if [ "${head_bad:-1}" -eq 0 ]; then
  echo "ok   the tree records every page it measures"
else
  echo "FAIL the tree's budget has ${head_bad} finding(s)"
  jq -r '.budgetHead | to_entries[] | select(.value | length > 0) | "     \(.key): \(.value | join(", "))"' <<<"$out"
  fail=1
fi

echo "== capabilities-are-traits-not-names"
if [ "$(jq -r '.hostnamePast | length' <<<"$out")" -ge 5 ]; then
  echo "ok   the past tree keeps its hostname lists ($(jq -r '.hostnamePast | length' <<<"$out") modules)"
else
  echo "FAIL the past tree no longer carries the hostname gates this fixture exists for"
  jq -r '.hostnamePast[]' <<<"$out" | sed 's/^/     /'
  fail=1
fi
for f in modules/dev.nix modules/env.nix modules/nixoshmsymlinks.nix \
  modules/user/ai/default.nix modules/user/desktop/multimedia.nix; do
  if jq -e --arg p "$f" '.hostnamePast | index($p)' <<<"$out" >/dev/null; then
    echo "ok   the past tree gates on a hostname in $f"
  else
    echo "FAIL $f is not named — the predicate misses one of the lists"
    fail=1
  fi
done
if [ "$(jq -r '.hostnameHead | length' <<<"$out")" -eq 0 ]; then
  echo "ok   the tree reads traits, not names"
else
  echo "FAIL the tree still gates on a hostname"
  jq -r '.hostnameHead[]' <<<"$out" | sed 's/^/     /'
  fail=1
fi

}

echo "== the gate"
# The verdict is eval-time: every red case throws before a derivation exists.
# When iets is present, evaluate only that drvPath through its tracing cache and
# let nix-store realise the green witness; this is still eval-only iets, with
# the build itself in Nix. Without iets, keep the original one-command gate.
. scripts/task/lib/iets.sh
iets_bin="$(resolve_iets "$repo" 2>/dev/null || true)"

# A green witness needs a realise; a host pinned max-jobs = 0 with no builders
# can never provide one (lumi, by deliberate invariant). Detect that once: the
# red cases still prove themselves — every refusal is an eval-time throw — but
# each green case becomes cannot-tell rather than a false red.
host_can_build=1
if [ "$(nix config show max-jobs 2>/dev/null)" = "0" ] && [ -z "$(nix config show builders 2>/dev/null)" ]; then
  host_can_build=0
fi
gate_in() {
  if [ -n "$iets_bin" ]; then
    drv=$("$iets_bin" eval --raw "path:$1#checks.$system.policies.drvPath") || return 1
    # iets is an eval-only use: a drvPath it renders is not written to the
    # store, so realising it plans nothing. Say so and let nix write the .drv.
    if [ -e "$drv" ]; then
      nix-store --realise --option builders "" "$drv" >/dev/null
    else
      nix build --no-link --builders "" "path:$1#checks.$system.policies"
    fi
  else
    nix build --no-link --builders "" "path:$1#checks.$system.policies"
  fi
}
# Both assertions are required: the headline alone would pass on any throw, and
# the id alone would pass if the message stopped naming the fault.
gate_red_in() { # tree label headline subject log
  local tree="$1" label="$2" head="$3" subj="$4" log="$5"
  if gate_in "$tree" >"$log" 2>&1; then
    echo "FAIL the gate passes ${label}"
    return 1
  elif grep -qF -- "$head" "$log" && grep -qF -- "$subj" "$log"; then
    echo "ok   the gate refuses ${label}"
    return 0
  else
    echo "FAIL the gate failed for a reason other than ${label}"
    grep -E 'error:|✗|->' "$log" | sed 's/^/     /' | head -8
    return 1
  fi
}
gate_green_in() { # tree label log
  if gate_in "$1" >"$3" 2>&1; then
    echo "ok   $2"
    return 0
  elif [ "$host_can_build" -eq 0 ] && grep -q 'local builds are disabled' "$3"; then
    echo "cannot-tell $2 — host cannot build locally (max-jobs = 0, no builders); the eval-time predicates are proven by the red cases, the green witness needs a realise"
    return 2
  else
    echo "FAIL $2"
    grep -E 'error:|✗|->' "$3" | sed 's/^/     /' | head -8
    return 1
  fi
}

seed_clean() { :; }
replace_file() { # path — stdin becomes the file, breaking a hardlink rather than writing through it
  local target="$1" seeded
  seeded="$(mktemp)" && cat >"$seeded" && chmod --reference="$target" "$seeded" && mv -f "$seeded" "$target"
}
seed_secrets() {
  git show ddb19d1c^:scripts/task/alwaysdata.sh 2>/dev/null | replace_file "$1/scripts/task/alwaysdata.sh"
}
seed_hostname() {
  git show 9d768615^:modules/user/ai/default.nix 2>/dev/null | replace_file "$1/modules/user/ai/default.nix"
}
seed_root_markdown() {
  printf '%s\n' '# A document in the wrong place' >"$1/STRAY-ROOT.md"
}
seed_submissions() {
  mkdir -p "$1/submissions/actian-director-platform" &&
    git show b5f50fac^:submissions/actian-director-platform/job-description.txt \
      >"$1/submissions/actian-director-platform/job-description.txt" 2>/dev/null
}
seed_generated() {
  mkdir -p "$1/docs-site" && printf '%s\n' 'generated residue' >"$1/docs-site/index.html"
}
seed_dangling() {
  { cat "$1/docs/ci-pipeline.md"; printf '\n[[flake/policies.nix#no-such-rule]]\n'; } | replace_file "$1/docs/ci-pipeline.md"
}
seed_uncited() {
  local seeded
  seeded="$(mktemp)" &&
    grep -Fv '[[flake/policies.nix#negative-cache-disabled]]' "$1/docs/nix-patterns.md" >"$seeded" &&
    chmod --reference="$1/docs/nix-patterns.md" "$seeded" &&
    mv -f "$seeded" "$1/docs/nix-patterns.md"
  local rc=$?
  rm -f "$seeded"
  return "$rc"
}
seed_budget() {
  local seeded
  seeded="$(mktemp)" || return 2
  cp "$1/flake/prose-budget.nix" "$seeded" || {
    rm -f "$seeded"
    return 2
  }
  python3 - "$seeded" <<'PYSEED'
import re
import sys
path = sys.argv[1]
s = open(path).read()
s, n = re.subn(r'("\.agents/skills/agent-browser/SKILL\.md" = )\d+;', r'\g<1>0;', s, count=1)
if n != 1:
    raise SystemExit('fixture: agent-browser budget anchor missing')
open(path, 'w').write(s)
PYSEED
  local rc=$?
  if [ "$rc" -eq 0 ]; then
    mv -f "$seeded" "$1/flake/prose-budget.nix"
    rc=$?
  fi
  rm -f "$seeded"
  return "$rc"
}
seed_override() {
  local seeded rc
  seeded="$(mktemp)"
  sed 's|^\( *\)overrides = {};|\1overrides = { no-such-policy = { because = "x"; evidence = "y"; since = "2026-01-01"; }; };|' \
    "$1/flake/epistemics.nix" >"$seeded"
  if cmp -s "$seeded" "$1/flake/epistemics.nix"; then
    rm -f "$seeded"
    return 2
  fi
  chmod --reference="$1/flake/epistemics.nix" "$seeded" && mv -f "$seeded" "$1/flake/epistemics.nix"
  rc=$?
  rm -f "$seeded"
  return "$rc"
}
seed_classes() {
  local seeded rc
  seeded="$(mktemp)"
  sed '/^| `capacity` |/a | `flaky` | a failure the table has no gate for | a run | name the class |' \
    "$1/docs/issue-classes.md" >"$seeded"
  if cmp -s "$seeded" "$1/docs/issue-classes.md"; then
    rm -f "$seeded"
    return 2
  fi
  chmod --reference="$1/docs/issue-classes.md" "$seeded" && mv -f "$seeded" "$1/docs/issue-classes.md"
  rc=$?
  rm -f "$seeded"
  return "$rc"
}

case_keys=()
# Parallel case evaluators are bounded by memory, not by the count of cases:
# iets keeps each eval small, but four concurrent evaluators are still the
# small-host posture; an 8 GiB host can hold eight.
case_par=4
mem_total_kb=$(awk '/^MemTotal/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
if [ "${mem_total_kb:-0}" -lt 2097152 ]; then
  case_par=1
elif [ "${mem_total_kb:-0}" -lt 4194304 ]; then
  case_par=2
elif [ "${mem_total_kb:-0}" -ge 8388608 ]; then
  case_par=8
fi
spawn_case() { # key green|red seed-fn label headline subject
  local key="$1" kind="$2" seed_fn="$3" label="$4" headline="$5" subj="$6"
  case_keys+=("$key")
  (
    rc=2
    ct="$tmp/case-$key"
    if cp -al "$tree" "$ct" 2>/dev/null || cp -r --reflink=auto "$tree" "$ct" 2>/dev/null || cp -r "$tree" "$ct"; then
      if "$seed_fn" "$ct"; then
        if [ "$kind" = green ]; then
          gate_green_in "$ct" "$label" "$tmp/gate-$key.log"
          rc=$?
        else
          gate_red_in "$ct" "$label" "$headline" "$subj" "$tmp/gate-$key.log"
          rc=$?
        fi
      else
        echo "fixture: cannot seed ${label}" >&2
      fi
    else
      echo "fixture: cannot copy the gate tree for ${label}" >&2
    fi
    echo "$rc" >"$tmp/case-$key.rc"
  ) >"$tmp/case-$key.out" 2>&1 &
  while [ "$(jobs -rp | wc -l)" -ge "$case_par" ]; do
    wait -n
  done
}

spawn_case secrets red seed_secrets \
  "a tree carrying the past secrets-path violation" \
  "policy violated:" "✗ secrets-path-is-resolved-in-one-place"
spawn_case green green seed_clean \
  "the same tree with the file restored passes" "" ""
spawn_case hostname red seed_hostname \
  "a tree carrying the past hostname-gated module" \
  "policy violated:" "✗ capabilities-are-traits-not-names"
spawn_case root-markdown red seed_root_markdown \
  "a tree carrying stray root markdown" \
  "✗ root-markdown-closed" "STRAY-ROOT.md"
spawn_case submissions red seed_submissions \
  "a tree carrying the past submissions violation" \
  "✗ submissions-are-private-state" \
  "submissions/actian-director-platform/job-description.txt"
spawn_case generated red seed_generated \
  "a tree carrying the retired generated-site directory" \
  "✗ generated-not-tracked" "docs-site"
spawn_case dangling red seed_dangling \
  "a doc citing a policy that does not exist" \
  "a doc cites a policy that does not exist:" "no-such-rule"
spawn_case uncited red seed_uncited \
  "a policy no document cites" \
  "a policy is enforced but no document cites it (invisible gate):" "negative-cache-disabled"
spawn_case budget red seed_budget \
  "a tree whose prose budget disagrees with agent-browser" \
  "✗ agent-prose-budget" ".agents/skills/agent-browser/SKILL.md"
spawn_case overturn red seed_override \
  "an override that names no policy" \
  "epistemics override is not a fact (flake/epistemics.nix):" "no-such-policy"
spawn_case classes red seed_classes \
  "a class table that disagrees with the gates" \
  "the error-classification table and docs/issue-classes.md disagree:" "flaky"
spawn_case final green seed_clean \
  "the tree passes again once every plant is restored" "" ""

wait
cannot_tell=0
for key in "${case_keys[@]}"; do
  cat "$tmp/case-$key.out"
  rc="$(cat "$tmp/case-$key.rc" 2>/dev/null || echo 2)"
  if [ "$rc" -eq 1 ]; then
    fail=1
  elif [ "$rc" -eq 2 ]; then
    if [ "$host_can_build" -eq 0 ] && grep -q '^cannot-tell' "$tmp/case-$key.out"; then
      cannot_tell=1
    else
      echo "fixture: case $key could not run" >&2
      exit 2
    fi
  fi
done

if [ "$(cat "$tmp/probe.rc" 2>/dev/null || echo 2)" -ne 0 ]; then
  echo "fixture: nix eval failed" >&2
  sed 's/^/     /' "$tmp/eval.err" >&2
  exit 2
fi
out="$(cat "$tmp/probe.out")"
probe_assertions

echo "== resolver message"
err="$(NIXCONFIG_ROOT="$tmp" bash -c '. "$1/scripts/task/lib/paths.sh"; secret_get "[\"k\"]"' _ "$repo" 2>&1 >/dev/null)"
if [ "$?" -eq 0 ]; then
  echo "FAIL the resolver reported success with no secrets file"
  fail=1
elif grep -q '\.yaml' <<<"$err" ; then
  echo "FAIL the resolver's failure message names a file: $err"
  fail=1
else
  echo "ok   the failure names the plane, not a file"
fi

if [ "$fail" -ne 0 ]; then
  echo "FAIL: a predicate is not the rule it claims"
  exit 1
fi
if [ "$cannot_tell" -ne 0 ]; then
  echo "CANNOT-TELL: the red predicates are proven, but the green witness needs a realise this host may never perform (max-jobs = 0, no builders)"
  exit 2
fi
echo "PASS: the predicates fail on the past mistake and hold on the tree."
