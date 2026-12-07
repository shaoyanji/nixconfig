#!/usr/bin/env bash
# Fixture for checks:intents (scripts/task/intents-check.sh + flake/intents.nix).
#
# Proves the gate's judgment on the report it consumes (a seeded broken report
# must fail and name the failure) AND the schema's verdicts through a live
# .#intents eval — the three refusal classes and the admit:
#
#   admit          devin admits a chain-change inside its radius
#   kind refuse    tmux-pane-steward cannot admit chain-change (route, do not execute)
#   radius refuse  freebuff's claims sit inside modules/,hosts/,AGENTS.nix only
#   undeclared     a capability name nobody declared refuses outright
#   place          admit names the tier; a capability providing a kind it cannot
#                  reach is the capReachMisses invariant — seeded, since declared
#                  data cannot produce one
#   route          .#intents.route answers kind -> {place,tier,io,gate,cmd} —
#                  experiment proves clanker, a lane without clanker is refused
#   schema red     a capability providing an undeclared kind must be the named
#                  capKindMisses failure, never an anonymous eval error
#   source leg     the imported schema fed a fixed corpus: an undeclared lane
#                  lands in the report by name, a declared corpus stays clean
#
# classOf: two dispatches with the same kind over the same claims share one
# quotient class — subject does not participate; kind does.
#
# verb audit: the snapshot's unmapped ACTION prefixes sort three ways —
# actor tags (capability ids + lane shorthands), kind-prefixed dispatches,
# and tense/morphology aliases folding into canonical verbs — leaving only
# true prose undeclared.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 2
# pwd -P, not pwd: `builtins.getFlake` refuses a path that is a symlink, and
# this checkout is reached through one on several hosts.
repo="$(pwd -P)"
. "$repo/tests/lib/fixture-tree.sh"

gate=scripts/task/intents-check.sh
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0

check() { # json  name  jq-expression  expected
  got="$(jq -r "$3" <<<"$1")"
  if [ "$got" = "$4" ]; then
    echo "ok   $2"
  else
    echo "FAIL $2 (want $4, got $got)"
    fail=1
  fi
}

# --- 1. the current tree passes ----------------------------------------------
if bash "$gate" >/dev/null 2>&1; then
  echo "ok   current tree passes the gate"
else
  echo "FAIL current tree does not pass the gate"
  fail=1
fi

# --- 2. a seeded broken report must fail and name the failure -----------------
cat >"$tmp/undeclared-source.json" <<'EOF'
{"ok":false,"failures":["xs source 'ghost-lane' has no capability declaration"],"undeclaredSources":["ghost-lane"],"undeclaredVerbs":[]}
EOF
if ! out=$(bash "$gate" "$tmp/undeclared-source.json" 2>&1); then
  echo "ok   undeclared source report fails the gate"
  grep -q "ghost-lane" <<<"$out" \
    && echo "ok   the failure names the source" \
    || { echo "FAIL the failure does not name the source"; fail=1; }
else
  echo "FAIL gate accepted a report with an undeclared source"
  fail=1
fi

cat >"$tmp/inconsistent-ok.json" <<'EOF'
{"ok":true,"failures":["xs source 'ghost-lane' has no capability declaration"],"undeclaredSources":["ghost-lane"],"undeclaredVerbs":[]}
EOF
if ! out=$(bash "$gate" "$tmp/inconsistent-ok.json" 2>&1); then
  echo "ok   ok=true report carrying failures fails the gate"
  grep -q "ghost-lane" <<<"$out" \
    && echo "ok   the inconsistent failure names the source" \
    || { echo "FAIL the inconsistent failure does not name the source"; fail=1; }
else
  echo "FAIL gate trusted ok=true over a non-empty failure list"
  fail=1
fi

