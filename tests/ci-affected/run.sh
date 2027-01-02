#!/usr/bin/env bash
# Regression fixture for `checks:ci:affected` (scripts/task/ci-affected-hosts.py).
#
# The three gaps it exists for, measured at 8b85195a:
#   1. a `modules/` change under the default `shared_strategy=anchor` built
#      frieren and nothing else, so a shared module could reach delphi with only
#      one runner shape's module graph proven;
#   2. lumi (kind=home, `homeConfigurations.lumi`) was skipped by construction,
#      because build-machines' per-host hostChecks step carried
#      `if: matrix.kind == 'nixos'`;
#   3. a darwin host in the matrix (cassini, `darwinConfigurations.cassini`) was
#      skipped by the same condition, so its assertions were never proven.
#
# The proof and the pipeline are one thing: this feeds the detector the same
# scratch inventory and changed-path list CI would derive (no git, no eval, no
# network), then reads the workflow the detector feeds and asks whether some
# build-machines step admits every kind in the emitted matrix. The old logic
# fails all three — delphi is absent from the shared matrix, and no hostChecks
# step admits kind home or kind darwin.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/ci-affected-hosts.py"
wf="$repo/.github/workflows/nixcachix.yml"

[ -f "$script" ] || {
  echo "fixture: no detector at $script" >&2
  exit 2
}
[ -f "$wf" ] || {
  echo "fixture: no workflow at $wf" >&2
  exit 2
}
for tool in python3 jq yq; do
  command -v "$tool" >/dev/null || {
    echo "fixture: no $tool" >&2
    exit 2
  }
done

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

inv="$tmp/inventory.toml"
cat >"$inv" <<'TOML'
[hosts.frieren]
status = "active"
kind = "nixos"
arch = "x86_64-linux"

[hosts.delphi]
status = "active"
kind = "nixos"
arch = "aarch64-linux"

[hosts.clanker]
status = "active"
kind = "home"
arch = "x86_64-linux"

[hosts.lumi]
status = "active"
kind = "home"
arch = "x86_64-linux"

[hosts.cassini]
status = "active"
kind = "darwin"
arch = "aarch64-darwin"

[hosts.mtfuji]
status = "preserved"
kind = "nixos"
arch = "x86_64-linux"

[hosts.stark]
status = "active"
kind = "nixos"
arch = "x86_64-linux"
ci = false
TOML

printf 'modules/services/foo.nix\n' >"$tmp/shared.txt"
printf 'modules/user/ai/hermes-persona/AGENTS.md\n' >"$tmp/persona.txt"
printf 'docs/agent-context/HOME-PREAMBLE.md\n' >"$tmp/preamble.txt"
printf 'docs/agent-context/WORKER-PREAMBLE.md\n' >"$tmp/worker-preamble.txt"
printf 'docs/x.md\ntaskfiles/ci.yml\n' >"$tmp/docs.txt"
printf 'lib/agent-notes/notes.json\n' >"$tmp/notes.txt"
printf 'hosts/lumi/home.nix\n' >"$tmp/home.txt"
printf 'hosts/mtfuji/configuration.nix\n' >"$tmp/preserved.txt"
printf 'hosts/cassini/configuration.nix\n' >"$tmp/darwin.txt"
cat >"$tmp/inv-dormant.toml" <<'TOML'
[hosts.frieren]
status = "active"
kind = "nixos"
arch = "x86_64-linux"

[hosts.cassini]
status = "preserved"
kind = "darwin"
arch = "aarch64-darwin"
TOML
printf 'hosts/stark/gaming.nix\n' >"$tmp/excluded.txt"

fail=0
check() { # label expected actual
  if [ "$2" = "$3" ]; then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$2" "$3"
    fail=1
  fi
}
report() { # label detail
  printf 'FAIL %s\n' "$1"
  printf '%s\n' "$2" | tail -8
  fail=1
}
detect() { python3 "$script" --inventory "$inv" "$@" 2>&1; }
names() { jq -r '.affected_hosts | sort | join(",")'; }

