#!/usr/bin/env bash
# trunk.sh — compatibility shim for `ac trunk`.
#
# ASSURANCE
#   PROBE:      bash skills/_tools/trunk.test.sh
#   SCHEDULE:   every ship path and branch guard
#   MODE:       blocking
#   ON-FAILURE: closed
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)"
exec python3 "$SCRIPT_DIR/ac" trunk "$@"
