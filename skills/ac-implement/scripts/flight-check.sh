#!/usr/bin/env bash
# flight-check.sh — compatibility shim for `ac flight` (claim-time premise pass & RED receipt).
#
# ASSURANCE
#   PROBE:      bash skills/ac-implement/scripts/flight-check.test.sh
#   SCHEDULE:   every ac2 worker claim (and again, before any fix, for a bead that delivers
#               its own harness); the harness runs on every scripts/run-all-proofs.sh
#               invocation, scheduled by CI's `proofs` job.
#   MODE:       blocking
#   ON-FAILURE: closed
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
exec python3 "$SCRIPT_DIR/../../_tools/ac" flight "$@"
