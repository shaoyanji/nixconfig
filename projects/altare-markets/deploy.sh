#!/usr/bin/env bash
# Deploy Altare Markets to a remote container and start it (read-only on its data dir).
set -euo pipefail
REMOTE="${REMOTE:-root@nl-ams04.altare.global}"
PORT="${PORT:-8765}"
SSH_PORT="${SSH_PORT:-27201}"
DATA_DIR="${DATA_DIR:-/root/work/stocks/data}"
REMOTE_DIR="${REMOTE_DIR:-/opt/altare-markets}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SSH_OPTS=(-p "$SSH_PORT" -o BatchMode=yes -o StrictHostKeyChecking=accept-new)

echo "== deploy -> $REMOTE:$REMOTE_DIR  (port $PORT, data-dir $DATA_DIR) =="
ssh "${SSH_OPTS[@]}" "$REMOTE" "mkdir -p '$REMOTE_DIR'"
scp -P "$SSH_PORT" -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
    "$HERE/app.py" "$REMOTE:$REMOTE_DIR/app.py"
ssh "${SSH_OPTS[@]}" "$REMOTE" \
  "pkill -f '$REMOTE_DIR/app.py --port $PORT' 2>/dev/null || true; \
   cd '$REMOTE_DIR' && setsid nohup python3 app.py --port $PORT --data-dir '$DATA_DIR' \
   >/tmp/altare-markets.log 2>&1 < /dev/null &"
sleep 2
echo "started. verify:"
echo "  ssh -p $SSH_PORT $REMOTE 'curl -sS localhost:$PORT/healthz'"
echo "  ssh -p $SSH_PORT $REMOTE 'curl -sS localhost:$PORT/api/data | head -c 400'; echo"