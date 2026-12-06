#!/usr/bin/env bash
# polish-fixpoint.test.sh — RED/GREEN proof harness for polish-fixpoint.sh.
#
# ASSURANCE-ROLE: test-harness
# CALLER: scripts/run-all-proofs.sh (discovered by its *.test.sh glob) and any local run.
#
# Every case asserts the VERDICT TOKEN, not just the exit status: the refusals differ from
# each other in kind (continue vs round-1-clean vs bound-exhausted vs out-of-band) and all
# four exit 1, so an exit-code-only harness would pass while the script confused them.
# It also asserts what the script must NOT do: spawn anything, or stamp without a receipt.
#
# Exit 0 = all cases pass.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/polish-fixpoint.sh"
[ -x "$SCRIPT" ] || { echo "HARNESS FAIL: $SCRIPT missing or not executable"; exit 1; }

W=$(mktemp -d "${TMPDIR:-/tmp}/polish-fixpoint-XXXXXX")
trap 'rm -rf "$W"' EXIT
PASS=0; FAIL=0

sha() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'; else sha256sum "$1" | awk '{print $1}'; fi; }

# expect <name> <want-exit> <want-token> -- <args...>
expect() {
  local name="$1" want_rc="$2" want_tok="$3"; shift 4
  local out rc
  out=$("$SCRIPT" "$@" 2>&1); rc=$?
  if [ "$rc" = "$want_rc" ] && printf '%s' "$out" | grep -q -- "$want_tok"; then
    PASS=$((PASS+1)); printf 'ok   %-46s rc=%s\n' "$name" "$rc"
  else
    FAIL=$((FAIL+1)); printf 'FAIL %-46s rc=%s want=%s\n     token %s not found in: %s\n' \
      "$name" "$rc" "$want_rc" "$want_tok" "$out"
  fi
}

echo "shell: ${ZSH_VERSION:+zsh $ZSH_VERSION}${BASH_VERSION:+bash $BASH_VERSION}"

# --- setup: a plan fixture with frontmatter -----------------------------------
mk_plan() { printf -- '---\ntitle: fixture\n---\n\nbody %s\n' "$1" > "$2"; }

# --- 1. usage / NOT-GATED: nothing measured means nothing claimed --------------
expect "-h prints usage + exit codes and exits 0" 0 "Exit codes" -- -h
expect "--help prints usage + exit codes and exits 0" 0 "NOT-GATED" -- --help
expect "missing --artifact -> NOT-GATED"        2 "NOT-GATED" -- --state "$W/s0" --round 1 --pre x
expect "nonexistent artifact -> NOT-GATED"      2 "NOT-GATED" -- --state "$W/s0" --artifact "$W/nope.md" --round 1 --pre x
mk_plan a "$W/p0.md"
expect "bad --round -> NOT-GATED"               2 "NOT-GATED" -- --state "$W/s0" --artifact "$W/p0.md" --round zero --pre "$(sha "$W/p0.md")"
expect "bead mode without --target -> NOT-GATED" 2 "NOT-GATED" -- --mode bead --state "$W/s0" --artifact "$W/p0.md" --round 1 --pre "$(sha "$W/p0.md")"

# --- 2. round 1 never stamps ---------------------------------------------------
S1="$W/s1"; mk_plan a "$W/p1.md"; PRE=$(sha "$W/p1.md")
mk_plan b "$W/p1.md"   # the round-1 reader changed it
expect "round 1 with changes -> CONTINUE"       1 "CONTINUE round=1" -- --state "$S1" --artifact "$W/p1.md" --round 1 --pre "$PRE"

S2="$W/s2"; mk_plan a "$W/p2.md"; PRE=$(sha "$W/p2.md")
expect "clean round 1 -> REFUSED round-1-clean" 1 "REFUSED round-1-clean" -- --state "$S2" --artifact "$W/p2.md" --round 1 --pre "$PRE"

