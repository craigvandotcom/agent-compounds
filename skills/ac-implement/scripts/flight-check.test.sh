#!/usr/bin/env bash
#
# flight-check.test.sh — the RED/GREEN proof harness for flight-check.sh (ac-k25c.2).
#
# ASSURANCE
#   PROBE:      this file IS the probe — bash skills/ac-implement/scripts/flight-check.test.sh
#   SCHEDULE:   every scripts/run-all-proofs.sh run (repo-wide *.test.sh discovery),
#               scheduled by CI's `proofs` job.
#   MODE:       blocking
#   ON-FAILURE: closed
#
# It proves the named refusals FIRE and NAME THEMSELVES, that the flight receipt
# carries the RED assertion fingerprint close-gate hash-locks against, that the fingerprint
# has the two declared scopes from ONE writer, and — the load-bearing one — that a post-fix
# re-fingerprint is STRUCTURALLY unreachable rather than merely discouraged.
#
# Every case drives the real script against a synthetic bead body in a scratch root, with
# AC2_DRY_RUN=1 so the premise-failure routing is asserted without touching a board.
#
# Exit 0  every case passed
# Exit 1  at least one case failed
#
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
GATE="$HERE/flight-check.sh"

PASS=0
FAIL=0
ok()   { PASS=$(( PASS + 1 )); echo "  ok   — $*"; }
bad()  { FAIL=$(( FAIL + 1 )); echo "  FAIL — $*"; }

if [ ! -x "$GATE" ]; then
  echo "flight-check.test: flight-check.sh missing or not executable at $GATE"
  exit 1
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/ac-flight-test.XXXXXX") || { echo "flight-check.test: cannot create scratch dir"; exit 1; }
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/root" "$WORK/receipts" "$WORK/bodies" "$WORK/bin"
: >"$WORK/root/present-artifact.md"
printf 'assert one\nassert two\n' >"$WORK/root/existing-harness.test.sh"

# Hermetic br shim: CONSUMES now runs through bead.py's own public reader (ac-m9y4.3:
# `consumes`, `consumes_violations`, `delivers`, `delivers_symlink_violations`,
# `probe_shape_violation` — never `bead.py check`'s whole CLI, which also EXECUTES every
# probe and has no timeout of its own). `consumes_violations` shells to `br show --json
# <id>` on PATH (never $AC2_BR_CMD — that indirection is br-call.sh's, and bead.py is not
# one of its callers) only for a blocker whose artifact is still absent, to read the
# blocker's own `## Delivers` and see whether it promises the missing path; whether the
# blocker is CLOSED no longer matters (D3a: the blocker-closed premise is deleted, an
# artifact its own Delivers already promises is enough).
# `show` is scanned for its id ANYWHERE in the trailing args — bead.py calls
# `show --json <id>`, not this suite's old `show <id> --json`.
# AC_TEST_SHOW_FAIL=1 makes every show exit 3 (a blocker's own read is unverifiable).
cat >"$WORK/bin/br" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
  show)
    [ "${AC_TEST_SHOW_FAIL:-}" = "1" ] && exit 3
    shift
    id=""
    for a in "$@"; do case "$a" in --json) ;; *) id="$a" ;; esac; done
    case "$id" in
      ac-test-0001)
        # The STALE-STAMP leg (Refusal 5) reads the bead itself unconditionally once
        # premises hold this far — labels:[] means it holds no `refined` and that leg
        # correctly skips re-gating.
        if [ "${AC_TEST_REFINED:-}" = "1" ]; then
          echo '[{"id":"ac-test-0001","labels":["refined"],"comments":[]}]'
        else
          echo '[{"id":"ac-test-0001","labels":[]}]'
        fi ;;
      blocker-promises)
        printf '[{"id":"blocker-promises","description":"## Delivers\\n- `skills/never-built/absent-artifact.md` — the thing this bead builds on\\n"}]\n' ;;
      blocker-silent)
        printf '[{"id":"blocker-silent","description":"## Delivers\\n- `skills/other/unrelated.md` — a different artifact entirely\\n"}]\n' ;;
      *) exit 3 ;;  # exact-id miss: not on the board under that spelling
    esac ;;
  *) echo '{}' ;;
esac
STUB
chmod +x "$WORK/bin/br"

# run <body-file> [extra env assignments…] -> stdout+stderr in RUN_OUT, status in RUN_RC
RUN_OUT=""
RUN_RC=0
run() {
  local body="$1"; shift
  RUN_OUT=$(env AC2_DRY_RUN=1 AC2_FLIGHT_DIR="$WORK/receipts" PATH="$WORK/bin:$PATH" "$@" \
    bash "$GATE" ac-test-0001 --body-file "$body" --root "$WORK/root" 2>&1)
  RUN_RC=$?
}

# ---------------------------------------------------------------------------------------
echo "flight-check.test: case 1 — premises hold and a RED is observed -> cleared, receipt written"
# ---------------------------------------------------------------------------------------
cat >"$WORK/bodies/clear.md" <<'BODY'
## Intent
A bead whose premises hold and whose second probe is honestly red.

## Acceptance Criteria
- The thing that already holds.
  Probe: `true` — tier: none
- The thing this bead has yet to build.
  Probe: `test -e ./not-built-yet.md` — tier: none

## Consumes
- none
BODY
run "$WORK/bodies/clear.md"
[ "$RUN_RC" -eq 0 ] && ok "exit 0 when premises hold" || bad "expected exit 0, got $RUN_RC: $RUN_OUT"
RECEIPT="$WORK/receipts/ac-test-0001.flight-receipt"
if [ -f "$RECEIPT" ]; then
  ok "the flight receipt was written"
  grep -q '^FLIGHT-RECEIPT v1' "$RECEIPT" && ok "receipt carries its format marker" \
    || bad "receipt has no FLIGHT-RECEIPT version marker"
  grep -q "^red-probe: test -e ./not-built-yet.md$" "$RECEIPT" \
    && ok "the recorded RED is the probe that actually failed, not the green one" \
    || bad "receipt names the wrong RED probe: $(grep '^red-probe:' "$RECEIPT")"
  grep -q '^premise: PASS' "$RECEIPT" && ok "receipt records the premise pass it rests on" \
    || bad "receipt does not record the premise pass"
else
  bad "no receipt at $RECEIPT"
fi

# ---------------------------------------------------------------------------------------
echo "flight-check.test: case 2 — the named refusals fire and each NAMES itself"
# ---------------------------------------------------------------------------------------

# 2a CONSUMES, via bead.py check (ac-m9y4.3) — the artifact is absent and no blocker is
# named to check a promise against.
cat >"$WORK/bodies/consumes.md" <<'BODY'
## Acceptance Criteria
- Something.
  Probe: `test -e ./nope.md` — tier: none

## Consumes
- -> skills/never-built/absent-artifact.md
BODY
run "$WORK/bodies/consumes.md"
[ "$RUN_RC" -eq 1 ] && ok "CONSUMES refusal exits 1 (routing decision, not an error)" \
  || bad "CONSUMES: expected exit 1, got $RUN_RC"
printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: CONSUMES' \
  && ok "CONSUMES refusal names its class" || bad "CONSUMES class not named: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'absent-artifact.md' \
  && ok "CONSUMES refusal names WHICH artifact is absent" || bad "CONSUMES did not name the artifact"
