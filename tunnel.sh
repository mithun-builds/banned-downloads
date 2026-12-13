#!/usr/bin/env bash
#
# tunnel.sh — run Banned Downloads locally and expose it on a free, public
# Cloudflare quick-tunnel URL, protected by a token.
#
#   ./tunnel.sh
#
# It generates a random token (unless BANNED_TOKEN is already set), starts the
# app on 127.0.0.1, opens a https://<random>.trycloudflare.com tunnel to it,
# and prints the public link with the token baked in. Ctrl+C stops both.
#
# Needs cloudflared:  brew install cloudflared
#
set -euo pipefail

cd "$(dirname "$0")"

PORT="${PORT:-5000}"
PY="./venv/bin/python"
[ -x "$PY" ] || PY="python3"

if ! command -v cloudflared >/dev/null 2>&1; then
  echo "cloudflared is not installed. Install it first:"
  echo "    brew install cloudflared"
  echo "  (other platforms: https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/)"
  exit 1
fi

# Token: reuse an existing one from the environment, otherwise mint a fresh one.
if [ -z "${BANNED_TOKEN:-}" ]; then
  BANNED_TOKEN="$("$PY" -c 'import secrets; print(secrets.token_urlsafe(16))')"
fi
export BANNED_TOKEN
export HOST=127.0.0.1
export PORT

LOG_DIR="$(mktemp -d)"
APP_LOG="$LOG_DIR/app.log"
CF_LOG="$LOG_DIR/cloudflared.log"
APP_PID=""
CF_PID=""

cleanup() {
  echo ""
  echo "Shutting down the app and tunnel…"
  [ -n "$CF_PID" ] && kill "$CF_PID" 2>/dev/null || true
  [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

# Start the app.
echo "Starting Banned Downloads on http://127.0.0.1:$PORT …"
"$PY" app.py >"$APP_LOG" 2>&1 &
APP_PID=$!

for _ in $(seq 1 30); do
  if curl -s -o /dev/null "http://127.0.0.1:$PORT/"; then break; fi
  if ! kill -0 "$APP_PID" 2>/dev/null; then
    echo "The app failed to start:"; echo "---"; cat "$APP_LOG"; exit 1
  fi
  sleep 0.5
done

# Open the public tunnel.
echo "Opening a free public Cloudflare tunnel…"
cloudflared tunnel --url "http://localhost:$PORT" >"$CF_LOG" 2>&1 &
CF_PID=$!

PUBLIC_URL=""
for _ in $(seq 1 40); do
  PUBLIC_URL="$(grep -Eo 'https://[a-z0-9-]+\.trycloudflare\.com' "$CF_LOG" | head -1 || true)"
  [ -n "$PUBLIC_URL" ] && break
  if ! kill -0 "$CF_PID" 2>/dev/null; then
    echo "cloudflared exited early:"; echo "---"; cat "$CF_LOG"; exit 1
  fi
  sleep 0.5
done

if [ -z "$PUBLIC_URL" ]; then
  echo "Couldn't detect the tunnel URL. cloudflared log:"; echo "---"; cat "$CF_LOG"; exit 1
fi

FULL_URL="$PUBLIC_URL/?token=$BANNED_TOKEN"
echo ""
echo "============================================================"
echo "  Banned Downloads is live and PUBLIC at:"
echo ""
echo "    $FULL_URL"
echo ""
echo "  Share the WHOLE link — the ?token=… part is the password."
echo "  Downloads run on THIS machine, so keep it awake."
echo "  Keep this terminal open; press Ctrl+C to stop everything."
echo "============================================================"
echo ""

# Stay alive until the tunnel dies or the user quits.
wait "$CF_PID"
