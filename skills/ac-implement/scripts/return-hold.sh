#!/usr/bin/env bash
# return-hold.sh — the return path for a worker-held bead that needs a human
# decision (a prod-write authorization fork, or any hold the next worker must
# not claim through). A return that lives only in comment prose is invisible to
# every eligibility filter — the bead stays refined and claimable, and the next
# worker proceeds (bd-0yu7v: two prose returns, then a third worker ran
# --execute against prod). This script applies board state, never prose alone:
#
#   1. adds the `human-gate` label and atomically strips `refined` (pick.sh excludes human-gate beads: UN-claimable)
#   2. writes a `Gate-reason: <reason>` line atop the body — the docket reads the body,
#      never comments
#   3. releases the claim (status open, assignee "") so no worker holds it, and sets P1
#
# Idempotent: re-running skips the label when present and the marker when
# recorded. Reads and writes go through `$AC2_BR_CMD` (as pick.sh does) so the
# proof harness can stub the board.
#
# Usage:  return-hold.sh <id> --reason <reason> [--actor NAME]
# Exit:   0 the hold landed (or already held) · 1 a write failed, hold uncertain
# Env:    AC2_BR_CMD — the br binary (default: br)
#
#   PROBE:      bash skills/ac-implement/scripts/return-hold.test.sh
#   SCHEDULE:   worker §4 every authorization-fork return · run-all-proofs.sh
#   MODE:       blocking
#   ON-FAILURE: closed — a failed hold exits non-zero; the worker retains the
#               claim and hands back, never unclaims-and-leaves it claimable
#
set -uo pipefail

BR="${AC2_BR_CMD:-br}"
ID=""
REASON=""
ACTOR=""

while [ $# -gt 0 ]; do
  case $1 in
    --reason) REASON=${2-}; shift 2 ;;
    --actor) ACTOR=${2-}; shift 2 ;;
    --*) echo "return-hold.sh: unknown argument: $1" >&2; exit 1 ;;
    *) if [ -n "$ID" ]; then echo "return-hold.sh: unexpected argument: $1" >&2; exit 1; fi
       ID=$1; shift ;;
  esac
done

[ -n "$ID" ] || { echo "return-hold.sh: a bead id is required" >&2; exit 1; }
[ -n "$REASON" ] || { echo "return-hold.sh: --reason is required (e.g. authorization)" >&2; exit 1; }
[ -n "$ACTOR" ] || { echo "return-hold.sh: --actor is required" >&2; exit 1; }
case "${REASON%% *}" in
  fork|authorization|intent|action) ;;
  *) echo "return-hold.sh: --reason must start with fork|authorization|intent|action (beads-standards § Human-gate template)" >&2; exit 1 ;;
esac

export RUST_LOG=error

_HOLD_TOOLS_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../../_tools" && pwd)"
# shellcheck source=../../_tools/br-call.sh
. "$_HOLD_TOOLS_DIR/br-call.sh"

MARKER="Gate-reason: $REASON"

# 1 — label, skipped when already held. The board read routes through br_call:
# with --json a br failure is a VALID error envelope on stdout, so a raw read
# would convert a dead board into "no labels" and skip the hold (Check 36).
show_json=$(br_one show --json "$ID") \
  || { echo "return-hold.sh: could not read $ID — hold uncertain, claim retained" >&2; exit 1; }
labels=$(printf '%s' "$show_json" | jq -r '.labels // [] | .[]') \
  || { echo "return-hold.sh: could not parse $ID — hold uncertain, claim retained" >&2; exit 1; }
held=0
has_refined=0
while IFS= read -r lab; do
  [ "$lab" = "human-gate" ] && held=1
  [ "$lab" = "refined" ] && has_refined=1
done <<EOF
$labels
EOF
if [ "$held" -eq 0 ] || [ "$has_refined" -eq 1 ]; then
  RUST_LOG=error "$BR" update "$ID" --add-label human-gate --remove-label refined --actor "$ACTOR" >/dev/null \
    || { echo "return-hold.sh: could not label $ID human-gate — hold uncertain, claim retained" >&2; exit 1; }
fi

# 2 — marker line atop the body, skipped when a body line already starts with it.
body=$(printf '%s' "$show_json" | jq -r '.description // ""')
if ! printf '%s\n' "$body" | awk -v m="$MARKER" 'index($0, m) == 1 { f = 1 } END { exit !f }'; then
  _desc_tmp=$(mktemp) || { echo "return-hold.sh: mktemp failed — hold uncertain, claim retained" >&2; exit 1; }
  printf '%s — returned by %s\n%s\n' "$MARKER" "$ACTOR" "$body" >"$_desc_tmp"
  if ! RUST_LOG=error "$BR" update "$ID" --description-file "$_desc_tmp" --actor "$ACTOR" >/dev/null; then
    rm -f "$_desc_tmp"
    echo "return-hold.sh: could not record the marker on $ID — hold uncertain, claim retained" >&2
    exit 1
  fi
  rm -f "$_desc_tmp"
fi

# 3 — release the claim and set P1, on every run: a hold is a human's card, and a re-hold must
# not leave it at the priority the bead had. The label (step 1) is the exclusion; an unclaim
# failure leaves the bead held-but-claimed, so it still fails loud, never silent.
RUST_LOG=error "$BR" update "$ID" --status open --assignee "" --priority 1 --actor "$ACTOR" >/dev/null \
  || { echo "return-hold.sh: hold applied but the claim could not be released — retry, never leave silently" >&2; exit 1; }

echo "return-hold: $ID held (human-gate + '$MARKER'), claim released"
