#!/usr/bin/env bash
# checks:profiles:retired — a profile/global module whose enable is never set.
#
# Why (2026-11-28): services:retired covers modules/services; the same shape in
# profiles/ and global/ is invisible to it. server-hardening sat imported in
# frieren for years, knob-declared for frieren+delphi, enabled nowhere — delphi
# even documents why it stays unimported. A knob is an armed toggle by design,
# so the gate's question is narrower: is ANY of the module's enable trees set
# anywhere in the fleet? Enablement channels are the dotted form, the block
# form, and mkDefault through another module (desktop-client enables nasMedia).
# Holds are declared here with their evidence and listed every run.
#
# Exit 0 = every enable-gated profile/global is enabled somewhere or a declared
# hold, 1 = an undocumented never-enabled module, 2 = cannot scan.
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd) || exit 2
cd "$root" || exit 2

python3 - <<'PYEOF'
import re, os, subprocess, sys

# Retirement holds: documented, evidence in the string. server-hardening is the
# open question — knob hosts frieren+delphi, frieren imports and never enables,
# delphi documents refusing the import (bind-mounts /var/log). Operator call:
# prune the import and knob, or keep armed. Declared so a second one cannot
# arrive undeclared.
holds = {
    'server-hardening': 'knob-declared for frieren+delphi; frieren imports, neither enables; delphi refuses — armed-knob or prune is the operator call',
}

def enabled_any(paths, selffile):
    evidence = []
    for path, attr in paths:
        pat = re.escape(path) + '[[:space:]]*=[[:space:]]*(lib[.])?mkDefault[[:space:]]+true|' + re.escape(path) + '[[:space:]]*=[[:space:]]*true'
        r = subprocess.run(['grep','-rn','-E',pat,'hosts','modules','--include=*.nix'],capture_output=True,text=True)
        for line in r.stdout.splitlines():
            if selffile not in line and 'mkEnableOption' not in line:
                evidence.append(line.strip()[:90])
        parent = path.split('.')[-2] if attr == 'enable' else path.split('.')[-1]
        r = subprocess.run(['grep','-rn','-A6','-E',rf'\b{parent}\s*=\s*\{{','hosts','modules','--include=*.nix'],capture_output=True,text=True)
        for block in r.stdout.split('--'):
            if re.search(rf'\b{attr}\s*=\s*(?:lib\.)?mkDefault\s+true|\b{attr}\s*=\s*true', block) and selffile not in block:
                first = block.splitlines()[0] if block.splitlines() else ''
                if ('hosts/' in first or 'modules/' in first) and selffile not in first:
                    evidence.append(first.strip()[:90])
    return evidence

dead, held, scanned = [], [], 0
for d in ['modules/profiles', 'modules/global']:
    for f in sorted(os.listdir(d)):
        if not f.endswith('.nix') or '.shadow.' in f or f == 'default.nix':
            continue
        fp = f'{d}/{f}'
        lines = open(fp).read().splitlines()
        src = '\n'.join(lines)
        if 'mkEnableOption' not in src or 'mkIf' not in src:
            continue
        # collect every option tree the module declares; a module is dead
        # only when NOTHING enables any of its trees — dell-dock's primary
        # tree is a plain mkOption bool defaulting to the docking-station
        # tree, so tracking mkEnableOption alone misreads it.
        trees = []
        for i, l in enumerate(lines):
            pm = re.match(r'\s*options\.([\w.-]+?)\s*=\s*\{', l)
            if pm:
                trees.append((pm.group(1) + '.enable', 'enable'))
            dm = re.match(r'\s*options\.([\w.-]+?)\.enable\s*=\s*(?:lib\.)?mkEnableOption', l)
            if dm:
                trees.append((dm.group(1) + '.enable', 'enable'))
            m = re.match(r'\s*(\w+)\s*=\s*(?:lib\.)?mkEnableOption', l)
            if m and m.group(1) != 'enable':
                path = None
                for j in range(i, -1, -1):
                    pm2 = re.match(r'\s*options\.([\w.-]+?)\s*=\s*\{', lines[j])
                    if pm2:
                        path = pm2.group(1)
                        break
                if path:
                    trees.append((f'{path}.{m.group(1)}', m.group(1)))
        if not trees:
            continue
        scanned += 1
        primary = trees
        ev = enabled_any(primary, fp)
        name = f[:-4]
        if ev:
            continue
        if name in holds:
            held.append((name, holds[name]))
        else:
            dead.append((name, primary[0][0]))

for name, why in held:
    print(f'ok   hold {name} — {why}')
if dead:
    for name, opt in dead:
        print(f'RETIRED-IMPORT {name} — nothing sets {opt} anywhere; prune it, or declare the hold here', file=sys.stderr)
    print(f'profiles-retired: {len(dead)} undocumented never-enabled module(s) of {scanned} scanned', file=sys.stderr)
    sys.exit(1)
print(f'profiles-retired: clean — {scanned} enable-gated profiles/globals, each enabled somewhere or a declared hold')
PYEOF
