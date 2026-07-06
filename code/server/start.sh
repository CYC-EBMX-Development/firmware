#!/bin/bash
# Build and run the firmware management backend.
#
# The server reads/writes the repo's test/cyc directory. Since the code now
# lives under code/server, point FW_REPO_ROOT at the actual repo root (two
# levels up) so the default test/cyc target resolves correctly.
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

cd "$SCRIPT_DIR"
# Allow local operators to override runtime settings without editing the file.
: "${FW_ADDR:=:8080}"
: "${FW_REPO_ROOT:=$REPO_ROOT}"
: "${FW_TARGET_DIR:=test/cyc}"
: "${FW_USERNAME:=admin}"
: "${FW_PASSWORD:=123456}"
: "${FW_AUTH_SECRET:=12345678}"
# Optional for /api/publish. Keep empty by default; do not hardcode secrets.
: "${FW_GIT_TOKEN:=}"
: "${FW_DEFAULT_BRANCH:=dev}"

# CGO_ENABLED=0 avoids a local linker crash (dyld: missing LC_UUID).
CGO_ENABLED=0 go build -o fwserver .
FW_ADDR="$FW_ADDR" \
  FW_REPO_ROOT="$FW_REPO_ROOT" \
  FW_TARGET_DIR="$FW_TARGET_DIR" \
  FW_USERNAME="$FW_USERNAME" \
  FW_PASSWORD="$FW_PASSWORD" \
  FW_AUTH_SECRET="$FW_AUTH_SECRET" \
  FW_GIT_TOKEN="$FW_GIT_TOKEN" \
  FW_DEFAULT_BRANCH="$FW_DEFAULT_BRANCH" \
  exec ./fwserver