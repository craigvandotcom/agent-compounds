#!/usr/bin/env bash
# stamp-refined.sh — compatibility shim for `ac bead stamp` (bash + zsh, sourced or executed).
if [ -n "${ZSH_VERSION:-}" ]; then
  _STAMP_REFINED_SELF="$0"
else
  _STAMP_REFINED_SELF="${BASH_SOURCE[0]}"
fi
_STAMP_REFINED_DIR="$(cd "$(dirname "$_STAMP_REFINED_SELF")" && pwd)"
BEAD_PY_TOOL="${BEAD_PY_TOOL:-$_STAMP_REFINED_DIR/bead.py}"
BEAD_PY_CHECK_TOOL="${BEAD_PY_CHECK_TOOL:-$BEAD_PY_TOOL}"
BEAD_PY_CHECK_TIMEOUT="${BEAD_PY_CHECK_TIMEOUT:-600}"

stamp_refined() {
  local id="${1:-}" path_label="${2:-${REFINE_PATH:-refine-full}}"
  BEAD_PY_TOOL="$BEAD_PY_TOOL" \
  BEAD_PY_CHECK_TOOL="$BEAD_PY_CHECK_TOOL" \
  BEAD_PY_CHECK_TIMEOUT="$BEAD_PY_CHECK_TIMEOUT" \
  python3 "$_STAMP_REFINED_DIR/ac" bead stamp "$id" --path-label "$path_label"
}

_STAMP_REFINED_DIRECT=0
if [ -n "${ZSH_VERSION:-}" ]; then
  [ "${zsh_eval_context[-1]-}" = toplevel ] && _STAMP_REFINED_DIRECT=1
else
  [ "${BASH_SOURCE[0]-}" = "${0}" ] && _STAMP_REFINED_DIRECT=1
fi

if [ "$_STAMP_REFINED_DIRECT" = 1 ]; then
  BEAD_PY_TOOL="$BEAD_PY_TOOL" \
  BEAD_PY_CHECK_TOOL="$BEAD_PY_CHECK_TOOL" \
  BEAD_PY_CHECK_TIMEOUT="$BEAD_PY_CHECK_TIMEOUT" \
  exec python3 "$_STAMP_REFINED_DIR/ac" bead stamp "$@"
fi
