#!/usr/bin/env bash
# checks:services:retired — an enable-gated service module nothing enables.
#
# Why (2026-11-28): sqlite-maintenance sat imported in frieren for a year with
# `enable = false` and a consolidation note — the work had moved into
# fleetGovernor, and the pin was the only thing keeping the module alive. The
# modules:dead gate cannot see the shape because the import exists; what makes
# it dead is that nothing anywhere sets the enable true. A pin with a
# documented destination is a retirement hold, declared here with its evidence;
# anything else is an undocumented retirement and fails.
#
# Exit 0 = every enable-gated service is enabled somewhere or a declared hold,
# 1 = an undocumented never-enabled module, 2 = cannot scan.
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$root" || exit 2

python3 - <<'PYEOF'
import re, os, subprocess, sys

# Retirement holds: documented consolidations and moves, pinned false on
# frieren 2026-11-xx with the destination in the adjacent comment. Prune or
# revive, but do not let a seventh arrive undeclared.
holds = {
    'btrfs-watchdog': 'pinned false on frieren; superseded by fleet monitoring',
    'flake-advisory-audit': 'pinned false on frieren',
    'kiwix-watchdog': 'pinned false on frieren',
    'postgres-pgvector-audit': 'pinned false on frieren; audit moved with the service',
    'postgres-upgrade': 'both hosts reached 19 on 2026-12-03; the vchord preload fix stays for the next major — docs/ops/postgres-19-upgrade-plan.md',
    'tls-cert-watchdog': 'pinned false on frieren',
}

def enabled_true(opt):
    r = subprocess.run(['grep','-rn',f'{opt}.enable = true','hosts','modules','--include=*.nix'],capture_output=True,text=True)
    for l in r.stdout.splitlines():
        if 'mkEnableOption' not in l and 'modules/services/' not in l:
            return True
    r = subprocess.run(['grep','-rn','-A4',f'{opt} = {{','hosts','--include=*.nix'],capture_output=True,text=True)
    return 'enable = true' in r.stdout

dead = []
held = []
for f in sorted(os.listdir('modules/services')):
    if not f.endswith('.nix') or '.shadow.' in f:
        continue
    src = open(f'modules/services/{f}').read()
    if 'mkEnableOption' not in src or 'mkIf' not in src:
        continue
    cfgm = re.search(r'cfg\s*=\s*config\.([\w.-]+)', src)
    if not cfgm:
        continue
    opt = cfgm.group(1)
    if enabled_true(opt):
        continue
    name = f[:-4]
    if name in holds:
        held.append((name, holds[name]))
    else:
        dead.append((name, opt))

for name, why in held:
    print(f'ok   hold {name} — {why}')
if dead:
    for name, opt in dead:
        print(f'RETIRED-IMPORT {name} — nothing sets {opt}.enable = true; prune it, or declare the hold here', file=sys.stderr)
    print(f'services-retired: {len(dead)} undocumented never-enabled module(s)', file=sys.stderr)
    sys.exit(1)
print('services-retired: clean — every enable-gated service is enabled somewhere or a declared hold')
PYEOF
