#!/bin/bash
set -euo pipefail

# One-command production-like launcher for the firmware management platform.
# Builds the Go backend and Vue frontend, then runs both in the background.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

: "${FW_RUNTIME_DIR:=$SCRIPT_DIR/.runtime}"
: "${HOST:=0.0.0.0}"
: "${PORT:=4173}"
: "${FW_ADDR:=:8080}"
: "${FW_REPO_ROOT:=$REPO_ROOT}"
: "${FW_TARGET_DIR:=cyc}"
: "${FW_USERNAME:=admin}"
: "${FW_PASSWORD:=123456}"
: "${FW_AUTH_SECRET:=12345678}"
: "${FW_GIT_TOKEN:?FW_GIT_TOKEN is required}"
: "${FW_DEFAULT_BRANCH:=test}"

SERVER_PID_FILE="$FW_RUNTIME_DIR/server.pid"
WEB_PID_FILE="$FW_RUNTIME_DIR/web.pid"
LOG_DIR="$FW_RUNTIME_DIR/logs"
SERVER_LOG="$LOG_DIR/server.log"
WEB_LOG="$LOG_DIR/web.log"

pid_is_running() {
  local pid="$1"
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null
}

ensure_not_running() {
  local name="$1"
  local pid_file="$2"

  if [[ ! -f "$pid_file" ]]; then
    return
  fi

  local pid
  pid="$(cat "$pid_file")"
  if pid_is_running "$pid"; then
    echo "$name is already running with PID $pid. Run ./stop.sh first." >&2
    exit 1
  fi

  rm -f "$pid_file"
}

server_url_from_addr() {
  local addr="$1"
  case "$addr" in
    :*) echo "http://127.0.0.1${addr}" ;;
    0.0.0.0:*) echo "http://127.0.0.1:${addr##*:}" ;;
    \[::\]:*) echo "http://127.0.0.1:${addr##*:}" ;;
    http://*|https://*) echo "$addr" ;;
    *) echo "http://$addr" ;;
  esac
}

web_url_from_host_port() {
  local host="$1"
  local port="$2"
  if [[ "$host" == "0.0.0.0" || "$host" == "::" ]]; then
    host="127.0.0.1"
  fi
  echo "http://$host:$port"
}

# lan_ip prints the machine's primary LAN IPv4 address, or empty if none found.
lan_ip() {
  local ip=""
  if command -v ipconfig >/dev/null 2>&1; then
    for iface in en0 en1 en2; do
      ip="$(ipconfig getifaddr "$iface" 2>/dev/null || true)"
      [[ -n "$ip" ]] && break
    done
  fi
  if [[ -z "$ip" ]] && command -v hostname >/dev/null 2>&1; then
    ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  fi
  echo "$ip"
}

wait_for_http() {
  local name="$1"
  local url="$2"
  local log_file="$3"

  for _ in $(seq 1 30); do
    local status
    status="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 2 "$url" 2>/dev/null || true)"
    if [[ "$status" != "000" ]]; then
      return
    fi
    sleep 1
  done

  echo "$name did not become reachable at $url. Last log lines:" >&2
  tail -n 80 "$log_file" >&2 || true
  exit 1
}

mkdir -p "$LOG_DIR"
ensure_not_running "Backend" "$SERVER_PID_FILE"
ensure_not_running "Frontend" "$WEB_PID_FILE"

echo "Building backend..."
(
  cd "$SCRIPT_DIR/server"
  CGO_ENABLED=0 go build -o fwserver .
)

echo "Installing frontend dependencies and building dist..."
(
  cd "$SCRIPT_DIR/web"
  npm install
  npm run build
)

SERVER_URL="$(server_url_from_addr "$FW_ADDR")"
WEB_URL="$(web_url_from_host_port "$HOST" "$PORT")"

cleanup_on_failure() {
  local status=$?
  if [[ "$status" -ne 0 ]]; then
    "$SCRIPT_DIR/stop.sh" >/dev/null 2>&1 || true
  fi
  exit "$status"
}
trap cleanup_on_failure EXIT

echo "Starting backend at $SERVER_URL ..."
(
  cd "$SCRIPT_DIR/server"
  exec env \
    FW_ADDR="$FW_ADDR" \
    FW_REPO_ROOT="$FW_REPO_ROOT" \
    FW_TARGET_DIR="$FW_TARGET_DIR" \
    FW_USERNAME="$FW_USERNAME" \
    FW_PASSWORD="$FW_PASSWORD" \
    FW_AUTH_SECRET="$FW_AUTH_SECRET" \
    FW_GIT_TOKEN="$FW_GIT_TOKEN" \
    FW_DEFAULT_BRANCH="$FW_DEFAULT_BRANCH" \
    ./fwserver
) >"$SERVER_LOG" 2>&1 &
echo "$!" > "$SERVER_PID_FILE"

wait_for_http "Backend" "$SERVER_URL/api/login" "$SERVER_LOG"

echo "Starting frontend at $WEB_URL ..."
(
  cd "$SCRIPT_DIR/web"
  exec env VITE_API_TARGET="$SERVER_URL" "$SCRIPT_DIR/web/node_modules/.bin/vite" preview --host "$HOST" --port "$PORT" --strictPort
) >"$WEB_LOG" 2>&1 &
echo "$!" > "$WEB_PID_FILE"

wait_for_http "Frontend" "$WEB_URL" "$WEB_LOG"

trap - EXIT

LAN_HINT=""
if [[ "$HOST" == "0.0.0.0" || "$HOST" == "::" ]]; then
  LAN_ADDR="$(lan_ip)"
  if [[ -n "$LAN_ADDR" ]]; then
    LAN_HINT="
LAN access (share with colleagues on the same network):
  http://$LAN_ADDR:$PORT"
  fi
fi

cat <<EOF
Firmware management platform is running.

Frontend: $WEB_URL
Backend:  $SERVER_URL
$LAN_HINT

Logs:
  Backend:  $SERVER_LOG
  Frontend: $WEB_LOG

Stop:
  $SCRIPT_DIR/stop.sh
EOF
