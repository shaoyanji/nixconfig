#!/usr/bin/env bash
# Install the A2A worker on a host that is not flake-managed (hoody).
#
# Run it ON the host as root, from a nixconfig checkout, or through
# `task hoody:ssh -- ...` after copying the checkout:
#   bash scripts/a2a-worker/install.sh [--files-only]
#
# It installs: the worker and its helpers under /opt/a2a-worker, the xs poster
# (xs-turn-post.sh, xs-turn.jq, lib/paths.sh) under /opt/a2a-worker/xs, a
# non-root user `a2a` (home /var/lib/a2a-worker), the unit
# /etc/systemd/system/a2a-worker.service and /etc/a2a-worker/env.example with
# placeholders only. It never writes /etc/a2a-worker/env, never starts the unit:
# the operator writes the tokens (mode 0600, owner root) and then
#   systemctl daemon-reload && systemctl enable --now a2a-worker
#
# Prerequisites it checks and does not install: tmux git python3 jq curl, and
# `freebuff` for the user a2a (A2A_WORKER_AGENT_CMD can name another agent).
# UNVERIFIED on hoody: systemd as init, the tailnet address answering on the
# port, and the Hoody firewall letting tailnet traffic reach it. Measure with
# `task agents:a2a:probe PEER=hoody-twin` from a fleet host after starting.
#
# Env: A2A_INSTALL_PREFIX (default /opt/a2a-worker), A2A_INSTALL_UNIT_DIR
# (default /etc/systemd/system), A2A_INSTALL_ETC (default /etc/a2a-worker).
# --files-only skips useradd, chown and the tool checks (tests, staging).
# Exit: 0 installed · 1 a prerequisite or step failed · 2 bad usage
set -euo pipefail

here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
root=$(CDPATH='' cd -- "$here/../.." && pwd)
prefix=${A2A_INSTALL_PREFIX:-/opt/a2a-worker}
unit_dir=${A2A_INSTALL_UNIT_DIR:-/etc/systemd/system}
etc=${A2A_INSTALL_ETC:-/etc/a2a-worker}
files_only=0

case "${1:-}" in
'') ;;
--files-only) files_only=1 ;;
*)
  printf 'install: usage: install.sh [--files-only]\n' >&2
  exit 2
  ;;
esac

if [ "$files_only" = 0 ]; then
  [ "$(id -u)" = 0 ] || { printf 'install: run as root\n' >&2; exit 1; }
  for tool in tmux git python3 jq curl; do
    command -v "$tool" >/dev/null || { printf 'install: missing prerequisite: %s\n' "$tool" >&2; exit 1; }
  done
  command -v freebuff >/dev/null || printf 'install: note: freebuff is not on PATH; install it for user a2a or set A2A_WORKER_AGENT_CMD\n' >&2
  id a2a >/dev/null 2>&1 || useradd --system --create-home --home-dir /var/lib/a2a-worker --shell /bin/bash a2a
fi

install -d -m 0755 "$prefix" "$prefix/xs/scripts/task/lib" "$etc" "$unit_dir"
install -m 0644 "$here/a2a_worker.py" "$prefix/a2a_worker.py"
install -m 0755 "$here/launch.sh" "$here/report.sh" "$prefix/"
install -m 0644 "$root/scripts/task/xs-turn-post.sh" "$prefix/xs/scripts/task/xs-turn-post.sh"
install -m 0644 "$root/scripts/task/xs-turn.jq" "$prefix/xs/scripts/task/xs-turn.jq"
install -m 0644 "$root/scripts/task/lib/paths.sh" "$prefix/xs/scripts/task/lib/paths.sh"
printf '#!/bin/sh\nexec bash %s/xs/scripts/task/xs-turn-post.sh\n' "$prefix" >"$prefix/xs-post"
chmod 0755 "$prefix/xs-post"

cat >"$etc/env.example" <<'ENV'
# Copy to /etc/a2a-worker/env (root:root, mode 0600) and fill in. No values are shipped.
# Bearer tokens peers must present, name:token comma separated.
A2A_WORKER_TOKENS=
# The worker's own xs turn token (turns it posts and the agent's report helper posts).
AGENT_TURNS_TOKEN=
# Repos a task may name, name=/absolute/path comma separated. Add each path to ReadWritePaths as -/path.
A2A_WORKER_REPOS=
# Optional: restrict lanes, override the agent command words.
#A2A_WORKER_LANES=
#A2A_WORKER_AGENT_CMD=
ENV
chmod 0644 "$etc/env.example"

cat >"$unit_dir/a2a-worker.service" <<UNIT
[Unit]
Description=A2A coding-handoff worker
After=network-online.target
Wants=network-online.target

[Service]
User=a2a
Group=a2a
EnvironmentFile=$etc/env
Environment=A2A_HOST=100.103.100.122
Environment=A2A_PORT=9900
Environment=A2A_PUBLIC_URL=http://100.103.100.122:9900
Environment=A2A_AGENT_NAME=hoody-twin
Environment=A2A_WORKER_STATE=/var/lib/a2a-worker/state
Environment=A2A_WORKER_XS_CMD=$prefix/xs-post
Environment=TMUX_TMPDIR=/var/lib/a2a-worker/tmux
ExecStartPre=/usr/bin/install -d -m 0700 /var/lib/a2a-worker/tmux
ExecStart=/usr/bin/python3 $prefix/a2a_worker.py
Restart=on-failure
RestartSec=5
KillMode=process
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ReadWritePaths=-/var/lib/a2a-worker

[Install]
WantedBy=multi-user.target
UNIT
chmod 0644 "$unit_dir/a2a-worker.service"

if [ "$files_only" = 0 ]; then
  install -d -m 0700 -o a2a -g a2a /var/lib/a2a-worker/state /var/lib/a2a-worker/tmux
fi
printf 'install: done. Next: write %s/env, add repo paths to ReadWritePaths (with a - prefix), then systemctl daemon-reload && systemctl enable --now a2a-worker\n' "$etc"
