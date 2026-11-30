#!/usr/bin/env bash
# stamp-refined.test.sh — the prod-write and Delivers legs at their integration seam.
#
# touchers is stubbed PASS so every verdict below belongs to the two new legs.
# The mocked board mutates labels, which makes the downgrade and read-back behaviour real.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STAMP="$DIR/stamp-refined.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
MOCK="$WORK/bin"
mkdir -p "$MOCK"
BOARD="$WORK/beads.json"
BR_LOG="$WORK/br.log"
export BR_LOG BOARD

cat >"$MOCK/br" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$BR_LOG"
case "${1:-}" in
  show)
    id="${3:-}"
    jq --arg id "$id" '[.[] | select(.id == $id)]' "$BOARD"
    ;;
  label)
    op="${2:-}"; id="${3:-}"; name="${4:-}"
    tmp=$(mktemp)
    jq --arg id "$id" --arg name "$name" --arg op "$op" '
      [.[] | if .id == $id then
        if $op == "add" then .labels = ((.labels // []) + [$name] | unique)
        else .labels = ((.labels // []) - [$name]) end
      else . end]' "$BOARD" >"$tmp" && mv "$tmp" "$BOARD"
    ;;
esac
exit 0
EOF
chmod +x "$MOCK/br"

cat >"$WORK/touchers-pass.sh" <<'EOF'
#!/usr/bin/env bash
touchers_check() { printf 'touchers: OK test stub\n'; return 0; }
EOF

# The ONE-BEAD CHECK GATE (bead.py check <id>, run before every stamp): every case ABOVE
# this comment exists to prove one of stamp-refined's OWN legs, not bead.py's — a real
# bead.py check would re-run every probe for real (RED-at-HEAD) and refuse a self-referential
# `bash skills/_tools/stamp-refined.test.sh` probe as already-GREEN, which is this file's own
# placeholder shape, not a defect under test here. Every `run_stamp` call is therefore
# stubbed PASS for this gate by default; the gate's own three verdicts (OK / REFUSED /
# NOT-GATED-or-timeout) get their own cases below, each pointed at its own stub.
cat >"$WORK/bead-check-pass.py" <<'EOF'
import sys
print("bead.py check: OK stub")
sys.exit(0)
EOF
cat >"$WORK/bead-check-refuse.py" <<'EOF'
import sys
print(f"bead.py check: REFUSED {sys.argv[-1]} — test-forced content refusal", file=sys.stderr)
sys.exit(1)
EOF
cat >"$WORK/bead-check-notgated.py" <<'EOF'
import sys
print(f"bead.py check: NOT-GATED {sys.argv[-1]} — test-forced cannot-check", file=sys.stderr)
sys.exit(2)
EOF
cat >"$WORK/bead-check-hang.py" <<'EOF'
import sys, time
time.sleep(30)
sys.exit(0)
EOF

BASE='## Intent
Guard a local parser.

## Acceptance Criteria
- The guard lands.
  Probe: `bash skills/_tools/stamp-refined.test.sh` — tier: standing-harness

## Delivers
- lib/parser.sh

## Consumes
- none
'
WHOLE_SUITE="${BASE/bash skills\/_tools\/stamp-refined.test.sh/pnpm test}"
DEVICE="${BASE}"$'\n'"- Device verified."$'\n'"  Probe: \`br comments x | grep -q 'DEVICE VERDICT:'\` — tier: none"
ECHO_ONLY='## Intent
Investigate a UI feel.

## Acceptance Criteria
- The morph is evaluated.
  Probe: `echo "investigation: evaluate gooey morph on FAB add-discs"` — tier: none

## Delivers
- lib/morph.sh

## Consumes
- none
'
ECHO_PLUS_REAL="${ECHO_ONLY}"$'\n'"- The guard lands."$'\n'"  Probe: \`bash skills/_tools/stamp-refined.test.sh\` — tier: standing-harness"
SIGNAL="${BASE}"$'\n'"The repair is a one-off data fix for the affected production database rows."
NEGATIVE="${SIGNAL}"$'\n'"prod-write: none — the repair is confined to the sanitized test fixture."
NO_DELIVERS='## Intent
Document a local outcome.

## Acceptance Criteria
- The outcome is recorded.
  Probe: `bash skills/_tools/stamp-refined.test.sh` — tier: standing-harness

## Consumes
- none
'
PROSE_DELIVERS='## Intent
Document a local outcome.

## Acceptance Criteria
- The outcome is recorded.
  Probe: `bash skills/_tools/stamp-refined.test.sh` — tier: standing-harness

## Delivers
- a documented outcome with no artifact path

## Consumes
- none
'

HUMAN_GATE="${BASE}"

# The fixpoint receipt now owes on EVERY origin, not just the family six (ac-m9y4.7) — every
# fixture below that is meant to reach a real STAMP carries one; a fixture whose OWN leg
# refuses earlier (whole-suite, device, echo-only, prod-write-unmarked/label-only, no-Delivers)
# never reaches the receipt leg, so it needs none.
RECEIPT='POLISH-FIXPOINT: mode=bead rounds=2 sha256=deadbeefcafebabe at=2026-08-27T00:00:00Z engine=polish-fixpoint.sh'

jq -n \
  --arg base "$BASE" --arg signal "$SIGNAL" --arg negative "$NEGATIVE" \
  --arg none "$NO_DELIVERS" --arg prose "$PROSE_DELIVERS" \
  --arg whole "$WHOLE_SUITE" --arg device "$DEVICE" --arg humangate "$HUMAN_GATE" \
  --arg echoonly "$ECHO_ONLY" --arg echoplusreal "$ECHO_PLUS_REAL" --arg receipt "$RECEIPT" '[
  {id:"bd-whole-suite", issue_type:"task", title:"whole suite probe", labels:["origin:test"],
   description:$whole, dependencies:[]},
  {id:"bd-device-bare", issue_type:"task", title:"device verdict, no label", labels:["origin:test"],
   description:$device, dependencies:[]},
  {id:"bd-echo-only", issue_type:"task", title:"every probe is an echo", labels:["origin:test"],
   description:$echoonly, dependencies:[]},
  {id:"bd-echo-plus-real", issue_type:"task", title:"echo plus a real probe", labels:["origin:test"],
   description:$echoplusreal, dependencies:[], comments:[{text:$receipt}]},
  {id:"bd-device-labelled", issue_type:"task", title:"device verdict, labelled", labels:["origin:test","device"],
   description:$device, dependencies:[], comments:[{text:$receipt}]},
  {id:"bd-prod-unmarked", issue_type:"task", title:"escaped fix", labels:["origin:test","refined"],
   description:$signal, dependencies:[]},
  {id:"bd-prod-negative", issue_type:"task", title:"recorded negative", labels:["origin:test"],
   description:$negative, dependencies:[], comments:[{text:$receipt}]},
  {id:"bd-prod-gated", issue_type:"task", title:"gated fix", labels:["origin:test","sensitive-prod"],
   description:$signal, dependencies:[{id:"dec-1", title:"DECISION: approve repair", status:"closed", dependency_type:"blocks"}],
   comments:[{text:$receipt}]},
  {id:"bd-prod-label-only", issue_type:"task", title:"label without edge", labels:["origin:test","sensitive-prod"],
   description:$signal, dependencies:[]},
  {id:"bd-prod-plain", issue_type:"task", title:"plain code", labels:["origin:test"],
   description:$base, dependencies:[], comments:[{text:$receipt}]},
  {id:"bd-task-no-delivers", issue_type:"task", title:"task without artifacts", labels:["origin:test"],
   description:$none, dependencies:[], comments:[{text:$receipt}]},
  {id:"bd-feature-prose", issue_type:"feature", title:"feature without artifacts", labels:["origin:test"],
   description:$prose, dependencies:[], comments:[{text:$receipt}]},
  {id:"bd-bug-prose", issue_type:"bug", title:"bug outside Delivers scope", labels:["origin:test"],
   description:$prose, dependencies:[], comments:[{text:$receipt}]},
  {id:"bd-human-gate", issue_type:"task", title:"human-gate co-present", labels:["origin:test","human-gate"],
   description:$humangate, dependencies:[], comments:[{text:$receipt}]},
  {id:"bd-beadcheck-refuse", issue_type:"task", title:"bead.py check refuses, never stamped", labels:["origin:test"],
   description:$base, dependencies:[], comments:[{text:$receipt}]},
  {id:"bd-beadcheck-refuse-stale", issue_type:"task", title:"bead.py check refuses a stale refined stamp", labels:["origin:test","refined"],
   description:$base, dependencies:[], comments:[{text:$receipt}]},
  {id:"bd-beadcheck-notgated", issue_type:"task", title:"bead.py check cannot be run", labels:["origin:test"],
   description:$base, dependencies:[], comments:[{text:$receipt}]},
  {id:"bd-beadcheck-timeout", issue_type:"task", title:"bead.py check hangs past its timeout", labels:["origin:test"],
   description:$base, dependencies:[], comments:[{text:$receipt}]}
]' >"$BOARD"

PASSES=0
FAILURES=0
pass() { echo "  PASS: $1"; PASSES=$((PASSES + 1)); }
fail() { echo "  FAIL: $1"; FAILURES=$((FAILURES + 1)); }
run_stamp() {
  : >"$BR_LOG"
  STAMP_OUT=$(PATH="$MOCK:$PATH" TOUCHERS_TOOL="$WORK/touchers-pass.sh" \
    BEAD_PY_CHECK_TOOL="${BEAD_PY_CHECK_TOOL_OVERRIDE:-$WORK/bead-check-pass.py}" \
    BEAD_PY_CHECK_TIMEOUT="${BEAD_PY_CHECK_TIMEOUT_OVERRIDE:-600}" \
    bash "$STAMP" "$1" 2>&1)
  STAMP_RC=$?
}
label_count() { grep -c "label $1 $2 $3" "$BR_LOG" || true; }

run_stamp bd-prod-unmarked
if [ "$STAMP_RC" -eq 1 ] && printf '%s\n' "$STAMP_OUT" | grep -q "\[data-state\]" \
    && [ "$(label_count add bd-prod-unmarked refined)" -eq 0 ] \
    && [ "$(label_count remove bd-prod-unmarked refined)" -eq 1 ] \
    && [ "$(label_count add bd-prod-unmarked unrefined)" -eq 1 ] \
    && ! grep -q "sensitive-prod" "$BR_LOG"; then
  pass "signal without a recorded verdict is refused, downgraded, and never labelled"
else
  fail "unmarked prod-write signal" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi

run_stamp bd-prod-negative
if [ "$STAMP_RC" -eq 0 ] && [ "$(label_count add bd-prod-negative refined)" -eq 1 ]; then
  pass "a non-empty prod-write: none verdict passes"
else
  fail "negative prod-write verdict" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi

run_stamp bd-prod-gated
if [ "$STAMP_RC" -eq 0 ] && [ "$(label_count add bd-prod-gated refined)" -eq 1 ] \
    && ! grep -q "sensitive-prod" "$BR_LOG"; then
  pass "sensitive-prod plus a DECISION blocks edge passes without auto-labelling"
else
  fail "gated prod-write signal" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi

run_stamp bd-prod-label-only
if [ "$STAMP_RC" -eq 1 ] && printf '%s\n' "$STAMP_OUT" | grep -q "missing recorded gate pair" \
    && [ "$(label_count add bd-prod-label-only refined)" -eq 0 ] && ! grep -q "sensitive-prod" "$BR_LOG"; then
  pass "sensitive-prod without its DECISION blocks edge is refused"
else
  fail "label-only prod-write signal" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi

run_stamp bd-prod-plain
if [ "$STAMP_RC" -eq 0 ] && [ "$(label_count add bd-prod-plain refined)" -eq 1 ]; then
  pass "a plain code-only bead still stamps"
else
  fail "plain code bead" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi

for pair in "bd-whole-suite WHOLE-SUITE" "bd-device-bare DEVICE-UNLABELLED"; do
  set -- $pair
  run_stamp "$1"
  if [ "$STAMP_RC" -eq 1 ] && printf '%s\n' "$STAMP_OUT" | grep -q "$2" \
      && [ "$(label_count add "$1" refined)" -eq 0 ]; then
    pass "$2 probe is refused and never stamped"
  else
    fail "$2" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
  fi
done

run_stamp bd-device-labelled
if [ "$STAMP_RC" -eq 0 ] && [ "$(label_count add bd-device-labelled refined)" -eq 1 ]; then
  pass "a device-verdict probe on a device-labelled bead stamps"
else
  fail "device-labelled bead" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi

run_stamp bd-echo-only
if [ "$STAMP_RC" -eq 1 ] && printf '%s\n' "$STAMP_OUT" | grep -q "ECHO-ONLY" \
    && [ "$(label_count add bd-echo-only refined)" -eq 0 ]; then
  pass "a bead whose every probe is a bare echo is refused"
else
  fail "echo-only probe" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi

run_stamp bd-echo-plus-real
if [ "$STAMP_RC" -eq 0 ] && [ "$(label_count add bd-echo-plus-real refined)" -eq 1 ]; then
  pass "an echo alongside a real probe is not caught by the echo-only leg"
else
  fail "echo plus real probe" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi

# NO-DELIVERS/UNVERIFIABLE-DELIVERS MOVED into bead.py's own `task_feature_delivers_violation`
# (checker recheck 2026-09-27) — this script no longer carries the rule, so a global PASS
# stub for the new gate would silently pass these two fixtures. The exact content distinction
# (empty vs. prose-only Delivers) is unit-tested directly against bead.py itself
# (bead.test.py); this integration level only needs to prove stamp-refined.sh still relays
# a bead.py-check REFUSED verdict for either shape into its own REFUSED/no-stamp behaviour —
# a stub standing in for the now-single home of the rule.
cat >"$WORK/bead-check-delivers-refuse.py" <<'EOF'
import sys
bid = sys.argv[-1]
label = "NO-DELIVERS" if "no-delivers" in bid else "UNVERIFIABLE-DELIVERS"
print(f"bead.py check: REFUSED {bid} — {label}: task/feature bead has no usable "
      "Delivers artifact (test stub)", file=sys.stderr)
sys.exit(1)
EOF
BEAD_PY_CHECK_TOOL_OVERRIDE="$WORK/bead-check-delivers-refuse.py"
for id in bd-task-no-delivers bd-feature-prose; do
  run_stamp "$id"
  if [ "$STAMP_RC" -eq 1 ] && { printf '%s\n' "$STAMP_OUT" | grep -q "NO-DELIVERS" \
      || printf '%s\n' "$STAMP_OUT" | grep -q "UNVERIFIABLE-DELIVERS"; } \
      && [ "$(label_count add "$id" refined)" -eq 0 ]; then
    pass "$id is refused before refined can be written"
  else
    fail "$id" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
  fi
done
unset BEAD_PY_CHECK_TOOL_OVERRIDE

run_stamp bd-bug-prose
if [ "$STAMP_RC" -eq 0 ] && [ "$(label_count add bd-bug-prose refined)" -eq 1 ]; then
  pass "the Delivers leg stays scoped to task/feature; a prose-only bug still stamps"
else
  fail "bug outside Delivers scope" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi

run_stamp bd-human-gate
if [ "$STAMP_RC" -eq 1 ] && printf '%s\n' "$STAMP_OUT" | grep -q "human-gate" \
    && [ "$(label_count add bd-human-gate refined)" -eq 0 ]; then
  pass "a human-gate bead is refused refined, prospectively, before every other leg"
else
  fail "human-gate co-present" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi

# --- the ONE-BEAD CHECK GATE (bead.py check <id>, ac-m9y4 Vision/D4) -------------------
# `refined` must imply a clean `bead.py check` — every leg above already passes for these
# fixtures (fixpoint receipt included), so only the new gate's own three verdicts differ.

BEAD_PY_CHECK_TOOL_OVERRIDE="$WORK/bead-check-refuse.py"
run_stamp bd-beadcheck-refuse
if [ "$STAMP_RC" -eq 1 ] && printf '%s\n' "$STAMP_OUT" | grep -q "bead.py check refused" \
    && [ "$(label_count add bd-beadcheck-refuse refined)" -eq 0 ]; then
  pass "a bead.py check REFUSED verdict is never stamped refined"
else
  fail "bead.py check refused (fresh)" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi

run_stamp bd-beadcheck-refuse-stale
if [ "$STAMP_RC" -eq 1 ] && printf '%s\n' "$STAMP_OUT" | grep -q "bead.py check refused" \
    && [ "$(label_count add bd-beadcheck-refuse-stale refined)" -eq 0 ] \
    && [ "$(label_count remove bd-beadcheck-refuse-stale refined)" -eq 1 ] \
    && [ "$(label_count add bd-beadcheck-refuse-stale unrefined)" -eq 1 ]; then
  pass "a bead.py check REFUSED verdict strips an existing stale refined stamp (downgraded)"
else
  fail "bead.py check refused (stale refined)" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi
unset BEAD_PY_CHECK_TOOL_OVERRIDE

BEAD_PY_CHECK_TOOL_OVERRIDE="$WORK/bead-check-notgated.py"
run_stamp bd-beadcheck-notgated
if [ "$STAMP_RC" -eq 2 ] && printf '%s\n' "$STAMP_OUT" | grep -q "NOT-GATED or timed out" \
    && [ "$(label_count add bd-beadcheck-notgated refined)" -eq 0 ] \
    && [ "$(label_count remove bd-beadcheck-notgated refined)" -eq 0 ] \
    && [ "$(label_count add bd-beadcheck-notgated unrefined)" -eq 0 ]; then
  pass "a bead.py check NOT-GATED verdict (exit 2) mutates nothing — never a pass, never a downgrade"
else
  fail "bead.py check NOT-GATED" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi
unset BEAD_PY_CHECK_TOOL_OVERRIDE

BEAD_PY_CHECK_TOOL_OVERRIDE="$WORK/bead-check-hang.py"
BEAD_PY_CHECK_TIMEOUT_OVERRIDE=1
run_stamp bd-beadcheck-timeout
if [ "$STAMP_RC" -eq 2 ] && printf '%s\n' "$STAMP_OUT" | grep -q "NOT-GATED or timed out" \
    && [ "$(label_count add bd-beadcheck-timeout refined)" -eq 0 ] \
    && [ "$(label_count remove bd-beadcheck-timeout refined)" -eq 0 ]; then
  pass "a bead.py check that hangs past its timeout mutates nothing (exit 2, never a pass)"
else
  fail "bead.py check timeout" "rc=$STAMP_RC: $STAMP_OUT / log: $(cat "$BR_LOG")"
fi
unset BEAD_PY_CHECK_TOOL_OVERRIDE BEAD_PY_CHECK_TIMEOUT_OVERRIDE

# --- root resolution: the CALLER's repo, never this script's own (measured 2026-09-27) --
# stamp-refined.sh is symlinked into every consuming app; a run from one such app once
# had every restamp read the agent-compounds board instead (`br show` exited 3, NOT-GATED,
# 15 beads in one day) because root resolution crossed the symlink at the OS level. Proof:
# invoke stamp-refined.sh from a SEPARATE throwaway git repo and confirm the bead.py-check
# gate actually ran with THAT repo as its cwd — never $DIR (this script's own directory)
# and never wherever this test file's own process happens to sit.
OTHERREPO="$WORK/other-repo"
mkdir -p "$OTHERREPO"
git -C "$OTHERREPO" init -q
OTHERREPO_ROOT=$(git -C "$OTHERREPO" rev-parse --show-toplevel)
THIS_TEST_ROOT=$(git rev-parse --show-toplevel 2>/dev/null || true)

cat >"$WORK/bead-check-record-cwd.py" <<'EOF'
import os, sys
with open(os.environ["BPC_CWD_LOG"], "a") as f:
    f.write(os.getcwd() + "\n")
print("bead.py check: OK stub (cwd recorded)")
sys.exit(0)
EOF

CWD_LOG="$WORK/bpc-cwd.log"; : >"$CWD_LOG"
: >"$BR_LOG"
STAMP_OUT=$(cd "$OTHERREPO" && PATH="$MOCK:$PATH" \
  TOUCHERS_TOOL="$WORK/touchers-pass.sh" BEAD_PY_CHECK_TOOL="$WORK/bead-check-record-cwd.py" \
  BPC_CWD_LOG="$CWD_LOG" bash "$STAMP" bd-prod-plain 2>&1); STAMP_RC=$?
RECORDED_CWD=$(tail -1 "$CWD_LOG" 2>/dev/null || true)
if [ "$STAMP_RC" -eq 0 ] && [ -n "$RECORDED_CWD" ] && [ "$RECORDED_CWD" = "$OTHERREPO_ROOT" ] \
    && { [ -z "$THIS_TEST_ROOT" ] || [ "$RECORDED_CWD" != "$THIS_TEST_ROOT" ]; } \
    && [ "$RECORDED_CWD" != "$DIR" ]; then
  pass "a call from a different repo root runs bead.py check against THAT repo, not this script's own"
else
  fail "root resolution" "rc=$STAMP_RC recorded='$RECORDED_CWD' want='$OTHERREPO_ROOT' (not '$THIS_TEST_ROOT', not '$DIR')"
fi

# ============================================================================
# The guarded stamp path against the REAL gates (no stub): a refused bead writes no label,
# a Declared RED without a probe is refused (the probe floor), a runs-something probe
# stamps, and nothing-left-to-run is refused. Own board and mock: these cases read the
# whole chain, so they must not share the stubbed board above.
# ============================================================================
MOCK2="$WORK/bin2"; mkdir -p "$MOCK2"
FIXTURE_BEADS="$WORK/beads2.json"; export FIXTURE_BEADS
cat >"$MOCK2/br" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$BR_LOG"
if [ "$1" = "show" ]; then
  shift
  ids=()
  while [ $# -gt 0 ]; do case "$1" in --json) shift ;; *) ids+=("$1"); shift ;; esac; done
  want=$(printf '%s\n' "${ids[@]}" | jq -R . | jq -s .)
  out=$(jq --argjson want "$want" '[ .[] | select(.id as $i | $want | index($i)) ]' "$FIXTURE_BEADS")
  [ "$(printf '%s' "$out" | jq 'length')" -gt 0 ] && { printf '%s\n' "$out"; exit 0; }
  echo '{"error":{"code":"ISSUE_NOT_FOUND"}}'
  exit 0
fi
if [ "$1" = "label" ]; then
  op="$2"; id="$3"; name="$4"
  tmp=$(mktemp)
  jq --arg id "$id" --arg name "$name" --arg op "$op" '
    [ .[] | if .id == $id then
      if $op == "add" then .labels = ((.labels // []) + [$name] | unique)
      else .labels = ((.labels // []) - [$name]) end
    else . end ]' "$FIXTURE_BEADS" >"$tmp" && cat "$tmp" >"$FIXTURE_BEADS"
  exit 0
fi
exit 0
EOF
chmod +x "$MOCK2/br"

RED_OK='## Declared RED\nTest `x` must FAIL before the fix; assert exit 1.\n'
RED_PROBED='## Declared RED\nTest `x` must FAIL before the fix; assert exit 1.\n\n## Acceptance Criteria\n- The fix lands.\n  Probe: `grep -q "the fix" src/x.ts` — tier: none\n'
SH_BARE='## Acceptance Criteria\n- The script exists.\n  Probe: `test -x scripts/x.sh` — tier: none\n- The script contains the marker.\n  Probe: `grep -q marker scripts/x.sh` — tier: none\n\n## Delivers\n- script: scripts/x.sh\n'
SH_RUNS='## Acceptance Criteria\n- The script is run.\n  Probe: `test -x scripts/x.sh && bash scripts/x.sh` — tier: none\n\n## Delivers\n- script: scripts/x.sh\n\n## Seams\n- scripts/x.sh · new — no touchers\n'
RECEIPT2='POLISH-FIXPOINT: mode=bead rounds=2 sha256=deadbeefcafebabe at=2026-08-27T00:00:00Z engine=polish-fixpoint.sh'
jq -n --arg red "$(printf "$RED_OK")" --arg redp "$(printf "$RED_PROBED")" \
      --arg bare "$(printf "$SH_BARE")" --arg runs "$(printf "$SH_RUNS")" --arg receipt "$RECEIPT2" '[
  {id:"bd-good", issue_type:"bug", description:$red, labels:["origin:ac-triage"]},
  {id:"bd-good-probed", issue_type:"bug", description:$redp, labels:["origin:ac-triage"], comments:[{text:$receipt}]},
  {id:"bd-bad", issue_type:"bug", description:"## Anchors\nnone\n", labels:["origin:ac-triage"]},
  {id:"bd-sh-bare", issue_type:"task", description:$bare, labels:["origin:ac-triage"]},
  {id:"bd-sh-runs", issue_type:"task", description:$runs, labels:["origin:ac-triage"], comments:[{text:$receipt}]}
]' >"$FIXTURE_BEADS"

: >"$BR_LOG"
OUT=$(PATH="$MOCK2:$PATH" bash "$STAMP" bd-bad 2>&1); RC=$?
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q "REFUSED bd-bad" && ! grep -q 'label add bd-bad refined' "$BR_LOG"; then
  pass "real gates: a bead with no Declared RED and no probe is REFUSED and no 'refined' label is written"
else
  fail "real gates: bd-bad expected a refusal with no label write, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

: >"$BR_LOG"
OUT=$(PATH="$MOCK2:$PATH" REFINE_PATH=refine-full bash "$STAMP" bd-good 2>&1); RC=$?
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -qi "probe" && ! grep -q 'label add bd-good refined' "$BR_LOG"; then
  pass "probe floor: a Declared RED with no Probe: line is REFUSED, no label written"
else
  fail "probe floor: expected a refusal with no label write, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

: >"$BR_LOG"
OUT=$(PATH="$MOCK2:$PATH" REFINE_PATH=refine-full bash "$STAMP" bd-good-probed 2>&1); RC=$?
if [ "$RC" -eq 0 ] && grep -q 'label add bd-good-probed refined' "$BR_LOG" \
   && grep -q 'label add bd-good-probed refine-full' "$BR_LOG"; then
  pass "probe floor: a probed Declared-RED bead STAMPS (remove unrefined, add refined and the path label)"
else
  fail "probe floor: expected a full stamp, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

: >"$BR_LOG"
OUT=$(PATH="$MOCK2:$PATH" bash "$STAMP" bd-sh-bare 2>&1); RC=$?
if [ "$RC" -eq 1 ] && echo "$OUT" | grep -q "nothing left to run" && ! grep -q 'label add bd-sh-bare refined' "$BR_LOG"; then
  pass "nothing-left-to-run: .sh tier-none probes (test -x, grep -q) are REFUSED"
else
  fail "nothing-left-to-run: expected a refusal with no label, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

: >"$BR_LOG"
OUT=$(PATH="$MOCK2:$PATH" REFINE_PATH=refine-full bash "$STAMP" bd-sh-runs 2>&1); RC=$?
if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q "STAMPED" && grep -q 'label add bd-sh-runs refined' "$BR_LOG"; then
  pass "nothing-left-to-run: a .sh probe with 'test -x && bash' is STAMPED"
else
  fail "nothing-left-to-run: expected a stamp of the runs-something probe, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

# --- self-location under zsh, the fleet's default shell -----------------------------------
# zsh populates no BASH_SOURCE. A bash-only self-read resolves against $PWD, which refuses
# every bead when sourced and exits 0 writing nothing when executed. Each case runs both
# polarities: the fixed script AND a mutant forced onto the bash-only branch, which must fail.
if ! command -v zsh >/dev/null 2>&1; then
  fail "self-location: zsh not installed — the zsh contract is UNPROVEN on this host"
else
  FIXED="$WORK/fixed"; MUTANT="$WORK/mutant"; mkdir -p "$FIXED" "$MUTANT"
  for d in "$FIXED" "$MUTANT"; do
    cp "$DIR/br-call.sh" "$d/br-call.sh"; cp "$DIR/bead.py" "$d/bead.py"
  done
  cp "$STAMP" "$FIXED/stamp-refined.sh"
  sed 's/\[ -n "${ZSH_VERSION:-}" \]/false/g' "$STAMP" >"$MUTANT/stamp-refined.sh"

  if [ "$(grep -c '^if false; then' "$MUTANT/stamp-refined.sh")" -eq 2 ]; then
    pass "self-location: the negative-control mutation applied (both zsh branches disabled)"
  else
    fail "self-location: mutation did not apply — the ZSH_VERSION sentinel moved; the controls below are vacuous"
  fi

  ask_sourced() {  # $1 = dir holding the script; echoes the resolved BEAD_PY_TOOL
    zsh -f -c "cd /; unset BEAD_PY_TOOL; . '$1/stamp-refined.sh'; printf '%s' \"\$BEAD_PY_TOOL\""
  }
  GOT=$(ask_sourced "$FIXED")
  if [ "$GOT" = "$FIXED/bead.py" ]; then
    pass "self-location: zsh-sourced from a foreign cwd resolves BEAD_PY_TOOL to its own sibling"
  else
    fail "self-location: expected '$FIXED/bead.py', got '$GOT'"
  fi
  GOT=$(ask_sourced "$MUTANT")
  if [ "$GOT" != "$MUTANT/bead.py" ]; then
    pass "self-location: NEGATIVE CONTROL — the bash-only read misresolves under zsh (got '$GOT')"
  else
    fail "self-location: negative control did not go RED — the mutant resolved correctly"
  fi

  : >"$BR_LOG"
  OUT=$(cd / && PATH="$MOCK2:$PATH" zsh -f "$FIXED/stamp-refined.sh" bd-bad 2>&1); RC=$?
  if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q "REFUSED bd-bad" && ! grep -q 'label add bd-bad refined' "$BR_LOG"; then
    pass "self-location: 'zsh <script> bd-bad' REFUSES like bash does, writing no label"
  else
    fail "self-location: expected a loud refusal under zsh, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
  fi
  : >"$BR_LOG"
  OUT=$(cd / && PATH="$MOCK2:$PATH" zsh -f "$MUTANT/stamp-refined.sh" bd-bad 2>&1); RC=$?
  if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then
    pass "self-location: NEGATIVE CONTROL — the bash-only guard exits 0 silently under zsh"
  else
    fail "self-location: negative control did not go RED — mutant rc=$RC, output: $OUT"
  fi
  for SH in bash zsh; do
    OUT=$($SH -f -c "cd /; PATH='$MOCK2:\$PATH'; . '$FIXED/stamp-refined.sh' bd-bad" 2>&1 || true)
    if echo "$OUT" | grep -q "REFUSED bd-bad"; then
      fail "self-location ($SH): sourcing ran the argument loop — the direct-invocation guard is inverted"
    else
      pass "self-location ($SH): sourcing defines the function without consuming its arguments"
    fi
  done
fi

echo
if [ "$FAILURES" -eq 0 ]; then
  echo "$PASSES passed, $FAILURES failed — all stamp-refined integration tests passed."
  exit 0
fi
echo "$FAILURES stamp-refined integration test(s) FAILED."
exit 1