printf '%s' "$RUN_OUT" | grep -q 'NEXT: pick' \
  && ok "a routed premise failure tells the worker what to do next (NEXT: pick)" \
  || bad "no NEXT: pick after a routed premise failure: $RUN_OUT"

# 2a' CONSUMES passes when the artifact IS on the tree — no blocker read needed at all.
cat >"$WORK/bodies/consumes-ok.md" <<'BODY'
## Acceptance Criteria
- Something.
  Probe: `test -e ./nope.md` — tier: none

## Consumes
- upstream -> ./present-artifact.md
BODY
run "$WORK/bodies/consumes-ok.md"
[ "$RUN_RC" -eq 0 ] && ok "CONSUMES clears when the artifact is present" \
  || bad "CONSUMES(ok): expected exit 0, got $RUN_RC: $RUN_OUT"

# 2a'' A Consumes line written with `→` is the same premise as `->` — no blocker read
# needed here either, since the artifact already exists.
printf '## Acceptance Criteria\n- Something.\n  Probe: `test -e ./nope.md` — tier: none\n\n## Consumes\n- upstream → ./present-artifact.md\n' \
  >"$WORK/bodies/consumes-arrow.md"
run "$WORK/bodies/consumes-arrow.md"
[ "$RUN_RC" -eq 0 ] && ok "CONSUMES reads a → line the same as ->" \
  || bad "CONSUMES(arrow): expected exit 0, got $RUN_RC: $RUN_OUT"

# 2a''' the looser premise this bead lands (D3a): an absent artifact is still fine when
# its blocker's OWN `## Delivers` promises the exact same path — the blocker need not be
# CLOSED. This is the behaviour bead.py check adds that flight-check's own hand-rolled
# Consumes leg never had.
cat >"$WORK/bodies/consumes-promised.md" <<'BODY'
## Acceptance Criteria
- Something.
  Probe: `test -e ./nope.md` — tier: none

## Consumes
- blocker-promises -> skills/never-built/absent-artifact.md
BODY
run "$WORK/bodies/consumes-promised.md"
[ "$RUN_RC" -eq 0 ] && ok "CONSUMES clears when the blocker's own Delivers promises the artifact" \
  || bad "CONSUMES(promised): expected exit 0, got $RUN_RC: $RUN_OUT"

# 2a'''' the blocker resolves but its Delivers does NOT promise the missing artifact —
# still refused, naming both halves.
cat >"$WORK/bodies/consumes-not-promised.md" <<'BODY'
## Acceptance Criteria
- Something.
  Probe: `test -e ./nope.md` — tier: none

## Consumes
- blocker-silent -> skills/never-built/absent-artifact.md
BODY
run "$WORK/bodies/consumes-not-promised.md"
[ "$RUN_RC" -eq 1 ] && printf '%s' "$RUN_OUT" | grep -q "blocker 'blocker-silent' does not promise it" \
  && ok "CONSUMES refuses when the blocker's own Delivers does not promise the artifact" \
  || bad "CONSUMES(not-promised): expected a named refusal, got rc=$RUN_RC: $RUN_OUT"

# 2a''''' an unfilled <placeholder> artifact always refuses, regardless of any blocker.
cat >"$WORK/bodies/consumes-placeholder.md" <<'BODY'
## Acceptance Criteria
- Something.
  Probe: `test -e ./nope.md` — tier: none

## Consumes
- blocker-promises -> skills/<name>/thing.md
BODY
run "$WORK/bodies/consumes-placeholder.md"
[ "$RUN_RC" -eq 1 ] && printf '%s' "$RUN_OUT" | grep -q 'unfilled <placeholder>' \
  && ok "CONSUMES refuses an unfilled <placeholder> artifact" \
  || bad "CONSUMES(placeholder): expected a named refusal, got rc=$RUN_RC: $RUN_OUT"

# 2a'''''' a blocker's own read is unverifiable (br show refuses entirely, not merely a
# prefix miss) — NOT-GATED, never a fabricated refusal. bead.py's Consumes reader resolves
# EXACT ids only (no prefix-resolution fallback — that mechanism lived in flight-check's
# own deleted code, never in bead.py); an id this stub does not know at all stands in for
# an unresolvable blocker of any shape.
cat >"$WORK/bodies/consumes-blocker-unreadable.md" <<'BODY'
## Acceptance Criteria
- Something.
  Probe: `test -e ./nope.md` — tier: none

## Consumes
- blocker-unknown -> skills/never-built/absent-artifact.md (the thing this bead builds on)
BODY
run "$WORK/bodies/consumes-blocker-unreadable.md"
[ "$RUN_RC" -eq 2 ] && ok "an unresolvable blocker read is NOT-GATED, not a fabricated refusal" \
  || bad "CONSUMES(unreadable blocker): expected exit 2, got $RUN_RC: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'NOT-GATED' \
  && ok "the unreadable-blocker case carries the NOT-GATED token" || bad "no NOT-GATED token: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'NEXT: handback' \
  && ok "NOT-GATED tells the worker what to do next (NEXT: handback)" || bad "no NEXT: handback: $RUN_OUT"

# 2f a banned probe shape (bead.py's own rule, ac-m9y4.3's new claim-time reach) maps to
# RED — a probe built only from a bare `grep -c` can never bank a valid RED either.
cat >"$WORK/bodies/probe-shape.md" <<'BODY'
## Acceptance Criteria
- A count-only probe that always exits 0 on any match.
  Probe: `grep -c NEEDLE ./haystack.md` — tier: none

## Consumes
- none
BODY
run "$WORK/bodies/probe-shape.md"
[ "$RUN_RC" -eq 1 ] && ok "a banned probe shape refuses exit 1 (routing decision)" \
  || bad "probe-shape: expected exit 1, got $RUN_RC: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: RED' \
  && ok "a banned probe shape is mapped to RED" || bad "probe-shape did not map to RED: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'bare `grep -c`' \
  && ok "the banned-shape refusal names which rule fired" || bad "banned-shape reason not named: $RUN_OUT"

# 2g bead.py missing or crashing is NOT-GATED, never a silent pass (the plan's fail-closed
# rule for every adopting gate).
run "$WORK/bodies/clear.md" BEAD_PY_TOOL=/definitely/not/a/real/path/bead.py
[ "$RUN_RC" -eq 2 ] && ok "a missing bead.py is NOT-GATED" \
  || bad "bead.py missing: expected exit 2, got $RUN_RC: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'NOT-GATED' && ok "the missing-bead.py case carries the NOT-GATED token" \
  || bad "no NOT-GATED token: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'NEXT: handback' && ok "missing bead.py tells the worker what to do next" \
  || bad "no NEXT: handback: $RUN_OUT"

cat >"$WORK/bin/bead-crash.py" <<'PY'
import sys
sys.exit(99)
PY
run "$WORK/bodies/clear.md" BEAD_PY_TOOL="$WORK/bin/bead-crash.py"
[ "$RUN_RC" -eq 2 ] && ok "a crashing bead.py (an exit code this leg does not recognise) is NOT-GATED, not a silent pass" \
  || bad "bead.py crash: expected exit 2, got $RUN_RC: $RUN_OUT"

# 2b ENVIRONMENT — a declared env precondition, not mere artifact existence.
cat >"$WORK/bodies/env.md" <<'BODY'
## Intent
Requires-env: AC2_FLIGHT_TEST_PROD_ONLY

## Acceptance Criteria
- A live-DB criterion that only holds in the prod-shaped environment.
  Probe: `test -e ./nope.md` — tier: none

