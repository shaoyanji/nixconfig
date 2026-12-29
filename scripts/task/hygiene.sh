#!/usr/bin/env bash
# hygiene.sh — the repo hygiene gates, one implementation for two enforcement points.
#
#   .githooks/pre-push                 strict: any FAIL refuses the push
#   .github/workflows/nixcachix.yml    advisory (HYGIENE_ADVISORY=1): the `hygiene`
#                                      job reports every failure and stays green
#
# Why one script: the gate list used to live twice (workflow steps, pre-push
# blocks) and drifted. It also stopped the job at the first red step, so a
# census that was off by one hid every gate after it. Every gate runs here even
# after a failure, and the run ends with a per-gate PASS/FAIL/SKIPPED table.
# A client hook is opt-in and `--no-verify` or an agent/sandbox push skips it, so
# CI still runs the same list and says so loudly (::warning:: annotations and
# $GITHUB_STEP_SUMMARY), it just no longer blocks.
#
# Gates, in order, and why each exists (the commands are the GATES array below):
#   agents-ceiling   AGENTS.nix within its byte ceiling. First on purpose: a
#                    later failure must not hide it. Client-side hooks are opt-in
#                    per clone, so notes commits landed over ceiling twice in one
#                    night (e50a433a, 91c5f278); this is the backstop.
#   sops-drift       age recipients embedded in sops files match .sops.yaml.
#   docs-budget      living documents within their SCHEMA.md §2 budget. Counts
#                    tracked files at eval time, so a *.md-only push (which
#                    allocates zero build runners) is still gated.
#   skills-schema,
#   agents-notes-schema
#                    agent skills and note references validate. Nix builds, no
#                    --builders: they must run where they are asked.
#   agents-notes     `checks:notes` offline against the committed snapshot (no
#                    delphi shim or token), incl. the AGENTS.nix ontology vs
#                    validate.go drift check. Needs yq-go and go-task.
#   taskfile-graph   yq compiles the shards, go-task confirms the name set.
#                    ~1 s, no host eval. `yq-go` is Mike Farah's Go yq (reads
#                    `-o=json`); nixpkgs' `yq` is the Python wrapper and rejects
#                    that flag, reporting "yq cannot parse Taskfile.yml".
#   nix-comments     the half of #nix-comments-are-pointers Nix cannot answer: a
#                    `task <name>` cited in a comment must resolve in
#                    taskfiles/*.yml, and go-task is the oracle for that set.
#   modules-edges    modules compose by name, not by relative path.
#   policies         checks.policies reads the docs, the taskfiles and
#                    flake/policies.nix together; every citation must resolve in
#                    both directions and each failure prints its class.
#   fixtures         docs-build.sh exit codes (2 capacity, 3 bound, 4 nix error)
#                    and pane-watch.sh pane-state classification: offline stubs.
#
# Environment:
#   HYGIENE_ADVISORY=1       run everything, print the table, warn, exit 0
#   HYGIENE_SKIP_NIX=1       mark every gate that needs nix SKIPPED (fast local run)
#   HYGIENE_REQUIRE_TOOLS=1  a missing toolchain is a FAIL, not a SKIPPED
#   HYGIENE_ONLY="a b"       run only the named gates (test hook; others omitted)
#   HYGIENE_FORCE_FAIL="a"   replace the named gate's command with `false` (test
#                            hook: proves the strict path fails and advisory warns)
#
# A gate whose toolchain is absent (nix, yq, go-task, python3) is SKIPPED loudly
# and never a silent pass.
#
# Exit: 0 no FAIL (or HYGIENE_ADVISORY=1), 1 at least one FAIL.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if root="$(env -u GIT_DIR -u GIT_WORK_TREE git -C "$here" rev-parse --show-toplevel 2>/dev/null)"; then
  cd "$root" || exit 1
else
  cd "$here/../.." || exit 1
fi

# name|needs|command. needs: space-separated from `nix`, `python3`, `tools`
# (`tools` = yq and go-task on PATH, or `nix shell` can supply them).
# Order matters: see the header.
FLAKE='.?submodules=1'
GATES=(
  "agents-ceiling||bash scripts/task/agents-ceiling-check.sh"
  "sops-drift|tools|bash scripts/task/sops-drift-check.sh --repo-only"
  "docs-budget|nix|nix build -L --no-link ${FLAKE}#checks.x86_64-linux.docs-budget"
  "skills-schema|nix|nix build -L --no-link --builders '' ${FLAKE}#checks.x86_64-linux.skills-schema"
  "agents-notes-schema|nix|nix build -L --no-link --builders '' ${FLAKE}#checks.x86_64-linux.agents-notes-schema"
  "agents-notes|tools|bash scripts/task/agents-notes-check.sh"
  "taskfile-graph|tools python3|bash scripts/task/taskfile-graph.sh"
  "nix-comments|tools|bash scripts/task/nix-comments.sh"
  "modules-edges||bash scripts/task/modules-edges.sh"
  "policies|nix|nix build -L --no-link ${FLAKE}#checks.x86_64-linux.policies"
  "fixtures||bash tests/docs-build/run.sh && bash tests/pane-watch/run.sh"
)

