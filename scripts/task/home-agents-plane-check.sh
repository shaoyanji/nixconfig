#!/usr/bin/env bash
# The live ~/AGENTS.md must be the flake's store artifact, not a hand edit.
#
# `lib/home-agents.nix` builds one `builtins.toFile` per host (preamble +
# compiled host card + persona) and `modules/user/ai/home-agents.nix` links it
# into $HOME at activation. So only two shapes are correct: a symlink into
# /nix/store naming that artifact, or no file at all (no host serves the
# module). A regular file here is hand-made: it shadows the generated text and
# drifts from inventory.toml silently, because nothing reads the copy.
#
# Exit: 0 declared artifact or absent, 1 hand-made or stale, 2 the declaration
# cannot be read (no nix, no host) — never 0 on a read failure.
set -uo pipefail

plane="${PLANE:-$HOME/AGENTS.md}"
host="${HOST:-$(hostname 2>/dev/null || true)}"
host="${host%%.*}"
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

if [ ! -e "$plane" ] && [ ! -L "$plane" ]; then
  echo "ok   live plane absent (no host serves the module)"
  exit 0
fi

if [ -n "${DECLARED:-}" ]; then
  declared="$DECLARED"
else
  if [ -z "$host" ]; then
    echo "FAIL live plane: no hostname, so .#homeAgents.<host> cannot be declared" >&2
    exit 2
  fi
  declared="$(cd "$repo" && nix eval --raw ".#homeAgents.$host" 2>/dev/null)"
  if [ -z "$declared" ]; then
    echo "FAIL live plane: .#homeAgents.$host does not resolve" >&2
    exit 2
  fi
fi

if [ ! -L "$plane" ]; then
  echo "FAIL live plane: $plane is hand-made (a regular file, not the store link)" >&2
  exit 1
fi

target="$(readlink "$plane")"
case "$target" in
  /nix/store/*) ;;
  *)
    echo "FAIL live plane: the symlink does not point into /nix/store ($target)" >&2
    exit 1
    ;;
esac

# home.file links $HOME/AGENTS.md into its own -home-manager-files store dir,
# whose AGENTS.md is the second hop to the artifact; follow one store hop.
if [ -L "$target" ]; then
  target="$(readlink "$target")"
fi

if [ "$target" != "$declared" ]; then
  echo "FAIL live plane: points at $target, the flake declares $declared" >&2
  exit 1
fi

echo "ok   live plane is the declared artifact ($target)"
