#!/usr/bin/env bash
# plan-coverage.sh — compatibility shim for `ac plan coverage`.
#
# ASSURANCE (ac-pipeline/references/assurance-declarations.md § The four fields):
#   PROBE:      skills/_tools/plan-coverage.test.sh — both polarities
#   SCHEDULE:   every ac-beadify compile, before plan retirement (SKILL.md step 7);
#               every plan-deliver.sh stamp (the backstop); and on every CI run via
#               scripts/run-all-proofs.sh
#   MODE:       blocking
#   ON-FAILURE: closed   (an unreadable board or a plan with no Done when is a refusal)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
exec python3 "$HERE/ac" plan coverage "$@"
