#!/usr/bin/env bash
# Stop the Altare Markets service on a remote container (if running).
set -euo pipefail
REMOTE="${REMOTE:-root@nl-ams04.altare.global}"
PORT="${PORT:-8765}"
SSH_PORT="${SSH_PORT:-27201}"
REMOTE_DIR="${REMOTE_DIR:-/opt/altare-markets}"
ssh -p "$SSH_PORT" -o BatchMode=yes -o StrictHostKeyChecking=accept-new "$REMOTE" \
  "pkill -f '$REMOTE_DIR/app.py --port $PORT' 2>/dev/null || true; echo stopped"