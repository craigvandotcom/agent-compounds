#!/usr/bin/env bash
# plan-approve.sh — compatibility shim for `ac plan approve|ready|check`.
set -u
command -v python3 >/dev/null 2>&1 || { printf 'NOT-GATED: python3 not on PATH — cannot compute a digest\n'; exit 2; }
case "${1:-}" in
  approve|ready|check) ;;
  '') printf 'NOT-GATED: a mode is required: approve | ready | check\n'; exit 2 ;;
  *)  printf "NOT-GATED: unknown mode '%s' — expected approve | ready | check\n" "$1"; exit 2 ;;
esac
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
exec python3 "$HERE/ac" plan "$@"