## Consumes
- none
BODY
run "$WORK/bodies/env.md"
[ "$RUN_RC" -eq 1 ] && ok "ENVIRONMENT refusal exits 1" || bad "ENVIRONMENT: expected exit 1, got $RUN_RC"
printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: ENVIRONMENT' \
  && ok "ENVIRONMENT refusal names its class" || bad "ENVIRONMENT class not named: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'AC2_FLIGHT_TEST_PROD_ONLY' \
  && ok "ENVIRONMENT refusal names WHICH precondition failed" || bad "ENVIRONMENT did not name the variable"
run "$WORK/bodies/env.md" AC2_FLIGHT_TEST_PROD_ONLY=1
[ "$RUN_RC" -eq 0 ] && ok "ENVIRONMENT clears once the precondition actually holds" \
  || bad "ENVIRONMENT(ok): expected exit 0, got $RUN_RC: $RUN_OUT"

# 2b' ENVIRONMENT — a probe whose interpreter is missing would report a FALSE red.
cat >"$WORK/bodies/env-cmd.md" <<'BODY'
## Acceptance Criteria
- A criterion probed by a tool this box does not have.
  Probe: `ac-definitely-not-installed --check` — tier: none

## Consumes
- none
BODY
run "$WORK/bodies/env-cmd.md"
printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: ENVIRONMENT' \
  && ok "a missing probe interpreter is caught as ENVIRONMENT, not banked as a false RED" \
  || bad "missing interpreter was not caught: $RUN_OUT"

# 2c PERISHABLE — external state re-asserted at claim, because refine-time answers decay.
cat >"$WORK/bodies/perish.md" <<'BODY'
## Intent
Perishable: the legacy_schema.entries column still exists :: false

## Acceptance Criteria
- Something.
  Probe: `test -e ./nope.md` — tier: none

## Consumes
- none
BODY
run "$WORK/bodies/perish.md"
[ "$RUN_RC" -eq 1 ] && ok "PERISHABLE refusal exits 1" || bad "PERISHABLE: expected exit 1, got $RUN_RC"
printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: PERISHABLE' \
  && ok "PERISHABLE refusal names its class" || bad "PERISHABLE class not named: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'legacy_schema.entries column' \
  && ok "PERISHABLE refusal quotes the claim that stopped holding" || bad "PERISHABLE did not quote the claim"

# 2d RED — every named probe is already green, so there is no RED to record.
cat >"$WORK/bodies/nored.md" <<'BODY'
## Acceptance Criteria
- Already true at HEAD.
  Probe: `true` — tier: none
- Also already true at HEAD.
  Probe: `test -e ./present-artifact.md` — tier: none

## Consumes
- none
BODY
run "$WORK/bodies/nored.md"
[ "$RUN_RC" -eq 1 ] && ok "no-RED refusal exits 1" || bad "RED: expected exit 1, got $RUN_RC"
printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: RED' \
  && ok "no-RED refusal names its class" || bad "RED class not named: $RUN_OUT"

# 2e HANG — a probe that never exits refuses as ENVIRONMENT, so the bead is stamped, not re-picked.
cat >"$WORK/bodies/hang.md" <<'BODY'
## Acceptance Criteria
- Watches instead of exiting.
  Probe: `sleep 30` — tier: none

## Consumes
- none
BODY
run "$WORK/bodies/hang.md" AC2_PROBE_TIMEOUT=1
[ "$RUN_RC" -eq 1 ] && printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: ENVIRONMENT — probe .sleep 30. did not exit' \
  && ok "a hanging probe refuses as ENVIRONMENT within the timeout" \
  || bad "HANG: expected exit 1 + ENVIRONMENT timeout, got $RUN_RC: $RUN_OUT"

# All four, distinctly named — the AC is "names WHICH of the four fired".
CLASSES=$(for b in consumes env perish nored; do
  run "$WORK/bodies/$b.md"
  printf '%s\n' "$RUN_OUT" | grep -o 'PREMISE-FAILED: [A-Z]*'
done | sort -u | wc -l | awk '{print $1}')
[ "$CLASSES" -eq 4 ] && ok "all four refusal classes are distinct and self-naming" \
  || bad "expected 4 distinct refusal classes, saw $CLASSES"

# ---------------------------------------------------------------------------------------
echo "flight-check.test: case 3 — one writer, one receipt format, receipts APPEND"
# ---------------------------------------------------------------------------------------
rm -f "$WORK/receipts/ac-test-0001.flight-receipt"
# (b') at claim, for a bead that delivers its own harness: the harness does not exist yet.
cat >"$WORK/bodies/ownharness-claim.md" <<'BODY'
## Acceptance Criteria
- The bead delivers its own harness, which does not exist at claim.
  Probe: `test -x ./own.test.sh && bash ./own.test.sh` — tier: none

## Consumes
- none
BODY
run "$WORK/bodies/ownharness-claim.md"

# (b) re-invocation, once the harness IS written and BEFORE any fix.
cat >"$WORK/bodies/ownharness-written.md" <<'BODY'
## Acceptance Criteria
- The harness now exists and is honestly red against the unfixed tree.
  Probe: `test -f ./existing-harness.test.sh && grep -q FIXED ./existing-harness.test.sh` — tier: none

## Consumes
- none
BODY
run "$WORK/bodies/ownharness-written.md"
[ "$(grep -c '^FLIGHT-RECEIPT v1' "$RECEIPT")" -ge 2 ] \
  && ok "receipts APPEND, so close-gate reads the last-observed RED" \
  || bad "receipts did not append — the re-invocation lost the earlier moment"

# ---------------------------------------------------------------------------------------
echo "flight-check.test: case 4 — a post-fix receipt is STRUCTURALLY unreachable"
# ---------------------------------------------------------------------------------------
# The same bead, after the fix: the probe is now GREEN, so the only writer of the receipt
# refuses. There is no path that banks a RED after the diff — which is what makes the receipt
# a temporal anchor rather than a formality.
printf 'FIXED\n' >>"$WORK/root/existing-harness.test.sh"
RECEIPTS_BEFORE=$(grep -c '^FLIGHT-RECEIPT v1' "$RECEIPT")
run "$WORK/bodies/ownharness-written.md"
[ "$RUN_RC" -eq 1 ] && printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: RED' \
  && ok "after the fix the writer refuses — a RED cannot be banked post-diff" \
  || bad "post-fix re-invocation did not refuse (rc=$RUN_RC): $RUN_OUT"
[ "$(grep -c '^FLIGHT-RECEIPT v1' "$RECEIPT")" -eq "$RECEIPTS_BEFORE" ] \
  && ok "the refused run appended NO receipt — the anchor is unchanged" \
  || bad "the post-fix run appended a receipt anyway"

# ---------------------------------------------------------------------------------------
echo "flight-check.test: case 5 — a gate that cannot verify says so and FAILS"
# ---------------------------------------------------------------------------------------
cat >"$WORK/bodies/noprobe.md" <<'BODY'
## Intent
A bead with no extractable probe at all.

## Acceptance Criteria
- Diff the file and eyeball it.

## Consumes
- none
BODY
run "$WORK/bodies/noprobe.md"
[ "$RUN_RC" -eq 2 ] && ok "zero extractable probes exits 2, not 0 — scanned-nothing is not a pass" \
  || bad "no-probe body: expected exit 2, got $RUN_RC"