# --- 3. the stamp: clean round 2 over a recorded round 1 -----------------------
S3="$W/s3"; mk_plan a "$W/p3.md"; PRE=$(sha "$W/p3.md")
mk_plan b "$W/p3.md"
"$SCRIPT" --state "$S3" --artifact "$W/p3.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
PRE2=$(sha "$W/p3.md")   # round-2 reader changed nothing
expect "clean round 2 -> STAMPED"               0 "STAMPED mode=plan round=2" -- --state "$S3" --artifact "$W/p3.md" --round 2 --pre "$PRE2" --findings 0
if grep -q '^polish_fixpoint_sha256: ' "$W/p3.md" && grep -q '^polish_rounds: 2' "$W/p3.md"; then
  PASS=$((PASS+1)); echo "ok   plan frontmatter stamped in place"
else
  FAIL=$((FAIL+1)); echo "FAIL plan frontmatter not stamped"; fi
if [ -f "$S3/receipt.txt" ] && grep -q '^POLISH-FIXPOINT: mode=plan rounds=2 sha256=.* findings=0 ' "$S3/receipt.txt"; then
  PASS=$((PASS+1)); echo "ok   fixpoint receipt written, finding count recorded"
else
  FAIL=$((FAIL+1)); echo "FAIL receipt missing or malformed"; fi

# --- 3b. THE FINDING COUNT (ac-polish-fixpoint-digest-only-bnyx) — the digest-only stamp
# is unreachable: findings dispositioned elsewhere (the ledger, a human) leave the artifact
# byte-identical while real defects remain, and the engine must refuse that, not stamp it.
S3C="$W/s3c"; mk_plan a "$W/p3c.md"; PRE=$(sha "$W/p3c.md")
"$SCRIPT" --state "$S3C" --artifact "$W/p3c.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
expect "round 2, 3 findings, IDENTICAL digest -> REFUSED findings" 1 "REFUSED findings round=2 findings=3" -- --state "$S3C" --artifact "$W/p3c.md" --round 2 --pre "$(sha "$W/p3c.md")" --findings 3
if [ -f "$S3C/receipt.txt" ]; then
  FAIL=$((FAIL+1)); echo "FAIL findings refusal wrote a receipt"
else
  PASS=$((PASS+1)); echo "ok   no receipt written while findings remain"; fi
S3D="$W/s3d"; mk_plan a "$W/p3d.md"; PRE=$(sha "$W/p3d.md")
"$SCRIPT" --state "$S3D" --artifact "$W/p3d.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
expect "round 2 without --findings -> NOT-GATED" 2 "NOT-GATED --findings is required at round >= 2" -- --state "$S3D" --artifact "$W/p3d.md" --round 2 --pre "$(sha "$W/p3d.md")"
S3E="$W/s3e"; mk_plan a "$W/p3e.md"; PRE=$(sha "$W/p3e.md")
mk_plan b "$W/p3e.md"   # round 2 changed the artifact AND reported findings: still refused
"$SCRIPT" --state "$S3E" --artifact "$W/p3e.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
expect "round 2, findings > 0, non-empty diff -> REFUSED findings regardless" 1 "REFUSED findings round=2 findings=1" -- --state "$S3E" --artifact "$W/p3e.md" --round 2 --pre "$(sha "$W/p3e.md")" --findings 1

# --- 4. a non-empty final diff is NOT stamped (the core refusal) ---------------
S4="$W/s4"; mk_plan a "$W/p4.md"; PRE=$(sha "$W/p4.md")
mk_plan b "$W/p4.md"
"$SCRIPT" --state "$S4" --artifact "$W/p4.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
PRE2=$(sha "$W/p4.md"); mk_plan c "$W/p4.md"   # round 2 changed it again
expect "round 2 with a non-empty diff -> CONTINUE" 1 "CONTINUE round=2" -- --state "$S4" --artifact "$W/p4.md" --round 2 --pre "$PRE2" --findings 0 --findings 0
if grep -q '^polish_fixpoint_sha256:' "$W/p4.md"; then
  FAIL=$((FAIL+1)); echo "FAIL stamped an artifact with a non-empty final diff"
else
  PASS=$((PASS+1)); echo "ok   no stamp written when the diff is non-empty"; fi