cat >"$tmp/source-only-inconsistent.json" <<'EOF'
{"ok":true,"failures":[],"undeclaredSources":["ghost-lane"],"undeclaredVerbs":[]}
EOF
if ! out=$(bash "$gate" "$tmp/source-only-inconsistent.json" 2>&1); then
  echo "ok   ok=true report carrying only an undeclared source fails the gate"
  grep -q "undeclared source: ghost-lane" <<<"$out" \
    && echo "ok   the source-only failure names the undeclared source" \
    || { echo "FAIL the source-only failure does not name the source"; fail=1; }
else
  echo "FAIL gate trusted ok=true over a non-empty undeclared-source list"
  fail=1
fi

cat >"$tmp/sample-miss.json" <<'EOF'
{"ok":false,"failures":["sample nixconfig:steward-devin-drive-x on devin: want true, got false"],"undeclaredSources":[],"undeclaredVerbs":[]}
EOF
if ! out=$(bash "$gate" "$tmp/sample-miss.json" 2>&1); then
  echo "ok   admit-verdict miss report fails the gate"
  grep -q "want true, got false" <<<"$out" \
    && echo "ok   the failure names the verdict miss" \
    || { echo "FAIL the failure does not name the verdict miss"; fail=1; }
else
  echo "FAIL gate accepted a report with a sample miss"
  fail=1
fi

cat >"$tmp/reach-miss.json" <<'EOF'
{"ok":false,"failures":["freebuff provides chain-change but cannot reach place 'local-gate'"],"undeclaredSources":[],"undeclaredVerbs":[]}
EOF
if ! out=$(bash "$gate" "$tmp/reach-miss.json" 2>&1); then
  echo "ok   reach-miss report fails the gate"
  grep -q "cannot reach place" <<<"$out" \
    && echo "ok   the failure names the unreachable place" \
    || { echo "FAIL the failure does not name the place"; fail=1; }
else
  echo "FAIL gate accepted a report with a reach miss"
  fail=1
fi

# --- 3. a schema regression must be the named invariant, not an eval error ---
# The report cases above prove the shell judgment. This seeds the schema itself:
# devin provides a kind nobody declared. capKindMisses is the invariant that
# must say so; an anonymous Nix eval error is the failure mode being refused.
fixture_tree "$tmp/wt" HEAD || {
  echo "fixture: cannot materialise the tree" >&2
  exit 2
}
cp "$repo/flake/intents.nix" "$tmp/wt/flake/intents.nix"
cp "$repo/scripts/task/intents-check.sh" "$tmp/wt/scripts/task/intents-check.sh"
if ! python3 - "$tmp/wt/flake/intents.nix" <<'PYSEED'
import sys
path = sys.argv[1]
s = open(path).read()
old = 'provides = ["chain-change" "gate-change" "flake-change" "note-change" "experiment"];'
new = 'provides = ["chain-change" "gate-change" "flake-change" "note-change" "experiment" "ghost-kind"];'
if old not in s:
    raise SystemExit('fixture: devin provides anchor missing')
open(path, 'w').write(s.replace(old, new, 1))
PYSEED
then
  echo "fixture: cannot seed the undeclared kind" >&2
  exit 2
