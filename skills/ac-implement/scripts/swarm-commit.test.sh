#!/usr/bin/env bash
# swarm-commit.test.sh — proof harness for swarm-commit.sh, the ac2 repo-global commit lane.
#
# Every case builds a REAL git repository with a REAL bare remote and drives the lane
# end-to-end. There is no mock git: the whole point of the lane is that git's own
# behaviour under a shared index, a pre-commit hook and a linked worktree is what bites,
# and a mock would only ever reproduce the author's belief about that behaviour.
#
# The refusal cases are the product. Each asserts BOTH the exit code AND that the output
# NAMES THE RULE — a refusal that does not say which rule fired is a wall, not a control.
#
# Exit 0 = all cases pass · 77 = self-skip (flock(1) absent; the lane cannot be exercised).
set -uo pipefail
# The harness never inherits a live autopilot session's switch: the autopilot cases set it
# per run, every other case runs with it unset.
unset AC2_AUTOPILOT

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LANE="$SCRIPT_DIR/swarm-commit.sh"
CASES=0
FAILURES=0

pass() { CASES=$((CASES+1)); echo "ok   $*"; }
fail() { CASES=$((CASES+1)); FAILURES=$((FAILURES+1)); echo "FAIL $*"; }

command -v flock >/dev/null 2>&1 || {
  echo "SKIP: flock(1) is not installed — the lane cannot be exercised here"; exit 77; }
[ -x "$LANE" ] || { echo "FAIL swarm-commit.sh is missing or not executable at $LANE"; exit 1; }

WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/swarm-commit.XXXXXX")"
cleanup() { rm -rf "$WORKDIR"; }
trap cleanup EXIT

# A repo with a bare origin, two tracked files (mine.txt is ours, sib.txt belongs to a
# concurrent session sharing the checkout) and a message file on disk.
new_repo() {
  d="$WORKDIR/$1"
  mkdir -p "$d"
  git init -q "$d"
  git -C "$d" symbolic-ref HEAD refs/heads/main
  git -C "$d" config user.email lane@test.local
  git -C "$d" config user.name "lane-test"
  git -C "$d" config commit.gpgsign false
  git init -q --bare "$d.git"
  git -C "$d" remote add origin "$d.git"
  printf 'mine v1\n' >"$d/mine.txt"
  printf 'sib v1\n'  >"$d/sib.txt"
  git -C "$d" add -- mine.txt sib.txt
  git -C "$d" commit -qm seed
  git -C "$d" push -q origin main
  printf "lane: a body with an apostrophe — don't truncate me\n" >"$d/msg.txt"
  printf 'mine v2\n' >"$d/mine.txt"
  echo "$d"
}

# --- 1. refusal: no identity ---------------------------------------------------------------
R="$(new_repo no-identity)"
out="$(cd "$R" && "$LANE" --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[no-identity\]'; then
  pass "refuses without an explicit identity, naming no-identity"
else fail "no-identity: rc=$rc out=$out"; fi

# The ambient AGENT_NAME must NOT satisfy it — that static fallback is the measured scar.
out="$(cd "$R" && AGENT_NAME=FoggyCreek "$LANE" --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[no-identity\]'; then
  pass "an ambient AGENT_NAME does not count as identity"
else fail "ambient AGENT_NAME accepted as identity: rc=$rc out=$out"; fi

# --- 2. refusal: inline message ------------------------------------------------------------
out="$(cd "$R" && "$LANE" --identity t -m "inline body" --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[inline-message\]'; then
  pass "refuses an inline -m message, naming inline-message"
else fail "inline-message: rc=$rc out=$out"; fi

# --- 3. refusal: unscoped pathspec ---------------------------------------------------------
for bad in "." ":/" "mine.*"; do
  out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path "$bad" 2>&1)"; rc=$?
  if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[unscoped-pathspec\]'; then
    pass "refuses unscoped path '$bad', naming unscoped-pathspec"
  else fail "unscoped-pathspec '$bad': rc=$rc out=$out"; fi
done
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[unscoped-pathspec\]'; then
  pass "refuses with no --path at all, naming unscoped-pathspec"
else fail "no-path: rc=$rc out=$out"; fi
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt -A 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[unscoped-pathspec\]'; then
  pass "refuses a whole-tree flag, naming unscoped-pathspec"
else fail "whole-tree flag: rc=$rc out=$out"; fi

# --- 3b. bracket paths: a literal filename is not a glob -------------------------------------
# Every Next.js dynamic-route file is a literal `[...]` name. The pattern guard used to refuse
# all of them BY THEIR OWN NAME, so the only way through the lane was to commit the enclosing
# DIRECTORY — a wider pathspec than the change, and precisely the sibling-sweeping the rule
# exists to prevent. The rule as written pushed writers toward the harm it names.
#
# The discriminator is deliberate: read as a GLOB, `app/foods/[id]/page.tsx` matches
# `app/foods/d/page.tsx` and NOT the bracket file; read LITERALLY it matches only the bracket
# file. One assertion therefore separates the two readings with no ambiguity.
R="$(new_repo bracket-path)"
mkdir -p "$R/app/foods/[id]" "$R/app/foods/d"
printf 'route v1\n' >"$R/app/foods/[id]/page.tsx"
printf 'sib v1\n'   >"$R/app/foods/d/page.tsx"
GIT_LITERAL_PATHSPECS=1 git -C "$R" add -- "app/foods/[id]/page.tsx" "app/foods/d/page.tsx"
git -C "$R" commit -qm seed-routes
printf 'route v2\n' >"$R/app/foods/[id]/page.tsx"
printf 'sib v2\n'   >"$R/app/foods/d/page.tsx"

out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path "app/foods/[id]/page.tsx" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then
  pass "accepts a literal bracket path that exists as a regular file"
else fail "bracket path refused: rc=$rc out=$out"; fi
if [ "$(git -C "$R" show "HEAD:app/foods/[id]/page.tsx" 2>/dev/null)" = "route v2" ]; then
  pass "the bracket file itself is what landed in the commit"
else fail "bracket file not committed: '$(git -C "$R" show "HEAD:app/foods/[id]/page.tsx" 2>&1)'"; fi
if [ "$(git -C "$R" show "HEAD:app/foods/d/page.tsx" 2>/dev/null)" = "sib v1" ]; then
  pass "git ran with literal pathspecs — the glob-reading sibling was NOT swept in"
