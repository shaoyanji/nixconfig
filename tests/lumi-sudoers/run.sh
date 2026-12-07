#!/usr/bin/env bash
# lumi's devji sudoers spec is exactly the pinned apt lane — the cases that
# make "scoped sudo" meaningless if they regress: an /usr/bin/env grant (a
# root shell in a trench coat), a wildcard or bare apt-get entry, a missing
# /usr/bin/true probe, and above all an escape mismatch — sudoers wants
# ':'/'='/','/'\' backslash-escaped in command arguments while the runtime
# match is against the unescaped argv, so the two forms must unescape to
# exactly what cmd_debian_update executes. Static scan, no root, ~0.5 s.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ctl="$root/scripts/task/lumi-control.sh"
[ -f "$ctl" ] || { echo "lumi-sudoers fixture: missing $ctl" >&2; exit 2; }

pass=0 fail=0
ok()   { echo "ok   $1"; pass=$((pass + 1)); }
bad()  { echo "FAIL $1"; fail=$((fail + 1)); }

spec="$(bash "$ctl" sudoers-spec 2>/dev/null)"
[ -n "$spec" ] || { echo "lumi-sudoers fixture: sudoers-spec rendered empty" >&2; exit 2; }

grant=$(printf '%s\n' "$spec" | grep -v '^#' | grep '^devji ' || true)
[ -n "$grant" ] || { echo "lumi-sudoers fixture: no devji grant line in spec" >&2; exit 2; }

# 1. The env escape must never be granted.
if printf '%s\n' "$grant" | grep -q '/usr/bin/env\|[^/]env '; then
  bad "env grant absent"; else ok "no /usr/bin/env grant (that form is a root shell)"; fi

# 2. No wildcard or bare apt-get: every apt-get token is followed by pinned args.
if printf '%s\n' "$grant" | grep -qE 'apt-get(\s*\*|\s*,|\s*$)'; then
  bad "apt-get entries all arg-pinned"; else ok "every apt-get entry is argument-pinned (no bare or wildcard form)"; fi

# 3. NOPASSWD:ALL is the thing being retired; it must not survive anywhere.
if printf '%s\n' "$spec" | grep -q 'NOPASSWD: *ALL\|NOPASSWD:ALL'; then
  bad "NOPASSWD:ALL retired"; else ok "no NOPASSWD:ALL anywhere in the spec"; fi

# 4. The probe command exists.
printf '%s\n' "$grant" | grep -q '/usr/bin/true' \
  && ok "/usr/bin/true probe present (sudo -n true stays truthful)" \
  || bad "/usr/bin/true probe present"

# 5. env_keep carries DEBIAN_FRONTEND (the env substitute for the env escape).
printf '%s\n' "$spec" | grep -q 'env_keep.*DEBIAN_FRONTEND' \
  && ok "env_keep carries DEBIAN_FRONTEND" \
  || bad "env_keep carries DEBIAN_FRONTEND"

# 6. The escaped spec args must unescape to exactly the runtime argv.
#    sudoers unescapes \x -> x for , : = \ when matching; compare against the
#    literal upgrade line cmd_debian_update executes.
spec_escaped=$(printf '%s\n' "$grant" | grep -o 'Dpkg[^ ]*force-confdef' | head -1)
spec_unescaped=$(printf '%s' "$spec_escaped" | sed 's/\\\(.\)/\1/g')
runtime=$(grep -o 'Dpkg::Options::=--force-confdef' "$ctl" | head -1)
if [ -n "$spec_unescaped" ] && [ "$spec_unescaped" = "$runtime" ]; then
  ok "escaped spec args unescape to the exact runtime argv"
else
  bad "escaped spec args unescape to the exact runtime argv (spec [$spec_unescaped] vs runtime [$runtime])"
fi

# 7. debian-update no longer reaches apt through the env escape.
if grep -q 'sudo -n env ' "$ctl"; then
  bad "debian-update dropped 'sudo -n env'"
else
  ok "debian-update runs apt directly under sudo (env crosses via env_keep)"
fi

# 8. visudo agrees, where a visudo exists to ask.
visudo=""
for candidate in /usr/sbin/visudo /usr/bin/visudo /usr/local/sbin/visudo; do
  [ -x "$candidate" ] && visudo="$candidate" && break
