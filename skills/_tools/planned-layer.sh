#!/usr/bin/env bash
# planned-layer.sh — compatibility shim for `ac plan layer`.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
exec python3 "$HERE/ac" plan layer "$@"
