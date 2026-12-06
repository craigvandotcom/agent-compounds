#!/usr/bin/env sh
# dcg-fail-closed — wrapper enforcing ruling ac-dcg-fails-closed-u7hj (maintainer ruling, 2026-09-02):
# dcg guards irreversible actions, so when dcg cannot render a decision — crash, missing
# binary, non-JSON output — the wrapper BLOCKS. A broken destructive-command guard stops
# the line; it does not wave commands through at the moment the environment is broken
# enough to have crashed the guard. dcg's own decisions (exit 0) pass through untouched.
# It writes no file: a full /tmp must not block every command.
# Canon: engine/hooks.wiring.json + ac-pipeline/references/assurance-declarations.md.
set -u
DCG="${DCG_UNDER_TEST:-$HOME/.local/bin/dcg}"
if [ ! -x "$DCG" ]; then
  echo "dcg-fail-closed: dcg missing or not executable at $DCG — BLOCKED (fail-closed)" >&2
  exit 2
fi
if ! command -v jq >/dev/null 2>&1; then
  echo "dcg-fail-closed: jq not found on PATH — BLOCKED (fail-closed)" >&2
  exit 2
fi
OUT="$("$DCG" "$@")"
RC=$?
if [ "$RC" -eq 0 ] && { [ -z "$OUT" ] || printf '%s' "$OUT" | jq -e . >/dev/null 2>&1; }; then
  printf '%s' "$OUT"
  exit 0
fi
SNIP="$(printf '%s' "$OUT" | tr '\r\n' ' ' | cut -c1-160)"
if [ -n "$SNIP" ]; then
  echo "dcg-fail-closed: dcg exited ${RC:-0} without a parseable decision (output: ${SNIP}) — BLOCKED (fail-closed ruling ac-dcg-fails-closed-u7hj)" >&2
else
  echo "dcg-fail-closed: dcg exited ${RC:-0} without a parseable decision — BLOCKED (fail-closed ruling ac-dcg-fails-closed-u7hj)" >&2
fi
exit 2