printf '%s' "$RUN_OUT" | grep -q 'NOT-GATED' \
  && ok "the unverifiable case carries the NOT-GATED token" || bad "no NOT-GATED token: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'NEXT: handback' \
  && ok "a NOT-GATED refusal tells the worker what to do next (NEXT: handback)" \
  || bad "no NEXT: handback on a NOT-GATED refusal: $RUN_OUT"

RUN_OUT=$(env AC2_DRY_RUN=1 AC2_FLIGHT_DIR="$WORK/receipts" bash "$GATE" ac-test-0001 \
  --body-file "$WORK/bodies/does-not-exist.md" --root "$WORK/root" 2>&1); RUN_RC=$?
[ "$RUN_RC" -eq 2 ] && ok "an unreadable bead body exits 2 (fail closed)" \
  || bad "unreadable body: expected exit 2, got $RUN_RC"

RUN_OUT=$(env AC2_DRY_RUN=1 bash "$GATE" 2>&1); RUN_RC=$?
[ "$RUN_RC" -eq 2 ] && ok "no bead id exits 2" || bad "missing bead id: expected exit 2, got $RUN_RC"

# ---------------------------------------------------------------------------------------
echo "flight-check.test: case 6 — the routing decision, and the birth declaration"
# ---------------------------------------------------------------------------------------
run "$WORK/bodies/perish.md"
for want in 'br comments add' 'PREMISE-FAILED-prefixed title' "--status open --assignee"; do
  printf '%s' "$RUN_OUT" | grep -q -- "$want" \
    && ok "premise failure routes: $want" || bad "routing step missing: $want"
done

DECL_MISSING=""
for field in 'PROBE:' 'SCHEDULE:' 'MODE:' 'ON-FAILURE:'; do
  grep -q "$field" "$GATE" || DECL_MISSING="$DECL_MISSING $field"
done
[ -z "$DECL_MISSING" ] && ok "flight-check.sh carries its 4-field assurance declaration at birth" \
  || bad "flight-check.sh declares no$DECL_MISSING"

# ---------------------------------------------------------------------------------------
echo "flight-check.test: case 7 — --check-only answers the question and writes nothing"
# ---------------------------------------------------------------------------------------
# refly.sh re-asks every stamped bead through this flag; a check that routed or wrote a
# receipt on the way would re-stamp or pre-certify — either is a write with no observer.
CO_DIR="$WORK/receipts-check-only"; mkdir -p "$CO_DIR"
RUN_OUT=$(env AC2_FLIGHT_DIR="$CO_DIR" PATH="$WORK/bin:$PATH" \
  bash "$GATE" ac-test-0001 --body-file "$WORK/bodies/perish.md" --root "$WORK/root" --check-only 2>&1)
RUN_RC=$?
[ "$RUN_RC" -eq 1 ] && ok "check-only: a failing premise exits 1" \
  || bad "check-only(fail): expected exit 1, got $RUN_RC: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: PERISHABLE' && ok "check-only: the refusal still names its class" \
  || bad "check-only(fail): class not named: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -qE 'ROUTE|br comments add|br update' \
  && bad "check-only(fail): routed a premise failure it was told not to write: $RUN_OUT" \
  || ok "check-only: nothing is routed on failure"

RUN_OUT=$(env AC2_FLIGHT_DIR="$CO_DIR" PATH="$WORK/bin:$PATH" \
  bash "$GATE" ac-test-0001 --body-file "$WORK/bodies/clear.md" --root "$WORK/root" --check-only 2>&1)
RUN_RC=$?
[ "$RUN_RC" -eq 0 ] && ok "check-only: a flyable bead exits 0" \
  || bad "check-only(pass): expected exit 0, got $RUN_RC: $RUN_OUT"
[ ! -e "$CO_DIR/ac-test-0001.flight-receipt" ] && ok "check-only: no receipt is written on pass" \
  || bad "check-only(pass): a receipt was written — a re-check must not pre-certify a RED"

# ---------------------------------------------------------------------------------------
echo "flight-check.test: case 8 — a stale \`refined\` stamp is re-gated at claim (ac-l7xt)"
# ---------------------------------------------------------------------------------------
# A stamp written under an older contract survives every later pass unless something
# re-checks it where it is spent. The fixture: a scratch repo whose bead delivers an
# EXISTING path and has no `## Seams` section — stamped `refined` under a looser contract.
# flight-check must refuse it with stale-stamp, the stamp gate must strip the label, and
# after the section is added flight-check must clear the bead.
R2="$WORK/root2"; mkdir -p "$R2"
mkdir -p "$R2/fix"
printf 'the re-gate fixture deliverable\n' >"$R2/fix/fixture-deliverable.md"
printf 'references fix/fixture-deliverable\n' >"$R2/fix/referrer.txt"
git -C "$R2" init -q
git -C "$R2" -c user.email=f@f -c user.name=f add -A
git -C "$R2" -c user.email=f@f -c user.name=f commit -qm fixture

B2="$WORK/bin2"; mkdir -p "$B2"
cat >"$B2/br" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
  show)   shift; id=""; json=""
          while [ $# -gt 0 ]; do case "$1" in --json) json=1 ;; *) id="$1" ;; esac; shift; done
          [ "$id" = ac-l7xt-fix ] && cat "${AC_FIXTURE_JSON:?}" || exit 3 ;;
  label)  printf '%s\n' "$*" >> "${AC_LABEL_LOG:?}"
          # MUTATE the fixture so stamp-refined's READ-BACK (ac-heyt.7) sees the write:
          # the downgrade leg asserts refined is gone and unrefined present on re-read.
          op="${2:-}"; id="${3:-}"; name="${4:-}"
          [ "$op" = add ] || [ "$op" = remove ] || exit 0
          [ -n "${AC_FIXTURE_JSON:-}" ] && [ -f "$AC_FIXTURE_JSON" ] || exit 0
          tmp="${AC_FIXTURE_JSON}.tmp"
          jq --arg op "$op" --arg name "$name" \
            'if $op == "add" then .labels = ((.labels // []) + [$name] | unique) else .labels = ((.labels // []) - [$name]) end' \
            "$AC_FIXTURE_JSON" >"$tmp" && mv "$tmp" "$AC_FIXTURE_JSON"
          exit 0 ;;
  comments) exit 0 ;;
  update) exit 0 ;;
  *) exit 3 ;;
esac
STUB
chmod +x "$B2/br"

cat >"$WORK/fix-desc1.md" <<'BODY'
## Intent
Re-gate fixture: a plan-less deliverable owes a Seams section.

## Acceptance Criteria
- The deliverable is present.
  Probe: `test -f fix/fixture-deliverable.md` — tier: none
- The referrer is present.
  Probe: `test -f fix/referrer.txt` — tier: none
- The absent artifact is still absent.
  Probe: `test -f fixture-absent.md` — tier: none

## Delivers
- `fix/fixture-deliverable.md` — the re-gate fixture deliverable

## Consumes
- none
BODY
cat >"$WORK/fix-desc2.md" <<'BODY'
## Intent
Re-gate fixture: a plan-less deliverable owes a Seams section.

## Acceptance Criteria
- The deliverable is present.
  Probe: `test -f fix/fixture-deliverable.md` — tier: none
- The referrer is present.
  Probe: `test -f fix/referrer.txt` — tier: none
- The absent artifact is still absent.
  Probe: `test -f fixture-absent.md` — tier: none

