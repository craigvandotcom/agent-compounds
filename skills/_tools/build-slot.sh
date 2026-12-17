#!/usr/bin/env bash
# build-slot.sh — compatibility shim for `ac build`.
#
# ASSURANCE
#   PROBE:      bash skills/_tools/build-slot.test.sh
#   SCHEDULE:   run-all-proofs.sh · concurrent build/test lanes
#   MODE:       blocking
#   ON-FAILURE: closed
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)"
exec python3 "$SCRIPT_DIR/ac" build "$@"