fi
out=$(cd "$tmp/wt" && bash scripts/task/intents-check.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q "devin provides undeclared 'ghost-kind'" <<<"$out"; then
  echo "ok   schema-level undeclared kind fails by name"
else
  echo "FAIL schema-level undeclared kind: rc=$rc — expected capKindMisses named, not an anonymous eval error"
  echo "$out" | tail -8
  fail=1
fi

# --- 3b. the schema computes source coverage, it does not default it ----------
# The seeded reports prove the shell judgment and section 3 proves the kind
# invariant; the source computation was driven by nothing. With
# `undeclaredSources = []` forced in flake/intents.nix, every case above still
# passed (measured 2026-11-29 on 4f4bb5f7) — the committed snapshot happens to be
# clean, so a broken computation and a clean ledger are the same green. Two fixed
# corpora, not the rolling window, so an assertion here cannot rot.
cat >"$tmp/turns-dirty.json" <<'EOF'
{"turns":[
  {"source":"devin","action":"claim: chain-change"},
  {"source":"ghost-lane","action":"claim: gate-change"}
]}
EOF
cat >"$tmp/turns-clean.json" <<'EOF'
{"turns":[
  {"source":"devin","action":"claim: chain-change"},
  {"source":"buffy","action":"done: nothing owed"}
]}
EOF
coverage="$(nix eval --impure --json --expr "
  let
    f = builtins.getFlake (toString $repo);
    schema = turns: import $repo/flake/intents.nix {
      lib = f.inputs.nixpkgs.lib;
      inherit turns;
    };
  in {
    dirty = (schema (builtins.fromJSON (builtins.readFile $tmp/turns-dirty.json))).gateReport;
    clean = (schema (builtins.fromJSON (builtins.readFile $tmp/turns-clean.json))).gateReport;
  }" 2>/dev/null)"

check "$coverage" "the schema reports an undeclared xs source"        '.dirty.undeclaredSources == ["ghost-lane"]' 'true'
check "$coverage" "the source miss is a failure row naming the lane"    '.dirty.failures | map(select(test("ghost-lane"))) | length == 1' 'true'
check "$coverage" "a dirty snapshot makes the report not ok"           '.dirty.ok' 'false'
check "$coverage" "a declared corpus leaves the source leg empty"      '.clean.undeclaredSources' '[]'
check "$coverage" "a declared corpus stays ok"                         '.clean.ok' 'true'

# --- 4. the verdict classes, through the live spec ----------------------------
verdicts="$(nix eval --json .#intents --apply 'i: {
  admitted = i.admit { intent = { subject = "t"; kind = "chain-change"; claims = ["modules/"]; gate = "checks:drv-equality"; }; capability = "devin"; };
  kindRefused = i.admit { intent = { subject = "t"; kind = "chain-change"; claims = ["modules/"]; gate = "checks:drv-equality"; }; capability = "tmux-pane-steward"; };
  radiusRefused = i.admit { intent = { subject = "t"; kind = "chain-change"; claims = ["lib/agent-turns/"]; gate = "checks:drv-equality"; }; capability = "freebuff"; };
  undeclared = i.admit { intent = { subject = "t"; kind = "chain-change"; claims = []; gate = "checks:drv-equality"; }; capability = "ghost-lane"; };
}' 2>/dev/null)"

check "$verdicts" "devin admits chain-change in radius"        '.admitted.ok'         'true'
check "$verdicts" "admit names the place tier"                 '.admitted.why | test("at local-gate")' 'true'
check "$verdicts" "steward refused chain-change"               '.kindRefused.ok'      'false'
check "$verdicts" "kind refusal says route-not-execute"        '.kindRefused.why | test("route, do not execute")' 'true'
check "$verdicts" "freebuff refused out-of-radius claim"       '.radiusRefused.ok'    'false'
check "$verdicts" "radius refusal names the claim"             '.radiusRefused.why | test("outside")' 'true'
check "$verdicts" "undeclared capability refused"              '.undeclared.ok'       'false'

# --- 5. the route — kind -> place, tier, gate, command --------------------------
routes="$(nix eval --json .#intents --apply 'i: {
  exp = i.route.experiment;
  expAdmit = i.admit { intent = { subject = "t"; kind = "experiment"; claims = ["modules/"]; gate = "clanker:jobs"; }; capability = "devin"; };
  expRefused = i.admit { intent = { subject = "t"; kind = "experiment"; claims = ["modules/"]; gate = "clanker:jobs"; }; capability = "freebuff"; };
  flakeChange = i.route."flake-change";
  drive = i.route.drive;
}' 2>/dev/null)"

