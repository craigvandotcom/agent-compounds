#!/usr/bin/env bash
# plan-approve.test.sh — RED/GREEN over every plan-approve.sh verdict, all three modes
# (ac-ympj.1, hardened ac-zug5.2). Every verdict case asserts the EXIT CODE as well as
# the token, so weakening a refusal (or zeroing an exit) turns a case red. Decision
# fixtures use the one card grammar decisions.md prescribes — a top-level `-` bullet
# plus `-` or `+` sub-bullets (both shapes pinned: ac-zug5.13), plain `settled:`,
# `vision:` quoting the ## Vision line on its own sub-bullet — because the shipped
# parser groups a card as one top-level bullet block; a one-line bold card is a
# shape the grammar never prescribes. Coverage: a
# failing polarity for every gated section (Vision, Deliverables, Decisions, Out of
# scope, Success criterion, Seams, Human gates, Planned layer) and every refusal token
# (needs-human, no-decisions, no-seams, seams-incomplete, uncited-decision, no-approver,
# planned-layer-undeclared, not-polished, not-approved, regate, digest-mismatch,
# NOT-GATED); a `## Success Criteria` (capital-C) fixture proving the SuccessCriterion
# digest leg hashes real content instead of empty; a no-sha-tool case asserting exit 2;
# an absent-vs-present-but-empty ## Planned layer hash-equality case proving that leg
# hashes exactly as before it joined the digest; and the whole suite runs from any cwd
# (it parks itself in a scratch git repo under TMPDIR before the first case —
# planned-layer.sh, which approve now calls, needs one to resolve _plans). approve's
# board/plan-layer reads go through the AC2_BR_CMD / AC2_PLANS_DIR seams
# planned-layer.test.sh already uses, pointed at a fixture board and a directory that
# never exists, so every case here runs against a scripted board, never this repo's own.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/plan-approve.sh"
PF="$HERE/polish-fixpoint.sh"
BASH_BIN="$(command -v bash)"
FAILURES=0
CASES=0

expect() {
  CASES=$((CASES + 1))
  if [ "$1" = "$2" ]; then
    printf '  PASS  %s\n' "$3"
  else
    printf '  FAIL  %s (want %s got %s)\n' "$3" "$2" "$1"
    FAILURES=$((FAILURES + 1))
  fi
}

# cap runs the script, banking stdout in $OUT and the exit code in $RC: every
# verdict case then asserts BOTH, so a refusal that prints right but exits
# wrong (or vice versa) still goes red.
cap() {
  OUT=$("$@" 2>&1); RC=$?
}

W=$(mktemp -d /tmp/plan-approve-test-XXXXXX)

# The suite never depends on the invoking cwd: everything it touches travels by
# absolute path, and it parks itself in a scratch git repo under TMPDIR before the
# first case — planned-layer.sh (approve's new write-path call) needs a git repo to
# resolve _plans, and `git rev-parse --show-toplevel` would otherwise NOT-GATE every
# case in this file.
git init -q "$W" >/dev/null 2>&1
cd "$W" || exit 2

# planned-layer.sh seams (same shape planned-layer.test.sh uses): a stub `br` serving
# a scripted board from $FIX, and a plans directory that never exists — so approve's
# new planned-layer check runs against a controlled fixture, never this repo's own
# board or _plans/. AC2_PLANS_DIR points outside $W on purpose: $W is where every plan
# fixture in this file lives, and if it doubled as the plans-layer scan root, an
# already-approved fixture plan would count as a second promised-work source undeclared
# overlap cases never intend to exercise.
FIX="$W/fix"; mkdir -p "$FIX"
export FIX
AC2_PLANS_DIR="$W/no-such-plans-dir"; export AC2_PLANS_DIR
AC2_BR_CMD="$W/br"; export AC2_BR_CMD
cat > "$AC2_BR_CMD" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  list) cat "$FIX/list.json" ;;
  show) id="$2"; [ -f "$FIX/show-$id.json" ] && cat "$FIX/show-$id.json" || echo '[]' ;;
  *) exit 9 ;;
esac
STUB
chmod +x "$AC2_BR_CMD"

# id status title [delivers-body] -> one board issue as JSON (planned-layer.test.sh's
# own shape, issue_type fixed to task since no epic case is needed here).
mk_bead() {
  local id="$1" status="$2" title="$3" delivers="${4-}" desc
  if [ -n "$delivers" ]; then desc=$(printf '## Delivers\n%s\n' "$delivers")
  else desc="no delivers section in this bead"; fi
  jq -n --arg id "$id" --arg s "$status" --arg ti "$title" --arg d "$desc" \
    '{id:$id, title:$ti, description:$d, status:$s, issue_type:"task"}'
}
write_board() { printf '%s\n' "$@" | jq -s '{issues: .}' > "$FIX/list.json"; }

# Empty by default: every existing verdict case below expects planned-layer.sh check to
# see NO overlap at all, so it never refuses for a reason this suite is not testing.
write_board

# A Deliverable path with a ## Seams row carrying the same FULL path, so the
# seams-complete fixtures exercise the full-path row requirement (ac-zug5.1: rows
# match by full path, never basename, and exempt nothing).
REAL_PATH="skills/_tools/touchers.sh"

vision_line='writes the vision back in plain prose'

mk_plan() {
  local file="$1" deliv="$2" dec="$3" seams="$4" extra="${5:-}"
  if ! printf '%s\n' "$deliv" | grep -q 'Done when:'; then
    deliv="$deliv
  Done when: the named deliverable is present and its observable result is available."
  fi
  {
    printf -- '---\nstatus: draft\ncreated: 2026-09-05\n'
    [ -n "$extra" ] && printf '%s\n' "$extra"
    printf -- '---\n# Plan\n\n## Vision\n\n%s\n\n## Deliverables\n\n%s\n\n## Decisions\n\n%s\n\n## Seams\n\n%s\n\n## Out of scope\n\n- nothing\n\n## Success criterion\n\nSome criterion.\n' \
      "$vision_line" "$deliv" "$dec" "$seams"
  } > "$file"
}

# The prescribed card: top-level `-` bullet, `+` sub-bullets, plain `settled:`,
# `vision:` quoting the ## Vision line on its own sub-bullet.
SETTLED_CARD="- **A fork?**
  + options: a, b.
  + settled: a (Alex).
  + vision: \"$vision_line\""
OPEN_CARD="- **A fork?**
  + options: a, b.
  + needs-human"
NOVISION_CARD="- **A fork?**
  + options: a, b.
  + settled: a (Alex)."
# needs-human beats settled: a card carrying both the open token and a settled
# line is refused as open — settled+needs-human never settles silently.
BOTH_CARD="- **A fork?**
  + options: a, b.
  + needs-human
  + settled: a (Alex).
  + vision: \"$vision_line\""
# The prescribed `-` sub-bullet shape (ac-zug5.13): same grammar as above with the
# `-` sub-bullet marker decisions.md prescribes — the parser used to split every
# `-` line into its own block and false-refuse the card as uncited-decision.
SETTLED_DASH_CARD="- **A fork?**
  - options: a, b.
  - settled: a (Alex).
  - vision: \"$vision_line\""