# --- 5. the bound: exhaustion sends findings to the human, never a stamp -------
S5="$W/s5"; mk_plan a "$W/p5.md"; PRE=$(sha "$W/p5.md")
for r in 1 2; do
  mk_plan "r$r" "$W/p5.md"
  "$SCRIPT" --state "$S5" --artifact "$W/p5.md" --round "$r" --pre "$PRE" --max-rounds 3 >/dev/null 2>&1 || true
  PRE=$(sha "$W/p5.md")
done
mk_plan final "$W/p5.md"
expect "bound reached, still dirty -> bound-exhausted" 1 "REFUSED bound-exhausted" -- --state "$S5" --artifact "$W/p5.md" --round 3 --pre "$PRE" --max-rounds 3 --findings 0

# --- 5b. CYCLING: a state the artifact already held can never converge --------
# a -> b -> a. Round 3 returns to round 1's digest: readers are reverting each other.
S5B="$W/s5b"; mk_plan a "$W/p5b.md"; PRE=$(sha "$W/p5b.md")
mk_plan b "$W/p5b.md"
"$SCRIPT" --state "$S5B" --artifact "$W/p5b.md" --round 1 --pre "$PRE" --max-rounds 0 >/dev/null 2>&1 || true
PRE=$(sha "$W/p5b.md")
mk_plan c "$W/p5b.md"
"$SCRIPT" --state "$S5B" --artifact "$W/p5b.md" --round 2 --pre "$PRE" --max-rounds 0 --findings 0 >/dev/null 2>&1 || true
PRE=$(sha "$W/p5b.md")
mk_plan b "$W/p5b.md"
expect "artifact returns to an older state -> ENDED cycling" 1 "ENDED cycling" -- --state "$S5B" --artifact "$W/p5b.md" --round 3 --pre "$PRE" --max-rounds 0 --findings 0
if [ -f "$S5B/receipt.txt" ]; then
  FAIL=$((FAIL+1)); echo "FAIL cycling wrote a receipt"
else
  PASS=$((PASS+1)); echo "ok   no receipt written when the loop is cycling"; fi

# --- 5c. --max-rounds 0 disables the runaway guard; convergence decides --------
S5C="$W/s5c"; mk_plan a "$W/p5c.md"; PRE=$(sha "$W/p5c.md")
r=1
while [ "$r" -le 11 ]; do
  mk_plan "u$r" "$W/p5c.md"
  "$SCRIPT" --state "$S5C" --artifact "$W/p5c.md" --round "$r" --pre "$PRE" --max-rounds 0 --findings 0 >/dev/null 2>&1 || true
  PRE=$(sha "$W/p5c.md")
  r=$((r+1))
done
mk_plan u12 "$W/p5c.md"
expect "round 12 with --max-rounds 0 -> CONTINUE, not exhausted" 1 "CONTINUE round=12" -- --state "$S5C" --artifact "$W/p5c.md" --round 12 --pre "$PRE" --max-rounds 0 --findings 0

# --- 5d. a converging run stamps at round 10 with no quota to trip -------------
mk_plan u12 "$W/p5c.md"
expect "clean round 13 after 12 dirty rounds -> STAMPED" 0 "STAMPED" -- --state "$S5C" --artifact "$W/p5c.md" --round 13 --pre "$(sha "$W/p5c.md")" --max-rounds 0 --findings 0 --dry-run

# --- 5e. code mode: third mode, same engine, bead-side receipt ----------------
expect "code mode without --target -> NOT-GATED" 2 "NOT-GATED" -- --mode code --state "$W/s5e" --artifact "$W/p0.md" --round 1 --pre "$(sha "$W/p0.md")"
expect "unknown mode -> NOT-GATED"              2 "NOT-GATED" -- --mode sideways --target x --state "$W/s5e" --artifact "$W/p0.md" --round 1 --pre "$(sha "$W/p0.md")"
S5E="$W/s5e"; mk_plan a "$W/p5e.md"; PRE=$(sha "$W/p5e.md")
mk_plan b "$W/p5e.md"
"$SCRIPT" --mode code --target ac-fixture --state "$S5E" --artifact "$W/p5e.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
expect "code mode, clean round 2 -> STAMPED"    0 "STAMPED mode=code round=2" -- --mode code --target ac-fixture --state "$S5E" --artifact "$W/p5e.md" --round 2 --pre "$(sha "$W/p5e.md")" --findings 0 --dry-run
if grep -q "mode=code" "$S5E/receipt.txt" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok   code receipt records mode=code"
else
  FAIL=$((FAIL+1)); echo "FAIL code receipt missing mode=code"; fi

