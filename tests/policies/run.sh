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
# Those cases drive the predicates. The last section drives the GATE: a
# `git archive HEAD` copy with `ddb19d1c^`'s script put back must make
# `checks.<system>.policies` exit nonzero and name the rule, and the same copy
# with the file restored must pass. A predicate that can fail is not a gate
# that does: the throw, the citation checks and the exit status are the thing
# CI refuses on, so they get their own red.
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
  f = builtins.getFlake (toString $repo);
  c = import $repo/flake/policies.nix {lib = f.inputs.nixpkgs.lib;};
  p = c.probes;
in {
  budgetPast = p.budget $tmp/past;
  budgetHead = p.budget (toString $repo);
  ciPast = p.ciKeys (builtins.readFile $tmp/wf-past.yml);
  ciHead = p.ciKeys (builtins.readFile $tmp/wf-head.yml);
  ciFlagsAfter = p.ciKeys (builtins.readFile $tmp/wf-flags-after.yml);
  ciKeyElsewhere = p.ciKeys (builtins.readFile $tmp/wf-elsewhere.yml);
  secretsPast = p.secretsScript "scripts/task/alwaysdata.sh" (builtins.readFile $tmp/spells.sh);
  secretsHead = p.secretsScript "scripts/task/alwaysdata.sh" (builtins.readFile $repo/scripts/task/alwaysdata.sh);
  secretsReader = p.secretsScript "scripts/task/reader.sh" (builtins.readFile $tmp/reader.sh);
  secretsHelper = p.secretsScript "scripts/task/lib/paths.sh" (builtins.readFile $repo/scripts/task/lib/paths.sh);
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

echo "== the gate"
# Today's commit, not the working tree: the copy is the committed one, so a
# neighbour's uncommitted edit cannot be the reason this section goes red.
system="$(nix eval --impure --raw --expr builtins.currentSystem)"
tree="$tmp/gate-tree"
mkdir -p "$tree"
git archive HEAD | tar -x -C "$tree" 2>/dev/null || {
  echo "fixture: cannot archive HEAD for the gate tree" >&2
  exit 2
}
# The submodule carries no git archive content; the predicates guard on its
# presence, so an absent copy is fine and a present one keeps the tree whole.
mkdir -p "$tree/modules/secrets"
cp -a "$repo/modules/secrets/." "$tree/modules/secrets/" 2>/dev/null
gate() {
  nix build --no-link --builders "" "path:$tree#checks.$system.policies"
}
git show ddb19d1c^:scripts/task/alwaysdata.sh >"$tree/scripts/task/alwaysdata.sh" 2>/dev/null || {
  echo "fixture: cannot read the past script for the gate tree" >&2
  exit 2
}
if gate >"$tmp/gate-red.log" 2>&1; then
  echo "FAIL the gate passes a tree that carries the past secrets-path violation"
  fail=1
elif grep -q '✗ secrets-path-is-resolved-in-one-place' "$tmp/gate-red.log"; then
  echo "ok   the gate refuses the past violation, by name"
else
  echo "FAIL the gate failed for a reason other than the planted violation"
  grep -E 'error:|✗' "$tmp/gate-red.log" | sed 's/^/     /' | head -10
  fail=1
fi
git show HEAD:scripts/task/alwaysdata.sh >"$tree/scripts/task/alwaysdata.sh"
if gate >"$tmp/gate-green.log" 2>&1; then
  echo "ok   the same tree with the file restored passes"
else
  echo "FAIL the restored tree still fails the gate — the red was not the violation"
  grep -E 'error:|✗' "$tmp/gate-green.log" | sed 's/^/     /' | head -10
  fail=1
fi

echo "== resolver message"
err="$(NIXCONFIG_ROOT="$tmp" bash -c '. "$1/scripts/task/lib/paths.sh"; secret_get "[\"k\"]"' _ "$repo" 2>&1 >/dev/null)"
if [ "$?" -eq 0 ]; then
  echo "FAIL the resolver reported success with no secrets file"
  fail=1
elif grep -q '\.yaml' <<<"$err"; then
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
