#!/usr/bin/env bash
# checks:modules:dead — every file under modules/ is imported by a chain, a
# host, or another module, or is a declared keep.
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
# The keep-list is the decision, same shape as the sail lane in
# checks:infron: each entry carries the evidence that the module is a
# deliberate record, not drift. `.shadow` files are the archive mechanism and
# exempt by rule.
#
# Exit 0 = clean, 1 = dead module(s), 2 = cannot evaluate.
set -uo pipefail

root="$(cd "${1:-.}" && pwd)"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$script_dir/../.." && pwd)"

json="$({ nix eval --impure --json --expr "
let
  flake = builtins.getFlake \"git+file://$repo\";
  nf = import $root/lib/nix-files.nix { lib = flake.inputs.nixpkgs.lib; root = $root; };
in {
  moduleFiles = nf.moduleFiles;
  names = map nf.nameOf nf.moduleFiles;
  edges = nf.edges;
}" 2>/dev/null; })" || {
  echo "modules-dead: registry eval failed for $root" >&2
  exit 2
}
[ -n "$json" ] || {
  echo "modules-dead: registry eval empty for $root" >&2
  exit 2
}

python3 - "$json" "$root" <<'PYEOF'
import json, sys, re, os

data = json.loads(sys.argv[1])
root = sys.argv[2]
mod_files = data['moduleFiles']
names = data['names']
edges = data['edges']

referenced = set()
for targets in edges.values():
    referenced.update(targets)

# Dynamic channels: hmModules strings and leaf resolution name modules as
# plain strings. A quoted registry name anywhere in non-comment nix text is a
# conservative keep-alive — the gate fires only when truly nothing names it.
name_set = set(names)
quoted = set()
nixfiles = []
for base in ['flake', 'hosts', 'modules']:
    for dirpath, _, fns in os.walk(os.path.join(root, base)):
        for fn in fns:
            if fn.endswith('.nix'):
                nixfiles.append(os.path.join(dirpath, fn))
flake_nix = os.path.join(root, 'flake.nix')
if os.path.isfile(flake_nix):
    nixfiles.append(flake_nix)
for nf in nixfiles:
    for line in open(nf, errors='replace'):
        code = line.split('#')[0]
        for m in re.findall(r'"([A-Za-z0-9_.-]+)"', code):
            if m in name_set:
                quoted.add(m)

# The keep-list: each entry is a documented deliberate record, with the
# evidence. An entry here that loses its evidence is drift of its own.
keeps = {
    'profiles.impermanence-greeter': 'intentionally not imported — hosts/ares/configuration.nix',
    'services.gokrazy': 'module output is the spec scripts/task/gok.sh renders',
    'user.ai.dsh-launcher': 'retired leaf slot — modules/user/ai/default.nix',
    'user.ai.reasonix': 'retired leaf slot — modules/user/ai/default.nix',
    'scripts.dsh-remote': 'dsh retired fleet-wide 2026-11-21, record kept',
    'user.edge-caller': 'needle3 experiment service, disabled by default',
}

dead = []
kept = []
for name, f in sorted(zip(names, mod_files)):
    if f in referenced or name in quoted:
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
        print(f'DEAD {name}  {f} — no chain, host or module imports it; import it, delete it, or declare the keep here', file=sys.stderr)
    print(f'modules-dead: {len(dead)} unreferenced module(s)', file=sys.stderr)
    sys.exit(1)
print(f'modules-dead: clean — {len(mod_files)} modules, every file referenced or a declared keep')
PYEOF