## Delivers
- `fix/fixture-deliverable.md` — the re-gate fixture deliverable

## Seams
- fix/fixture-deliverable.md · reads — the fixture referrer cites it

## Consumes
- none
BODY
# Every origin now owes the fixpoint receipt (ac-m9y4.7): a fixture meant to reach a real
# STAMP through the stamp gate carries one.
FIXTURE_RECEIPT='POLISH-FIXPOINT: mode=bead rounds=2 sha256=deadbeefcafebabe at=2026-08-27T00:00:00Z engine=polish-fixpoint.sh'
mk_json() { jq -n --arg d "$(cat "$1")" --argjson c "${2:-[]}" \
  '{id:"ac-l7xt-fix",issue_type:"task",labels:["origin:ac-triage","refined","refine-full"],description:$d,comments:$c}'; }

: >"$WORK/labels1.log"
mk_json "$WORK/fix-desc1.md" "[]" >"$WORK/fix1.json"
RUN_OUT=$(env AC2_DRY_RUN=1 AC2_FLIGHT_DIR="$WORK/receipts2" PATH="$B2:$PATH" \
  AC_FIXTURE_JSON="$WORK/fix1.json" AC_LABEL_LOG="$WORK/labels1.log" \
  bash "$GATE" ac-l7xt-fix --body-file "$WORK/fix-desc1.md" --root "$R2" 2>&1)
RUN_RC=$?
[ "$RUN_RC" -eq 1 ] && ok "stale stamp: flight-check refuses with exit 1" \
  || bad "stale stamp: expected exit 1, got $RUN_RC: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'STALE-STAMP' && ok "stale stamp: the refusal names its class" \
  || bad "stale stamp: class not named: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'fixpoint receipt' && ok "stale stamp: the stamp gate's own refusal (missing fixpoint receipt) surfaced" \
  || bad "stale stamp: stamp-gate refusal missing: $RUN_OUT"
grep -q 'remove ac-l7xt-fix refined' "$WORK/labels1.log" && grep -q 'add ac-l7xt-fix unrefined' "$WORK/labels1.log" \
  && ok "stale stamp: the downgrade leg stripped refined and added unrefined" \
  || bad "stale stamp: downgrade did not run: $(cat "$WORK/labels1.log")"
printf '%s' "$RUN_OUT" | grep -q 'ROUTE (dry-run)' && ok "stale stamp: routed as a premise failure" \
  || bad "stale stamp: not routed: $RUN_OUT"

# ...and after the Seams section is added, the same bead clears for flight.
: >"$WORK/labels2.log"
mk_json "$WORK/fix-desc2.md" "[{\"text\":\"$FIXTURE_RECEIPT\"}]" >"$WORK/fix2.json"
RUN_OUT=$(env AC2_DRY_RUN=1 AC2_FLIGHT_DIR="$WORK/receipts2" PATH="$B2:$PATH" \
  AC_FIXTURE_JSON="$WORK/fix2.json" AC_LABEL_LOG="$WORK/labels2.log" \
  bash "$GATE" ac-l7xt-fix --body-file "$WORK/fix-desc2.md" --root "$R2" 2>&1)
RUN_RC=$?
[ "$RUN_RC" -eq 0 ] && ok "stale stamp: with the Seams section, flight-check clears the bead" \
  || bad "stale stamp: expected exit 0, got $RUN_RC: $RUN_OUT"
[ -e "$WORK/receipts2/ac-l7xt-fix.flight-receipt" ] && ok "stale stamp: cleared bead wrote its RED receipt" \
  || bad "stale stamp: no receipt after clearing"
grep -q 'add ac-l7xt-fix refined' "$WORK/labels2.log" && ok "stale stamp: the re-gate re-stamped on the way through" \
  || bad "stale stamp: re-gate did not stamp: $(cat "$WORK/labels2.log")"

# ---------------------------------------------------------------------------------------
echo "flight-check.test: case 8b — the refined stamp is re-gated at CLAIM time, not on every re-run"
# ---------------------------------------------------------------------------------------
# Reuses case 8's stub br (B2), root (R2) and the stale-contract body (fix-desc1.md, no
# Seams section — the body that made the stamp gate downgrade in case 8). Each sub-case
# adds a `comments` array to the fixture JSON and pre-seeds a flight receipt directly, so
# the skip decision can be driven without a prior flight-check run writing it.
mk_json_c() { jq -n --arg d "$(cat "$1")" --argjson c "$2" \
  '{id:"ac-l7xt-fix",issue_type:"task",labels:["origin:ac-triage","refined","refine-full"],description:$d,comments:$c}'; }
write_receipt() { mkdir -p "$(dirname "$1")"; cat >"$1" <<EOF
FLIGHT-RECEIPT v1
bead: ac-l7xt-fix
at: $2
tree: $(git -C "$R2" rev-parse HEAD)
premise: PASS consumes=0 environment=0 perishable=0
freshness-key: tree=$(git -C "$R2" rev-parse HEAD);tracked=clean
red-probe: test -f fixture-absent.md
red-exit: 1
red-green-siblings: 2 of 3 probe(s) already green

EOF
}

# 8b(a) — CLAIM before the receipt: the prior run in THIS claim already re-gated it. A
# stale-contract body must NOT bounce; the stamp leg is skipped, not re-run.
: >"$WORK/labels8b-a.log"
write_receipt "$WORK/receipts8b-a/ac-l7xt-fix.flight-receipt" "2024-01-02T00:00:00Z"
mk_json_c "$WORK/fix-desc1.md" '[{"text":"CLAIM: someone","created_at":"2024-01-01T00:00:00Z"}]' >"$WORK/fix8b-a.json"
RUN_OUT=$(env AC2_DRY_RUN=1 AC2_FLIGHT_DIR="$WORK/receipts8b-a" PATH="$B2:$PATH" \
  AC_FIXTURE_JSON="$WORK/fix8b-a.json" AC_LABEL_LOG="$WORK/labels8b-a.log" \
  bash "$GATE" ac-l7xt-fix --body-file "$WORK/fix-desc1.md" --root "$R2" 2>&1)
RUN_RC=$?
[ "$RUN_RC" -eq 0 ] && ok "8b(a): receipt after claim -> a stale-contract body does not bounce" \
  || bad "8b(a): expected exit 0, got $RUN_RC: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'STAMP skipped' && ok "8b(a): output names the skip" \
  || bad "8b(a): no STAMP skipped line: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'STAMP ok' && bad "8b(a): STAMP ok printed after a skip: $RUN_OUT" \
  || ok "8b(a): STAMP ok does not print after a skip"
grep -q 'remove ac-l7xt-fix refined' "$WORK/labels8b-a.log" \
  && bad "8b(a): the stamp gate ran anyway (label log): $(cat "$WORK/labels8b-a.log")" \
  || ok "8b(a): the stamp gate never ran — no downgrade in the label log"

# 8b(b) — receipt OLDER than a newer CLAIM: the receipt predates this claim, so it is not
# evidence of a re-gate within it. STALE-STAMP must fire and the stamp must downgrade.
: >"$WORK/labels8b-b.log"
write_receipt "$WORK/receipts8b-b/ac-l7xt-fix.flight-receipt" "2024-01-01T00:00:00Z"
mk_json_c "$WORK/fix-desc1.md" '[{"text":"CLAIM: someone","created_at":"2024-01-02T00:00:00Z"}]' >"$WORK/fix8b-b.json"
RUN_OUT=$(env AC2_DRY_RUN=1 AC2_FLIGHT_DIR="$WORK/receipts8b-b" PATH="$B2:$PATH" \
  AC_FIXTURE_JSON="$WORK/fix8b-b.json" AC_LABEL_LOG="$WORK/labels8b-b.log" \
  bash "$GATE" ac-l7xt-fix --body-file "$WORK/fix-desc1.md" --root "$R2" 2>&1)
