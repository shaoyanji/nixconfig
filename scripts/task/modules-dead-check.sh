#!/usr/bin/env bash
# checks:modules:dead — every file under modules/ is reachable from a live
# chain, host, or library root, or is a declared keep.
#
# Why (2026-11-28): the registry exposes every module file as an importable
# name whether or not anything imports it, so a module orphaned by a refactor
# dies silently — it evals in no closure, its tests test nothing, and the
# first hint is a stale file a later editor trusts. The scan resolves through
# the registry's own logic (lib/nix-files.nix: the nameOf rule for
# default.nix and same-named dir/file pairs, the edge walk for path tokens
# and moduleFiles./self.modules. references), plus the dynamic channels the
# edges cannot see: inventory hmModules strings and leaf-name resolution in
# modules/user/ai.
#
# Reachability is the decision, not mere reference: a dead importer cannot keep
# a dead service alive. `flake.nix` is the one operational root; its static
# imports reach the output assembler, the module-set composer, the registered
# host inventory and devshells, and the fixpoint walks every host/module edge
# from there. An unregistered host file or dead helper cannot keep a module
# alive merely by sitting under `hosts/` or `lib/`. Dynamic leaf lists in a
# reachable file are conservative edges, so the gate fires only when no live
# path names the file.
#
# The keep-list is the decision, same shape as the sail lane in
# checks:infron: each entry carries the evidence that the module is a
# deliberate record, not drift. `.shadow` files are the archive mechanism and
# exempt by rule.
#
# Exit 0 = clean, 1 = dead module(s), 2 = cannot evaluate — and a 2 carries the
# eval's own words. `2>/dev/null` made every cannot-tell say the same sentence:
# the gate exited 2 under a parallel sweep in half the runs and passed
# standalone, and the reason was discarded each time (2026-11-28), so the only
# way to learn why was to re-run the eval by hand. A gate that cannot judge says
# what stopped it.
#
# Exit 0 = clean, 1 = dead module(s), 2 = cannot evaluate.
set -uo pipefail

root="$(cd "${1:-.}" && pwd)"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$script_dir/../.." && pwd)"

errfile="$(mktemp)"
trap 'rm -f "$errfile"' EXIT

# why FILE — the eval's reason, without nix's progress noise. A `warning:` about a
# dirty git tree is not why anything failed, and two lines of it are enough.
why() {
  local reason
  reason="$(grep -E 'error: .' "$1" 2>/dev/null | head -n 2)"
  [ -n "$reason" ] || reason="$(grep -vE '^warning:|^$' "$1" 2>/dev/null | head -n 2)"
  [ -z "$reason" ] || printf '  %s\n' "$reason" >&2
}

. "$repo/scripts/task/lib/iets.sh"
json="$({ iets_eval_json --impure --expr "
let
  flake = builtins.getFlake \"path:$repo\";
  nf = import $root/lib/nix-files.nix { lib = flake.inputs.nixpkgs.lib; root = $root; };
in {
  moduleFiles = nf.moduleFiles;
  names = map nf.nameOf nf.moduleFiles;
  edges = nf.edges;
  paths = nf.paths;
}" 2>"$errfile"; })" || {
  echo "modules-dead: registry eval failed for $root" >&2
  why "$errfile"
  exit 2
}
[ -n "$json" ] || {
  echo "modules-dead: registry eval empty for $root" >&2
  why "$errfile"
  exit 2
}

python3 - "$json" "$root" <<'PYEOF'
import json, sys, re, os

data = json.loads(sys.argv[1])
root = sys.argv[2]
mod_files = data['moduleFiles']
names = data['names']
edges = data['edges']
paths = data['paths']
path_set = set(paths)
name_to_path = dict(zip(names, mod_files))
name_set = set(names)

# Dynamic channels: hmModules strings and leaf resolution name modules as
# plain strings. They are edges only when the file carrying them is itself
# reachable; a dead module's prose or leaf table cannot keep a service alive.
quoted_by_file = {}
for rel in paths:
    full = os.path.join(root, rel)
    quoted = set()
    try:
        lines = open(full, errors='replace')
    except OSError:
        continue
    with lines:
        for line in lines:
            code = line.split('#')[0]
            for m in re.findall(r'"([A-Za-z0-9_.-]+)"', code):
                if m in name_set:
                    quoted.add(m)
    quoted_by_file[rel] = quoted

# The output function is the only root. Tests, docs and templates are not: an
# example naming a module is not an import. Library helpers such as
# lib/hm-shared.nix enter through their real `self.nixFiles` import edge, not by
# treating the whole library as a root.
def live_root(path):
    # One operational root: the flake output function. Its static imports reach
    # outputs.nix, the module-set composer, the host inventory and devshells;
    # every further host/module edge is discovered by the fixpoint below. Seeding
    # all of flake/, hosts/ or lib/ instead would make an unregistered host or a
    # dead helper the reason a module looked alive.
    return path == 'flake.nix'

reachable = {p for p in paths if live_root(p)}
stack = list(reachable)
while stack:
    source = stack.pop()
    targets = set(edges.get(source, []))
    targets.update(name_to_path[name] for name in quoted_by_file.get(source, ()))
    for target in targets:
        if target in path_set and target not in reachable:
            reachable.add(target)
            stack.append(target)

# The keep-list: each entry is a documented deliberate record, with the
# evidence. An entry here that loses its evidence is drift of its own.
keeps = {
    'services.gokrazy': 'module output is the spec scripts/task/gok.sh renders',
    'scripts.dsh-remote': 'dsh retired fleet-wide 2026-11-21, record kept',
    'user.edge-caller': 'needle3 experiment service, disabled by default',
}

dead = []
kept = []
for name, f in sorted(zip(names, mod_files)):
    if f in reachable:
        continue
    if name.endswith('.shadow') or '.shadow.' in name:
        continue  # the archive mechanism, exempt by rule
    if name in keeps:
        kept.append((name, keeps[name]))
    else:
        dead.append((name, f))

for name, why in kept:
    print(f'ok   kept {name} — {why}')
if dead:
    for name, f in dead:
        print(f'DEAD {name}  {f} — no live chain, host or library reaches it; import it, delete it, or declare the keep here', file=sys.stderr)
    print(f'modules-dead: {len(dead)} unreachable module(s)', file=sys.stderr)
    sys.exit(1)
print(f'modules-dead: clean — {len(mod_files)} modules, every file reachable or a declared keep')
PYEOF