check "$routes" "experiment routes to clanker (never local disk)" '.exp.place'   'clanker'
check "$routes" "clanker is the offload tier"                    '.exp.tier'     '3'
check "$routes" "the route names a clanker command"              '.exp.cmd | test("clanker")' 'true'
check "$routes" "devin admits experiment at clanker"             '.expAdmit.why | test("at clanker")' 'true'
check "$routes" "a lane without clanker reach is refused"        '.expRefused.ok' 'false'
check "$routes" "flake-change stays eval"                        '.flakeChange.place' 'eval'
check "$routes" "drive stays delphi"                             '.drive.place'  'delphi'

# --- 6. classOf — the dedup key -----------------------------------------------
classes="$(nix eval --json .#intents --apply 'i: let
  a = i.classOf { subject = "s-1"; kind = "chain-change"; claims = ["modules/" "hosts/"]; gate = "g"; };
  b = i.classOf { subject = "s-2"; kind = "chain-change"; claims = ["hosts/" "modules/"]; gate = "g"; };
  c = i.classOf { subject = "s-1"; kind = "gate-change";  claims = ["modules/" "hosts/"]; gate = "g"; };
in { inherit a b c; }' 2>/dev/null)"

check "$classes" "same kind+claims share a class (subject, claim order ignored)" '.a == .b' 'true'
check "$classes" "a different kind is a different class"                         '.a == .c' 'false'
check "$classes" "the class is a quotient hash (a number)"                       '.a | type == "number"' 'true'

# --- 7. verb audit — a controlled corpus, not the rolling snapshot ---------------
# The committed snapshot is a rolling 200-turn window the pre-commit hook
# re-pins on nearly every commit, so an assertion pinned to one turn's
# wording rots the next time the window moves — exactly how "jev" and
# "tailored" broke 2026-11-26. The logic is what the fixture pins, against a
# corpus that never moves: actor tags sort as actors, kind prefixes as kinds,
# aliases canonicalize away, and true prose is the residual.
cat >"$tmp/corpus.json" <<'EOF'
[
  {"source":"devin","action":"jev: routed the lane"},
  {"source":"devin","action":"devin: chain-change landed"},
  {"source":"devin","action":"gate-change|0.9|0.8: fixture work"},
  {"source":"devin","action":"verify: the gate re-proved"},
  {"source":"devin","action":"no-op: nothing to do"},
  {"source":"devin","action":"tailored cv and letter for the packet"},
  {"source":"devin","action":"steward: dispatched the pane"}
]
EOF
vaudit="$(nix eval --json --impure --expr \
  "let f = builtins.getFlake (toString ./.); c = builtins.fromJSON (builtins.readFile $tmp/corpus.json); in f.intents.verbAuditOf c" 2>/dev/null)"
declared="$(nix eval --json .#intents.verbIds 2>/dev/null)"

check "$vaudit"   "actor tags sort into artifacts, not verbs"      '.actors | index("devin") != null and index("jev") != null' 'true'
check "$vaudit"   "kind prefixes are dispatches, not verbs"        '.kinds | index("gate-change") != null' 'true'
check "$vaudit"   "no actor tag remains undeclared"                '.undeclared | index("devin") == null and index("steward") == null' 'true'
check "$vaudit"   "no kind id remains undeclared"                  '.undeclared | index("gate-change") == null' 'true'
check "$vaudit"   "aliases canonicalize (verify is not left raw)"  '.undeclared | index("verify") == null' 'true'
check "$vaudit"   "aliases canonicalize (no-op folds into no)"     '.undeclared | index("no-op") == null' 'true'
check "$declared" "the audit declared the verify verb"             '. | index("verified") != null' 'true'
check "$vaudit"   "the residual is prose, not convention"          '.undeclared | index("tailored") != null' 'true'

# The live snapshot is still asserted, but structurally: nothing the sort
# classifies may reappear in the residual, whatever the window holds.
live="$(nix eval --json .#intents --apply 'i: { actors = i.verbActorArtifacts; kinds = i.verbKindArtifacts; undeclared = i.undeclaredVerbs; }' 2>/dev/null)"
check "$live" "live residual carries no actor artifact"  '[.undeclared[] as $u | .actors[] | select(. == $u)] | length == 0' 'true'
check "$live" "live residual carries no kind artifact"   '[.undeclared[] as $u | .kinds[] | select(. == $u)] | length == 0' 'true'

