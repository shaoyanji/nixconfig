#!/usr/bin/env bash
# vera-gemini.sh — install, inspect, or stop the tailnet-only port 1965 Gemini
# server (`agate`) on vera. The source archive deliberately excludes
# modules/secrets, matching vera-lumi-html.sh.
set -euo pipefail

self=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo_root=$(cd -- "$self/../.." && pwd -P)
vera_sh="$self/vera.sh"
mode=${1:-}
attr=${VERA_GEMINI_ATTR:-".#legacyPackages.x86_64-linux.sites.vera-gemini-capsule"}
host=${VERA_GEMINI_HOST:-"vera-elven-goddess.cloudforest-kardashev.ts.net"}
min_mib=${VERA_GEMINI_MIN_MIB:-1024}

usage() {
  cat >&2 <<'USAGE'
usage: vera-gemini.sh up|status|down

  up       build vera-gemini-capsule + agate on vera and enable vera-gemini.service (:1965, tailnet-only)
  status   show vera-gemini.service state, listening :1965 socket, and capsule target on vera
  down     stop and disable vera-gemini.service on vera
USAGE
}

case "$mode" in
  up)
    attr_suffix=${attr#.#}
    archive=$(mktemp /tmp/nixconfig-vera-gemini.XXXXXX.tar.gz)
    trap 'rm -f "$archive"' EXIT

    cd "$repo_root"
    tar \
      --exclude=./.git \
      --exclude=./.clanker-out \
      --exclude=./.task \
      --exclude=./modules/secrets \
      --exclude=./result \
      --exclude='./result-*' \
      -czf "$archive" .

    remote=$(printf 'attr=%q\nhost=%q\nmin_mib=%q\n' "$attr_suffix" "$host" "$min_mib")
    remote+=$'\n'$(cat <<'EOF'
set -euo pipefail
avail=$(df -Pm / | awk 'NR==2{print $4}')
[ "${avail:-0}" -ge "$min_mib" ] || { echo "vera-gemini: ${avail} MiB free on /, need $min_mib — task vera:gc" >&2; exit 9; }
export PATH="$HOME/.nix-profile/bin:/nix/var/nix/profiles/default/bin:$PATH"

d=$(mktemp -d /tmp/vera-gemini.XXXXXX)
trap 'rm -rf "$d"' EXIT
tar -xzf - -C "$d"

state="$HOME/.local/state/vera-gemini"
mkdir -p "$state/certs" "$HOME/public" "$HOME/.local/bin" "$HOME/.config/systemd/user"
chmod 700 "$state/certs"

capsule=$(nix --accept-flake-config build "$d#$attr" --out-link "$state/capsule-root" --print-out-paths)
agate=$(nix --accept-flake-config build --impure --out-link "$state/agate-root" --print-out-paths --expr "(builtins.getFlake \"$d\").inputs.nixpkgs.legacyPackages.x86_64-linux.agate")
ln -sfn "$capsule" "$HOME/public/vera-gemini"

{
  printf '#!/usr/bin/env bash\nset -eu\n'
  printf 'agate=%q\nstate=%q\ncontent=%q\nhost=%q\n' "$agate" "$state" "$HOME/public/vera-gemini" "$host"
  cat <<'RUN'
ts_bin="$(command -v tailscale 2>/dev/null || echo /nix/var/nix/gcroots/tailscale-vera/bin/tailscale)"
ip=""
for _ in $(seq 1 30); do
  ip="$("$ts_bin" ip -4 2>/dev/null | head -n 1 || true)"
  case "$ip" in
    100.*) break ;;
    *) ip=""; sleep 1 ;;
  esac
done
if [ -z "$ip" ]; then
  echo "vera-gemini: no tailnet IPv4 address" >&2
  exit 1
fi
exec "$agate/bin/agate" \
  --content "$content" \
  --certs "$state/certs" \
  --addr "$ip:1965" \
  --hostname "$host" \
  --lang en
RUN
} >"$HOME/.local/bin/vera-gemini-run"
chmod 755 "$HOME/.local/bin/vera-gemini-run"

cat >"$HOME/.config/systemd/user/vera-gemini.service" <<UNIT
[Unit]
Description=Tailnet-only Gemini capsule for $host
StartLimitIntervalSec=300
StartLimitBurst=5

[Service]
ExecStart=%h/.local/bin/vera-gemini-run
Restart=always
RestartSec=3
MemoryMax=64M
NoNewPrivileges=true
PrivateTmp=true

[Install]
WantedBy=default.target
UNIT

systemctl --user daemon-reload
systemctl --user enable --now vera-gemini.service
systemctl --user restart vera-gemini.service
systemctl --user is-active vera-gemini.service
printf 'vera-gemini: serving %s on gemini://%s/\n' "$capsule" "$host"
EOF
)
    bash "$vera_sh" ssh -- "$remote" < "$archive"
    ;;
  status)
    bash "$vera_sh" ssh -- '
      set -euo pipefail
      systemctl --user status vera-gemini.service --no-pager -n 10 || true
      echo "== socket =="
      ss -tlnp 2>/dev/null | grep ":1965 " || echo "not listening on :1965"
      echo "== capsule =="
      readlink -f "$HOME/public/vera-gemini" 2>/dev/null || echo "missing"
    '
    ;;
  down)
    bash "$vera_sh" ssh -- '
      set -euo pipefail
      systemctl --user disable --now vera-gemini.service 2>/dev/null || true
      echo "vera-gemini: stopped"
    '
    ;;
  *)
    usage
    exit 2
    ;;
esac
