#!/usr/bin/env bash
# ledger-sync.sh — compatibility shim for `ac ledger`.
#
# ASSURANCE
#   PROBE:      bash skills/_tools/ledger-sync.test.sh
#   SCHEDULE:   run-all-proofs.sh · coordinator / session ledger flush
#   MODE:       blocking
#   ON-FAILURE: closed
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)"
exec python3 "$SCRIPT_DIR/ac" ledger "$@"
