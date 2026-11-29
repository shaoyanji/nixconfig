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

out="$(nix eval --impure --json --file "$tmp/probe.nix" 2>"$tmp/eval.err")" || {
  echo "fixture: nix eval failed" >&2
  sed 's/^/     /' "$tmp/eval.err" >&2
  exit 2
}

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

echo "== the gate"
gate() {
  nix build --no-link --builders "" "path:$tree#checks.$system.policies"
}
# Both assertions are required: the headline alone would pass on any throw, and
# the id alone would pass if the message stopped naming the fault.
gate_red() { # label headline subject log
  local label="$1" head="$2" subj="$3" log="$4"
  if gate >"$log" 2>&1; then
    echo "FAIL the gate passes ${label}"
    fail=1
  elif grep -qF -- "$head" "$log" && grep -qF -- "$subj" "$log"; then
    echo "ok   the gate refuses ${label}"
  else
    echo "FAIL the gate failed for a reason other than ${label}"
    grep -E 'error:|✗|->' "$log" | sed 's/^/     /' | head -8
    fail=1
  fi
}
gate_green() { # label log
  if gate >"$2" 2>&1; then
    echo "ok   $1"
  else
    echo "FAIL $1"
    grep -E 'error:|✗|->' "$2" | sed 's/^/     /' | head -8
    fail=1
  fi
}
restore() { git -C "$repo" show "HEAD:$1" >"$tree/$1"; }

git show ddb19d1c^:scripts/task/alwaysdata.sh >"$tree/scripts/task/alwaysdata.sh" 2>/dev/null || {
  echo "fixture: cannot read the past script for the gate tree" >&2
  exit 2
}
gate_red "a tree carrying the past secrets-path violation" \
  "policy violated:" "✗ secrets-path-is-resolved-in-one-place" "$tmp/gate-red.log"
restore scripts/task/alwaysdata.sh
gate_green "the same tree with the file restored passes" "$tmp/gate-green.log"

git show 9d768615^:modules/user/ai/default.nix >"$tree/modules/user/ai/default.nix" 2>/dev/null || {
  echo "fixture: cannot read the past module for the gate tree" >&2
  exit 2
}
gate_red "a tree carrying the past hostname-gated module" \
  "policy violated:" "✗ capabilities-are-traits-not-names" "$tmp/gate-hostname.log"
restore modules/user/ai/default.nix

# A root markdown file outside the living/pointer list is a new document in the
# one place the corpus says documents do not go. The detail must name the file:
# the policy id alone would not tell the operator which stray page to move.
printf '%s\n' '# A document in the wrong place' >"$tree/STRAY-ROOT.md"
gate_red "a tree carrying stray root markdown" \
  "✗ root-markdown-closed" "STRAY-ROOT.md" "$tmp/gate-root-markdown.log"
rm "$tree/STRAY-ROOT.md"

# b5f50fac deleted the tracked submissions tree after application packets had
# lived in the public repo. Replay one public JD file from its parent — enough
# to recreate the privacy boundary violation without copying a packet's PII —
# and require the failure to name the exact tracked path.
mkdir -p "$tree/submissions/actian-director-platform"
git show b5f50fac^:submissions/actian-director-platform/job-description.txt \
  >"$tree/submissions/actian-director-platform/job-description.txt" 2>/dev/null || {
  echo "fixture: cannot replay the past submissions file" >&2
  exit 2
}
gate_red "a tree carrying the past submissions violation" \
  "✗ submissions-are-private-state" \
  "submissions/actian-director-platform/job-description.txt" \
  "$tmp/gate-submissions.log"
rm "$tree/submissions/actian-director-platform/job-description.txt"
rmdir "$tree/submissions/actian-director-platform" "$tree/submissions"

# docs-site was the retired generated-renderer tree: generated output is a
# store artifact, never a tracked directory whose copy can drift.
mkdir -p "$tree/docs-site"
printf '%s\n' 'generated residue' >"$tree/docs-site/index.html"
gate_red "a tree carrying the retired generated-site directory" \
  "✗ generated-not-tracked" "docs-site" "$tmp/gate-generated.log"