RUN_RC=$?
[ "$RUN_RC" -eq 1 ] && ok "8b(b): receipt older than the claim -> STALE-STAMP fires" \
  || bad "8b(b): expected exit 1, got $RUN_RC: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'STALE-STAMP' && ok "8b(b): the refusal names its class" \
  || bad "8b(b): STALE-STAMP not named: $RUN_OUT"
grep -q 'remove ac-l7xt-fix refined' "$WORK/labels8b-b.log" \
  && ok "8b(b): the stamp downgraded refined" \
  || bad "8b(b): no downgrade in the label log: $(cat "$WORK/labels8b-b.log")"

# 8b(c) — a receipt is present but there is no CLAIM comment at all: the skip's other key
# is empty, so the gate runs exactly as it does today (fail closed on the stale contract).
: >"$WORK/labels8b-c.log"
write_receipt "$WORK/receipts8b-c/ac-l7xt-fix.flight-receipt" "2024-01-01T00:00:00Z"
mk_json_c "$WORK/fix-desc1.md" '[]' >"$WORK/fix8b-c.json"
RUN_OUT=$(env AC2_DRY_RUN=1 AC2_FLIGHT_DIR="$WORK/receipts8b-c" PATH="$B2:$PATH" \
  AC_FIXTURE_JSON="$WORK/fix8b-c.json" AC_LABEL_LOG="$WORK/labels8b-c.log" \
  bash "$GATE" ac-l7xt-fix --body-file "$WORK/fix-desc1.md" --root "$R2" 2>&1)
RUN_RC=$?
[ "$RUN_RC" -eq 1 ] && ok "8b(c): no CLAIM comment -> the gate runs" \
  || bad "8b(c): expected exit 1, got $RUN_RC: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'STALE-STAMP' && ok "8b(c): the refusal names its class" \
  || bad "8b(c): STALE-STAMP not named: $RUN_OUT"
grep -q 'remove ac-l7xt-fix refined' "$WORK/labels8b-c.log" \
  && ok "8b(c): the stamp gate ran and downgraded refined" \
  || bad "8b(c): no downgrade in the label log: $(cat "$WORK/labels8b-c.log")"

# ---------------------------------------------------------------------------------------
echo "flight-check.test: case 8c — a predecessor's new referrer does NOT bounce the stamp (ac-ftfz.6)"
# ---------------------------------------------------------------------------------------
# The measured failure this bead retired: a predecessor commits a new referrer after a
# receipt was written, a stored-count comparison read the bead as stale and downgraded
# `refined`. Nothing stores a count now, so a predecessor's new file alone never bounces
# either check-only or the claim-time gate.
R3="$WORK/root3"; mkdir -p "$R3/fix"
printf 'the count fixture deliverable\n' >"$R3/fix/fixture-deliverable.md"
printf 'references fix/fixture-deliverable\n' >"$R3/fix/referrer.txt"
git -C "$R3" init -q
git -C "$R3" -c user.email=f@f -c user.name=f add -A
git -C "$R3" -c user.email=f@f -c user.name=f commit -qm initial

cat >"$WORK/count-desc.md" <<'BODY'
## Intent
A bead that must survive a predecessor landing unedited — no count to go stale.

## Acceptance Criteria
- The delivered artifact is present.
  Probe: `test -f fix/fixture-deliverable.md` — tier: none
- The absent artifact is still absent.
  Probe: `test -f fix/fixture-absent.md` — tier: none

## Delivers
- `fix/fixture-deliverable.md` — count fixture

## Seams
- fix/fixture-deliverable.md · reads — the fixture referrer cites it

## Consumes
- none
BODY

OLD_TREE3=$(git -C "$R3" rev-parse HEAD)
printf 'references fix/fixture-deliverable from the predecessor\n' >"$R3/fix/predecessor.txt"
git -C "$R3" -c user.email=f@f -c user.name=f add -A
git -C "$R3" -c user.email=f@f -c user.name=f commit -qm predecessor
NEW_TREE3=$(git -C "$R3" rev-parse HEAD)
COUNT_RECEIPTS="$WORK/receipts8c"; mkdir -p "$COUNT_RECEIPTS"
cat >"$COUNT_RECEIPTS/ac-l7xt-fix.flight-receipt" <<EOF
FLIGHT-RECEIPT v1
bead: ac-l7xt-fix
at: 2024-01-02T00:00:00Z
tree: $OLD_TREE3
premise: PASS consumes=0 environment=0 perishable=0
freshness-key: tree=$OLD_TREE3;tracked=clean
red-probe: test -f fix/fixture-absent.md
red-exit: 1
red-green-siblings: 1 of 2 probe(s) already green

EOF
: >"$WORK/labels8c-check.log"
mk_json_c "$WORK/count-desc.md" '[{"text":"CLAIM: someone","created_at":"2024-01-01T00:00:00Z"}]' >"$WORK/count8c.json"
RUN_OUT=$(env AC2_DRY_RUN=1 AC2_FLIGHT_DIR="$COUNT_RECEIPTS" PATH="$B2:$PATH" \
  AC_FIXTURE_JSON="$WORK/count8c.json" AC_LABEL_LOG="$WORK/labels8c-check.log" \
  bash "$GATE" ac-l7xt-fix --body-file "$WORK/count-desc.md" --root "$R3" --check-only 2>&1)
RUN_RC=$?
[ "$RUN_RC" -eq 0 ] \
  && ok "8c: check-only survives the predecessor's new referrer — nothing stale" \
  || bad "8c: expected exit 0 (no count to go stale), got rc=$RUN_RC: $RUN_OUT"

: >"$WORK/labels8c-gate.log"
mk_json_c "$WORK/count-desc.md" \
  "[{\"text\":\"CLAIM: someone\",\"created_at\":\"2024-01-01T00:00:00Z\"},{\"text\":\"$FIXTURE_RECEIPT\"}]" \
  >"$WORK/count8c-gate.json"
RUN_OUT=$(env AC2_DRY_RUN=1 AC2_FLIGHT_DIR="$COUNT_RECEIPTS" PATH="$B2:$PATH" \
  AC_FIXTURE_JSON="$WORK/count8c-gate.json" AC_LABEL_LOG="$WORK/labels8c-gate.log" \
  bash "$GATE" ac-l7xt-fix --body-file "$WORK/count-desc.md" --root "$R3" 2>&1)
RUN_RC=$?
[ "$RUN_RC" -eq 0 ] && printf '%s' "$RUN_OUT" | grep -q 'STAMP re-derived' \
  && ok "8c: claim-time gate re-derives on the new freshness key and still clears (STALE-STAMP never fires)" \
  || bad "8c: expected a re-derived, cleared claim, got rc=$RUN_RC: $RUN_OUT"
grep -q 'remove ac-l7xt-fix refined' "$WORK/labels8c-gate.log" \
  && bad "8c: the stamp gate downgraded refined over a predecessor's new referrer alone: $(cat "$WORK/labels8c-gate.log")" \
  || ok "8c: refined was never downgraded — the predecessor's new referrer is not staleness"
