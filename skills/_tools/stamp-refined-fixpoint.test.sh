#!/usr/bin/env bash
# stamp-refined-fixpoint.test.sh — the lean fixpoint-receipt gate inside stamp-refined.sh.
#
# `refined` is what the worker loop selects on, and stamp-refined.sh is its only sanctioned
# writer. For an ac-origin bead the stamp is legal only against a fixpoint receipt — so the
# gate lives in the WRITER, not in ac-polish's procedure: a check a caller can route around
# is not a gate.
#
# THE SEAM IS EXECUTED, NOT COPIED: the accept case RUNS skills/_tools/polish-fixpoint.sh to
# produce a real receipt and feeds THAT through the mocked `br` into the stamp. A hand-copied
# fixture string stays green when either side of the seam drifts, which is the untested seam
# rather than coverage — Case 7 mutates the producer's token to prove the coupling.
#
# Run directly:  bash skills/_tools/stamp-refined-fixpoint.test.sh
# Discovered automatically by scripts/run-all-proofs.sh (glob over *.test.sh).
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
STAMP="$DIR/stamp-refined.sh"
FIXPOINT="$ROOT/skills/_tools/polish-fixpoint.sh"

FAILURES=0
PASSES=0
pass() { echo "  PASS: $1"; PASSES=$((PASSES + 1)); }
fail() { echo "  FAIL: $1"; FAILURES=$((FAILURES + 1)); }

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

# The ONE-BEAD CHECK GATE (bead.py check <id>, ac-m9y4 Vision/D4) is a NEW, separate leg —
# every case in this file exists to prove the fixpoint-receipt gate, not bead.py's own rules
# (a real bead.py check would re-run every probe for real and refuse several of these
# fixtures' probes as already-GREEN, which is a fixture-shape artifact, not a defect under
# test here). Stubbed PASS globally, once, for every `bash "$STAMP" ...` call below — the
# gate's own three verdicts get their own coverage in stamp-refined.test.sh.
cat >"$WORK/bead-check-pass.py" <<'EOF'
import sys
print("bead.py check: OK stub")
sys.exit(0)
EOF
export BEAD_PY_CHECK_TOOL="$WORK/bead-check-pass.py"

# Every case runs INSIDE a throwaway git repo: the stamp resolves its own `git rev-parse
# --show-toplevel` before running the (stubbed) `bead.py check`. The probe and origin
# rules live in bead.py now and are proven there (bead.test.py, and the
# real-bead.py cases in stamp-refined.test.sh); this file proves the receipt gate only.
FIXREPO="$WORK/repo"; mkdir -p "$FIXREPO"
(cd "$FIXREPO" && git init -q)
cd "$FIXREPO" || { echo "HARNESS FAIL: cannot enter fixture repo"; exit 1; }