OPEN_DASH_CARD="- **A fork?**
  - options: a, b.
  - needs-human"
NOVISION_DASH_CARD="- **A fork?**
  - options: a, b.
  - settled: a (Alex)."
SEAMS_OK="| object | finding | disposition |
| --- | --- | --- |
| \`$REAL_PATH\` | some finding | -> D1 |"

# 1 — approve on a clean plan -> APPROVED (exit 0), identity keys + ledger written
mk_plan "$W/p1.md" "- **D1 \`$REAL_PATH\`** — a thing." "$SETTLED_CARD" "$SEAMS_OK"
cap "$SCRIPT" approve "$W/p1.md" "Alex"
expect "$RC" 0 "clean plan -> exit 0"
expect "$(grep -c '^APPROVED:' <<<"$OUT")" 1 "clean plan -> APPROVED"
expect "$(grep -c '^status: approved$' "$W/p1.md")" 1 "approve writes status: approved"
expect "$(grep -c '^approved_by: Alex$' "$W/p1.md")" 1 "approve writes approved_by"
expect "$(grep -c '^approved_at:' "$W/p1.md")" 1 "approve writes approved_at"
expect "$(grep -c '^approved_sha256:' "$W/p1.md")" 1 "approve writes approved_sha256"
expect "$(grep -c '^approved_section_digest:' "$W/p1.md")" 1 "approve writes the internal section ledger"

{
  printf -- '---\nstatus: draft\n---\n# Plan\n\n## Vision\n\n%s\n\n## Deliverables\n\n- D1 x\n\n## Decisions\n\n%s\n\n## Seams\n\n%s\n\n## Out of scope\n\n- nothing\n\n## Success criterion\n\nSome criterion.\n' "$vision_line" "$SETTLED_CARD" "$SEAMS_OK"
} > "$W/no-done.md"
cap "$SCRIPT" approve "$W/no-done.md" "Alex"
expect "$RC" 1 "missing Done when -> exit 1"
expect "$(grep -c 'REFUSED no-done-when' <<<"$OUT")" 1 "missing Done when -> REFUSED no-done-when"
expect "$(grep -c '^status: draft$' "$W/no-done.md")" 1 "missing Done when leaves the plan unstamped"

{
  printf -- '---\nstatus: draft\n---\n# Plan\n\n## Vision\n\n%s\n\n## Deliverables\n\n| # | artifact | resolves |\n|---|---|---|\n| D1 | `%s` | x |\n\n## Decisions\n\n%s\n\n## Seams\n\n%s\n\n## Out of scope\n\n- nothing\n\n## Success criterion\n\nSome criterion.\n' "$vision_line" "$REAL_PATH" "$SETTLED_CARD" "$SEAMS_OK"
} > "$W/no-done-table.md"
cap "$SCRIPT" approve "$W/no-done-table.md" "Alex"
expect "$RC" 1 "table without Done when column -> exit 1"
expect "$(grep -c 'REFUSED no-done-when' <<<"$OUT")" 1 "table without Done when column -> REFUSED no-done-when"

# 3 — a card carrying both needs-human and settled: is refused as OPEN (exit 1)
mk_plan "$W/p2b.md" "- D1 x" "$BOTH_CARD" "a"
cap "$SCRIPT" approve "$W/p2b.md" "Alex"
expect "$RC" 1 "needs-human + settled card -> exit 1"
expect "$(grep -c 'REFUSED needs-human 1' <<<"$OUT")" 1 "needs-human beats settled: both-tokens card -> REFUSED needs-human 1"
expect "$(grep -c '^status: draft$' "$W/p2b.md")" 1 "both-tokens plan is not re-stamped"

# 3b — the prescribed `-` sub-bullet card approves (ac-zug5.13)
mk_plan "$W/p1dash.md" "- D1 x" "$SETTLED_DASH_CARD" "a"
cap "$SCRIPT" approve "$W/p1dash.md" "Alex"
expect "$RC" 0 "dash sub-bullet card -> exit 0"
expect "$(grep -c '^APPROVED:' <<<"$OUT")" 1 "dash sub-bullet card -> APPROVED"

# 3c — a dash open card is still refused as open: the grouping fix must not swallow needs-human
mk_plan "$W/p2dash.md" "- D1 x" "$OPEN_DASH_CARD" "a"
cap "$SCRIPT" approve "$W/p2dash.md" "Alex"
expect "$RC" 1 "dash open card -> exit 1"
expect "$(grep -c 'REFUSED needs-human 1' <<<"$OUT")" 1 "dash open card -> REFUSED needs-human 1"

# 3d — a dash settled card with no vision quote is still refused as uncited
mk_plan "$W/p6dash.md" "- D1 x" "$NOVISION_DASH_CARD" "a"
cap "$SCRIPT" approve "$W/p6dash.md" "Alex"
expect "$RC" 1 "dash settled card with no vision quote -> exit 1"
expect "$(grep -c 'REFUSED uncited-decision 1' <<<"$OUT")" 1 "dash settled card with no vision quote -> REFUSED uncited-decision 1"

# 4 — approve refuses a missing ## Decisions section (exit 1)
{
  printf -- '---\nstatus: draft\n---\n# Plan\n\n## Vision\n\nv\n\n## Deliverables\n\n- D1 x\n\n## Seams\n\na\n\n## Out of scope\n\nn\n\n## Success criterion\n\ns\n'
} > "$W/p3.md"
cap "$SCRIPT" approve "$W/p3.md" "Alex"
expect "$RC" 1 "no ## Decisions -> exit 1"
expect "$(grep -c 'REFUSED no-decisions' <<<"$OUT")" 1 "no ## Decisions -> REFUSED no-decisions"

# 5 — approve refuses a missing ## Seams section (exit 1)
{
  printf -- '---\nstatus: draft\n---\n# Plan\n\n## Vision\n\nv\n\n## Deliverables\n\n- D1 x\n\n## Decisions\n\n%s\n\n## Out of scope\n\nn\n\n## Success criterion\n\ns\n' "$SETTLED_CARD"
} > "$W/p4.md"
cap "$SCRIPT" approve "$W/p4.md" "Alex"
expect "$RC" 1 "no ## Seams -> exit 1"
expect "$(grep -c 'REFUSED no-seams' <<<"$OUT")" 1 "no ## Seams -> REFUSED no-seams"

# 6 — approve refuses an existing Deliverable path with no ## Seams row (exit 1)
mk_plan "$W/p5.md" "- **D1 \`$REAL_PATH\`** — a thing." "$SETTLED_CARD" "| object | finding | disposition |
| --- | --- | --- |
| \`unrelated-name\` | x | -> D1 |"
cap "$SCRIPT" approve "$W/p5.md" "Alex"
expect "$RC" 1 "existing path with no Seams row -> exit 1"
expect "$(grep -c "REFUSED seams-incomplete $REAL_PATH" <<<"$OUT")" 1 "existing path with no Seams row -> REFUSED seams-incomplete"

# 6b — a seams-mode hand-off's reader-diagnosis header ("## Seams — seen by more than one
# lens" and its kin) must never satisfy the no-seams refusal by PREFIX (ac-4y7l.3): a plan
# carrying only a look-alike header, and no exact ## Seams section, is still refused.
{
  printf -- '---\nstatus: draft\n---\n# Plan\n\n## Vision\n\nv\n\n## Deliverables\n\n- D1 x\n\n## Decisions\n\n%s\n\n## Seams — seen by more than one lens\n\nsome reader evidence, never the real Seams table\n\n## Out of scope\n\nn\n\n## Success criterion\n\ns\n' "$SETTLED_CARD"
} > "$W/p5b.md"
cap "$SCRIPT" approve "$W/p5b.md" "Alex"
expect "$RC" 1 "look-alike Seams header -> REFUSED no-seams exit 1"
expect "$(grep -c 'REFUSED no-seams' <<<"$OUT")" 1 "look-alike Seams header -> REFUSED no-seams"

# 7 — approve refuses a settled card with no vision: quote (exit 1)
mk_plan "$W/p6.md" "- D1 x" "$NOVISION_CARD" "a"
cap "$SCRIPT" approve "$W/p6.md" "Alex"
expect "$RC" 1 "settled card with no vision quote -> exit 1"
expect "$(grep -c 'REFUSED uncited-decision 1' <<<"$OUT")" 1 "settled card with no vision quote -> REFUSED uncited-decision 1"

# 8 — approve refuses an explicitly empty approver (exit 1)
mk_plan "$W/p7.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/p7.md" ""
expect "$RC" 1 "empty approver -> exit 1"
expect "$(grep -c 'REFUSED no-approver' <<<"$OUT")" 1 "empty approver -> REFUSED no-approver"

# 9 — approve with no second arg defaults to git config user.name; the value is injected
#     through git's env config so the case does not depend on the host (CI has none set)
mk_plan "$W/p8.md" "- D1 x" "$SETTLED_CARD" "a"
OUT=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.name GIT_CONFIG_VALUE_0=ci-tester "$SCRIPT" approve "$W/p8.md" 2>&1); RC=$?
expect "$RC" 0 "omitted approver falls back to git config user.name -> exit 0"
expect "$(grep -c '^APPROVED:' <<<"$OUT")" 1 "omitted approver falls back to git config user.name"
expect "$(grep -c '^approved_by: ci-tester$' "$W/p8.md")" 1 "the git user.name is what gets written"

# 10 — no second arg AND no git user.name anywhere -> REFUSED no-approver (exit 1)
mk_plan "$W/p8b.md" "- D1 x" "$SETTLED_CARD" "a"
OUT=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.name GIT_CONFIG_VALUE_0= "$SCRIPT" approve "$W/p8b.md" 2>&1); RC=$?
expect "$RC" 1 "empty git user.name and no arg -> exit 1"
expect "$(grep -c 'REFUSED no-approver' <<<"$OUT")" 1 "empty git user.name and no arg -> REFUSED no-approver"
expect "$(grep -c '^approved_by:' "$W/p8b.md")" 0 "a refused approve writes no approver"

# 10b — a polluted environment cannot smuggle an approver past the git default:
# any env fallback re-added under another name would land its sentinel here.
mk_plan "$W/p8c.md" "- D1 x" "$SETTLED_CARD" "a"
OUT=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.name GIT_CONFIG_VALUE_0=ci-tester APPROVER=env-sentinel APPROVED_BY=env-sentinel PLAN_APPROVER=env-sentinel AGENT_NAME=env-sentinel AGENT_IDENTITY=env-sentinel "$SCRIPT" approve "$W/p8c.md" 2>&1); RC=$?
expect "$RC" 0 "polluted env with no arg -> exit 0"
expect "$(grep -c '^APPROVED:' <<<"$OUT")" 1 "polluted env with no arg -> APPROVED via git user.name"
expect "$(grep -c '^approved_by: ci-tester$' "$W/p8c.md")" 1 "polluted env leaves the git user.name as approver"
expect "$(grep -c 'env-sentinel' "$W/p8c.md")" 0 "no env value leaks into the approval record"

# 11 — missing plan file -> NOT-GATED (exit 2, never a refusal)
cap "$SCRIPT" approve "$W/absent.md" "Alex"
expect "$RC" 2 "missing plan -> exit 2"
expect "$(grep -c 'NOT-GATED' <<<"$OUT")" 1 "missing plan -> NOT-GATED"

# 12 — the bare positional form (no mode) refuses; so does an unknown mode (exit 2)
cap "$SCRIPT" "$W/p1.md" "Alex"
expect "$RC" 2 "bare positional form (no mode) -> exit 2"
expect "$(grep -c 'NOT-GATED' <<<"$OUT")" 1 "bare positional form (no mode) -> NOT-GATED"
cap "$SCRIPT" frobnicate "$W/p1.md"
expect "$RC" 2 "unknown mode -> exit 2"
expect "$(grep -c 'NOT-GATED' <<<"$OUT")" 1 "unknown mode -> NOT-GATED"

# 13 — the AM_SELF / BR_AGENT_NAME agent-identity fallback is entirely gone
expect "$(grep -cE 'AM_SELF|BR_AGENT_NAME' "$SCRIPT")" 0 "AM_SELF/BR_AGENT_NAME fallback is gone from the script"

# 14 — a ## Success Criteria (capital-C) fixture: approve then ready succeed, so the
# SuccessCriterion digest leg is proven hashing real content instead of empty.
{
  printf -- '---\nstatus: draft\n---\n# Plan\n\n## Vision\n\n%s\n\n## Deliverables\n\n- D1 x\n  Done when: the named deliverable is present and its observable result is available.\n\n## Decisions\n\n%s\n\n## Seams\n\na\n\n## Out of scope\n\nn\n\n## Success Criteria\n\nSome criterion.\n' \
    "$vision_line" "$SETTLED_CARD"
} > "$W/capc.md"
cap "$SCRIPT" approve "$W/capc.md" "Alex"
expect "$RC" 0 "## Success Criteria plan -> exit 0"
expect "$(grep -c '^APPROVED:' <<<"$OUT")" 1 "## Success Criteria plan -> APPROVED"

# --- ready mode -----------------------------------------------------------------------

add_polish_keys() {
  # Simulate a polish stamp without running the reader loop: the two keys ready() checks.
  local file="$1"
  awk 'NR==2{print; print "polish_rounds: 2"; print "polish_fixpoint_sha256: deadbeef"; next}1' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
}

# 15 — ready refuses not-polished before polish keys exist (exit 1)
mk_plan "$W/r1.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/r1.md" "Alex"
expect "$RC" 0 "setup: approve r1"
cap "$SCRIPT" ready "$W/r1.md"
expect "$RC" 1 "ready before polish -> exit 1"
expect "$(grep -c 'REFUSED not-polished' <<<"$OUT")" 1 "ready before polish -> REFUSED not-polished"

# 16 — ready refuses not-approved when status never reached approved (exit 1)
mk_plan "$W/r2.md" "- D1 x" "$SETTLED_CARD" "a"
add_polish_keys "$W/r2.md"
cap "$SCRIPT" ready "$W/r2.md"
expect "$RC" 1 "ready on a never-approved plan -> exit 1"
expect "$(grep -c 'REFUSED not-approved' <<<"$OUT")" 1 "ready on a never-approved plan -> REFUSED not-approved"

# 17 — ready with a matching digest -> READY (exit 0), writes bead-ready + regate: none
mk_plan "$W/r3.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/r3.md" "Alex"
expect "$RC" 0 "setup: approve r3"
add_polish_keys "$W/r3.md"
cap "$SCRIPT" ready "$W/r3.md"
expect "$RC" 0 "matching digest -> exit 0"
expect "$(grep -c '^READY:' <<<"$OUT")" 1 "matching digest -> READY"
expect "$(grep -c '^status: bead-ready$' "$W/r3.md")" 1 "ready writes status: bead-ready"
expect "$(grep -c '^bead_ready_at:' "$W/r3.md")" 1 "ready writes bead_ready_at"
expect "$(grep -c '^regate: none$' "$W/r3.md")" 1 "ready writes regate: none"

# 18 — ready on the capital-C fixture with no edits -> READY (exit 0)
add_polish_keys "$W/capc.md"
cap "$SCRIPT" ready "$W/capc.md"
expect "$RC" 0 "## Success Criteria plan with no edits -> exit 0"
expect "$(grep -c '^READY:' <<<"$OUT")" 1 "## Success Criteria plan with no edits -> READY"

# 19 — ready after an edit INSIDE ## Deliverables -> REFUSED regate Deliverables (exit 1)
mk_plan "$W/r4.md" "- **D1 \`$REAL_PATH\`** — a thing." "$SETTLED_CARD" "$SEAMS_OK"
cap "$SCRIPT" approve "$W/r4.md" "Alex"
expect "$RC" 0 "setup: approve r4"
add_polish_keys "$W/r4.md"
sed -i.bak 's/a thing\./a DIFFERENT thing./' "$W/r4.md"; rm -f "$W/r4.md.bak"
cap "$SCRIPT" ready "$W/r4.md"
expect "$RC" 1 "edit inside ## Deliverables -> exit 1"
expect "$(grep -c '^REFUSED regate Deliverables$' <<<"$OUT")" 1 "edit inside ## Deliverables -> REFUSED regate Deliverables"

# 20 — ready after an edit INSIDE ## Vision names only that section (exit 1)
mk_plan "$W/v.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/v.md" "Alex"
expect "$RC" 0 "setup: approve v"
add_polish_keys "$W/v.md"
sed -i.bak '/^## Vision$/,/^## / s/plain prose/plain PROSE/' "$W/v.md"; rm -f "$W/v.md.bak"
cap "$SCRIPT" ready "$W/v.md"
expect "$RC" 1 "edit inside ## Vision -> exit 1"
expect "$(grep -c '^REFUSED regate Vision$' <<<"$OUT")" 1 "edit inside ## Vision -> REFUSED regate Vision"

# 21 — ready after an edit INSIDE ## Decisions names only that section (exit 1)
mk_plan "$W/d.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/d.md" "Alex"
expect "$RC" 0 "setup: approve d"
add_polish_keys "$W/d.md"
sed -i.bak 's/options: a, b\./options: a, b, c./' "$W/d.md"; rm -f "$W/d.md.bak"
cap "$SCRIPT" ready "$W/d.md"
expect "$RC" 1 "edit inside ## Decisions -> exit 1"
expect "$(grep -c '^REFUSED regate Decisions$' <<<"$OUT")" 1 "edit inside ## Decisions -> REFUSED regate Decisions"

# 22 — ready after an edit INSIDE ## Out of scope names only that section (exit 1)
mk_plan "$W/o.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/o.md" "Alex"
expect "$RC" 0 "setup: approve o"
add_polish_keys "$W/o.md"
sed -i.bak 's/^- nothing$/- everything else/' "$W/o.md"; rm -f "$W/o.md.bak"
cap "$SCRIPT" ready "$W/o.md"
expect "$RC" 1 "edit inside ## Out of scope -> exit 1"
expect "$(grep -c '^REFUSED regate OutOfScope$' <<<"$OUT")" 1 "edit inside ## Out of scope -> REFUSED regate OutOfScope"

# 23 — ready after an edit INSIDE ## Success Criteria names only that section (exit 1):
# the capital-C leg hashes content, so moving the section regates instead of staying READY.
{
  printf -- '---\nstatus: draft\n---\n# Plan\n\n## Vision\n\n%s\n\n## Deliverables\n\n- D1 x\n  Done when: the named deliverable is present and its observable result is available.\n\n## Decisions\n\n%s\n\n## Seams\n\na\n\n## Out of scope\n\nn\n\n## Success Criteria\n\nSome criterion.\n' \
    "$vision_line" "$SETTLED_CARD"
} > "$W/capc-reg.md"
cap "$SCRIPT" approve "$W/capc-reg.md" "Alex"
expect "$RC" 0 "setup: approve capc-reg"
add_polish_keys "$W/capc-reg.md"
sed -i.bak 's/Some criterion\./Some amended criterion./' "$W/capc-reg.md"; rm -f "$W/capc-reg.md.bak"
cap "$SCRIPT" ready "$W/capc-reg.md"
expect "$RC" 1 "edit inside ## Success Criteria -> exit 1"
expect "$(grep -c '^REFUSED regate SuccessCriterion$' <<<"$OUT")" 1 "edit inside ## Success Criteria -> REFUSED regate SuccessCriterion"

# 23b — the same edit under the lowercase heading "## Success criterion" (the chain's
# case 1). mk_plan already writes that heading; both spellings name SuccessCriterion.
mk_plan "$W/sc.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/sc.md" "Alex"
expect "$RC" 0 "setup: approve sc"
add_polish_keys "$W/sc.md"
sed -i.bak 's/Some criterion\./Some amended criterion./' "$W/sc.md"; rm -f "$W/sc.md.bak"
cap "$SCRIPT" ready "$W/sc.md"
expect "$RC" 1 "edit inside ## Success criterion -> exit 1"
expect "$(grep -c '^REFUSED regate SuccessCriterion$' <<<"$OUT")" 1 "edit inside ## Success criterion -> REFUSED regate SuccessCriterion"

# 24 — ready after an edit INSIDE ## Seams names only that section (exit 1)
mk_plan "$W/s.md" "- **D1 \`$REAL_PATH\`** — a thing." "$SETTLED_CARD" "$SEAMS_OK"
cap "$SCRIPT" approve "$W/s.md" "Alex"
expect "$RC" 0 "setup: approve s"
add_polish_keys "$W/s.md"
sed -i.bak 's/some finding/some OTHER finding/' "$W/s.md"; rm -f "$W/s.md.bak"
cap "$SCRIPT" ready "$W/s.md"
expect "$RC" 1 "edit inside ## Seams -> exit 1"
expect "$(grep -c '^REFUSED regate Seams$' <<<"$OUT")" 1 "edit inside ## Seams -> REFUSED regate Seams"

# 24b — a plan carrying BOTH an exact ## Seams section and a look-alike (## Seams — seen
# by more than one lens) digests only the exact one (ac-4y7l.3): an edit made INSIDE the
# look-alike section does not regate Seams, or anything else.
{
  printf -- '---\nstatus: draft\ncreated: 2026-09-05\n---\n# Plan\n\n## Vision\n\n%s\n\n## Deliverables\n\n%s\n\n## Decisions\n\n%s\n\n## Seams\n\n%s\n\n## Seams — seen by more than one lens\n\nsome reader evidence, never the real Seams table\n\n## Out of scope\n\n- nothing\n\n## Success criterion\n\nSome criterion.\n' \
     "$vision_line" "- **D1 \`$REAL_PATH\`** — a thing.
  Done when: the named deliverable is present and its observable result is available." "$SETTLED_CARD" "$SEAMS_OK"
} > "$W/s-lookalike.md"
cap "$SCRIPT" approve "$W/s-lookalike.md" "Alex"
expect "$RC" 0 "setup: approve s-lookalike"
add_polish_keys "$W/s-lookalike.md"
sed -i.bak 's/some reader evidence/some OTHER reader evidence/' "$W/s-lookalike.md"; rm -f "$W/s-lookalike.md.bak"
cap "$SCRIPT" ready "$W/s-lookalike.md"
expect "$RC" 0 "edit inside look-alike Seams section does not regate -> exit 0"
expect "$(grep -c '^READY:' <<<"$OUT")" 1 "edit inside look-alike Seams section does not regate -> READY"

# 25 — ready after adding a Human gates: line names only that section (exit 1):
# the line lives in frontmatter, outside every ## body, so only its own leg moves.
mk_plan "$W/h.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/h.md" "Alex"
expect "$RC" 0 "setup: approve h"
add_polish_keys "$W/h.md"
awk 'NR==2{print; print "Human gates: none"; next}1' "$W/h.md" > "$W/h.md.tmp" && mv "$W/h.md.tmp" "$W/h.md"
cap "$SCRIPT" ready "$W/h.md"
expect "$RC" 1 "added Human gates: line -> exit 1"
expect "$(grep -c '^REFUSED regate HumanGates$' <<<"$OUT")" 1 "added Human gates: line -> REFUSED regate HumanGates"

# 26 — ready after an edit OUTSIDE every gated section -> READY (exit 0)
mk_plan "$W/r5.md" "- D1 x" "$SETTLED_CARD" "a" "amended_after_stamp: an ungated frontmatter note"
cap "$SCRIPT" approve "$W/r5.md" "Alex"
expect "$RC" 0 "setup: approve r5"
add_polish_keys "$W/r5.md"
sed -i.bak 's/an ungated frontmatter note/a DIFFERENT ungated frontmatter note/' "$W/r5.md"; rm -f "$W/r5.md.bak"
cap "$SCRIPT" ready "$W/r5.md"
expect "$RC" 0 "edit outside every gated section -> exit 0"
expect "$(grep -c '^READY:' <<<"$OUT")" 1 "edit outside every gated section -> READY, no regate"

# --- check mode -------------------------------------------------------------------------

# 27 — check refuses missing-keys before any approval (exit 1)
mk_plan "$W/c1.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" check "$W/c1.md"
expect "$RC" 1 "check with no approval keys -> exit 1"
expect "$(grep -c 'REFUSED missing-keys' <<<"$OUT")" 1 "check with no approval keys -> REFUSED missing-keys"

# 28 — check refuses status <status> when approved but not yet ready (exit 1)
mk_plan "$W/c2.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/c2.md" "Alex"
expect "$RC" 0 "setup: approve c2"
cap "$SCRIPT" check "$W/c2.md"
expect "$RC" 1 "check on approved-but-not-ready -> exit 1"
expect "$(grep -c 'REFUSED status approved' <<<"$OUT")" 1 "check on approved-but-not-ready -> REFUSED status approved"

# 29 — check passes OK on a bead-ready plan (exit 0)
mk_plan "$W/c3.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/c3.md" "Alex"
expect "$RC" 0 "setup: approve c3"
add_polish_keys "$W/c3.md"
cap "$SCRIPT" ready "$W/c3.md"
expect "$RC" 0 "setup: ready c3"
cap "$SCRIPT" check "$W/c3.md"
expect "$RC" 0 "bead-ready plan -> exit 0"
expect "$(grep -c '^OK:' <<<"$OUT")" 1 "bead-ready plan -> check OK"

# 30 — check also passes on a retired plan's shape: status: done, keys untouched (exit 0)
mk_plan "$W/c4.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/c4.md" "Alex"
expect "$RC" 0 "setup: approve c4"
add_polish_keys "$W/c4.md"
cap "$SCRIPT" ready "$W/c4.md"
expect "$RC" 0 "setup: ready c4"
sed -i.bak 's/^status: bead-ready$/status: done/' "$W/c4.md"; rm -f "$W/c4.md.bak"
cap "$SCRIPT" check "$W/c4.md"
expect "$RC" 0 "retired (status: done) plan -> exit 0"
expect "$(grep -c '^OK:' <<<"$OUT")" 1 "retired (status: done) plan -> check OK"

# 31 — check refuses digest-mismatch when a gated section moved after ready (exit 1)
mk_plan "$W/c5.md" "- **D1 \`$REAL_PATH\`** — a thing." "$SETTLED_CARD" "$SEAMS_OK"
cap "$SCRIPT" approve "$W/c5.md" "Alex"
expect "$RC" 0 "setup: approve c5"
add_polish_keys "$W/c5.md"
cap "$SCRIPT" ready "$W/c5.md"
expect "$RC" 0 "setup: ready c5"
sed -i.bak 's/a thing\./a THIRD thing./' "$W/c5.md"; rm -f "$W/c5.md.bak"
cap "$SCRIPT" check "$W/c5.md"
expect "$RC" 1 "gated section moved after ready -> exit 1"
expect "$(grep -c 'REFUSED digest-mismatch' <<<"$OUT")" 1 "gated section moved after ready -> REFUSED digest-mismatch"

# --- check --approved mode ---------------------------------------------------------------

# 31b — check --approved passes OK on an approved-but-unpolished plan (exit 0): the whole
# point of the lowered floor.
mk_plan "$W/ca1.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/ca1.md" "Alex"
expect "$RC" 0 "setup: approve ca1"
cap "$SCRIPT" check --approved "$W/ca1.md"
expect "$RC" 0 "approved-but-unpolished plan, untouched -> check --approved exit 0"
expect "$(grep -c '^OK:' <<<"$OUT")" 1 "approved-but-unpolished plan, untouched -> check --approved OK"

# 31c — plain check still refuses the SAME approved-but-unpolished plan (exit 1): the new
# flag leaves the plain mode's floor where it is.
cap "$SCRIPT" check "$W/ca1.md"
expect "$RC" 1 "approved-but-unpolished plan -> plain check exit 1 (floor unchanged)"
expect "$(grep -c 'REFUSED status approved' <<<"$OUT")" 1 "approved-but-unpolished plan -> plain check REFUSED status approved"

# 31d — check --approved refuses digest-mismatch when the Vision section moved since
# approval (exit 1): the digest verification is the same as plain check, only the floor
# moved.
mk_plan "$W/ca2.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/ca2.md" "Alex"
expect "$RC" 0 "setup: approve ca2"
sed -i.bak '/^## Vision$/,/^## / s/plain prose/plain PROSE/' "$W/ca2.md"; rm -f "$W/ca2.md.bak"
cap "$SCRIPT" check --approved "$W/ca2.md"
expect "$RC" 1 "approved plan whose Vision moved -> check --approved exit 1"
expect "$(grep -c 'REFUSED digest-mismatch' <<<"$OUT")" 1 "approved plan whose Vision moved -> check --approved REFUSED digest-mismatch"

# 31e — `check --approved` also passes at bead-ready (the floor is a minimum, not an
# exact match) — reuses c3 from case 29 above.
cap "$SCRIPT" check --approved "$W/c3.md"
expect "$RC" 0 "bead-ready plan -> check --approved exit 0 too"

# 31f — the `--approved` flag is parsed as a flag, never taken as the plan path: passing
# a real plan after it resolves to THAT plan, not to a file literally named `--approved`
# (which does not exist — if the flag were mis-parsed as the path, this would NOT-GATE
# missing/unreadable instead of returning OK).
cap "$SCRIPT" check --approved "$W/ca1.md"
expect "$RC" 0 "--approved flag consumed, plan path resolved correctly -> exit 0"
expect "$(grep -c '^OK:' <<<"$OUT")" 1 "--approved flag consumed, plan path resolved correctly -> OK"

# 32 — the documented `## Deliverables (artifacts)` prefix-match fixture: approve, then
# ready with no edits -> both succeed against the variant header (exit 0).
{
  printf -- '---\nstatus: draft\n---\n# Plan\n\n## Vision\n\n%s\n\n## Deliverables (artifacts)\n\n- **D1 `%s`** — a thing.\n  Done when: the named deliverable is present and its observable result is available.\n\n## Decisions\n\n%s\n\n## Seams\n\n%s\n\n## Out of scope\n\n- nothing\n\n## Success criterion\n\nSome criterion.\n' \
    "$vision_line" "$REAL_PATH" "$SETTLED_CARD" "$SEAMS_OK"
} > "$W/artifacts.md"
cap "$SCRIPT" approve "$W/artifacts.md" "Alex"
expect "$RC" 0 "## Deliverables (artifacts) header -> exit 0"
expect "$(grep -c '^APPROVED:' <<<"$OUT")" 1 "## Deliverables (artifacts) header -> APPROVED"
add_polish_keys "$W/artifacts.md"
cap "$SCRIPT" ready "$W/artifacts.md"
expect "$RC" 0 "## Deliverables (artifacts) header with no edits -> exit 0"
expect "$(grep -c '^READY:' <<<"$OUT")" 1 "## Deliverables (artifacts) header with no edits -> READY"