grep -q "freshness-key: tree=$NEW_TREE3;tracked=clean" "$COUNT_RECEIPTS/ac-l7xt-fix.flight-receipt" \
  && ok "8c: the cleared claim's receipt records the new tree's freshness key" \
  || bad "8c: receipt does not carry the new freshness key"

# ---------------------------------------------------------------------------------------
# case 9 (a refused resolved-blocker show is NOT-GATED, never a fabricated status) tested
# flight-check's own br-list prefix-resolution — deleted along with the rest of its
# hand-rolled Consumes parsing (ac-m9y4.3). bead.py's Consumes reader resolves EXACT ids
# only; the equivalent "an unresolvable blocker read is NOT-GATED" coverage now lives in
# case 2's consumes-blocker-unreadable.md.
# ---------------------------------------------------------------------------------------

# ---------------------------------------------------------------------------------------
echo "flight-check.test: case 10 — the RED is the first EXECUTING probe, static is only the fallback"
# ---------------------------------------------------------------------------------------
# A static probe (grep/test/ls/rg/find/stat, alone or joined by connectors) proves only
# that a file is absent or a pattern is unmatched — never that a fix runs and fails. An
# executing probe (anything else, e.g. invoking a script) is a real failing test. When
# both are red, the executing one is the recorded RED; a static-only bead is unchanged.
printf 'exit 1\n' >"$WORK/root/failing.test.sh"
chmod +x "$WORK/root/failing.test.sh"

# 10a — a failing grep (static) first, a failing test (executing) second -> the test wins.
cat >"$WORK/bodies/static-then-exec.md" <<'BODY'
## Acceptance Criteria
- A pattern that is not on the tree.
  Probe: `grep -q NEVER-MATCHES ./failing.test.sh` — tier: none
- A real test that is honestly red.
  Probe: `bash ./failing.test.sh` — tier: none

## Consumes
- none
BODY
run "$WORK/bodies/static-then-exec.md"
[ "$RUN_RC" -eq 0 ] && ok "10a: premises hold, RED observed" || bad "10a: expected exit 0, got $RUN_RC: $RUN_OUT"
grep -q '^red-probe: bash ./failing.test.sh$' "$RECEIPT" \
  && ok "10a: the first EXECUTING probe is the recorded RED, not the earlier static grep" \
  || bad "10a: wrong red-probe recorded: $(grep '^red-probe:' "$RECEIPT")"

# 10b — the executing probe comes FIRST, the static one second -> order does not matter,
# the executing probe still wins over a later static red.
cat >"$WORK/bodies/exec-then-static.md" <<'BODY'
## Acceptance Criteria
- A real test that is honestly red.
  Probe: `bash ./failing.test.sh` — tier: none
- A pattern that is not on the tree.
  Probe: `grep -q NEVER-MATCHES ./failing.test.sh` — tier: none

## Consumes
- none
BODY
run "$WORK/bodies/exec-then-static.md"
grep -q '^red-probe: bash ./failing.test.sh$' "$RECEIPT" \
  && ok "10b: the executing probe still wins when it is named first" \
  || bad "10b: wrong red-probe recorded: $(grep '^red-probe:' "$RECEIPT")"

# 10c — a STATIC-ONLY bead (no executing probe at all) is UNCHANGED: the first failing
# static probe, in document order, is still the one recorded.
cat >"$WORK/bodies/static-only.md" <<'BODY'
## Acceptance Criteria
- The first absent path.
  Probe: `test -f ./static-only-a.md` — tier: none
- A second absent path, also red.
  Probe: `test -f ./static-only-b.md` — tier: none

## Consumes
- none
BODY
run "$WORK/bodies/static-only.md"
grep -q '^red-probe: test -f ./static-only-a.md$' "$RECEIPT" \
  && ok "10c: a static-only bead falls back to the first failing static probe, unchanged" \
  || bad "10c: static-only fallback picked the wrong probe: $(grep '^red-probe:' "$RECEIPT")"

# ---------------------------------------------------------------------------------------
echo "flight-check.test: case 11 — the bead's own uncommitted work is not a premise failure"
# ---------------------------------------------------------------------------------------
# A worker's finished, uncommitted work for the bead sits in the tree; a later claim finds
# every probe green. That must not stamp the bead (or strip its `refined` label): exit 3,
# one OWN-WIP line naming the files, nothing routed, nothing banked.
R4="$WORK/root4"; mkdir -p "$R4/src"
printf 'echo built\n' >"$R4/src/work.sh"
printf 'unrelated\n' >"$R4/other.txt"
git -C "$R4" init -q
git -C "$R4" -c user.email=f@f -c user.name=f add -A
git -C "$R4" -c user.email=f@f -c user.name=f commit -qm fixture
cat >"$WORK/stamp-gate-fake.sh" <<'FAKE'
#!/usr/bin/env bash
echo "$1" >>"${AC_STAMP_CALLS:?}"
echo "stamp_refined: REFUSED $1 — bead.py check refused (above); no label written." >&2
exit 1
FAKE
chmod +x "$WORK/stamp-gate-fake.sh"
cat >"$WORK/bodies/ownwip-green.md" <<'BODY'
## Delivers
- `src/work.sh` — the thing this bead builds

## Acceptance Criteria
- The work exists.
  Probe: `test -e ./src/work.sh` — tier: none
- And it runs.
  Probe: `true` — tier: none

## Consumes
- none
BODY
cat >"$WORK/bodies/ownwip-red.md" <<'BODY'
## Delivers
- `src/work.sh` — the thing this bead builds

## Acceptance Criteria
- Not built yet.
  Probe: `test -e ./src/not-built-yet.sh` — tier: none

## Consumes
- none
BODY
run4() { # <body> [env…] -> RUN_OUT / RUN_RC, root = the git fixture
  local body="$1"; shift
  RUN_OUT=$(env AC2_DRY_RUN=1 AC2_FLIGHT_DIR="$WORK/receipts4" AC_STAMP_CALLS="$WORK/stamp-calls" \
    STAMP_GATE="$WORK/stamp-gate-fake.sh" PATH="$WORK/bin:$PATH" "$@" \
    bash "$GATE" ac-test-0001 --body-file "$body" --root "$R4" 2>&1)
  RUN_RC=$?
}
: >"$WORK/stamp-calls"; rm -rf "$WORK/receipts4"

# 11a — a clean tree with green probes is still stamped, exactly as before.
run4 "$WORK/bodies/ownwip-green.md"
if [ "$RUN_RC" -eq 1 ] && printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: RED'; then
  ok "11a: green probes on a clean tree still stamp PREMISE-FAILED: RED"
else bad "11a: expected exit 1 + PREMISE-FAILED: RED, got $RUN_RC: $RUN_OUT"; fi

# 11b — the bead's own Delivers file is modified in the tree: exit 3, nothing stamped or banked.
printf 'echo built and finished\n' >>"$R4/src/work.sh"
run4 "$WORK/bodies/ownwip-green.md"
if [ "$RUN_RC" -eq 3 ] \
   && [ "$(printf '%s\n' "$RUN_OUT" | grep -c '^OWN-WIP:')" -eq 1 ] \
   && printf '%s' "$RUN_OUT" | grep '^OWN-WIP:' | grep -q 'src/work.sh' \
   && printf '%s' "$RUN_OUT" | grep '^OWN-WIP:' | grep -q 'landed' \
   && printf '%s' "$RUN_OUT" | grep -q 'NEXT: handback' \
   && ! printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED' \
   && ! printf '%s' "$RUN_OUT" | grep -q 'ROUTE' \
   && [ ! -e "$WORK/receipts4/ac-test-0001.flight-receipt" ]; then
  ok "11b: own uncommitted Delivers work -> exit 3, one OWN-WIP line naming the file, no stamp, no route, no receipt"
