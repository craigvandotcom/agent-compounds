#!/usr/bin/env bash
# return-hold.sh — compatibility shim for `ac hold`.
#
#   PROBE:      bash skills/ac-implement/scripts/return-hold.test.sh
#   SCHEDULE:   worker §4 every authorization-fork return · run-all-proofs.sh
#   MODE:       blocking
#   ON-FAILURE: closed
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)"
exec python3 "$SCRIPT_DIR/../../_tools/ac" hold "$@"