else fail "sibling swept in by glob expansion: '$(git -C "$R" show "HEAD:app/foods/d/page.tsx" 2>&1)'"; fi

# A genuine glob is still refused: brackets alone buy nothing, EXISTENCE is the whole test.
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path "app/foods/[xy].tsx" 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[unscoped-pathspec\]'; then
  pass "a bracket pattern matching nothing on disk is still refused as unscoped-pathspec"
else fail "nonexistent bracket pattern accepted: rc=$rc out=$out"; fi

# --- 4. refusal: missing / empty message file ----------------------------------------------
out="$(cd "$R" && "$LANE" --identity t --message-file nope.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[no-message-file\]'; then
  pass "refuses a missing message file, naming no-message-file"
else fail "no-message-file: rc=$rc out=$out"; fi

# --- 5. refusal: running outside the lock --------------------------------------------------
# --_locked is the in-lane phase. Invoked directly, no lock is held, and the lane must
# detect that by PROBING the lock rather than trusting the flag it was handed.
out="$(cd "$R" && "$LANE" --_locked --identity t --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[outside-lock\]'; then
  pass "refuses a commit taken outside the lock, naming outside-lock"
else fail "outside-lock: rc=$rc out=$out"; fi

# --- 5b. refusal: placeholder subject/body (fcc88b3 shipped subject "test" / body "body") --
PR="$(new_repo placeholder)"
printf 'test\n\nbody\n' >"$PR/placeholder.txt"
out="$(cd "$PR" && "$LANE" --identity t --message-file placeholder.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[placeholder-message\]'; then
  pass "placeholder subject refused (fcc88b3's 'test' / 'body' shape), naming placeholder-message"
else fail "placeholder-message: rc=$rc out=$out"; fi

# --- 5c. a short commit of a type outside the usual set is NOT a placeholder ---------------
PR2="$(new_repo reviewtype)"
printf 'review(ac-4y7l): batch3 findings\n\nfiled.\n' >"$PR2/review.txt"
out="$(cd "$PR2" && "$LANE" --identity t --message-file review.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then
  pass "a short review(scope): subject with a thin body is accepted — any lowercase type prefix is conventional"
else
  fail "short review(scope): subject refused: rc=$rc $out"
fi

# A short conventional subject is never flagged, even with a thin body — its own repo, so
# the assertion covers a real commit attempt, not just a skipped refusal.
PR2="$(new_repo placeholder-short-conventional)"
printf 'fix: bug\n' >"$PR2/short-conventional.txt"
out="$(cd "$PR2" && "$LANE" --identity t --message-file short-conventional.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then
  pass "a short conventional subject is never flagged as a placeholder"
else fail "short-conventional falsely refused as placeholder: rc=$rc out=$out"; fi

# An unconventional subject with a real explanatory body is never flagged either.
PR3="$(new_repo placeholder-real-body)"
printf 'lane docs update\n\nnames the actual failure this commit prevents in enough words\n' >"$PR3/real-body.txt"
out="$(cd "$PR3" && "$LANE" --identity t --message-file real-body.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then
  pass "an unconventional subject with a real explanatory body is never flagged as a placeholder"
else fail "real-body falsely refused as placeholder: rc=$rc out=$out"; fi

# --- 6. happy path: commits and scopes, and never touches the remote -----------------------
R="$(new_repo happy)"
printf 'sib v2\n' >"$R/sib.txt"
git -C "$R" add -- sib.txt                       # a concurrent session's staged work
before_remote="$(git -C "$R" rev-parse origin/main)"
out="$(cd "$R" && "$LANE" --identity NightlyOne --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then pass "commits through the lane"
else fail "happy path: rc=$rc out=$out"; fi
if [ "$(git -C "$R" show HEAD:mine.txt)" = "mine v2" ]; then
  pass "the commit carries our file"
else fail "commit missing our bytes: $(git -C "$R" show HEAD:mine.txt)"; fi
if [ "$(git -C "$R" show HEAD:sib.txt)" = "sib v1" ]; then
  pass "the pathspec is on the COMMIT — a sibling's staged file is not published"
else fail "sibling's staged file was swept into the commit"; fi
if [ "$(git -C "$R" rev-parse origin/main)" = "$before_remote" ]; then
  pass "the lane never touches the remote — commit only, the publish step is a separate layer"
else fail "the remote moved — this lane must never push"; fi
if grep -q "don't truncate me" <<<"$(git -C "$R" log -1 --format=%B)"; then
  pass "an apostrophe in the message file survives intact (-F, never inline -m)"
else fail "message body truncated: $(git -C "$R" log -1 --format=%B)"; fi

# --- 7. lint-staged repair ------------------------------------------------------------------
# A pre-commit hook that rewrites the worktree WITHOUT re-staging: the commit would carry
# the pre-lint bytes while the worktree carries the post-lint bytes.
R="$(new_repo lint-staged)"
mkdir -p "$R/.git/hooks"
cat >"$R/.git/hooks/pre-commit" <<'HOOK'
#!/bin/sh
printf 'mine LINTED\n' > mine.txt
exit 0
HOOK
chmod +x "$R/.git/hooks/pre-commit"
out="$(cd "$R" && "$LANE" --identity NightlyOne --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(git -C "$R" show HEAD:mine.txt)" = "mine LINTED" ]; then
  pass "post-lint-staged bytes are re-added — the commit carries what lint produced"
else fail "lint-staged repair: rc=$rc committed='$(git -C "$R" show HEAD:mine.txt)' out=$out"; fi
if [ -z "$(git -C "$R" status --porcelain -- mine.txt)" ]; then
  pass "the repair leaves no divergence behind for the next writer"
else fail "worktree still diverges after repair: $(git -C "$R" status --porcelain -- mine.txt)"; fi

# --- 8. foreign branch ----------------------------------------------------------------------
R="$(new_repo foreign-branch)"
git -C "$R" checkout -q -b someone-elses-branch
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 9 ] && printf '%s' "$out" | grep -q 'foreign-branch'; then
  pass "stops on a foreign branch (exit 9) without committing"