# A kind is gated when a build-machines step that runs hostChecks admits it: no
# `if:` at all, or one that names `matrix.kind == '<kind>'`.
gate_missing() { # matrix-file
  out=$(python3 - "$1" "$wf" <<'PY'
import json
import re
import subprocess
import sys

matrix = json.load(open(sys.argv[1]))["matrix"]
doc = json.loads(subprocess.run(["yq", "-o=json", ".", sys.argv[2]],
                                capture_output=True, text=True, check=True).stdout)
steps = doc["jobs"]["build-machines"]["steps"]
gates = [s.get("if") or "" for s in steps if "hostChecks." in (s.get("run") or "")]
missing = sorted({
    h["kind"] for h in matrix["include"]
    if not any(g == "" or re.search(r"matrix\.kind\s*==\s*['\"]" + re.escape(h["kind"]) + r"['\"]", g)
               for g in gates)
})
print(",".join(missing))
PY
  ) || out="gate-check-error"
  printf '%s' "$out"
}

# --- case A: a shared Nix change -------------------------------------------
shared_out=$(detect --files-from "$tmp/shared.txt" --format json)
rc=$?
check "a shared change is detected" 0 "$rc"
if ! jq -e . >/dev/null 2>&1 <<<"$shared_out"; then
  report "shared: the detector did not answer JSON" "$shared_out"
  shared_out='{"affected_hosts":[],"matrix":{"include":[]}}'
fi
check "a shared change anchors one host per runner shape" \
  "cassini,clanker,delphi,frieren,lumi" "$(names <<<"$shared_out")"
check "delphi (aarch64 nixos) is in the shared matrix" "delphi" \
  "$(jq -r '[.affected_hosts[] | select(. == "delphi")] | join("")' <<<"$shared_out")"
check "a home config (lumi) is in the shared matrix" "lumi" \
  "$(jq -r '[.affected_hosts[] | select(. == "lumi")] | join("")' <<<"$shared_out")"
check "a darwin host (cassini) is in the shared matrix" "cassini" \
  "$(jq -r '[.affected_hosts[] | select(. == "cassini")] | join("")' <<<"$shared_out")"
check "cassini routes to a macOS runner" "aarch64-darwin macos-latest" \
  "$(jq -r '.matrix.include[] | select(.host == "cassini") | "\(.arch) \(.os)"' <<<"$shared_out")"
check "delphi routes to the arm runner" "aarch64-linux ubuntu-24.04-arm" \
  "$(jq -r '.matrix.include[] | select(.host == "delphi") | "\(.arch) \(.os)"' <<<"$shared_out")"
check "delphi carries its toplevel attribute" "nixosConfigurations.delphi.config.system.build.toplevel" \
  "$(jq -r '.matrix.include[] | select(.host == "delphi") | .attr' <<<"$shared_out")"
check "lumi carries a home attribute" "homeConfigurations.lumi.activationPackage" \
  "$(jq -r '.matrix.include[] | select(.host == "lumi") | .attr' <<<"$shared_out")"

# --- case B: the home config a shared change now reaches --------------------
home_out=$(detect --files-from "$tmp/home.txt" --format json)
rc=$?
check "a home-only change is detected" 0 "$rc"
check "a home-only change builds that config" "lumi" "$(names <<<"$home_out")"
printf '%s' "$home_out" >"$tmp/home-matrix.json"
check "kind home reaches a hostChecks gate" "" "$(gate_missing "$tmp/home-matrix.json")"
printf '%s' "$shared_out" >"$tmp/shared-matrix.json"
check "every kind in the shared matrix reaches a hostChecks gate" "" \
  "$(gate_missing "$tmp/shared-matrix.json")"

# --- case C: the darwin config a shared change now reaches --------------
darwin_out=$(detect --files-from "$tmp/darwin.txt" --format json)
rc=$?
check "a darwin-only change is detected" 0 "$rc"
check "a darwin-only change builds that config" "cassini" "$(names <<<"$darwin_out")"
check "darwin carries its toplevel attribute" \
  "darwinConfigurations.cassini.config.system.build.toplevel" \
  "$(jq -r '.matrix.include[] | select(.host == "cassini") | .attr' <<<"$darwin_out")"