rm "$tree/docs-site/index.html"
rmdir "$tree/docs-site"

# A citation to an id the corpus does not have: Obsidian greys it out and the
# graph drops the edge, so the rule becomes unreachable without anyone noticing.
printf '\n[[flake/policies.nix#no-such-rule]]\n' >>"$tree/docs/ci-pipeline.md"
gate_red "a doc citing a policy that does not exist" \
  "a doc cites a policy that does not exist:" "no-such-rule" "$tmp/gate-dangling.log"
restore docs/ci-pipeline.md

# The other direction: a rule the gate enforces that no document cites. Its only
# citation is this line, so removing it is the whole mistake.
grep -Fv '[[flake/policies.nix#negative-cache-disabled]]' "$tree/docs/nix-patterns.md" >"$tmp/nix-patterns.md"
cat "$tmp/nix-patterns.md" >"$tree/docs/nix-patterns.md"
gate_red "a policy no document cites" \
  "a policy is enforced but no document cites it (invisible gate):" "negative-cache-disabled" "$tmp/gate-uncited.log"
restore docs/nix-patterns.md

# The prose-budget probe above proves the measurement; this proves the gate
# refuses when that measurement and the record disagree. One count is enough:
# the drift detail must name the page, not merely lower a total.
if ! python3 - "$tree/flake/prose-budget.nix" <<'PYSEED'
import re
import sys
path = sys.argv[1]
s = open(path).read()
s, n = re.subn(r'("\.agents/skills/agent-browser/SKILL\.md" = )\d+;', r'\g<1>0;', s, count=1)
if n != 1:
    raise SystemExit('fixture: agent-browser budget anchor missing')
open(path, 'w').write(s)
PYSEED
then
  echo "fixture: cannot seed the prose-budget drift" >&2
  exit 2
fi
gate_red "a tree whose prose budget disagrees with agent-browser" \
  "✗ agent-prose-budget" ".agents/skills/agent-browser/SKILL.md" "$tmp/gate-budget-red.log"
restore flake/prose-budget.nix

# An override that names no policy: it silences nothing and hides nothing, and
# the table must refuse it before it can be used to excuse a real failure.
sed 's|^\( *\)overrides = {};|\1overrides = { no-such-policy = { because = "x"; evidence = "y"; since = "2026-01-01"; }; };|' \
  "$tree/flake/epistemics.nix" >"$tmp/epistemics.nix"
cmp -s "$tmp/epistemics.nix" "$tree/flake/epistemics.nix" && {
  echo "fixture: the override plant matched nothing" >&2
  exit 2
}
cat "$tmp/epistemics.nix" >"$tree/flake/epistemics.nix"
gate_red "an override that names no policy" \
  "epistemics override is not a fact (flake/epistemics.nix):" "no-such-policy" "$tmp/gate-overturn.log"
restore flake/epistemics.nix

# The classification table: a class this page declares that the gate table does
# not hold is the class that gets patched ad hoc next time. A fifth row keeps
# `issue-classes-have-one-home` holding (it needs the four to be present), which
# is what leaves the parity check as the throw under test.
sed '/^| `capacity` |/a | `flaky` | a failure the table has no gate for | a run | name the class |' \
  "$tree/docs/issue-classes.md" >"$tmp/issue-classes.md"
cmp -s "$tmp/issue-classes.md" "$tree/docs/issue-classes.md" && {
  echo "fixture: the class-row plant matched nothing" >&2
  exit 2
}
cat "$tmp/issue-classes.md" >"$tree/docs/issue-classes.md"
gate_red "a class table that disagrees with the gates" \
  "the error-classification table and docs/issue-classes.md disagree:" "flaky" "$tmp/gate-classes.log"
restore docs/issue-classes.md

gate_green "the tree passes again once every plant is restored" "$tmp/gate-final.log"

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
echo "PASS: the predicates fail on the past mistake and hold on the tree."
