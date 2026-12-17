#!/usr/bin/env bash
# chore-land.sh — compatibility shim for `ac chore land`.
#
# ASSURANCE
#   PROBE:      bash skills/_tools/chore-land.test.sh
#   SCHEDULE:   ac-align · ac-tidy · ac-triage · run-all-proofs.sh
#   MODE:       blocking
#   ON-FAILURE: closed
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)"
exec python3 "$SCRIPT_DIR/ac" chore land "$@"