# --- 5f. seams mode: plan-side writer, seams_ prefix, coexists with the plan stamp ---
# The same file is polished twice in its life (seams first, then plan). Each mode must
# stamp its OWN three keys and leave the other's untouched — otherwise the second run
# silently erases the first fixpoint. A free-form prefix flag is refused by design.
S5F="$W/s5f"; mk_plan a "$W/p5f.md"; PRE=$(sha "$W/p5f.md")
mk_plan b "$W/p5f.md"
"$SCRIPT" --mode seams --state "$S5F" --artifact "$W/p5f.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
expect "seams mode needs no --target"          0 "STAMPED mode=seams round=2" -- --mode seams --state "$S5F" --artifact "$W/p5f.md" --round 2 --pre "$(sha "$W/p5f.md")" --findings 0
if grep -q '^seams_rounds: 2' "$W/p5f.md" && grep -q '^seams_fixpoint_sha256: ' "$W/p5f.md" && ! grep -q '^polish_' "$W/p5f.md"; then
  PASS=$((PASS+1)); echo "ok   seams stamp uses seams_ keys and writes no polish_ keys"
else
  FAIL=$((FAIL+1)); echo "FAIL seams stamp keys wrong: $(grep -E '^(seams|polish)_' "$W/p5f.md" | tr '\n' ' ')"; fi
# now the SAME file goes through plan mode: seams_ keys must survive, polish_ keys appear
S5F2="$W/s5f2"; PRE=$(sha "$W/p5f.md")
printf 'more\n' >> "$W/p5f.md"
"$SCRIPT" --mode plan --state "$S5F2" --artifact "$W/p5f.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
expect "plan mode after seams mode -> STAMPED"  0 "STAMPED mode=plan round=2" -- --mode plan --state "$S5F2" --artifact "$W/p5f.md" --round 2 --pre "$(sha "$W/p5f.md")" --findings 0
if grep -q '^seams_rounds: 2' "$W/p5f.md" && grep -q '^polish_rounds: 2' "$W/p5f.md"; then
  PASS=$((PASS+1)); echo "ok   both fixpoints coexist in the frontmatter"
else
  FAIL=$((FAIL+1)); echo "FAIL plan stamp clobbered the seams stamp: $(grep -E '^(seams|polish)_rounds' "$W/p5f.md" | tr '\n' ' ')"; fi
expect "--stamp-prefix is not a flag"           2 "NOT-GATED" -- --mode seams --stamp-prefix x_ --state "$S5F" --artifact "$W/p5f.md" --round 1 --pre "$(sha "$W/p5f.md")"

# --- 5g. load mode: fifth mode, plan-side writer, load_ prefix, coexists with the seams stamp ---
# The same file can be polished by two modes across its life (seams first, then load). Each
# mode must stamp its OWN three keys and leave the other's untouched — otherwise the load run
# silently erases the seams fixpoint. load is plan-side: no --target, and a load round drops
# no cell, so the orchestrator passes --findings 0.
S5G="$W/s5g"; mk_plan a "$W/p5g.md"; PRE=$(sha "$W/p5g.md")
mk_plan b "$W/p5g.md"
"$SCRIPT" --mode seams --state "$S5G" --artifact "$W/p5g.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
"$SCRIPT" --mode seams --state "$S5G" --artifact "$W/p5g.md" --round 2 --pre "$(sha "$W/p5g.md")" --findings 0 >/dev/null 2>&1 || true
if grep -q '^seams_rounds: 2' "$W/p5g.md"; then
  PASS=$((PASS+1)); echo "ok   seams stamp laid down first (the load run's predecessor)"