printf '%s' "$darwin_out" >"$tmp/darwin-matrix.json"
check "kind darwin reaches a hostChecks gate" "" "$(gate_missing "$tmp/darwin-matrix.json")"

# --- a kind with no eligible host is named, not silently dropped ----------
dormant_out=$(python3 "$script" --inventory "$tmp/inv-dormant.toml" \
  --files-from "$tmp/shared.txt" --format json 2>&1)
case "$(jq -r '.reason' <<<"$dormant_out" 2>/dev/null)" in
*"no CI-eligible host for kind: darwin"*)
  printf 'ok   a dormant kind is named in the reason\n'
  ;;
*)
  report "a dormant kind is absent from the matrix without explanation" "$dormant_out"
  ;;
esac

# --- the strategy knob ------------------------------------------------------
check "strategy none keeps host-specific only" "" \
  "$(detect --files-from "$tmp/shared.txt" --shared-strategy none --format names)"
check "strategy all is every CI-eligible active host" "cassini clanker delphi frieren lumi" \
  "$(detect --files-from "$tmp/shared.txt" --shared-strategy all --format names)"

# --- what is not a build ----------------------------------------------------
docs_out=$(detect --files-from "$tmp/docs.txt" --format json)
check "documentation alone builds nothing" "false" "$(jq -r '.has_machines' <<<"$docs_out")"
check "documentation alone names no host" "" "$(names <<<"$docs_out")"
notes_out=$(detect --files-from "$tmp/notes.txt" --format json)
check "the note snapshot alone builds nothing" "false" "$(jq -r '.has_machines' <<<"$notes_out")"
check "the note snapshot alone names no host" "" "$(names <<<"$notes_out")"
persona_out=$(detect --files-from "$tmp/persona.txt" --format json)
check "persona markdown triggers a shared build" "true" "$(jq -r '.has_machines' <<<"$persona_out")"
check "persona markdown reaches delphi" "delphi" \
  "$(jq -r '[.affected_hosts[] | select(. == "delphi")] | join("")' <<<"$persona_out")"
preamble_out=$(detect --files-from "$tmp/preamble.txt" --format json)
check "HOME-PREAMBLE markdown triggers a shared build" "true" "$(jq -r '.has_machines' <<<"$preamble_out")"
check "HOME-PREAMBLE markdown reaches delphi" "delphi" \
  "$(jq -r '[.affected_hosts[] | select(. == "delphi")] | join("")' <<<"$preamble_out")"
worker_out=$(detect --files-from "$tmp/worker-preamble.txt" --format json)
check "WORKER-PREAMBLE markdown triggers a shared build" "true" "$(jq -r '.has_machines' <<<"$worker_out")"
check "a preserved host is ignored" "" \
  "$(detect --files-from "$tmp/preserved.txt" --format names)"
excluded_out=$(detect --files-from "$tmp/excluded.txt" --format json)
check "a ci = false host is excluded" "" \
  "$(jq -r '.affected_hosts | join(",")' <<<"$excluded_out")"
case "$(jq -r '.reason' <<<"$excluded_out")" in
*"ci = false"*) printf 'ok   the reason names the ci policy rather than going quiet\n' ;;
*)
  report "the ci = false exclusion is not explained" "$excluded_out"
  ;;
esac

# --- the dispatch input -----------------------------------------------------
check "host=delphi is a deliberate request" "delphi" \
  "$(detect --dispatch-host delphi --files-from "$tmp/docs.txt" --format names)"
check "host=all ignores the diff and keeps ci = false reachable" "cassini clanker delphi frieren lumi stark" \
  "$(detect --dispatch-host all --files-from "$tmp/docs.txt" --format names)"
check "host=auto falls back to the diff" "" \
  "$(detect --dispatch-host auto --files-from "$tmp/docs.txt" --format names)"

# --- the `[ci all]` commit marker ------------------------------------------
# 51711e44 described the marker mid-subject and its push built the whole fleet,
# a ci = false Pi kernel included. It is a trailing subject marker, on two refs.
pins_ref=refs/heads/chore/auto-upgrade-pins
all_subject='chore(flake): auto-upgrade flake inputs and pins [ci all]'
check "[ci all] on the pins branch is every CI-eligible active host" "cassini clanker delphi frieren lumi" \
  "$(detect --ref "$pins_ref" --commit-msg "$all_subject" --files-from "$tmp/docs.txt" --format names)"
