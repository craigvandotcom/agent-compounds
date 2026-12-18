#!/usr/bin/env bash
# plan-deliver.sh — compatibility shim for `ac plan deliver`.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
exec python3 "$HERE/ac" plan deliver "$@"
