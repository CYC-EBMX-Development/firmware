#!/bin/bash
set -euo pipefail

# Stop services started by start-prod.sh.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${FW_RUNTIME_DIR:=$SCRIPT_DIR/.runtime}"

SERVER_PID_FILE="$FW_RUNTIME_DIR/server.pid"
WEB_PID_FILE="$FW_RUNTIME_DIR/web.pid"

pid_is_running() {
  local pid="$1"
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null
}

stop_pid() {
  local name="$1"
  local pid_file="$2"

  if [[ ! -f "$pid_file" ]]; then
    echo "$name is not running."
    return
  fi

  local pid
  pid="$(cat "$pid_file")"
  if ! pid_is_running "$pid"; then
    echo "$name PID file was stale; removing it."
    rm -f "$pid_file"
    return
  fi

  echo "Stopping $name (PID $pid)..."
  kill "$pid"

  for _ in $(seq 1 15); do
    if ! pid_is_running "$pid"; then
      rm -f "$pid_file"
      echo "$name stopped."
      return
    fi
    sleep 1
  done

  echo "$name did not stop after 15 seconds; forcing stop."
  kill -9 "$pid"
  rm -f "$pid_file"
  echo "$name stopped."
}

stop_pid "Frontend" "$WEB_PID_FILE"
stop_pid "Backend" "$SERVER_PID_FILE"