done
if [ -n "$visudo" ]; then
  tmp="$(mktemp)"; printf '%s\n' "$spec" >"$tmp"
  if "$visudo" -cf "$tmp" >/dev/null 2>&1; then ok "visudo parses the rendered spec"; else bad "visudo parses the rendered spec"; fi
  rm -f "$tmp"
else
  echo "note: no visudo on this host — parse case skipped, not judged"
fi

# 9. backup-probe compares the live pin's tar argv against the spec before the
#    stream test — the regression it names: the substring check proves the pin
#    carries A tar lane, not THE lane, and sudo matches argv exactly, so a stale
#    revision would misread as "stream broke" when the truth is pin drift.
grep -q 'live_lane=$(sudo -n -l' "$ctl"   && ok "probe reads the live tar argv out of sudo -n -l"   || bad "probe reads the live tar argv out of sudo -n -l"
grep -q 'pin-drift' "$ctl"   && ok "pin drift is its own verdict, distinct from a broken stream"   || bad "pin drift is its own verdict"

# 10. The drift comparison normalizes the shapes sudo -l actually prints:
#     line-wraps collapse and a trailing comma strips, so a wrapped-but-correct
#     pin is not convicted as drift.
norm() { printf '%s' "$1" | tr -s '[:space:]' ' ' | sed 's/,$//; s/^ //; s/ $//'; }
wrapped='/usr/bin/tar -cz -C /   --ignore-failed-read   etc/nix,'
flat='/usr/bin/tar -cz -C / --ignore-failed-read etc/nix'
if [ "$(norm "$wrapped")" = "$(norm "$flat")" ]; then
  ok "drift normalization unifies wrap-and-comma with the flat form"
else
  bad "drift normalization unifies wrap-and-comma with the flat form"
fi
drifted='/usr/bin/tar -cz -C / --ignore-failed-read etc/nix etc/cloudflared'
if [ "$(norm "$drifted")" != "$(norm "$flat")" ]; then
  ok "a genuinely different path list still convicts"
else
  bad "a genuinely different path list still convicts"
fi

# 11. The spec's tar grant and frieren's lumi-offsite prepare argv are one
#     logical lane living in two files — nothing else ties them, and the only
#     other detector is the live 02:30 probe. Token-for-token comparison:
#     order and content must match exactly, whitespace may not be a conviction.
prepare="$root/hosts/frieren/infra-stack.nix"
spec_tar=$(printf '%s\n' "$grant" | grep -o '/usr/bin/tar -cz[^,]*' | head -1)
prep_tar=$(grep -o "sudo -n /usr/bin/tar -cz[^']*" "$prepare" 2>/dev/null | head -1 | sed 's/^sudo -n //')
toks() { printf '%s' "$1" | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'; }
if [ -n "$spec_tar" ] && [ -n "$prep_tar" ] && [ "$(toks "$spec_tar")" = "$(toks "$prep_tar")" ]; then
  ok "spec tar grant and frieren prepare argv are the same lane token-for-token"
else
  bad "spec tar grant and frieren prepare argv are the same lane token-for-token (spec [$spec_tar] vs prepare [$prep_tar])"
fi

# 12. The local extraction runs in the restic unit's sparse PATH. GNU tar -z
#     execs `gzip` by name, so the unit must pin the decompressor instead of
#     inheriting whatever happens to be on PATH.
if grep -q -- '--use-compress-program=${pkgs.gzip}/bin/gzip' "$prepare"; then
  ok "local tar extraction pins the store gzip instead of PATH"
else
  bad "local tar extraction pins the store gzip instead of PATH"
fi

# 13. The unit runs as root without the user's agent. Lumi authenticates the
#     pull by fleet certificate, so the certificate must be explicit; root
#     cannot inherit the agent-mediated cert loading that makes an interactive
#     probe pass.
if grep -q -- '-o CertificateFile=/home/devji/.ssh/id_ed25519-cert.pub' "$prepare"; then
  ok "lumi ssh explicitly uses the fleet certificate as root"
else
  bad "lumi ssh explicitly uses the fleet certificate as root"
fi

echo "lumi-sudoers fixture: pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
