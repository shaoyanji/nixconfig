#!/usr/bin/env bash
# checks:notes — the note snapshot answers to the ontology in the sweep, not
# only as an unbuildable flake check. Also proves the ontology constants in
# AGENTS.nix equal the ones the Go shim validates with (validate.go), so the
# runtime and the record cannot drift.
#
# Nix owns the note schema. The task graph resolves refs.tasks, including
# aliases and wildcard tasks, without an import-from-derivation during eval.
#
# Usage: agents-notes-check.sh [ROOT]   (ROOT defaults to this checkout)
# Exit 0 = schema clean, 1 = issues (each printed), 2 = cannot evaluate.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${1:-${ROOT:-$(cd "$here/../.." && pwd)}}"
root="${root%/}"

[ -f "$root/AGENTS.nix" ] || {
  echo "agents-notes: no AGENTS.nix under $root — nothing to validate" >&2
  exit 2
}
[ -f "$root/lib/agents-notes.nix" ] || {
  echo "agents-notes: no lib/agents-notes.nix under $root — it holds the schema" >&2
  exit 2
}

err="$(mktemp)"
trap 'rm -f "$err"' EXIT
cd "$root" || exit 2

if ! raw="$(nix eval --json '.?submodules=1#agentsNotes' \
  --apply 'notes: { inherit (notes) issues byTask ontology; }' 2>"$err")"; then
  echo "agents-notes: could not evaluate the schema and task index" >&2
  tail -3 "$err" >&2
  exit 2
fi

python3 scripts/task/lib/taskfile_graph.py note-refs <<<"$raw" || exit $?

if python3 - "$raw" <<'PY'
import json, re, sys

data = json.loads(sys.argv[1])
onto = data["ontology"]
src = open("modules/services/agent-turns/shim/validate.go", encoding="utf-8").read()


def fail(msg):
    print(f"DRIFT agents-ontology  {msg}")
    return 1


def block_map(name):
    m = re.search(rf"var {name} = map\[string\]bool\{{(.*?)\n\}}", src, re.S)
    if not m:
        raise ValueError(f"validate.go has no map {name}")
    return set(re.findall(r'"([^"]+)"\s*:\s*true', m.group(1)))


def list_var(name):
    m = re.search(rf"var {name} = \[\]string\{{(.*?)\}}", src, re.S)
    if not m:
        raise ValueError(f"validate.go has no list {name}")
    return set(re.findall(r'"([^"]+)"', m.group(1)))


def int_map(name):
    m = re.search(rf"var {name} = map\[string\]int\{{(.*?)\n\}}", src, re.S)
    if not m:
        raise ValueError(f"validate.go has no int map {name}")
    return {k: int(v) for k, v in re.findall(r'"([^"]+)":\s*(\d+)', m.group(1))}


def regex_str(name):
    m = re.search(rf"{name}\s*=\s*regexp\.MustCompile\(`([^`]+)`\)", src)
    if not m:
        raise ValueError(f"validate.go has no regex {name}")
    return m.group(1)


problems = []
try:
    pairs = [
        ("turn.fields", set(onto["turn"]["fields"]), block_map("fields")),
        ("turn.required", set(onto["turn"]["required"]), list_var("required")),
        ("note.fields", set(onto["note"]["fields"]), block_map("noteFields")),
        ("note.required", set(onto["note"]["required"]), list_var("noteRequired")),
        ("note.kinds", set(onto["note"]["kinds"]), block_map("noteKinds")),
        ("note.statuses", set(onto["note"]["statuses"]), block_map("noteStatuses")),
        ("note.refs", set(onto["note"]["refs"]), block_map("noteRefKeys")),
    ]
    for label, onto_set, shim_set in pairs:
        if onto_set != shim_set:
            problems.append(
                f"{label}: AGENTS.nix {sorted(onto_set)} != validate.go {sorted(shim_set)}"
            )
    limits = onto["turn"]["limits"]
    freetext = int_map("maxFreetext")
    for key in ("subject", "action", "rationale", "outcome"):
        if freetext.get(key) != limits[key]:
            problems.append(f"turn.limits.{key}: AGENTS.nix {limits[key]} != validate.go {freetext.get(key)}")
    if int_map("maxNoteText")["summary"] != onto["note"]["summaryLimit"]:
        problems.append("note.summaryLimit differs from validate.go maxNoteText[summary]")
    if regex_str("noteIDRe") != "^" + onto["note"]["id"] + "$":
        problems.append("note.id differs from validate.go noteIDRe")
    prios = onto["note"]["priorities"]
    expected_priority = f"^P[{prios[0][1]}-{prios[-1][1]}]$"
    if regex_str("priorityRe") != expected_priority:
        problems.append("note.priorities differ from validate.go priorityRe")
except (KeyError, ValueError, IndexError) as exc:
    problems.append(f"could not compare ontology with validate.go: {exc}")

for p in problems:
    print(f"DRIFT agents-ontology  {p}")
sys.exit(1 if problems else 0)
PY
then
  echo "agents-ontology: AGENTS.nix ontology matches validate.go"
else
  exit 1
fi

echo "ok     agents notes: 0 issues, snapshot schema, task references and shim ontology valid"