else fail "foreign-branch: rc=$rc out=$out"; fi

# --- 10. a rejected commit never lands, and the remote (this lane never touches it anyway)
# stays put -------------------------------------------------------------------------------
R="$(new_repo commit-rejected)"
mkdir -p "$R/.git/hooks"
printf '#!/bin/sh\necho "guard: foreign reservation" >&2\nexit 1\n' >"$R/.git/hooks/pre-commit"
chmod +x "$R/.git/hooks/pre-commit"
before_head="$(git -C "$R" rev-parse HEAD)"
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 5 ] && [ "$(git -C "$R" rev-parse HEAD)" = "$before_head" ]; then
  pass "a guard-rejected commit exits 5 and NOTHING landed locally"
else fail "commit-rejected fell through: rc=$rc head-moved out=$out"; fi

# --- 10b. a rejecting hook leaves the shared index clean ---------------------------------------
# The lane adds only files git has never seen, so a rejection must unstage exactly those: not the
# tracked edit (never staged by the lane) and never an entry the caller had already staged.
R="$(new_repo rejecting-hook)"
mkdir -p "$R/.git/hooks"
printf '#!/bin/sh\necho "guard: foreign reservation" >&2\nexit 1\n' >"$R/.git/hooks/pre-commit"
chmod +x "$R/.git/hooks/pre-commit"
printf 'brand new\n' >"$R/new.txt"
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path mine.txt --path new.txt 2>&1)"; rc=$?
if [ "$rc" -eq 5 ] && [ -z "$(git -C "$R" diff --cached --name-only)" ] && [ -f "$R/new.txt" ]; then
  pass "a rejecting hook leaves 'git diff --cached --name-only' empty and the new file on disk"
else fail "rejecting hook left the index dirty: rc=$rc cached='$(git -C "$R" diff --cached --name-only)' out=$out"; fi
R="$(new_repo rejecting-prestaged)"
mkdir -p "$R/.git/hooks"
printf '#!/bin/sh\nexit 1\n' >"$R/.git/hooks/pre-commit"; chmod +x "$R/.git/hooks/pre-commit"
printf 'mine\n' >"$R/new.txt"; printf 'theirs\n' >"$R/staged.txt"
git -C "$R" add -- staged.txt
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path new.txt --path staged.txt 2>&1)"; rc=$?
if [ "$rc" -eq 5 ] && [ "$(git -C "$R" diff --cached --name-only)" = "staged.txt" ]; then
  pass "a rejecting hook unstages only what the lane added; the caller's own staged entry survives"
else fail "rejecting hook touched a caller-staged entry: rc=$rc cached='$(git -C "$R" diff --cached --name-only)'"; fi

# --- 10c. deletions commit with no special case: rm and git rm -----------------------------------
R="$(new_repo rm-deletion)"
rm "$R/mine.txt"
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! git -C "$R" cat-file -e HEAD:mine.txt 2>/dev/null && [ -z "$(git -C "$R" diff --cached --name-only)" ]; then
  pass "a plain rm deletion commits through the lane"
else fail "rm deletion: rc=$rc out=$out"; fi
R="$(new_repo git-rm-deletion)"
git -C "$R" rm -qf -- mine.txt
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! git -C "$R" cat-file -e HEAD:mine.txt 2>/dev/null; then
  pass "a git rm deletion commits through the lane"
else fail "git rm deletion: rc=$rc out=$out"; fi

# --- 11. NON-WORKER writer: no worker context at all -----------------------------------------
# A scheduled job invokes the lane directly. No AGENT_NAME, no reservation, no swarm run id,
# no worker environment of any kind — env -i strips the lot. The lane must still work.
R="$(new_repo non-worker)"
out="$(cd "$R" && env -i PATH="$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" \
        "$LANE" --identity nightly-ledger-job --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(git -C "$R" show HEAD:mine.txt)" = "mine v2" ]; then
  pass "non-worker writer: a scheduled job with NO worker context takes the lane and commits"
else fail "non-worker writer: rc=$rc out=$out"; fi
if grep -q lane-test <<<"$(git -C "$R" log -1 --format=%an)"; then
  pass "non-worker writer: the commit landed under the repo's own identity config"
else fail "non-worker commit identity: $(git -C "$R" log -1 --format=%an)"; fi