else bad "11b: expected exit 3 + OWN-WIP only, got $RUN_RC: $RUN_OUT"; fi

# 11c — --check-only (what refly asks) gets the same answer and writes nothing.
RUN_OUT=$(env AC2_DRY_RUN=1 AC2_FLIGHT_DIR="$WORK/receipts4" PATH="$WORK/bin:$PATH" \
  bash "$GATE" ac-test-0001 --body-file "$WORK/bodies/ownwip-green.md" --root "$R4" --check-only 2>&1); RUN_RC=$?
if [ "$RUN_RC" -eq 3 ] && printf '%s' "$RUN_OUT" | grep -q '^OWN-WIP:' && ! printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED'; then
  ok "11c: --check-only answers OWN-WIP (exit 3), not PREMISE-FAILED"
else bad "11c: expected exit 3 under --check-only, got $RUN_RC: $RUN_OUT"; fi

# 11d — a modified file the bead does NOT name is not its own work: still stamped.
git -C "$R4" checkout -- src/work.sh
printf 'edited by someone else\n' >>"$R4/other.txt"
run4 "$WORK/bodies/ownwip-green.md"
if [ "$RUN_RC" -eq 1 ] && printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: RED' && ! printf '%s' "$RUN_OUT" | grep -q 'OWN-WIP'; then
  ok "11d: a modified file outside the bead's Delivers is not its own work — still PREMISE-FAILED: RED"
else bad "11d: expected exit 1 + RED, got $RUN_RC: $RUN_OUT"; fi
git -C "$R4" checkout -- other.txt

# 11e — own work in the tree but a probe still RED (the build-your-own-harness loop): the RED
# is banked as before; the guard only replaces the all-green stamp.
printf 'echo half done\n' >>"$R4/src/work.sh"
run4 "$WORK/bodies/ownwip-red.md"
if [ "$RUN_RC" -eq 0 ] && grep -q '^red-probe: test -e ./src/not-built-yet.sh$' "$WORK/receipts4/ac-test-0001.flight-receipt" 2>/dev/null; then
  ok "11e: own work present but a probe still RED -> the RED is banked as before (exit 0)"
else bad "11e: expected exit 0 + banked RED, got $RUN_RC: $RUN_OUT"; fi
rm -rf "$WORK/receipts4"

# 11f — a `refined` bead: with own work in the tree the stamp gate must not run (it strips
# the label on all-green); without it, the gate runs and a stale stamp still routes.
: >"$WORK/stamp-calls"
run4 "$WORK/bodies/ownwip-green.md" AC_TEST_REFINED=1
if [ "$RUN_RC" -eq 3 ] && [ ! -s "$WORK/stamp-calls" ] && printf '%s' "$RUN_OUT" | grep -q 'STAMP deferred'; then
  ok "11f: refined bead + own work -> stamp gate not run (label not stripped), exit 3"
else bad "11f: expected exit 3 with the stamp gate uncalled, got $RUN_RC calls=$(cat "$WORK/stamp-calls"): $RUN_OUT"; fi
git -C "$R4" checkout -- src/work.sh
: >"$WORK/stamp-calls"
run4 "$WORK/bodies/ownwip-green.md" AC_TEST_REFINED=1
if [ "$RUN_RC" -eq 1 ] && [ -s "$WORK/stamp-calls" ] && printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: STALE-STAMP'; then
  ok "11f: refined bead on a clean tree -> the stamp gate still runs and a stale stamp still routes"
else bad "11f: expected the stamp gate to run (exit 1, STALE-STAMP), got $RUN_RC: $RUN_OUT"; fi

# ---------------------------------------------------------------------------------------
echo "flight-check.test: case 12 — accumulated premise failures, -f receipt posting, AC2_BR_CMD, --help"
# ---------------------------------------------------------------------------------------
cat >"$WORK/bodies/multi-premise.md" <<'BODY'
## Consumes
- blocker-silent -> `skills/never-built/absent-artifact.md`

## Preconditions
Requires-env: AC2_DEFINITELY_UNSET_VAR_XYZ
Perishable: stale external fact :: false

## Acceptance Criteria
1. Red probe — Probe: `false`
BODY
run "$WORK/bodies/multi-premise.md"
if [ "$RUN_RC" -eq 1 ] \
   && printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: CONSUMES' \
   && printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: ENVIRONMENT' \
   && printf '%s' "$RUN_OUT" | grep -q 'PREMISE-FAILED: PERISHABLE'; then
  ok "12a: accumulates CONSUMES + ENVIRONMENT + PERISHABLE failures into one refusal report"
else bad "12a: expected all 3 premise failures accumulated, got rc=$RUN_RC: $RUN_OUT"; fi

# 12b: receipt posted via temp file (-f) using AC2_BR_CMD
BR_WRAP="$WORK/custom-br"
BR_LOG="$WORK/custom-br.log"
cat >"$BR_WRAP" <<WRAP
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$BR_LOG"
if [ "\${1:-}" = "comments" ] && [ "\${2:-}" = "add" ]; then
  for a in "\$@"; do
    [ "\$prev" = "-f" ] && [ -s "\$a" ] && grep -q 'FLIGHT-RECEIPT v1' "\$a" && echo "FILE_OK" >>"$BR_LOG"
    prev="\$a"
  done
  exit 0
fi
exec "$WORK/bin/br" "\$@"
WRAP
chmod +x "$BR_WRAP"
: >"$BR_LOG"
R12_DIR="$WORK/receipts12"; mkdir -p "$R12_DIR"
RUN_OUT=$(env AC2_BR_CMD="$BR_WRAP" AC2_FLIGHT_DIR="$R12_DIR" \
  bash "$GATE" ac-test-0001 --body-file "$WORK/bodies/clear.md" --root "$WORK/root" 2>&1); RUN_RC=$?
if [ "$RUN_RC" -eq 0 ] && grep -q -- 'comments add ac-test-0001 -f ' "$BR_LOG" && grep -q 'FILE_OK' "$BR_LOG"; then
  ok "12b: posts receipt via -f temp file using AC2_BR_CMD"
else bad "12b: rc=$RUN_RC log=$(cat "$BR_LOG") out=$RUN_OUT"; fi

# 12c: --help exits 0 with full usage
HELP_OUT=$(bash "$GATE" --help 2>&1); HELP_RC=$?
if [ "$HELP_RC" -eq 0 ] && printf '%s' "$HELP_OUT" | grep -q 'Usage:' && printf '%s' "$HELP_OUT" | grep -q 'Exit 3'; then
  ok "12c: --help exits 0 with full usage"
else bad "12c: rc=$HELP_RC out=$HELP_OUT"; fi

# ---------------------------------------------------------------------------------------
echo ""
echo "flight-check.test: $PASS passed, $FAIL failed"
if [ "$PASS" -eq 0 ]; then
  echo "flight-check.test: NOT-GATED — zero cases ran; a harness that asserted nothing is not a pass"
  exit 1
fi
[ "$FAIL" -eq 0 ]
