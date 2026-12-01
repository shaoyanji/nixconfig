#!/usr/bin/env bash
# checks:clanker:browser:hygiene — browser jobs must not outlive their cleanup
# boundary. The canonical lane keeps browser writes inside the container's
# ephemeral /browser tmpfs and the janitor removes job scratch only after an
# authoritative exit while preserving unfetched output. The legacy per-command
# adapter has no container around it, so it must contain HOME/TMPDIR/XDG state
# under /data/tmp and remove that runtime on close.
#
# Exit 0 = both lanes are contained; 1 = a containment invariant regressed;
# 2 = the moved shape can no longer be judged.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export CLANKER_BROWSER_HYGIENE_ROOT="$root"

python3 <<'PYEOF'
import os
import re
import subprocess
import sys
from pathlib import Path

root = Path(os.environ["CLANKER_BROWSER_HYGIENE_ROOT"])
clanker = root / "scripts/task/clanker.sh"
container = root / "scripts/task/clanker-container.sh"
janitor = root / "scripts/task/clanker-janitor.sh"
adapter = root / "scripts/task/clanker-browser.sh"
for path in (clanker, container, janitor, adapter):
    if not path.exists():
        print(f"clanker-browser-hygiene: cannot tell — {path.relative_to(root)} is missing", file=sys.stderr)
        sys.exit(2)

clanker_text = clanker.read_text()
container_text = container.read_text()
janitor_text = janitor.read_text()
adapter_text = adapter.read_text()
failures = []

def require(haystack: str, needle: str, message: str) -> None:
    if needle not in haystack:
        failures.append(message)

require(clanker_text, 'BROWSER_OVERLAY', 'browser lane no longer has its own overlay cache boundary')
require(clanker_text, 'mkdir -p /job/out /browser/home /browser/xdg-cache /browser/tmp', 'browser lane no longer creates its tmpfs runtime directories')
require(clanker_text, 'export HOME=/browser/home XDG_CACHE_HOME=/browser/xdg-cache TMPDIR=/browser/tmp CLANKER_OUT=/job/out', 'browser lane no longer confines HOME, XDG cache and TMPDIR to the ephemeral browser tmpfs')
require(container_text, '--tmpfs /browser:rw,nosuid,nodev,size=256m', 'container runner no longer provides the ephemeral browser tmpfs')
require(clanker_text, 'clanker-janitor.sh', 'job push no longer invokes the cleanup janitor')
require(janitor_text, 'remove_tree "$job/tmp"', 'janitor no longer removes job tmp scratch')
require(janitor_text, 'remove_tree "$job/build"', 'janitor no longer removes job build scratch')
require(janitor_text, 'if [ -f "$sdir/out.fetched" ]; then', 'janitor no longer preserves unfetched job output')
require(janitor_text, 'remove_tree "$job/out"', 'janitor never removes fetched job output')
require(janitor_text, '"$status"/*', 'janitor cannot clear stale fetch markers inside the status boundary')

require(adapter_text, 'runtime="/data/tmp/clanker-browser-$session"', 'legacy adapter does not allocate a session runtime under /data/tmp')
require(adapter_text, 'AGENT_BROWSER_SESSION', 'legacy adapter does not name its agent-browser session')
require(adapter_text, 'CLANKER_BROWSER_RUNTIME', 'legacy adapter does not export its cleanup boundary')
require(adapter_text, 'keepalive', 'legacy adapter has no stale-session keepalive sweep')
require(adapter_text, 'reaper.pid', 'legacy adapter has no autonomous stale-session reaper')
require(adapter_text, '-mmin +75', 'legacy adapter stale-session reaper does not use the post-idle timeout')
require(adapter_text, 'close_command=false', 'legacy adapter does not identify close as the cleanup boundary')
require(adapter_text, 'if $close_command; then', 'legacy adapter does not special-case close as the cleanup boundary')
require(adapter_text, 'rm -rf $runtimeq', 'legacy adapter close does not remove the contained session runtime')

def printed(*args: str) -> str:
    proc = subprocess.run(
        ["bash", str(adapter), "--print-remote-command", *args],
        cwd=root,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if proc.returncode != 0:
        print(f"clanker-browser-hygiene: cannot tell — print-remote-command {' '.join(args)} exited {proc.returncode}: {proc.stderr.strip()}", file=sys.stderr)
        sys.exit(2)
    return proc.stdout

open_cmd = printed("open", "about:blank")
for needle, message in (
    ('TMPDIR="/data/tmp/clanker-browser-', 'legacy adapter does not redirect TMPDIR into the contained runtime'),
    ('XDG_CACHE_HOME="/data/tmp/clanker-browser-', 'legacy adapter does not redirect XDG_CACHE_HOME into the contained runtime'),
    ('XDG_CONFIG_HOME="/data/tmp/clanker-browser-', 'legacy adapter does not redirect XDG_CONFIG_HOME into the contained runtime'),
    ('HOME="/data/tmp/clanker-browser-', 'legacy adapter does not redirect HOME into the contained runtime'),
    ('AGENT_BROWSER_SESSION="', 'legacy adapter does not export a deterministic session name'),
    ('agent-browser "open" "about:blank"', 'legacy adapter no longer preserves the agent-browser argv'),
):
    require(open_cmd, needle, message)

close_cmd = printed("close")
if not re.search(r'agent-browser "close"; rc=\$\?; rm -rf "/data/tmp/clanker-browser-[^"\n]+"; exit \$rc', close_cmd):
    failures.append('legacy adapter close does not remove the exact session runtime while preserving close status')
session_close_cmd = printed("--session", "hygiene-probe", "close")
if not re.search(r'agent-browser "--session" "hygiene-probe" "close"; rc=\$\?; rm -rf "/data/tmp/clanker-browser-hygiene-probe"; exit \$rc', session_close_cmd):
    failures.append('legacy adapter does not treat close after --session as the cleanup boundary')

if failures:
    for failure in failures:
        print(f"clanker-browser-hygiene: {failure}", file=sys.stderr)
    sys.exit(1)

print('clanker-browser-hygiene: clean — canonical browser state is tmpfs-bound and legacy sessions are contained')
PYEOF
