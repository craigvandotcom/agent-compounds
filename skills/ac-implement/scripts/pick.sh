#!/usr/bin/env bash
# pick.sh — compatibility shim for `ac pick`.
#
#   PROBE:      bash skills/ac-implement/scripts/pick.test.sh — stub br, filter/order/gate/fail cases
#   SCHEDULE:   worker §1 every iteration · conductor Phase 0 (--count) · run-all-proofs.sh
#   MODE:       blocking
#   ON-FAILURE: closed — a failed read exits 2 NOT-GATED, never DRY and never a pick
set -euo pipefail
_TOOLS_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../../_tools" && pwd -P)"
exec python3 "$_TOOLS_DIR/ac" pick "$@"