# 33 — approve is re-runnable (the re-approve half of the regate flow): approving twice on
# an unchanged plan still succeeds (exit 0) and re-stamps a fresh approved_at.
mk_plan "$W/reapp.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/reapp.md" "Alex"
expect "$RC" 0 "setup: first approve reapp"
cap "$SCRIPT" approve "$W/reapp.md" "Alex"
expect "$RC" 0 "re-approve on an unchanged plan -> exit 0"
expect "$(grep -c '^APPROVED:' <<<"$OUT")" 1 "re-approve on an unchanged plan -> APPROVED again"
expect "$(grep -c '^approved_by: Alex$' "$W/reapp.md")" 1 "re-approve keeps exactly one approved_by line"

# 34 — with no shasum or sha256sum on PATH every mode refuses closed: NOT-GATED (exit 2),
# never a digest over empty input.
NOSHADIR=$(mktemp -d /tmp/plan-approve-test-nosha-XXXXXX)
mk_plan "$W/nosha.md" "- D1 x" "$SETTLED_CARD" "a"
OUT=$(PATH="$NOSHADIR" "$BASH_BIN" "$SCRIPT" approve "$W/nosha.md" "Alex" 2>&1); RC=$?
expect "$RC" 2 "approve with no sha tool -> exit 2"
expect "$(grep -c 'NOT-GATED' <<<"$OUT")" 1 "approve with no sha tool -> NOT-GATED"
OUT=$(PATH="$NOSHADIR" "$BASH_BIN" "$SCRIPT" ready "$W/nosha.md" 2>&1); RC=$?
expect "$RC" 2 "ready with no sha tool -> exit 2"
expect "$(grep -c 'NOT-GATED' <<<"$OUT")" 1 "ready with no sha tool -> NOT-GATED"
OUT=$(PATH="$NOSHADIR" "$BASH_BIN" "$SCRIPT" check "$W/nosha.md" 2>&1); RC=$?
expect "$RC" 2 "check with no sha tool -> exit 2"
expect "$(grep -c 'NOT-GATED' <<<"$OUT")" 1 "check with no sha tool -> NOT-GATED"
rm -rf "$NOSHADIR"