# --- 12. the lane is a REAL mutex, taken from a second unrelated process ----------------------
# Not a sibling worker and not a child of this harness's lane invocation: a bare flock on
# the same lock file, exactly what a second scheduled job is. The lane must be BUSY.
R="$(new_repo lane-busy)"
COMMON="$(git -C "$R" rev-parse --git-common-dir)"
case "$COMMON" in /*) ;; *) COMMON="$(cd "$R" && cd "$COMMON" && pwd)" ;; esac
LOCKFILE="$COMMON/ac-swarm-commit.lock"
flock -w 10 "$LOCKFILE" sleep 6 &
HOLDER=$!
sleep 1
out="$(cd "$R" && env -i PATH="$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" \
        "$LANE" --identity second-non-worker-job --message-file msg.txt --path mine.txt \
        --timeout 1 2>&1)"; rc=$?
if [ "$rc" -eq 4 ] && printf '%s' "$out" | grep -q 'LANE-BUSY'; then
  pass "non-worker second process holding the lane makes the next writer wait, then refuse (exit 4)"
else fail "lane-busy: rc=$rc out=$out"; fi
if [ "$(git -C "$R" rev-parse HEAD)" = "$(git -C "$R" rev-parse origin/main)" ]; then
  pass "a busy lane commits nothing"
else fail "a busy lane committed anyway"; fi
wait "$HOLDER" 2>/dev/null
# and the lane is takeable again once the holder is gone
out="$(cd "$R" && "$LANE" --identity third-job --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then pass "the lane is released and takeable again"
else fail "lane not released: rc=$rc out=$out"; fi

# --- 13. the lock is repo-global: git common dir, and .git as a FILE -------------------------
# In a linked worktree `.git` is a FILE, not a directory — the same shape a submodule
# has. A literal .git/<name>.lock path never opens there and the mutex
# silently does nothing, so the lane must resolve through --git-common-dir.
R="$(new_repo common-dir)"
git -C "$R" add -- mine.txt >/dev/null 2>&1
git -C "$R" commit -qm "settle worktree"
WT="$WORKDIR/common-dir-wt"
if git -C "$R" worktree add -q -b wtbranch "$WT" >/dev/null 2>&1; then
  if [ -f "$WT/.git" ] && [ ! -d "$WT/.git" ]; then
    pass "linked worktree reproduces the submodule shape (.git is a FILE)"
  else fail "worktree .git is not a file — the scar case was not reproduced"; fi
  printf 'wt v2\n' >"$WT/mine.txt"
  printf 'fix: commit through the worktree lane\n\nverifies the linked worktree case\n' >"$WT/msg.txt"
  out="$(cd "$WT" && "$LANE" --identity wt-job --message-file msg.txt --path mine.txt \
          --branch wtbranch 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ]; then pass "the lane works where .git is a FILE"
  else fail "worktree lane: rc=$rc out=$out"; fi
  if [ -e "$R/.git/ac-swarm-commit.lock" ]; then
    pass "the lock file lives in the shared git common dir — one lane for the whole repo"
  else fail "lock file is not in the common dir ($R/.git/)"; fi
  if [ ! -e "$WT/.git/ac-swarm-commit.lock" ]; then
    pass "no per-worktree lock was created"
  else fail "a per-worktree lock exists — the lane is not repo-global"; fi
else
  echo "note: git worktree add unavailable; common-dir shape case not run"
fi
if grep -q 'git-common-dir' "$LANE"; then
  pass "the lane resolves its lock through --git-common-dir"
else fail "the lane does not use --git-common-dir"; fi

# --- 14. assurance declaration at birth --------------------------------------------------------
miss=""
for f in "PROBE:" "SCHEDULE:" "MODE:" "ON-FAILURE:"; do
  grep -q "$f" "$LANE" || miss="$miss $f"
done
if [ -z "$miss" ]; then pass "4-field assurance declaration present"
else fail "assurance declaration missing:$miss"; fi

# --- 15. no-claim-receipt: a subject naming a claim-refused bead with no fresh receipt --------
# A commit whose subject names a bead whose claim flight-check refused, with no flight receipt
# dated after the refusal, is refused [no-claim-receipt]. The refusal record is the bead's
# PREMISE-FAILED: title + the latest `Premise failure:` comment in .beads/issues.jsonl; the
# receipts live in the git common dir's ac-flight/ (AC2_FLIGHT_DIR overrides for the test).
R="$(new_repo no-claim-receipt-red)"
COMMON="$(git -C "$R" rev-parse --git-common-dir)"
case "$COMMON" in /*) ;; *) COMMON="$(cd "$R" && cd "$COMMON" && pwd)" ;; esac
mkdir -p "$R/.beads" "$COMMON/ac-flight"
# a board with one bead: claimed, flight-check refused at 2026-09-07T07:00:00Z (title prefixed),
# never re-claimed (no receipt after the refusal). A non-`ac-` prefixed id (`bd-`) going RED
# proves the widened <prefix>-<id> grammar actually catches it (ac-4y7l.6) — not that the
# grep merely happened to match because the id started with `ac-`.
cat >"$R/.beads/issues.jsonl" <<'JSONL'
{"id":"bd-refused-demo","title":"PREMISE-FAILED: demo bead refused at claim","status":"open","issue_type":"task","updated_at":"2026-09-07T07:00:00Z","comments":[{"created_at":"2026-09-07T07:00:00Z","text":"Premise failure: RED — no RED is recorded per the bead's named probes"}]}
JSONL
printf 'feat(bd-refused-demo): ship the work anyway\n' >"$R/msg.txt"
out="$(cd "$R" && AC2_FLIGHT_DIR="$COMMON/ac-flight" "$LANE" --identity t --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[no-claim-receipt\]'; then
  pass "refuses a subject naming a claim-refused bead with no fresh receipt, naming no-claim-receipt"
else fail "no-claim-receipt red: rc=$rc out=$out"; fi
if [ "$(git -C "$R" rev-parse HEAD)" = "$(git -C "$R" rev-parse origin/main)" ]; then
  pass "the refused commit never landed"
else fail "no-claim-receipt red: the commit landed anyway"; fi

# --- 16. no-claim-receipt GREEN: a receipt dated after the refusal satisfies the gate ----------
R="$(new_repo no-claim-receipt-green)"
COMMON="$(git -C "$R" rev-parse --git-common-dir)"
case "$COMMON" in /*) ;; *) COMMON="$(cd "$R" && cd "$COMMON" && pwd)" ;; esac
mkdir -p "$R/.beads" "$COMMON/ac-flight"
# assignee "t" — this fixture's whole point is a worker who RE-CLAIMED after the refusal;
# the unclaimed leg (case 23 below) reads this same field, so it must reflect that re-claim.
cat >"$R/.beads/issues.jsonl" <<'JSONL'
{"id":"ac-reclaimed-demo","title":"PREMISE-FAILED: demo bead refused at claim","status":"in_progress","issue_type":"task","assignee":"t","updated_at":"2026-09-07T07:00:00Z","comments":[{"created_at":"2026-09-07T07:00:00Z","text":"Premise failure: RED — no RED is recorded per the bead's named probes"}]}
JSONL
# the worker re-claimed and banked a fresh RED AFTER the refusal
cat >"$COMMON/ac-flight/ac-reclaimed-demo.flight-receipt" <<'RECEIPT'
FLIGHT-RECEIPT v1
bead: ac-reclaimed-demo
at: 2026-09-08T10:00:00Z
tree: deadbeef
premise: PASS consumes=0 environment=1 perishable=0
red-probe: test -f mine.txt
red-exit: 1
red-green-siblings: 0 of 1 probe(s) already green
RECEIPT
printf 'feat(ac-reclaimed-demo): re-claimed, fresh RED banked\n' >"$R/msg.txt"
out="$(cd "$R" && AC2_FLIGHT_DIR="$COMMON/ac-flight" "$LANE" --identity t --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then
  pass "accepts a subject naming a claim-refused bead when a receipt postdates the refusal"
else fail "no-claim-receipt green: rc=$rc out=$out"; fi

# --- 23. unclaimed: a subject naming a bead this identity does not hold the claim on ---------
R="$(new_repo unclaimed)"
mkdir -p "$R/.beads"
cat >"$R/.beads/issues.jsonl" <<'JSONL'
{"id":"ac-unclaimed-demo","title":"some work","status":"in_progress","issue_type":"task","assignee":"SomeoneElse","description":"## Delivers\n- mine.txt\n"}
JSONL
printf 'fix(ac-unclaimed-demo): should be refused\n\nthis identity never claimed it\n' >"$R/msg.txt"
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[unclaimed\]'; then
  pass "refuses a commit for a bead this identity does not hold the claim on, naming unclaimed"
else fail "unclaimed: rc=$rc out=$out"; fi
if printf '%s' "$out" | grep -q 'NEXT: repair unclaimed'; then
  pass "unclaimed: the refusal tells the worker what to do next (NEXT: repair unclaimed)"
else fail "unclaimed: no NEXT: repair unclaimed: $out"; fi
if [ "$(git -C "$R" rev-parse HEAD)" = "$(git -C "$R" rev-parse origin/main)" ]; then
  pass "unclaimed: the refused commit never landed"
else fail "unclaimed: the commit landed anyway"; fi

# --- 24. outside-scope: a named path is not in the bead's own ## Delivers scope --------------
# delivers-paths.sh's extract_paths (the SAME pattern diff-closure.sh reads a bead's scope
# through) requires a multi-segment path — a bare repo-root file like "mine.txt" never
# matches it, so this fixture's Delivers entry names a real multi-segment path.
R="$(new_repo outside-scope)"
mkdir -p "$R/lib"
printf 'owned v1\n' >"$R/lib/owned.txt"
git -C "$R" add -- lib/owned.txt
git -C "$R" commit -qm "seed lib/owned.txt"
git -C "$R" push -q origin main
printf 'owned v2\n' >"$R/lib/owned.txt"
mkdir -p "$R/.beads"
cat >"$R/.beads/issues.jsonl" <<'JSONL'
{"id":"ac-scoped-demo","title":"some work","status":"in_progress","issue_type":"task","assignee":"t","description":"## Delivers\n- lib/owned.txt\n"}
JSONL
printf 'fix(ac-scoped-demo): touches an undeclared file\n\nsib.txt is not in this bead'"'"'s Delivers\n' >"$R/msg.txt"
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path sib.txt 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[outside-scope\]'; then
  pass "refuses a path outside the bead's own ## Delivers scope, naming outside-scope"
else fail "outside-scope: rc=$rc out=$out"; fi
if [ "$(git -C "$R" rev-parse HEAD)" = "$(git -C "$R" rev-parse origin/main)" ]; then
  pass "outside-scope: the refused commit never landed"
else fail "outside-scope: the commit landed anyway"; fi

# --- 25. in-scope: the same claimed bead accepts its OWN declared path -----------------------
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path lib/owned.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then
  pass "a claimed bead's own declared Delivers path is accepted, never falsely refused"
else fail "in-scope: rc=$rc out=$out"; fi

# --- 25b. any TEST file is in scope; a non-test file outside Delivers is not -------------------
# The Delivers section is still the boundary for every non-test path. A test path is in scope
# whether or not the bead names it: a changed symbol drags its tests and mocks with it.
R="$(new_repo test-outside-delivers)"
mkdir -p "$R/lib" "$R/__tests__/lib" "$R/.beads"
for f in lib/owned.txt lib/helper.ts __tests__/lib/unnamed.test.ts lib/__tests__/longer.test.ts \
         lib/widget.spec.ts; do
  mkdir -p "$R/$(dirname "$f")"; printf 'v1\n' >"$R/$f"
done
git -C "$R" add -- lib __tests__
git -C "$R" commit -qm "seed lib and tests"; git -C "$R" push -q origin main
for f in lib/owned.txt lib/helper.ts __tests__/lib/unnamed.test.ts lib/__tests__/longer.test.ts \
         lib/widget.spec.ts; do
  printf 'v2\n' >>"$R/$f"
done
cat >"$R/.beads/issues.jsonl" <<'JSONL'
{"id":"ac-testscope-demo","title":"some work","status":"in_progress","issue_type":"task","assignee":"t","description":"## Intent\nChange lib/owned.txt.\n\n## Delivers\n- lib/owned.txt\n"}
JSONL
printf 'fix(ac-testscope-demo): update the tests\n\nthe bead never names these test files\n' >"$R/msg.txt"
lane_paths() { (cd "$R" && "$LANE" --identity t --message-file msg.txt "$@" 2>&1); }
out="$(lane_paths --path lib/helper.ts)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[outside-scope\]'; then
  pass "a NON-test file outside Delivers is still refused: the Delivers rule is unchanged"
else fail "non-test outside Delivers: rc=$rc out=$out"; fi
out="$(lane_paths --path __tests__/lib/unnamed.test.ts)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q 'update the tests' <<<"$(git -C "$R" log -1 --format=%s)"; then
  pass "a __tests__ file the bead never names is in scope"
else fail "unnamed __tests__ file: rc=$rc out=$out"; fi
out="$(lane_paths --path lib/__tests__/longer.test.ts)"; rc=$?
if [ "$rc" -eq 0 ]; then pass "a *.test.* file under a nested __tests__ dir is in scope"
else fail "nested test file: rc=$rc out=$out"; fi
out="$(lane_paths --path lib/widget.spec.ts)"; rc=$?
if [ "$rc" -eq 0 ]; then pass "a *.spec.* file is in scope"
else fail "spec file: rc=$rc out=$out"; fi
out="$(lane_paths --path lib/helper.ts --path lib/owned.txt)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[outside-scope\]'; then
  pass "a commit mixing an in-scope path with an outside non-test path is refused"
else fail "mixed paths: rc=$rc out=$out"; fi

# --- 26. [no-bead] marker exempts a subject outright, even one that names a claimed-by-another
# bead — the coordinator's own ledger-flush commit is never any one bead's. ------------------
R="$(new_repo no-bead-marker)"
mkdir -p "$R/.beads"
cat >"$R/.beads/issues.jsonl" <<'JSONL'
{"id":"ac-someone-elses","title":"some work","status":"in_progress","issue_type":"task","assignee":"Other","description":"## Delivers\n- mine.txt\n"}
JSONL
printf 'chore(beads): flush ac-someone-elses ledger [no-bead]\n' >"$R/msg.txt"
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then
  pass "the [no-bead] marker exempts the subject outright — never checked against any bead"
else fail "no-bead-marker: rc=$rc out=$out"; fi

# --- 17. no-claim-receipt NOT-CHECKED: no board -> the gate reports the skip, never a pass ----
R="$(new_repo no-claim-receipt-noboard)"
printf 'feat(ac-whatever): no board here\n' >"$R/msg.txt"
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path mine.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q 'no-claim-receipt NOT-CHECKED'; then
  pass "with no board the gate reports NOT-CHECKED and never implies clean"
else fail "no-claim-receipt no-board: rc=$rc out=$out"; fi

# --- 18. ledger-behind-upstream: a ledger commit whose upstream is ahead is refused ---------
# The wedge precondition: two checkouts export overlapping content and one rebases. Here the
# remote lands a ledger commit while the local copy is stale; the lane must refuse the local
# ledger write BEFORE it exists and name the rule.
R="$(new_repo ledger-behind-upstream)"
git -C "$R" branch --set-upstream-to=origin/main main
mkdir -p "$R/.beads"
printf '%s\n' '{"id":"bd-ledger-demo","title":"demo","status":"open"}' >"$R/.beads/issues.jsonl"
git -C "$R" add -- .beads/issues.jsonl
git -C "$R" commit -qm "seed ledger"
git -C "$R" push -q origin main
# the remote (another checkout) exports and lands a ledger change
printf '%s\n' '{"id":"bd-ledger-demo","title":"demo","status":"closed"}' >"$R/.beads/issues.jsonl"
git -C "$R" add -- .beads/issues.jsonl
git -C "$R" commit -qm "remote ledger change"
git -C "$R" push -q origin main
# the local checkout rewinds to the pre-remote state and makes its own ledger write
git -C "$R" reset -q --hard HEAD~1
printf '%s\n' '{"id":"bd-ledger-demo","title":"demo","status":"open","note":"local write"}' >"$R/.beads/issues.jsonl"
printf 'chore(beads): ledger write from a stale checkout\n' >"$R/msg.txt"
before="$(git -C "$R" rev-parse HEAD)"
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path .beads/issues.jsonl 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[ledger-behind-upstream\]'; then
  pass "refuses a ledger commit whose upstream is ahead, naming ledger-behind-upstream"
else fail "ledger-behind-upstream: rc=$rc out=$out"; fi
if [ "$(git -C "$R" rev-parse HEAD)" = "$before" ]; then
  pass "the refused ledger commit never landed"
else fail "ledger-behind-upstream: the commit landed anyway"; fi

# --- 19. ledger-behind-upstream NOT-CHECKED: no upstream configured -> the skip is reported --
R="$(new_repo ledger-no-upstream)"
mkdir -p "$R/.beads"
printf '%s\n' '{"id":"bd-demo","title":"demo","status":"open"}' >"$R/.beads/issues.jsonl"
git -C "$R" add -- .beads/issues.jsonl
git -C "$R" commit -qm "seed ledger"
git -C "$R" remote remove origin
printf '%s\n' '{"id":"bd-demo","title":"demo","status":"open","note":"local write"}' >"$R/.beads/issues.jsonl"
printf 'chore(beads): ledger write, no upstream\n' >"$R/msg.txt"
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path .beads/issues.jsonl 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q 'ledger-behind-upstream NOT-CHECKED'; then
  pass "with no upstream configured the gate reports NOT-CHECKED and never implies clean"
else fail "ledger no-upstream: rc=$rc out=$out"; fi

# --- 20. message-file-rewrite: a rewrite during the lock wait must not change the commit --
# Swarm workers share one /tmp: a worker's lane call can wait minutes on the commit
# lock while a sibling rewrites the caller's message file. The lane snapshots the
# file before the wait, so the commit carries the original subject.
R="$(new_repo message-file-rewrite)"
COMMON="$(git -C "$R" rev-parse --git-common-dir)"
case "$COMMON" in /*) ;; *) COMMON="$(cd "$R" && cd "$COMMON" && pwd)" ;; esac
LOCKFILE="$COMMON/ac-swarm-commit.lock"
printf 'lane: original subject message-file-rewrite\n\noriginal body\n' >"$R/msg.txt"
flock -w 10 "$LOCKFILE" sleep 6 &
HOLDER=$!
sleep 1
(cd "$R" && "$LANE" --identity t --message-file msg.txt --path mine.txt >"$R/lane.out" 2>&1) &
LANE_PID=$!
sleep 1
printf 'lane: REWRITTEN subject — must not land\n\nrewritten body\n' >"$R/msg.txt"
wait "$HOLDER" 2>/dev/null
wait "$LANE_PID"; rc=$?
out="$(cat "$R/lane.out" 2>/dev/null)"
if [ "$rc" -eq 0 ] && [ "$(git -C "$R" log -1 --format=%s)" = "lane: original subject message-file-rewrite" ]; then
  pass "message-file-rewrite: a rewrite during the lock wait does not change the commit"
else fail "message-file-rewrite: rc=$rc subject='$(git -C "$R" log -1 --format=%s 2>/dev/null)' out=$out"; fi
if grep -q "original body" <<<"$(git -C "$R" log -1 --format=%B)"; then
  pass "message-file-rewrite: the commit body is the original too"
else fail "message-file-rewrite body: '$(git -C "$R" log -1 --format=%B 2>/dev/null)'"; fi

# --- 21. ledger-evasion: a non-exact spelling of the ledger still trips the upstream gate
# The ledger-behind-upstream leg used to detect the ledger by one exact-string
# comparison (`--path` must equal `.beads/issues.jsonl`). Any other spelling of the
# same file — `./.beads/issues.jsonl`, `.beads//issues.jsonl`, or the directory
# `.beads` itself — sailed past the gate while `git add` still staged the ledger.
# The ac-qvcb normalizer closed those but still admitted DOT-SEGMENT spellings
# (ac-b94y, convicted live by post-batch review against the landed script):
# `.beads/./issues.jsonl`, `.//.beads/issues.jsonl` (strip order turned `.//`
# into `/.`, defeating the `//` collapse), and `a/../.beads/issues.jsonl`.
# Each evasion spelling below rebuilds case 18's wedge (remote ahead on the ledger
# path) and asserts the UPSTREAM gate fires rather than a silent commit.
for evasion in "./.beads/issues.jsonl" ".beads//issues.jsonl" ".beads" ".beads/./issues.jsonl" ".//.beads/issues.jsonl" "a/../.beads/issues.jsonl"; do
  R="$(new_repo "ledger-evasion-$(printf '%s' "$evasion" | tr '/.' '__')")"
  git -C "$R" branch --set-upstream-to=origin/main main
  mkdir -p "$R/.beads"
  printf '%s\n' '{"id":"bd-ledger-evasion","title":"demo","status":"open"}' >"$R/.beads/issues.jsonl"
  git -C "$R" add -- .beads/issues.jsonl
  git -C "$R" commit -qm "seed ledger"
  git -C "$R" push -q origin main
  printf '%s\n' '{"id":"bd-ledger-evasion","title":"demo","status":"closed"}' >"$R/.beads/issues.jsonl"
  git -C "$R" add -- .beads/issues.jsonl
  git -C "$R" commit -qm "remote ledger change"
  git -C "$R" push -q origin main
  git -C "$R" reset -q --hard HEAD~1
  printf '%s\n' '{"id":"bd-ledger-evasion","title":"demo","status":"open","note":"local write"}' >"$R/.beads/issues.jsonl"
  printf 'chore(beads): ledger write from a stale checkout via %s\n' "$evasion" >"$R/msg.txt"
  before="$(git -C "$R" rev-parse HEAD)"
  out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path "$evasion" 2>&1)"; rc=$?
  if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[ledger-behind-upstream\]'; then
    pass "ledger-evasion: spelling '$evasion' trips ledger-behind-upstream, not a silent commit"
  else fail "ledger-evasion '$evasion': rc=$rc out=$out"; fi
  if [ "$(git -C "$R" rev-parse HEAD)" = "$before" ]; then
    pass "ledger-evasion: the '$evasion' commit never landed"
  else fail "ledger-evasion '$evasion': the commit landed anyway"; fi
done

# --- 22. the directory spelling of the whole tree stays an unscoped pathspec ------------
# `--path .` must NOT dodge into the ledger leg: it sweeps the shared index, so it stays
# refused as an unscoped pathspec (the directory spelling of the tree root, not of the
# ledger dir). The assertion pins BOTH the refusal AND which rule fired.
R="$(new_repo ledger-dot-path)"
out="$(cd "$R" && "$LANE" --identity t --message-file msg.txt --path "." 2>&1)"; rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[unscoped-pathspec\]'; then
  pass "the directory spelling '.' stays refused as unscoped-pathspec"
else fail "directory spelling '.': rc=$rc out=$out"; fi
if printf '%s' "$out" | grep -q 'ledger-behind-upstream'; then
  fail "directory spelling '.': dodged into the ledger leg"
else
  pass "directory spelling '.': cannot dodge into the ledger leg"
fi

# --- 23. autopilot-protected: unattended, no protected path and no deletion -------------------
# The leg resolves what git would STAGE, never the argv strings, and runs before the
# [no-bead]/board/scope legs. Every case below drives the real lane in a real repo that owns a
# real .claude/factory.json; AC2_AUTOPILOT=1 is set per run (the file-top `unset` keeps the
# harness itself from inheriting a live session's switch).
AP_BLOCK='{"autopilot":{"enabled":true,"max_priority":1,"protect":"^supabase/|\\.sql$|^\\.claude/"}}'
ap_repo() {  # ap_repo <name> <factory.json body> → a repo with tracked supabase/x.sql + ledger, both modified
  local r; r="$(new_repo "$1")"
  mkdir -p "$r/supabase" "$r/.claude" "$r/.beads"
  printf 'select 1;\n' >"$r/supabase/x.sql"
  printf '{"id":"zz-x"}\n' >"$r/.beads/issues.jsonl"
  git -C "$r" add -- supabase/x.sql .beads/issues.jsonl
  git -C "$r" commit -qm "seed protected"
  printf 'select 2;\n' >"$r/supabase/x.sql"
  printf '{"id":"zz-x","n":2}\n' >"$r/.beads/issues.jsonl"
  printf '%s\n' "$2" >"$r/.claude/factory.json"
  echo "$r"
}
ap_lane() {  # ap_lane <repo> <switch> <path>… → sets out, rc
  local r=$1 sw=$2; shift 2
  local args=() p; for p in "$@"; do args+=(--path "$p"); done
  if [ "$sw" = on ]; then
    out="$(cd "$r" && AC2_AUTOPILOT=1 "$LANE" --identity t --message-file msg.txt "${args[@]}" 2>&1)"; rc=$?
  else
    out="$(cd "$r" && "$LANE" --identity t --message-file msg.txt "${args[@]}" 2>&1)"; rc=$?
  fi
}
ap_refused() {  # ap_refused <label> <repo> <head-before>
  if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'REFUSED \[autopilot-protected\]' \
     && printf '%s' "$out" | grep -q 'NEXT: handback'; then
    pass "$1"
  else fail "$1: rc=$rc out=$out"; fi
  if [ "$(git -C "$2" rev-parse HEAD)" = "$3" ]; then pass "$1 — nothing landed"
  else fail "$1: the commit landed anyway"; fi
}

R="$(ap_repo ap-dir "$AP_BLOCK")"; before="$(git -C "$R" rev-parse HEAD)"
ap_lane "$R" on supabase
ap_refused "autopilot: a directory pathspec that stages a protected file is refused" "$R" "$before"

ap_lane "$R" on ./supabase/x.sql
ap_refused "autopilot: ./supabase/x.sql is refused" "$R" "$before"

ap_lane "$R" on a/../supabase/x.sql
ap_refused "autopilot: a/../supabase/x.sql is refused" "$R" "$before"

printf 'create table t();\n' >"$R/supabase/new.sql"
ap_lane "$R" on supabase/new.sql
ap_refused "autopilot: an untracked new protected file is refused" "$R" "$before"
rm -f "$R/supabase/new.sql"

git -C "$R" add -- supabase/x.sql
ap_lane "$R" on supabase/x.sql
ap_refused "autopilot: a protected file already staged (nothing left for add to do) is still refused" "$R" "$before"
git -C "$R" reset -q -- supabase/x.sql

printf 'chore(beads): flush [no-bead]\n\nledger flush body\n' >"$R/msg.txt"
ap_lane "$R" on supabase/x.sql
ap_refused "autopilot: a [no-bead] commit staging a protected path is still refused" "$R" "$before"

printf "lane: a body with an apostrophe — don't truncate me\n" >"$R/msg.txt"
rm "$R/sib.txt"
ap_lane "$R" on sib.txt
if [ "$rc" -eq 0 ] && ! git -C "$R" cat-file -e HEAD:sib.txt 2>/dev/null; then
  pass "autopilot: deleting an unprotected tracked file commits"
else fail "autopilot unprotected deletion: rc=$rc out=$out"; fi
before=$(git -C "$R" rev-parse HEAD)

mv "$R/supabase/x.sql" "$R/x.sql.keep"
ap_lane "$R" on supabase/x.sql
ap_refused "autopilot: deleting a protected file is refused" "$R" "$before"
mv "$R/x.sql.keep" "$R/supabase/x.sql"

ap_lane "$R" on mine.txt
if [ "$rc" -eq 0 ] && [ "$(git -C "$R" show HEAD:mine.txt)" = "mine v2" ]; then
  pass "autopilot: a clean unprotected path commits"
else fail "autopilot clean path: rc=$rc out=$out"; fi

printf 'chore(beads): ledger sync [no-bead]\n\nledger body\n' >"$R/msg.txt"
ap_lane "$R" on .beads/issues.jsonl
if [ "$rc" -eq 0 ] && [ "$(git -C "$R" show HEAD:.beads/issues.jsonl)" = '{"id":"zz-x","n":2}' ]; then
  pass "autopilot: the coordinator-shaped .beads/issues.jsonl commit passes the lane"
else fail "autopilot ledger commit: rc=$rc out=$out"; fi

# Inactive: switch unset, block disabled, and no block at all behave exactly like the plain lane.
printf "lane: a body with an apostrophe — don't truncate me\n" >"$R/msg.txt"
R="$(ap_repo ap-off "$AP_BLOCK")"
ap_lane "$R" off supabase/x.sql
if [ "$rc" -eq 0 ]; then pass "autopilot: switch unset, a protected path commits as before"
else fail "autopilot inactive (switch unset): rc=$rc out=$out"; fi
R="$(ap_repo ap-disabled '{"autopilot":{"enabled":false,"max_priority":1,"protect":"^supabase/"}}')"
ap_lane "$R" on supabase/x.sql
if [ "$rc" -eq 0 ]; then pass "autopilot: enabled:false, a protected path commits as before"
else fail "autopilot inactive (disabled): rc=$rc out=$out"; fi
R="$(ap_repo ap-noblock '{"ship":{}}')"
ap_lane "$R" on supabase/x.sql
if [ "$rc" -eq 0 ]; then pass "autopilot: no block, a protected path commits as before"
else fail "autopilot inactive (no block): rc=$rc out=$out"; fi

# A misconfigured block is NOT-GATED (exit 6), never a commit.
R="$(ap_repo ap-badere '{"autopilot":{"enabled":true,"max_priority":1,"protect":"^supabase/(["}}')"; before="$(git -C "$R" rev-parse HEAD)"
ap_lane "$R" on mine.txt
if [ "$rc" -eq 6 ] && printf '%s' "$out" | grep -q 'NOT-GATED' && printf '%s' "$out" | grep -q 'NEXT: handback' \
   && [ "$(git -C "$R" rev-parse HEAD)" = "$before" ]; then
  pass "autopilot: a malformed protect ERE is NOT-GATED (exit 6) and commits nothing"
else fail "autopilot malformed ERE: rc=$rc out=$out"; fi

# Trunk resolution: omitting --branch resolves default branch via trunk.sh (e.g. master).
TRUNK_BARE="$WORKDIR/trunk-master.git"
TRUNK_WORK="$WORKDIR/trunk-master"
git init -q --bare "$TRUNK_BARE"
git clone -q "$TRUNK_BARE" "$TRUNK_WORK"
git -C "$TRUNK_WORK" config user.email t@t; git -C "$TRUNK_WORK" config user.name t
git -C "$TRUNK_WORK" checkout -q -b master
printf 'init\n' >"$TRUNK_WORK/a.txt"; git -C "$TRUNK_WORK" add a.txt; git -C "$TRUNK_WORK" commit -qm "chore: init master"
git -C "$TRUNK_WORK" push -q -u origin master
git --git-dir="$TRUNK_BARE" symbolic-ref HEAD refs/heads/master
git -C "$TRUNK_WORK" remote set-head origin -a >/dev/null 2>&1
printf 'v2\n' >"$TRUNK_WORK/a.txt"
printf 'feat: update on master trunk\n\nBody explaining the change on master.\n' >"$TRUNK_WORK/msg.txt"
out="$(cd "$TRUNK_WORK" && bash "$LANE" --identity w1 --message-file "$TRUNK_WORK/msg.txt" --path a.txt 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(git -C "$TRUNK_WORK" show HEAD:a.txt)" = "v2" ]; then
  pass "trunk: omitting --branch resolves master via trunk.sh"
else fail "trunk master: rc=$rc out=$out"; fi

# Amend failure message: truthful about HEAD having moved, surfaces NEXT: handback (not repair hook).
COMMIT_IMPL="$(dirname "$LANE")/../../_tools/ac_cli/commit.py"
if grep -q 'NEXT: handback' "$COMMIT_IMPL" && ! grep -q 'worktree still diverges after one repair pass; nothing was committed' "$COMMIT_IMPL"; then
  pass "lint-staged repair: no lying 'nothing was committed' after HEAD moved; amend failure routes to handback"
else fail "lint-staged repair error prose check failed"; fi

echo "---"
echo "swarm-commit.test.sh: $CASES case(s), $FAILURES failure(s)"
[ "$FAILURES" -eq 0 ]
