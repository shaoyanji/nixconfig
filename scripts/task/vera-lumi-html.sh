#!/usr/bin/env bash
# vera-lumi-html.sh — evaluate or build lumi's HTML experiment site on vera.
# The source archive deliberately excludes modules/secrets: the site must build
# from the bare public tree, and vera's copy must not become a secrets mirror.
set -euo pipefail

self=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo_root=$(cd -- "$self/../.." && pwd -P)
vera_sh="$self/vera.sh"
mode=${1:-}
attr=${VERA_LUMI_HTML_ATTR:-".#legacyPackages.x86_64-linux.sites.lumi-html-experiments"}
min_mib=${VERA_LUMI_HTML_MIN_MIB:-1024}

usage() {
  cat >&2 <<'USAGE'
usage: vera-lumi-html.sh eval|build [flake-attr]

Copies the working tree to vera without .git, build outputs or modules/secrets,
then evaluates or builds the flake attribute there. The remote source is a
mktemp directory removed by the same invocation.
USAGE
}

[ "$mode" = eval ] || [ "$mode" = build ] || { usage; exit 2; }
[ $# -le 1 ] || attr=$2

attr_q=$(printf '%q' "$attr")
prelude='export PATH="$HOME/.nix-profile/bin:/nix/var/nix/profiles/default/bin:$PATH"'
guard='avail=$(df -Pm / | awk '"'"'NR==2{print $4}'"'"'); [ "${avail:-0}" -ge '"$min_mib"' ] || { echo "vera-lumi-html: ${avail} MiB free on /, need '"$min_mib"' — task vera:gc" >&2; exit 9; }'

if [ "$mode" = eval ]; then
  action="nix --accept-flake-config eval --raw $attr_q"
else
  action="nix --accept-flake-config build $attr_q --no-link --print-out-paths"
fi

archive=$(mktemp /tmp/nixconfig-lumi-html.XXXXXX.tar.gz)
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

remote="$guard; $prelude; d=\$(mktemp -d /tmp/lumi-html.XXXXXX); cd \"\$d\"; tar -xzf -; echo vera-src=\$d; rc=0; $action || rc=\$?; cd /; rm -rf \"\$d\"; exit \$rc"
bash "$vera_sh" ssh -- "$remote" < "$archive"
