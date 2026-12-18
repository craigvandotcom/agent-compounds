#!/usr/bin/env bash
# require-minted-actor.sh — compatibility shim for `ac minted`.
#
#   PROBE: bash skills/ac-implement/scripts/require-minted-actor.test.sh
#   SCHEDULE: worker §2, before br update --claim
#   MODE: blocking
#   ON-FAILURE: closed — exit 1, receipt on disk, no claim
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
exec python3 "$SCRIPT_DIR/../../_tools/ac" minted "$@"