advisory="${HYGIENE_ADVISORY:-0}"
skip_nix="${HYGIENE_SKIP_NIX:-0}"
require="${HYGIENE_REQUIRE_TOOLS:-0}"
only="${HYGIENE_ONLY:-}"
force_fail="${HYGIENE_FORCE_FAIL:-}"

logdir="$(mktemp -d)"
trap 'rm -rf "$logdir"' EXIT

have() { command -v "$1" >/dev/null 2>&1; }
in_list() { case " $2 " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

names=() results=() notes=()
fails=0

record() { names+=("$1"); results+=("$2"); notes+=("$3"); }

run_gate() {
  local name="$1" needs="$2" cmd="$3" log="$logdir/$1.log" n missing="" wrap=0
  if [ -n "$only" ] && ! in_list "$name" "$only"; then
    return 0
  fi
  if in_list "$name" "$force_fail"; then
    cmd="echo 'forced failure (HYGIENE_FORCE_FAIL)'; false"
    needs=""
  fi
  for n in $needs; do
    case "$n" in
      nix)
        if [ "$skip_nix" = 1 ]; then
          record "$name" SKIPPED "HYGIENE_SKIP_NIX=1"
          return 0
        fi
        have nix || missing="$missing nix"
        ;;
      python3) have python3 || missing="$missing python3" ;;
      tools)
        if ! { have yq && have task; }; then
          if [ "$skip_nix" != 1 ] && have nix; then
            wrap=1
          else
            missing="$missing yq go-task"
          fi
        fi
        ;;
    esac
  done
  if [ -n "$missing" ]; then
    if [ "$require" = 1 ]; then
      record "$name" FAIL "missing toolchain:$missing (HYGIENE_REQUIRE_TOOLS=1)"
      fails=$((fails + 1))
    else
      echo "hygiene: SKIPPED $name: missing toolchain:$missing" >&2
      record "$name" SKIPPED "missing toolchain:$missing"
    fi
    return 0
  fi
  echo "hygiene: >>> $name" >&2
  if [ "$wrap" = 1 ]; then
    nix shell nixpkgs#yq-go nixpkgs#go-task -c bash -c "$cmd" >"$log" 2>&1
  else
    bash -c "$cmd" >"$log" 2>&1
  fi
  local rc=$?
  if [ "$rc" -eq 0 ]; then
    record "$name" PASS ""
  else
    record "$name" FAIL "exit $rc"
    fails=$((fails + 1))
    tail -25 "$log" | sed 's/^/    | /' >&2
  fi
}

for g in "${GATES[@]}"; do
  IFS='|' read -r g_name g_needs g_cmd <<<"$g"
  run_gate "$g_name" "$g_needs" "$g_cmd"
done

echo
printf '%-22s %-8s %s\n' GATE RESULT NOTE
for i in "${!names[@]}"; do
  printf '%-22s %-8s %s\n' "${names[$i]}" "${results[$i]}" "${notes[$i]}"
done
echo

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### hygiene gates"
    echo
    echo "| gate | result | note |"
    echo "| --- | --- | --- |"
    for i in "${!names[@]}"; do
      echo "| ${names[$i]} | ${results[$i]} | ${notes[$i]} |"
    done
    if [ "$fails" -gt 0 ] && [ "$advisory" = 1 ]; then
      echo
      echo "Advisory: these failures did not fail the job. Pre-push enforces the same gates strictly."
    fi
  } >>"$GITHUB_STEP_SUMMARY"
fi

if [ "$advisory" = 1 ]; then
  for i in "${!names[@]}"; do
    [ "${results[$i]}" = FAIL ] || continue
    last="$(tail -5 "$logdir/${names[$i]}.log" 2>/dev/null | tr '\n' ' ' | tr -d '\r' | cut -c1-300)"
    echo "::warning title=hygiene gate ${names[$i]} FAILED::${notes[$i]} ${last}"
  done
  [ "$fails" -gt 0 ] && echo "hygiene: $fails gate(s) FAILED (advisory: exiting 0; pre-push enforces)."
  exit 0
fi

if [ "$fails" -gt 0 ]; then
  echo "hygiene: $fails gate(s) FAILED."
  exit 1
fi
echo "hygiene: no gate failed."
exit 0