# --- planned layer: approve refuses an undeclared overlap; PlannedLayer joins the digest -

# 35 — approve refuses REFUSED planned-layer-undeclared (exit 1) when an open bead's
# ## Delivers path overlaps a Deliverable path the plan never declares in its own
# ## Planned layer section, and writes no approval key.
write_board "$(mk_bead bd-overlap open 'Existing owner of the shared path' "- D1 \`$REAL_PATH\`")"
mk_plan "$W/pl-undeclared.md" "- **D1 \`$REAL_PATH\`** — a thing." "$SETTLED_CARD" "$SEAMS_OK"
cap "$SCRIPT" approve "$W/pl-undeclared.md" "Alex"
expect "$RC" 1 "undeclared planned-layer overlap -> exit 1"
expect "$(grep -c 'REFUSED planned-layer-undeclared' <<<"$OUT")" 1 "undeclared planned-layer overlap -> REFUSED planned-layer-undeclared"
expect "$(grep -c 'bd-overlap' <<<"$OUT")" 1 "REFUSED names the undeclared id"
expect "$(grep -c '^status: draft$' "$W/pl-undeclared.md")" 1 "undeclared overlap plan is not re-stamped"
expect "$(grep -c '^approved_by:' "$W/pl-undeclared.md")" 0 "undeclared overlap plan writes no approved_by key"

# 36 — the SAME overlap, declared in ## Planned layer, approves clean (exit 0): the
# refusal is about an UNDECLARED overlap, never about overlapping at all.
mk_plan "$W/pl-declared.md" "- **D1 \`$REAL_PATH\`** — a thing." "$SETTLED_CARD" "$SEAMS_OK"
cat >> "$W/pl-declared.md" <<EOF

## Planned layer

- bd-overlap · consumes — shares \`$REAL_PATH\`
EOF
cap "$SCRIPT" approve "$W/pl-declared.md" "Alex"
expect "$RC" 0 "declared planned-layer overlap -> exit 0"
expect "$(grep -c '^APPROVED:' <<<"$OUT")" 1 "declared planned-layer overlap -> APPROVED"

# Back to an empty board: the remaining cases below exercise the PlannedLayer digest leg
# itself, never the overlap scan.
write_board

# 37 — PlannedLayer joins _SECTION_LABELS: editing the ## Planned layer body after
# approval makes `ready` refuse naming PlannedLayer (exit 1), same shape as every other
# gated-section regate case above.
mk_plan "$W/pl1.md" "- D1 x" "$SETTLED_CARD" "a"
cat >> "$W/pl1.md" <<EOF

## Planned layer

- some-id · independent — unrelated note
EOF
cap "$SCRIPT" approve "$W/pl1.md" "Alex"
expect "$RC" 0 "setup: approve pl1"
add_polish_keys "$W/pl1.md"
sed -i.bak 's/unrelated note/a DIFFERENT unrelated note/' "$W/pl1.md"; rm -f "$W/pl1.md.bak"
cap "$SCRIPT" ready "$W/pl1.md"
expect "$RC" 1 "edit inside ## Planned layer -> exit 1"
expect "$(grep -c '^REFUSED regate PlannedLayer$' <<<"$OUT")" 1 "edit inside ## Planned layer -> REFUSED regate PlannedLayer"

# 38 — after a clean `ready`, editing ## Planned layer makes plain `check` refuse
# digest-mismatch (exit 1): the same after-ready leg every other section already proves.
mk_plan "$W/pl2.md" "- D1 x" "$SETTLED_CARD" "a"
cat >> "$W/pl2.md" <<EOF

## Planned layer

- some-id · independent — unrelated note
EOF
cap "$SCRIPT" approve "$W/pl2.md" "Alex"
expect "$RC" 0 "setup: approve pl2"
add_polish_keys "$W/pl2.md"
cap "$SCRIPT" ready "$W/pl2.md"
expect "$RC" 0 "setup: ready pl2"
sed -i.bak 's/unrelated note/a THIRD unrelated note/' "$W/pl2.md"; rm -f "$W/pl2.md.bak"
cap "$SCRIPT" check "$W/pl2.md"
expect "$RC" 1 "edit inside ## Planned layer after ready -> exit 1"
expect "$(grep -c 'REFUSED digest-mismatch' <<<"$OUT")" 1 "edit inside ## Planned layer after ready -> REFUSED digest-mismatch"

# 39 — a plan with NO ## Planned layer section hashes IDENTICALLY to one whose
# ## Planned layer section is present but carries no body (Decision 1 (a): the leg
# contributes zero bytes when absent, so the overall digest hashes exactly as it did
# before PlannedLayer joined).
mk_plan "$W/nopl.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/nopl.md" "Alex"
expect "$RC" 0 "setup: approve nopl"
mk_plan "$W/emptypl.md" "- D1 x" "$SETTLED_CARD" "a"
# No leading blank line: mk_plan's own file ends right after "Some criterion.\n" with
# nothing after it, so the header must land immediately behind that same byte for the
# two files to diverge in NOTHING but the trailing header line itself — a leading blank
# line here would instead extend the ## Success criterion BODY (every section boundary
# in this format is a blank line BEFORE the next header, which the current section's
# own digest swallows), which is a real property of the format, not of this leg, and
# would make the comparison fail for a reason unrelated to PlannedLayer.
printf '## Planned layer\n' >> "$W/emptypl.md"
cap "$SCRIPT" approve "$W/emptypl.md" "Alex"
expect "$RC" 0 "setup: approve emptypl"
NOPL_SHA=$(grep '^approved_sha256:' "$W/nopl.md" | awk '{print $2}')
EMPTYPL_SHA=$(grep '^approved_sha256:' "$W/emptypl.md" | awk '{print $2}')
expect "$NOPL_SHA" "$EMPTYPL_SHA" "absent ## Planned layer hashes exactly like a present-but-empty one"

# 40 — a plan approved BEFORE PlannedLayer joined the digest (no PlannedLayer entry in
# its approved_section_digest ledger) still reaches READY on `ready` when the section
# stays absent today: the absent-ledger-entry gap must read as unchanged, never a
# spurious regate PlannedLayer.
mk_plan "$W/pre.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/pre.md" "Alex"
expect "$RC" 0 "setup: approve pre"
sed -i.bak '/^approved_section_digest:/ s/,PlannedLayer=[^,]*//' "$W/pre.md"; rm -f "$W/pre.md.bak"
expect "$(grep -c 'PlannedLayer' "$W/pre.md")" 0 "setup: pre-existing ledger has no PlannedLayer entry"
add_polish_keys "$W/pre.md"
cap "$SCRIPT" ready "$W/pre.md"
expect "$RC" 0 "absent PlannedLayer ledger entry, section still absent -> ready exit 0"
expect "$(grep -c '^READY:' <<<"$OUT")" 1 "absent PlannedLayer ledger entry, section still absent -> READY"

# --- gotcha: approved keys survive polish-fixpoint.sh --mode plan -----------------------

mk_plan "$W/pf.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" approve "$W/pf.md" "Alex"
expect "$RC" 0 "setup: approve pf"
BEFORE_KEYS=$(grep '^approved_' "$W/pf.md" | sort)
STATE=$(mktemp -d /tmp/plan-approve-test-pf-XXXXXX)
sha() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'; else sha256sum "$1" | awk '{print $1}'; fi; }
D1=$(sha "$W/pf.md")
"$PF" --state "$STATE" --artifact "$W/pf.md" --round 1 --pre "$D1" --mode plan >/dev/null 2>&1
D2=$(sha "$W/pf.md")
"$PF" --state "$STATE" --artifact "$W/pf.md" --round 2 --pre "$D2" --findings 0 --mode plan >/dev/null 2>&1
AFTER_KEYS=$(grep '^approved_' "$W/pf.md" | sort)
expect "$([ "$BEFORE_KEYS" = "$AFTER_KEYS" ] && echo same)" "same" "approved_* keys survive polish-fixpoint.sh --mode plan across two rounds"
expect "$(grep -c '^polish_rounds: 2$' "$W/pf.md")" 1 "polish-fixpoint still stamps its own keys on the same file"
rm -rf "$STATE"

# --- bead.py fail-closed: a missing/crashing reader refuses NOT-GATED (ac-m9y4.9) -------

# 41 — BEAD_MODULE_PATH pointing nowhere drives the crash-path fixture without ever
# touching the real bead.py in this shared checkout (the same seam bead-capture-guard.py's
# own `_load_bead_module()` test already uses).
mk_plan "$W/badbead.md" "- D1 x" "$SETTLED_CARD" "a"
OUT=$(BEAD_MODULE_PATH="$W/no-such-bead.py" "$SCRIPT" approve "$W/badbead.md" "Alex" 2>&1); RC=$?
expect "$RC" 2 "crashing bead.py (BEAD_MODULE_PATH override) -> approve exit 2"
expect_seen=$(printf '%s' "$OUT" | grep -c 'NOT-GATED')
[ "$expect_seen" -ge 1 ] && printf '  PASS  %s\n' "crashing bead.py -> NOT-GATED" \
  || { printf '  FAIL  %s\n' "crashing bead.py -> NOT-GATED"; FAILURES=$((FAILURES + 1)); }
CASES=$((CASES + 1))
expect "$(grep -c '^status: draft$' "$W/badbead.md")" 1 "crashing bead.py leaves the plan unstamped"

# --- approve collects every independent refusal and prints them together -----------------

# 42 — two independent refusals (an open Decision card AND a Deliverables path with no Seams
# row) are both printed in one run, exit 1, and nothing is stamped.
mk_plan "$W/multi.md" "- **D1 \`$REAL_PATH\`** — a thing." "$OPEN_CARD" "| object | finding | disposition |
| --- | --- | --- |
| \`unrelated-name\` | x | -> D1 |"
cap "$SCRIPT" approve "$W/multi.md" "Alex"
expect "$RC" 1 "two independent refusals -> exit 1"
expect "$(grep -c 'REFUSED needs-human' <<<"$OUT")" 1 "two independent refusals -> needs-human printed"
expect "$(grep -c 'REFUSED seams-incomplete' <<<"$OUT")" 1 "two independent refusals -> seams-incomplete printed in the same run"
expect "$(grep -c '^status: draft$' "$W/multi.md")" 1 "two independent refusals -> plan left unstamped"

# 43 — a plan with no ## Seams prints ONE no-seams line and none of the seams-incomplete
# lines it implies (every Deliverables path would otherwise be listed as lacking a row).
{
  printf -- '---\nstatus: draft\n---\n# Plan\n\n## Vision\n\nv\n\n## Deliverables\n\n- **D1 `%s`** — a thing.\n  Done when: it exists.\n\n## Decisions\n\n%s\n\n## Out of scope\n\nn\n\n## Success criterion\n\ns\n' "$REAL_PATH" "$SETTLED_CARD"
} > "$W/noseams-path.md"
cap "$SCRIPT" approve "$W/noseams-path.md" "Alex"
expect "$RC" 1 "no ## Seams beside a Deliverables path -> exit 1"
expect "$(grep -c 'REFUSED no-seams' <<<"$OUT")" 1 "no ## Seams beside a Deliverables path -> one no-seams line"
expect "$(grep -c 'REFUSED seams-incomplete' <<<"$OUT")" 0 "no ## Seams beside a Deliverables path -> no seams-incomplete lines"

# 44 — a cannot-check (bead.py crash) after a refusal was collected prints that refusal,
# then NOT-GATED, and still exits 2.
mk_plan "$W/multi-ng.md" "- D1 x" "$OPEN_CARD" "a"
OUT=$(BEAD_MODULE_PATH="$W/no-such-bead.py" "$SCRIPT" approve "$W/multi-ng.md" "Alex" 2>&1); RC=$?
expect "$RC" 2 "cannot-check after a collected refusal -> exit 2"
expect "$(grep -c 'REFUSED needs-human' <<<"$OUT")" 1 "cannot-check after a collected refusal -> the refusal so far is printed"
expect "$(grep -q 'NOT-GATED' <<<"$OUT" && echo seen)" seen "cannot-check after a collected refusal -> NOT-GATED printed"

# 45 — missing <plan> arg in approve/ready/check returns NOT-GATED exit 2 (never unbound variable)
for m in approve ready check; do
  cap "$SCRIPT" "$m"
  expect "$RC" 2 "$m with no <plan> -> exit 2"
  expect "$(grep -c 'NOT-GATED' <<<"$OUT")" 1 "$m with no <plan> -> NOT-GATED"
done
cap "$SCRIPT" check --approved
expect "$RC" 2 "check --approved with no <plan> -> exit 2"
expect "$(grep -c 'NOT-GATED' <<<"$OUT")" 1 "check --approved with no <plan> -> NOT-GATED"

# 46 — trailing spaces on ## Seams and ## Planned Layer (capital L), bold/case/quote
# variants in Done when: and vision:, and check <plan> --approved (flag after path).
cat > "$W/variants.md" <<'EOF'
---
status: draft
---
# Variants

## Vision

The system writes clean output.

## Deliverables

- **D1** something
  **done when:** it works
- **D2** another
  *Done when:* it passes

## Decisions

- **Bold settled card?**
  + **Settled:** yes (Alex).
  + **Vision:** 'The system writes clean output.'

## Seams   

| object | finding | disposition |
| --- | --- | --- |
| none | n/a | n/a |

## Planned Layer   

- none

## Out of scope

- nothing

## Success criterion

Works.
EOF
cap "$SCRIPT" approve "$W/variants.md" "Alex"
expect "$RC" 0 "trailing-space Seams/Planned Layer + bold/case/quote Done when & vision -> APPROVED"
cap "$SCRIPT" check "$W/variants.md" --approved
expect "$RC" 0 "check <plan> --approved (flag after plan) -> exit 0"

# 47 — refusal lines name failing cards/bullets; ready & check collect all refusals
mk_plan "$W/named-fail.md" "- **D1** missing observable" "$OPEN_CARD" "a"
sed -i.bak '/Done when:/d' "$W/named-fail.md"; rm -f "$W/named-fail.md.bak"
cap "$SCRIPT" approve "$W/named-fail.md" "Alex"
expect "$RC" 1 "named-fail -> exit 1"
expect "$(grep -c 'D1 missing observable' <<<"$OUT")" 1 "no-done-when names failing bullet"
expect "$(grep -c 'REFUSED needs-human 1:.*(' <<<"$OUT")" 1 "needs-human names failing card"

# ready collects not-polished + not-approved together
mk_plan "$W/ready-multi.md" "- D1 x" "$SETTLED_CARD" "a"
cap "$SCRIPT" ready "$W/ready-multi.md"
expect "$RC" 1 "ready on unpolished+unapproved -> exit 1"
expect "$(grep -c 'REFUSED not-polished' <<<"$OUT")" 1 "ready collects not-polished"
expect "$(grep -c 'REFUSED not-approved' <<<"$OUT")" 1 "ready collects not-approved in same run"

# check collects status + digest-mismatch together
cap "$SCRIPT" approve "$W/ready-multi.md" "Alex"
sed -i.bak 's/writes the vision/Changed vision/' "$W/ready-multi.md"; rm -f "$W/ready-multi.md.bak"
cap "$SCRIPT" check "$W/ready-multi.md"
expect "$RC" 1 "check on approved+mutated -> exit 1"
expect "$(grep -c 'REFUSED status approved' <<<"$OUT")" 1 "check collects status refusal"
expect "$(grep -c 'REFUSED digest-mismatch' <<<"$OUT")" 1 "check collects digest-mismatch in same run"

rm -rf "$W"
printf 'plan-approve.test: %s cases, %s failures\n' "$CASES" "$FAILURES"
[ "$FAILURES" -eq 0 ]
