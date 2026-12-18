#!/usr/bin/env bash
# close-gate.sh — compatibility shim for `ac close` (temporal causal-necessity close gate).
#
# ASSURANCE
#   PROBE:      bash skills/ac-implement/scripts/close-gate.test.sh
#   SCHEDULE:   every ac2 worker close; the harness runs on every
#               scripts/run-all-proofs.sh invocation, scheduled by CI's `proofs` job.
#   MODE:       blocking
#   ON-FAILURE: closed
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
export AC2_CLOSE_SCRIPT_DIR="$SCRIPT_DIR"
exec python3 "$SCRIPT_DIR/../../_tools/ac" close "$@"
