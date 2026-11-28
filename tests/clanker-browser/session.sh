#!/bin/sh
# Deterministic agent-browser session for `task clanker:browser`: a local HTML
# page, one fill, one click, DOM proof, snapshot text and a screenshot artifact.
set -eu

out=${CLANKER_OUT:?CLANKER_OUT is required}
mkdir -p "$out"
export AGENT_BROWSER_DEFAULT_TIMEOUT=90000
export AGENT_BROWSER_SESSION=clanker-proof
printf '%s\n' "${FONTCONFIG_FILE:-missing}" >"$out/fontconfig.txt"

cat >"$out/proof.html" <<'HTML'
<html><body><h1>Proof</h1><input aria-label="Name" id="name"><button id="go">Go</button><script>document.getElementById("go").onclick=()=>{document.body.insertAdjacentHTML("beforeend","<p id=\"out\">Hello "+document.getElementById("name").value+"</p>")}</script></body></html>
HTML
url="file://$out/proof.html"

agent-browser close >/dev/null 2>&1 || true
trap 'agent-browser close >/dev/null 2>&1 || true' EXIT

agent-browser --version >"$out/version.txt" 2>&1
set +e
timeout 90 agent-browser --args '--no-sandbox,--disable-dev-shm-usage' open "$url" >"$out/open.txt" 2>&1
openrc=$?
set -e
printf '%s\n' "$openrc" >"$out/open.rc"
[ "$openrc" -eq 0 ]
timeout 90 agent-browser wait '#name' --timeout 60000 >"$out/wait.txt" 2>&1
timeout 30 agent-browser snapshot >"$out/snapshot-before.txt" 2>&1
grep -q 'textbox "Name"' "$out/snapshot-before.txt"
grep -q 'button "Go"' "$out/snapshot-before.txt"

timeout 20 agent-browser fill '#name' clanker-proof >"$out/fill.txt" 2>&1
timeout 20 agent-browser click '#go' >"$out/click.txt" 2>&1
timeout 30 agent-browser snapshot >"$out/snapshot-after.txt" 2>&1
timeout 20 agent-browser eval 'document.getElementById("out")?.textContent || "missing"' >"$out/eval.txt" 2>&1
timeout 30 agent-browser screenshot "$out/proof.png" >"$out/screenshot.txt" 2>&1

grep -q 'Hello clanker-proof' "$out/snapshot-after.txt"
grep -q 'Hello clanker-proof' "$out/eval.txt"
test -s "$out/proof.png"
pngsig=$(od -An -tx1 -N4 "$out/proof.png" | tr -d ' \n')
[ "$pngsig" = '89504e47' ]

printf 'agent-browser-proof: PASS\n'
printf 'artifacts: version.txt open.txt snapshot-before.txt fill.txt click.txt snapshot-after.txt eval.txt proof.png\n'