else
  FAIL=$((FAIL+1)); echo "FAIL seams setup stamp missing"; fi
S5G2="$W/s5g2"; PRE=$(sha "$W/p5g.md")
printf 'more\n' >> "$W/p5g.md"
"$SCRIPT" --mode load --state "$S5G2" --artifact "$W/p5g.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
expect "load mode needs no --target"            0 "STAMPED mode=load round=2" -- --mode load --state "$S5G2" --artifact "$W/p5g.md" --round 2 --pre "$(sha "$W/p5g.md")" --findings 0
if grep -q '^load_rounds: 2' "$W/p5g.md" && grep -q '^load_fixpoint_sha256: ' "$W/p5g.md" && grep -q '^seams_rounds: 2' "$W/p5g.md"; then
  PASS=$((PASS+1)); echo "ok   load stamp uses load_ keys and the seams_ keys survive the load re-polish"
else
  FAIL=$((FAIL+1)); echo "FAIL load stamp keys wrong or clobbered seams: $(grep -E '^(load|seams)_rounds' "$W/p5g.md" | tr '\n' ' ')"; fi
if [ -f "$S5G2/receipt.txt" ] && grep -q '^POLISH-FIXPOINT: mode=load rounds=2 ' "$S5G2/receipt.txt"; then
  PASS=$((PASS+1)); echo "ok   load receipt records mode=load"
else
  FAIL=$((FAIL+1)); echo "FAIL load receipt missing or malformed"; fi
expect "unknown mode still NOT-GATED"           2 "NOT-GATED" -- --mode sideways --target x --state "$S5G" --artifact "$W/p5g.md" --round 1 --pre "$(sha "$W/p5g.md")"

# --- 5h. ui mode: code's sibling, bead-side receipt ---------------------------
expect "ui mode without --target -> NOT-GATED"  2 "NOT-GATED" -- --mode ui --state "$W/s5h" --artifact "$W/p0.md" --round 1 --pre "$(sha "$W/p0.md")"
S5H="$W/s5h"; mk_plan a "$W/p5h.md"; PRE=$(sha "$W/p5h.md")
mk_plan b "$W/p5h.md"
"$SCRIPT" --mode ui --target ac-fixture --state "$S5H" --artifact "$W/p5h.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
expect "ui mode, clean round 2 -> STAMPED"      0 "STAMPED mode=ui round=2" -- --mode ui --target ac-fixture --state "$S5H" --artifact "$W/p5h.md" --round 2 --pre "$(sha "$W/p5h.md")" --findings 0 --dry-run
if grep -q "mode=ui" "$S5H/receipt.txt" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok   ui receipt records mode=ui"
else
  FAIL=$((FAIL+1)); echo "FAIL ui receipt missing mode=ui"; fi

# --- 6. FROZEN INPUT: an out-of-band amendment ends the loop -------------------
S6="$W/s6"; mk_plan a "$W/p6.md"; PRE=$(sha "$W/p6.md")
mk_plan b "$W/p6.md"
"$SCRIPT" --state "$S6" --artifact "$W/p6.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
mk_plan "edited-by-a-human" "$W/p6.md"          # moved from OUTSIDE the loop
expect "input moved between rounds -> ENDED"    1 "ENDED out-of-band-amendment" -- --state "$S6" --artifact "$W/p6.md" --round 2 --pre "$(sha "$W/p6.md")"

# --- 7. bead mode produces the receipt without touching any bead ---------------
S7="$W/s7"; mk_plan a "$W/p7.md"; PRE=$(sha "$W/p7.md")
mk_plan b "$W/p7.md"
"$SCRIPT" --mode bead --target ac-fixture --state "$S7" --artifact "$W/p7.md" --round 1 --pre "$PRE" --dry-run >/dev/null 2>&1 || true
expect "bead mode, clean round 2 -> STAMPED"    0 "STAMPED mode=bead round=2" -- --mode bead --target ac-fixture --state "$S7" --artifact "$W/p7.md" --round 2 --pre "$(sha "$W/p7.md")" --findings 0 --dry-run
if grep -q '^POLISH-FIXPOINT: mode=bead rounds=2 ' "$S7/receipt.txt"; then
  PASS=$((PASS+1)); echo "ok   bead receipt format is the one stamp-refined.sh will gate on"