check "[ci all] never selects a ci = false host" "" \
  "$(detect --ref "$pins_ref" --commit-msg "$all_subject" --files-from "$tmp/docs.txt" --format names | tr ' ' '\n' | grep -x stark)"
check "[ci all] survives the squash suffix on main" "cassini clanker delphi frieren lumi" \
  "$(detect --ref refs/heads/main --commit-msg "$all_subject (#66)" --files-from "$tmp/docs.txt" --format names)"
check "[ci all] mid-subject is prose, so the diff decides" "" \
  "$(detect --ref "$pins_ref" --commit-msg 'ci: lock refs, [ci all] on the pins PR, summary' --files-from "$tmp/docs.txt" --format names)"
check "[ci all] in a body is prose, so the diff decides" "" \
  "$(detect --ref "$pins_ref" --commit-msg $'docs: note\n\nthe pins PR carries [ci all]' --files-from "$tmp/docs.txt" --format names)"
check "[ci all] on a feature branch is prose, so the diff decides" "" \
  "$(detect --ref refs/heads/some-branch --commit-msg "$all_subject" --files-from "$tmp/docs.txt" --format names)"

# --- the GitHub step contract ----------------------------------------------
: >"$tmp/gh"
GITHUB_OUTPUT="$tmp/gh" python3 "$script" --inventory "$inv" \
  --files-from "$tmp/shared.txt" --ci >/dev/null 2>&1
check "the step writes has_machines" "has_machines=true" "$(grep '^has_machines=' "$tmp/gh")"
check "the step writes affected_hosts" "affected_hosts=cassini,clanker,delphi,frieren,lumi" \
  "$(grep '^affected_hosts=' "$tmp/gh")"

# --- the workflow runs this script, not a second copy -----------------------
detect_step_run=$(yq -o=json '.' "$wf" |
  jq -r '[.jobs.plan.steps[] | select(.id == "detect") | .run] | join(" ")')
case "$detect_step_run" in
*scripts/task/ci-affected-hosts.py*) printf 'ok   the detect step calls the script the fixture proves\n' ;;
*)
  report "the detect step does not call scripts/task/ci-affected-hosts.py" "$detect_step_run"
  ;;
esac

build_step=$(yq -o=json '.' "$wf" | jq -r '
  .jobs["build-machines"].steps[] | select(.env.DRV_DIAGNOSTICS == "${{ inputs.drv_diagnostics }}") | .run
  | gsub("\\$\\{\\{ github.repository \\}\\}"; "owner/repo")
  | gsub("\\$\\{\\{ github.sha \\}\\}"; "revision")
  | sub("\\$\\{\\{ join\\(matrix.attrs, [^)]*\\) \\}\\}"; "test-closure")
')
check "derivation diagnostics default to false" "false" \
  "$(yq -r '.on.workflow_dispatch.inputs.drv_diagnostics.default' "$wf")"

nix() {
  printf '%s %s\n' "$1" "${!#}" >>"$CI_NIX_TRACE"
}
export -f nix
for diagnostics in "" false true; do
  : >"$tmp/nix-trace"
  if ! DRV_DIAGNOSTICS="$diagnostics" CI_NIX_TRACE="$tmp/nix-trace" bash -c "$build_step" >/dev/null; then
    report "build step failed with diagnostics=${diagnostics:-unset}" "$build_step"
  fi
  expected="build github:owner/repo/revision#test-closure"
  if [[ "$diagnostics" == true ]]; then
    expected=$'eval .#test-closure.drvPath\neval github:owner/repo/revision#test-closure.drvPath\n'"$expected"
  fi
  check "build calls with diagnostics=${diagnostics:-unset}" "$expected" "$(cat "$tmp/nix-trace")"
done

if [ "$fail" -eq 0 ]; then
  printf 'ci-affected:test: all cases pass\n'
else
  printf 'ci-affected:test: FAILED\n' >&2
fi
exit "$fail"
