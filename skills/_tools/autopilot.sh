#!/usr/bin/env bash
# autopilot.sh — compatibility shim for `ac autopilot`.
#
# ASSURANCE
#   PROBE:      bash skills/_tools/autopilot.test.sh
#   SCHEDULE:   every unattended pick, commit-lane check and gate
#   MODE:       blocking
#   ON-FAILURE: closed
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
exec python3 "$HERE/ac" autopilot "$@"