# --- 7b. one case per alias, and one prefix the table never names -------------
# The corpus above proves three aliases in aggregate; the table's contract is
# per spelling: every alias folds into a declared verb, and a spelling nobody
# named stays in the residual. One eval, one row per alias.
printf '%s\n' \
  verify re-verified boundary-verified re-ran read-only published re-published \
  deploy check checks commit move no-op \
  gates run bounded level at probed research \
  report diagnosis premise close-out duplicate sync ff fast-forward rebase route authorized \
  direction agents ci reconciled measured diagnosed verdict fleetpane-roster-parity \
  final resumed resume hardening state-only done-noop void retraction frobnicate \
  | jq -R . | jq -s . >"$tmp/aliases.json"
alias_residual="$(nix eval --impure --json --expr "
  let
    f = builtins.getFlake (toString $repo);
    corpus = builtins.fromJSON (builtins.readFile $tmp/aliases.json);
  in map (a: (f.intents.verbAuditOf [{ source = \"devin\"; action = a + \": fixture work\"; }]).undeclared) corpus" 2>/dev/null)"

alias_i=0
for alias in verify re-verified boundary-verified re-ran read-only published \
  re-published deploy check checks commit move no-op \
  gates run bounded level at probed research \
  report diagnosis premise close-out duplicate sync ff fast-forward rebase route authorized \
  direction agents ci reconciled measured diagnosed verdict fleetpane-roster-parity \
  final resumed resume hardening state-only done-noop void retraction; do
  check "$alias_residual" "alias $alias canonicalizes" ".[$alias_i] == []" 'true'
  alias_i=$((alias_i + 1))
done
check "$alias_residual" "an unnamed prefix stays in the residual" '.[-1] == ["frobnicate"]' 'true'

# --- 7c. the shrink-only ceiling ------------------------------------------------
# ACTION is free prose, so the gate cannot close the vocabulary; it ratchets.
# At the ceiling is the steady state, one above is a failure that names the
# ceiling, and the ceiling is recorded with the census, not with this fixture.
schema_ceiling="$(nix eval --json .#intents.verbCeiling 2>/dev/null)"
ceiling_report="$(bash "$gate" 2>&1)"
if grep -q "ceiling ${schema_ceiling}" <<<"$ceiling_report"; then
  echo "ok   the gate prints the recorded ceiling"
else
  echo "FAIL the gate does not print the ceiling"
  fail=1
fi

verb_ceiling="$(nix eval --impure --json --expr "
  let
    f = builtins.getFlake (toString $repo);
    mk = n: { turns = map (c: { source = \"devin\"; action = \"frobnicate-\${c}: fixture work\"; }) (lib.take n (lib.stringToCharacters \"abcdefghijklmnopqrstuvwxyz\")); };
    lib = f.inputs.nixpkgs.lib;
    schema = turns: import $repo/flake/intents.nix { inherit lib turns; };
  in {
    at = (schema (mk ${schema_ceiling})).gateReport;
    over = (schema (mk $((schema_ceiling + 1)))).gateReport;
  }" 2>/dev/null)"

check "$verb_ceiling" "the ceiling is recorded with the census"        '.at.verbCeiling' "$schema_ceiling"
check "$verb_ceiling" "the residual at the ceiling is ok"               '.at.ok' 'true'
check "$verb_ceiling" "one above the ceiling fails"                     '.over.ok' 'false'
check "$verb_ceiling" "the failure names the ceiling"                   ".over.failures | map(select(test(\"above the ceiling ${schema_ceiling}\"))) | length == 1" 'true'
check "$verb_ceiling" "the report marks the ceiling broken"             '.over.verbCeilingBroken' 'true'

if [ "$fail" -eq 0 ]; then
  echo "intents fixture: all cases ok"
else
  exit 1
fi