else
  FAIL=$((FAIL+1)); echo "FAIL bead receipt malformed"; fi

# --- 7b. bead mode FANS THE RECEIPT OUT to every bead in the artifact ----------
# The set converged, so the set is what earned the receipt — and stamp-refined.sh reads it
# from each bead's own comments. A receipt that stops at --target refuses every child.
# `br` is stubbed on PATH: the harness proves the posts, never touches a board.
BIN="$W/bin"; mkdir -p "$BIN"
cat > "$BIN/br" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$1 $2 $3" >> "$BR_LOG"
if [ -n "${BR_FAIL:-}" ]; then echo "br: stub refusing $3" >&2; exit 1; fi
exit 0
STUB
chmod +x "$BIN/br"
OLD_PATH="$PATH"; PATH="$BIN:$PATH"; export PATH

mk_set() {  # $1 = body token, $2 = path — three BEAD markers, epic + two children
  : > "$2"
  for id in ac-epic ac-epic.1 ac-epic.2; do
    printf '<!-- BEAD:%s -->\n# %s — fixture\ntype: task · priority: 1 · labels: origin:ac-plan,unrefined\n\n## Intent\n%s\n\n## Acceptance Criteria\n- fails until built\n  Probe: `false` · tier: unit\n\n## Delivers\n- lint.sh\n\n## Consumes\n- none\n<!-- /BEAD:%s -->\n\n' \
      "$id" "$id" "$1" "$id" >> "$2"
  done
}

S7B="$W/s7b"; mk_set a "$W/p7b.md"; PRE=$(sha "$W/p7b.md")
mk_set b "$W/p7b.md"
BR_LOG="$W/br-fanout.log"; export BR_LOG; : > "$BR_LOG"
"$SCRIPT" --mode bead --target ac-epic --state "$S7B" --artifact "$W/p7b.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
expect "bead mode fan-out, clean round 2 -> STAMPED" 0 "receipt fanned out to 3 bead(s)" -- --mode bead --target ac-epic --state "$S7B" --artifact "$W/p7b.md" --round 2 --pre "$(sha "$W/p7b.md")" --findings 0
posted=$(grep -c '^comments add ' "$BR_LOG")
if [ "$posted" = 3 ] && grep -q '^comments add ac-epic$' "$BR_LOG" \
   && grep -q '^comments add ac-epic.1$' "$BR_LOG" && grep -q '^comments add ac-epic.2$' "$BR_LOG"; then
  PASS=$((PASS+1)); echo "ok   receipt posted to the target AND both children, once each"
else
  FAIL=$((FAIL+1)); echo "FAIL fan-out posts wrong: $(tr '\n' '|' < "$BR_LOG")"; fi

# a failed post is NOT-GATED: a receipt-less child is the failure this fan-out removes
S7C="$W/s7c"; mk_set a "$W/p7c.md"; PRE=$(sha "$W/p7c.md")
mk_set b "$W/p7c.md"
BR_LOG="$W/br-fail.log"; : > "$BR_LOG"
"$SCRIPT" --mode bead --target ac-epic --state "$S7C" --artifact "$W/p7c.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
BR_FAIL=1; export BR_FAIL
expect "a failed receipt post -> NOT-GATED"    2 "NOT-GATED receipt post failed for ac-epic" -- --mode bead --target ac-epic --state "$S7C" --artifact "$W/p7c.md" --round 2 --pre "$(sha "$W/p7c.md")" --findings 0
unset BR_FAIL

