#!/usr/bin/env bash
# push.sh — compatibility shim for `ac push`.
#
# ASSURANCE
#   PROBE:      bash skills/ac-pipeline/scripts/push.test.sh
#   SCHEDULE:   batch push · pre-push hook (--check-only) · run-all-proofs.sh
#   MODE:       blocking
#   ON-FAILURE: closed
set -euo pipefail
_TOOLS_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../../_tools" && pwd -P)"
exec python3 "$_TOOLS_DIR/ac" push "$@"