# --- the mocked board: `show --json`, `comments add -f`, and a call log -----------------
MOCK="$WORK/bin"; mkdir -p "$MOCK"
BR_LOG="$WORK/br.log"
BR_SHOW_COUNT="$WORK/br-show-count"; : >"$BR_SHOW_COUNT"
FIXTURE_BEADS="$WORK/beads.json"; export FIXTURE_BEADS BR_LOG BR_SHOW_COUNT
cat >"$MOCK/br" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$BR_LOG"
case "$1" in
  show)
    shift; ids=()
    while [ $# -gt 0 ]; do case "$1" in --json) shift ;; *) ids+=("$1"); shift ;; esac; done
    # BR_SHOW_BUDGET=N serves the first N show reads, then dies — the switch that
    # drives the dead-read cases (23–24) at a specific point in the flow.
    if [ -n "${BR_SHOW_BUDGET:-}" ]; then
      n=$(cat "$BR_SHOW_COUNT" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" >"$BR_SHOW_COUNT"
      [ "$n" -le "$BR_SHOW_BUDGET" ] || { echo '{"error":{"code":"BR_DEAD","message":"mock dead read"}}'; exit 1; }
    fi
    want=$(printf '%s\n' "${ids[@]}" | jq -R . | jq -s .)
    out=$(jq --argjson want "$want" '[ .[] | select(.id as $i | $want | index($i)) ]' "$FIXTURE_BEADS")
    # BR_SHOW_OBJECT=1 reproduces the shape the real `br` intermittently answers with under
    # concurrent readers: the bare OBJECT instead of a one-element array (Case 18).
    if [ "$(printf '%s' "$out" | jq 'length')" -eq 1 ] && [ "${BR_SHOW_OBJECT:-0}" = 1 ]; then
      printf '%s\n' "$out" | jq '.[0]'; exit 0
    fi
    [ "$(printf '%s' "$out" | jq 'length')" -gt 0 ] && { printf '%s\n' "$out"; exit 0; }
    echo '{"error":{"code":"ISSUE_NOT_FOUND"}}'; exit 1 ;;
  label)
    # `label add <id> <name>` / `label remove <id> <name>` — MUTATE the fixture board
    # so the read-back leg (D1, ac-heyt.7) sees what was written. BR_LABEL_FAIL=1
    # rejects the write without touching the board — the failed-write case.
    # BR_LABEL_FAIL_PATH=1 rejects only the path_label add (not refined/unrefined),
    # so a partial write (refined lands, path_label does not) is reachable.
    if [ "${2:-}" = add ] || [ "${2:-}" = remove ]; then
      op="$2"; id="$3"; name="$4"
      if [ "${BR_LABEL_FAIL:-0}" = 1 ]; then exit 1; fi
      if [ "${BR_LABEL_FAIL_PATH:-0}" = 1 ] && [ "$op" = add ] \
         && [ "$name" != "refined" ] && [ "$name" != "unrefined" ]; then
        exit 1
      fi
      tmp=$(mktemp)
      jq --arg id "$id" --arg name "$name" --arg op "$op" '
        [ .[] | if .id == $id then
          if $op == "add" then .labels = ((.labels // []) + [$name] | unique)
          else .labels = ((.labels // []) - [$name]) end
        else . end ]' "$FIXTURE_BEADS" >"$tmp" && mv "$tmp" "$FIXTURE_BEADS"
    fi
    exit 0 ;;
  comments)
    # `comments add <id> -f <file>` — append the file's text as a real comment, so the
    # receipt the producer wrote is the one the reader reads.
    if [ "${2:-}" = add ]; then
      id="$3"; file=""
      shift 3
      while [ $# -gt 0 ]; do case "$1" in -f) file="$2"; shift 2 ;; *) shift ;; esac; done
      text=$(cat "$file")
      tmp=$(mktemp)
      jq --arg id "$id" --arg t "$text" \
         '[ .[] | if .id == $id then .comments = ((.comments // []) + [{text:$t}]) else . end ]' \
         "$FIXTURE_BEADS" >"$tmp" && mv "$tmp" "$FIXTURE_BEADS"
    fi
    exit 0 ;;
esac
exit 0
EOF
chmod +x "$MOCK/br"

# An ac-schema description: four sections, every AC naming an executable probe. The element-4
# rule accepts this shape (ac-4y92), so anything refused below is refused by the RECEIPT gate.
SCHEMA_DESC='## Intent
Why this matters, with no line numbers.

## Acceptance Criteria
- The gate ships as an executable script.
  Probe: `test -x skills/ac-implement/scripts/close-gate.sh && true` — tier: none

## Delivers
- gate: skills/ac-implement/scripts/close-gate.sh

## Consumes
- none
'
LEGACY_DESC='## Declared RED
Test `x` must FAIL before the fix; assert exit 1.
'
LEGACY_PROBED_DESC='## Declared RED
Test `x` must FAIL before the fix; assert exit 1.

## Acceptance Criteria
- The fix lands.
  Probe: `grep -q "the fix" src/x.ts && true` — tier: none

## Delivers
- lib/lonely.ts
'

# The fixpoint receipt now owes on EVERY origin, not just the family six (ac-m9y4.7). A
# fixture built to isolate a LATER leg (the write read-back) carries this same receipt so it
# still reaches that leg; a fixture that is ITSELF proving the receipt gate carries none.
RECEIPT='POLISH-FIXPOINT: mode=bead rounds=2 sha256=deadbeefcafebabe at=2026-08-27T00:00:00Z engine=polish-fixpoint.sh'

write_board() {
  jq -n --arg schema_desc "$SCHEMA_DESC" --arg leg "$LEGACY_DESC" --arg legp "$LEGACY_PROBED_DESC" \
    --arg receipt "$RECEIPT" '[
    {id:"bd-ac-noreceipt", issue_type:"task", labels:["origin:ac-beadify"], description:$schema_desc, comments:[]},
    {id:"bd-ac-receipt",   issue_type:"task", labels:["origin:ac-beadify"], description:$schema_desc, comments:[]},
    {id:"bd-ac-malformed", issue_type:"task", labels:["origin:ac-beadify"], description:$schema_desc,
     comments:[{text:"POLISH-FIXPOINT:"}]},
    {id:"bd-ac-round1",    issue_type:"task", labels:["origin:ac-beadify"], description:$schema_desc,
     comments:[{text:"POLISH-FIXPOINT: mode=bead rounds=1 sha256=deadbeefdeadbeef at=2026-08-27T00:00:00Z engine=polish-fixpoint.sh"}]},
    {id:"bd-ac-direct",    issue_type:"task", labels:["origin:ac-beadify"], description:$schema_desc, comments:[]},
    {id:"bd-legacy",        issue_type:"task", labels:["origin:ac-beadify"],  description:$leg, comments:[]},
    {id:"bd-legacy-probed", issue_type:"task", labels:["origin:ac-beadify"],  description:$legp, comments:[]},
    {id:"bd-external-probed", issue_type:"task", labels:["origin:ac-triage"], description:$legp, comments:[]},
    {id:"bd-external-receipted", issue_type:"task", labels:["origin:ac-triage"], description:$legp,
     comments:[{text:$receipt}]},
    {id:"bd-legacy-stale",  issue_type:"task", labels:["origin:ac-triage","refined","refine-full"], description:$leg, comments:[]},
    {id:"bd-ac-stale-receipt", issue_type:"task", labels:["origin:ac-beadify","refined"], description:$schema_desc, comments:[]},
    {id:"bd-external-already", issue_type:"task", labels:["origin:ac-triage","refined","refine-full"], description:$legp,
     comments:[{text:$receipt}]},
    {id:"bd-clean",        issue_type:"task", labels:["origin:ac-triage"], description:$legp, comments:[{text:$receipt}]},
    {id:"bd-path-partial", issue_type:"task", labels:["origin:ac-triage"], description:$legp, comments:[{text:$receipt}]}
  ]' >"$FIXTURE_BEADS"
}
write_board

stamped_count() { grep -c "label add $1 refined" "$BR_LOG"; }
stripped_count() { grep -c "label remove $1 refined" "$BR_LOG"; }
unrefined_count() { grep -c "label add $1 unrefined" "$BR_LOG"; }

# --- Case 1: ac-origin bead with NO receipt -> REFUSED, and no label is written -------
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" bash "$STAMP" bd-ac-noreceipt 2>&1); RC=$?
if [ "$RC" -ne 0 ] && [ "$(stamped_count bd-ac-noreceipt)" -eq 0 ] \
   && echo "$OUT" | grep -qi "fixpoint"; then
  pass "Case 1: an ac-origin bead with no fixpoint receipt is REFUSED, no label written"
else
  fail "Case 1: expected refusal with no label write, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

# --- Case 2: THE SEAM — a receipt produced by polish-fixpoint.sh itself lets it stamp --
: >"$BR_LOG"
STATE="$WORK/state"; ART="$WORK/artifact.md"
printf 'round zero\n' >"$ART"
PRE0=$(if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$ART"; else sha256sum "$ART"; fi | awk '{print $1}')
PATH="$MOCK:$PATH" bash "$FIXPOINT" --mode bead --target bd-ac-receipt --artifact "$ART" \
  --state "$STATE" --round 1 --pre "deadbeef" >/dev/null 2>&1   # round 1: CONTINUE, records the sha
FP_OUT=$(PATH="$MOCK:$PATH" bash "$FIXPOINT" --mode bead --target bd-ac-receipt --artifact "$ART" \
  --state "$STATE" --round 2 --pre "$PRE0" --findings 0 2>&1); FP_RC=$?
if [ "$FP_RC" -eq 0 ] && grep -q "POLISH-FIXPOINT:" "$STATE/receipt.txt"; then
  pass "Case 2a: polish-fixpoint.sh reached a fixpoint and wrote a real receipt"
else
  fail "Case 2a: producer did not stamp, rc=$FP_RC. Output: $FP_OUT"
fi
OUT=$(PATH="$MOCK:$PATH" bash "$STAMP" bd-ac-receipt 2>&1); RC=$?
if [ "$RC" -eq 0 ] && [ "$(stamped_count bd-ac-receipt)" -eq 1 ]; then
  pass "Case 2b: with the PRODUCER'S OWN receipt on the bead, the stamp is written once"
else
  fail "Case 2b: expected exit 0 and one label write, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

# --- Case 3b: a PROBED family bead with no receipt is REFUSED (one pipeline: every ------
# --- family origin owes the receipt; the old ac2-only scoping is gone with the rename) --
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" bash "$STAMP" bd-legacy-probed 2>&1); RC=$?
if [ "$RC" -ne 0 ] && [ "$(stamped_count bd-legacy-probed)" -eq 0 ] \
   && echo "$OUT" | grep -qi "fixpoint"; then
  pass "Case 3b: a probed family-origin bead with no receipt is REFUSED — the receipt gate covers every family origin"
else
  fail "Case 3b: expected receipt refusal, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

# --- Case 3c: a probed bead from OUTSIDE the family ALSO now owes the receipt ----------
# --- (ac-m9y4.7: the receipt gate is no longer scoped to family origins) ----------------
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" bash "$STAMP" bd-external-probed 2>&1); RC=$?
if [ "$RC" -ne 0 ] && [ "$(stamped_count bd-external-probed)" -eq 0 ] \
   && echo "$OUT" | grep -qi "fixpoint"; then
  pass "Case 3c: a probed non-family-origin bead is ALSO refused with no receipt — the gate covers every origin"
else
  fail "Case 3c: expected receipt refusal, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

# --- Case 4: a receipt header with no rounds/sha is ABSENT, not satisfied --------------
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" bash "$STAMP" bd-ac-malformed 2>&1); RC=$?
if [ "$RC" -ne 0 ] && [ "$(stamped_count bd-ac-malformed)" -eq 0 ]; then
  pass "Case 4: a receipt header carrying no measurement is treated as ABSENT"
else
  fail "Case 4: expected refusal, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

# --- Case 5: rounds=1 is not a fixpoint — a clean first round proves nothing -----------
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" bash "$STAMP" bd-ac-round1 2>&1); RC=$?
if [ "$RC" -ne 0 ] && [ "$(stamped_count bd-ac-round1)" -eq 0 ]; then
  pass "Case 5: a rounds=1 receipt is REFUSED (a fixpoint needs a clean round >= 2)"
else
  fail "Case 5: expected refusal, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

# --- Case 6: the refusal comes from the SCRIPT, with no caller involved ----------------
# Sourced-and-called, the other entry point: the gate must not live in a wrapper.
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" bash -c ". '$STAMP'; stamp_refined bd-ac-direct" 2>&1); RC=$?
if [ "$RC" -ne 0 ] && [ "$(stamped_count bd-ac-direct)" -eq 0 ]; then
  pass "Case 6: the sourced function refuses too — the gate is in the writer, not a caller"
else
  fail "Case 6: expected refusal from the function itself, rc=$RC. Output: $OUT"
fi

# --- Case 7: NEGATIVE CONTROL on the seam — drift either side and this goes RED --------
# Rewrite the produced receipt's token as a drifted producer would, feed it in, demand a refusal.
: >"$BR_LOG"
DRIFTED=$(sed 's/^POLISH-FIXPOINT:/POLISH-FIXPOINT-V2:/' "$STATE/receipt.txt")
tmp=$(mktemp)
jq --arg t "$DRIFTED" '[ .[] | if .id == "bd-ac-noreceipt" then .comments = [{text:$t}] else . end ]' \
   "$FIXTURE_BEADS" >"$tmp" && mv "$tmp" "$FIXTURE_BEADS"
OUT=$(PATH="$MOCK:$PATH" bash "$STAMP" bd-ac-noreceipt 2>&1); RC=$?
if [ "$RC" -ne 0 ] && [ "$(stamped_count bd-ac-noreceipt)" -eq 0 ]; then
  pass "Case 7: NEGATIVE CONTROL — a drifted receipt token no longer satisfies the gate"
else
  fail "Case 7: a drifted receipt was accepted — the matcher is not coupled to the producer"
fi

# --- Case 8: DOWNGRADE — a bead still HOLDING `refined` that no longer qualifies -------
# The 2026-08-31 measured failure: pre-floor stamps survived every later pass because a
# refusal only declined to ADD the label — it never REMOVED the stale one. "Restamped on
# sight, never grandfathered" must be bidirectional: refusal + currently holds = strip.
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" bash "$STAMP" bd-legacy-stale 2>&1); RC=$?
if [ "$RC" -ne 0 ] && [ "$(stamped_count bd-legacy-stale)" -eq 0 ] \
   && [ "$(stripped_count bd-legacy-stale)" -eq 1 ] \
   && [ "$(unrefined_count bd-legacy-stale)" -eq 1 ] \
   && echo "$OUT" | grep -qi "DOWNGRADED"; then
  pass "Case 8: a stale refined stamp is STRIPPED (refined removed, unrefined added) on refusal"
else
  fail "Case 8: expected refusal + downgrade, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

# --- Case 9: an UNUSABLE gate mutates NOTHING — never strip on cannot-check -----------
# (the executed wrapper preserves the rc class — 0 stamped · 1 refused · 2 cannot-check —
# so a cannot-check mutates no label; the assertion that matters is the LABEL LOG)
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" bash "$STAMP" bd-absent-from-board 2>&1); RC=$?
if [ "$RC" -ne 0 ] && [ -z "$(grep -E 'label (add|remove) bd-absent-from-board' "$BR_LOG")" ]; then
  pass "Case 9: a cannot-check refusal writes no label change — stripping only on a content verdict"
else
  fail "Case 9: expected non-zero rc with zero label ops, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

# --- Case 10: a family bead HOLDING refined with no receipt is also downgraded ---------
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" bash "$STAMP" bd-ac-stale-receipt 2>&1); RC=$?
if [ "$RC" -ne 0 ] && [ "$(stripped_count bd-ac-stale-receipt)" -eq 1 ] \
   && [ "$(unrefined_count bd-ac-stale-receipt)" -eq 1 ]; then
  pass "Case 10: a pre-receipt family stamp is downgraded too (never grandfathered applies to the receipt gate)"
else
  fail "Case 10: expected refusal + downgrade, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

# --- Case 11: RE-STAMP is idempotent — a conforming bead already holding refined -------
# --- stays stamped (label add once) and is never stripped ------------------------------
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" bash "$STAMP" bd-external-already 2>&1); RC=$?
if [ "$RC" -eq 0 ] && [ "$(stamped_count bd-external-already)" -eq 1 ] \
   && [ "$(stripped_count bd-external-already)" -eq 0 ]; then
  pass "Case 11: a conforming bead already holding refined re-stamps cleanly, never stripped"
else
  fail "Case 11: expected rc 0, one stamp, zero strips, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

# --- Case 18: `br show --json` answering with a bare OBJECT still stamps ----------------
# Measured flake: under concurrent readers br sometimes answers with the object rather than
# a one-element array. Every filter in stamp-refined.sh is `.[0]`, which dies "Cannot index
# object with number" on that shape — and a dead filter reads as "no labels, no description",
# so the bead is refused for a defect the READER invented, not one the bead has.
# Uses bd-external-receipted (carries the receipt every origin now owes, ac-m9y4.7) so the
# ONLY thing standing between it and a stamp is the shape normaliser under test.
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" BR_SHOW_OBJECT=1 bash "$STAMP" bd-external-receipted 2>&1); RC=$?
if [ "$RC" -eq 0 ] && [ "$(stamped_count bd-external-receipted)" -eq 1 ]; then
  pass "Case 18a: an object-shaped 'br show --json' answer is normalised — the bead still stamps"
else
  fail "Case 18a: expected rc 0 + one stamp on the object shape, rc=$RC. Output: $OUT / log: $(cat "$BR_LOG")"
fi

# --- Case 18b: NEGATIVE CONTROL — strip the list-unwrapping normaliser and the array shape must NOT stamp -
MUTDIR="$WORK/mutant-shape"; mkdir -p "$MUTDIR"
cp "$STAMP" "$MUTDIR/stamp-refined.sh"
cp "$DIR/ac" "$MUTDIR/ac"
cp -r "$DIR/ac_cli" "$MUTDIR/ac_cli"
cp "$DIR/bead.py" "$MUTDIR/bead.py"
sed 's/if isinstance(data, list):/if False:/' "$DIR/ac_cli/bead_cmd.py" >"$MUTDIR/ac_cli/bead_cmd.py"
if ! grep -q 'if isinstance(data, list):' "$MUTDIR/ac_cli/bead_cmd.py" && grep -q 'if False:' "$MUTDIR/ac_cli/bead_cmd.py"; then
  pass "Case 18b-i: the negative-control mutation applied (the list-unwrapping normaliser is gone)"
else
  fail "Case 18b-i: mutation did not apply — the normaliser moved; Case 18b-ii is vacuous"
fi
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" \
      bash "$MUTDIR/stamp-refined.sh" bd-external-receipted 2>&1); RC=$?
if [ "$RC" -ne 0 ] && [ "$(stamped_count bd-external-receipted)" -eq 0 ]; then
  pass "Case 18b-ii: NEGATIVE CONTROL — without br_one the array shape refuses a conforming bead"
else
  fail "Case 18b-ii: the un-normalised reader accepted the array shape — Case 18a proves nothing, rc=$RC. Output: $OUT"
fi

# --- Cases 22–24: the WRITE READ-BACK (D1) — a write the board did not accept ------
# --- (or a board that cannot be re-read) is WRITE-FAILED, never a silent STAMPED -----
# The stamp leg and the downgrade leg each RE-READ the board after writing and assert
# the label set they meant to produce. Exit codes are never trusted: the sensor is the
# read-back. The stamp reads the board ONCE before its preconditions (bead.py check is
# stubbed here and reads nothing), so BR_SHOW_BUDGET=1 lets that read through and kills the
# next one: the read-back after the write (Case 23), or the downgrade's own re-read when the
# receipt gate refuses first (Case 24).

# Case 22: a FAILED `br label add` — the board is not updated, the read-back refuses.
# bd-clean is a never-stamped bead, so the read-back cannot find an earlier refined.
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" BR_LABEL_FAIL=1 bash "$STAMP" bd-clean 2>&1); RC=$?
if [ "$RC" -eq 2 ] && echo "$OUT" | grep -q "WRITE-FAILED bd-clean" \
   && ! echo "$OUT" | grep -q "STAMPED"; then
  pass "Case 22: a rejected label write is WRITE-FAILED (rc 2), never a STAMPED"
else
  fail "Case 22: expected rc 2 + WRITE-FAILED and no STAMPED, rc=$RC. Output: $OUT"
fi

# Case 23: a DEAD READ after the write — the read-back cannot verify the stamp.
: >"$BR_LOG"
: >"$BR_SHOW_COUNT"
OUT=$(PATH="$MOCK:$PATH" BR_SHOW_BUDGET=1 bash "$STAMP" bd-clean 2>&1); RC=$?
if [ "$RC" -eq 2 ] && echo "$OUT" | grep -q "WRITE-FAILED bd-clean"; then
  pass "Case 23: a dead read after the write is WRITE-FAILED — the stamp is not trusted on exit codes"
else
  fail "Case 23: expected rc 2 + WRITE-FAILED, rc=$RC. Output: $OUT"
fi

# Case 24: a DEAD READ during the downgrade — a cannot-check, never "no stale stamp held".
: >"$BR_LOG"
: >"$BR_SHOW_COUNT"
OUT=$(PATH="$MOCK:$PATH" BR_SHOW_BUDGET=1 bash "$STAMP" bd-legacy-stale 2>&1); RC=$?
if [ "$RC" -eq 2 ] && echo "$OUT" | grep -q "WRITE-FAILED bd-legacy-stale"; then
  pass "Case 24: a dead read during the downgrade is WRITE-FAILED (rc 2), never 'no stale stamp held'"
else
  fail "Case 24: expected rc 2 + WRITE-FAILED, rc=$RC. Output: $OUT"
fi

# Case 25: a PARTIAL write — refined lands, the path_label add is rejected. The
# read-back must refuse with WRITE-FAILED, never STAMPED: path_label absence costs
# the same exit-2 as a refined/unrefined failure.
: >"$BR_LOG"
OUT=$(PATH="$MOCK:$PATH" BR_LABEL_FAIL_PATH=1 bash "$STAMP" bd-path-partial 2>&1); RC=$?
if [ "$RC" -eq 2 ] && echo "$OUT" | grep -q "WRITE-FAILED bd-path-partial" \
   && ! echo "$OUT" | grep -q "STAMPED"; then
  pass "Case 25: a rejected path_label write is WRITE-FAILED (rc 2), never a STAMPED"
else
  fail "Case 25: expected rc 2 + WRITE-FAILED and no STAMPED, rc=$RC. Output: $OUT"
fi

echo
if [ "$FAILURES" -eq 0 ]; then
  echo "$PASSES passed, $FAILURES failed — all stamp-refined fixpoint-receipt tests passed."
  exit 0
else
  echo "$FAILURES fixture test(s) FAILED."
  exit 1
fi