# bead mode with a RED validate -> REFUSED validate-red, nothing stamped
S7D="$W/s7d"
printf '<!-- BEAD:ac-bad -->\n# ac-bad — broken\ntype: task · priority: 1 · labels: origin:ac-plan,unrefined\n\n## Intent\nno ACs\n<!-- /BEAD:ac-bad -->\n' > "$W/p7d.md"
PRE=$(sha "$W/p7d.md")
printf '<!-- BEAD:ac-bad -->\n# ac-bad — broken\ntype: task · priority: 1 · labels: origin:ac-plan,unrefined\n\n## Intent\nstill no ACs\n<!-- /BEAD:ac-bad -->\n' > "$W/p7d.md"
"$SCRIPT" --mode bead --target ac-bad --state "$S7D" --artifact "$W/p7d.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
expect "bead mode RED validate -> REFUSED validate-red" 1 "REFUSED validate-red" -- --mode bead --target ac-bad --state "$S7D" --artifact "$W/p7d.md" --round 2 --pre "$(sha "$W/p7d.md")" --findings 0

# --- 7c. code and ui modes: non-dry-run pass + BR_FAIL=1 -> NOT-GATED ----------
for m in code ui; do
  SM="$W/s7c-$m"; mk_plan a "$W/p7c-$m.md"; PRE=$(sha "$W/p7c-$m.md")
  mk_plan b "$W/p7c-$m.md"
  BR_LOG="$W/br-$m.log"; export BR_LOG; : > "$BR_LOG"
  "$SCRIPT" --mode "$m" --target "ac-$m-ok" --state "$SM" --artifact "$W/p7c-$m.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
  expect "$m mode non-dry-run -> STAMPED" 0 "STAMPED mode=$m round=2" -- --mode "$m" --target "ac-$m-ok" --state "$SM" --artifact "$W/p7c-$m.md" --round 2 --pre "$(sha "$W/p7c-$m.md")" --findings 0
  if grep -q "^comments add ac-$m-ok$" "$BR_LOG"; then
    PASS=$((PASS+1)); echo "ok   $m mode posted receipt to ac-$m-ok"
  else
    FAIL=$((FAIL+1)); echo "FAIL $m mode did not post receipt: $(cat "$BR_LOG")"
  fi

  SMF="$W/s7c-$m-fail"; mk_plan a "$W/p7c-$m-f.md"; PRE=$(sha "$W/p7c-$m-f.md")
  mk_plan b "$W/p7c-$m-f.md"
  BR_LOG="$W/br-$m-fail.log"; : > "$BR_LOG"
  "$SCRIPT" --mode "$m" --target "ac-$m-fail" --state "$SMF" --artifact "$W/p7c-$m-f.md" --round 1 --pre "$PRE" >/dev/null 2>&1 || true
  BR_FAIL=1; export BR_FAIL
  expect "$m mode failed receipt post -> NOT-GATED" 2 "NOT-GATED receipt post failed for ac-$m-fail" -- --mode "$m" --target "ac-$m-fail" --state "$SMF" --artifact "$W/p7c-$m-f.md" --round 2 --pre "$(sha "$W/p7c-$m-f.md")" --findings 0
  unset BR_FAIL
done
PATH="$OLD_PATH"; export PATH

# --- 8. the engine SPAWNS NOTHING ---------------------------------------------
if grep -nE '(^|[^[:alnum:]_-])(claude|codex|droid|amp|cursor-agent)[[:space:]]|subagent|[Tt]ask\(|--dangerously' "$SCRIPT" >/dev/null 2>&1; then
  FAIL=$((FAIL+1)); echo "FAIL the engine invokes an agent — it must measure and gate, nothing else"
  grep -nE '(^|[^[:alnum:]_-])(claude|codex|droid|amp|cursor-agent)[[:space:]]|subagent|[Tt]ask\(' "$SCRIPT" | sed 's/^/     /'
else
  PASS=$((PASS+1)); echo "ok   engine spawns nothing (no agent invocation in the script)"; fi

# --- 9. the assurance declaration is present at birth -------------------------
miss=""
for f in PROBE: SCHEDULE: MODE: ON-FAILURE:; do
  grep -q "$f" "$SCRIPT" || miss="$miss $f"
done
if [ -z "$miss" ]; then PASS=$((PASS+1)); echo "ok   4-field assurance declaration present"
else FAIL=$((FAIL+1)); echo "FAIL assurance declaration missing:$miss"; fi

echo "---"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
