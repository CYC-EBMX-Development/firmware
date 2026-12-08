#!/bin/bash
set -euo pipefail

if [[ -z ${MACOS_SIGNING_SHA1:-} ]]; then
  printf 'Error: Set MACOS_SIGNING_SHA1 to the 40-character Developer ID Application fingerprint.\n' >&2
  exit 1
fi

exec /bin/bash "$(dirname "${BASH_SOURCE[0]}")/macos/package.sh" \
  "$MACOS_SIGNING_SHA1" "${MACOS_NOTARY_PROFILE:-firmware-tool-notary}" "$@"
