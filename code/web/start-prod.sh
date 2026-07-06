#!/bin/bash
set -e

# Production-like mode for local deployment:
# 1) install deps
# 2) build dist/
# 3) serve the built assets with Vite preview
#
# Override if needed:
#   HOST=127.0.0.1 PORT=4173 ./start-prod.sh

: "${HOST:=0.0.0.0}"
: "${PORT:=4173}"

npm install
npm run build
npm run preview -- --host "$HOST" --port "$PORT" --strictPort
