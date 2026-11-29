#!/usr/bin/env bash
# touchers.test.sh — fixture tests for skills/_tools/touchers.sh.
#
# The tree the counts come from is a FIXTURE, not the live registry: three small files under
# skills/_tools/fixtures/touchers/ make "exists in the tree" and "is referenced by another
# file" true and stable, and every DECLARED command in a fixture description is scoped to
# that directory. A harness whose expected counts move whenever an unrelated file mentions a
# path is a flake, and a flake is not evidence.
#
# Both polarities, always: a check that refuses everything satisfies the REFUSED cases alone,
# and a check that refuses nothing satisfies the OK cases alone. The three defects measured
# 2026-09-06 each get their own case — the phantom obligation (Case 4), the per-bullet
# scoping the flat read lost (Cases 5 and 9), plus the NOT-GATED control (Case 10).
#
# Run directly:  bash skills/_tools/touchers.test.sh
# Discovered automatically by scripts/run-all-proofs.sh (glob over *.test.sh).
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
TOOL="$DIR/touchers.sh"
FIXDIR_REL="skills/_tools/fixtures/touchers"
TARGET="$FIXDIR_REL/tchr-target.md"
REFONE="$FIXDIR_REL/ref-one.md"
REFTWO="$FIXDIR_REL/ref-two.md"

FAILURES=0
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1"; FAILURES=$((FAILURES + 1)); }

cd "$ROOT" || { echo "HARNESS FAIL: cannot enter $ROOT"; exit 1; }
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

# Preconditions. A missing fixture would make every case below vacuously green.
for f in "$TOOL" "$TARGET" "$REFONE" "$REFTWO"; do
  [ -f "$ROOT/$f" ] || [ -f "$f" ] || { echo "HARNESS FAIL: missing $f"; exit 1; }
done

# Sourced (not just invoked as a subprocess) so Case 14 below can call _touchers_stem
# directly — the sourced form is a documented usage in touchers.sh's own header.
. "$TOOL"

# A stub board: every owner id a fixture names is on it (one closed, one open), and anything
# else answers the real binary's error envelope. BR_STUB_DOWN=1 makes the board unreadable.
cat >"$WORK/br" <<'BR'
#!/usr/bin/env bash
# br stub — `show <id> --json` only.
id=""; for a in "$@"; do case "$a" in show|--json) ;; *) id="$a" ;; esac; done
if [ "${BR_STUB_DOWN:-}" = 1 ]; then
  printf '%s' '{"error":{"code":"DB_LOCKED","message":"database is locked","retryable":true}}'; exit 3
fi
case "$id" in
  bd-fixture-refs|ac-qn7h.2) printf '[{"id":"%s","status":"open"}]' "$id"; exit 0 ;;
  bd-closed-owner)           printf '[{"id":"%s","status":"closed"}]' "$id"; exit 0 ;;
  *) printf '{"error":{"code":"ISSUE_NOT_FOUND","message":"Issue not found: %s","retryable":false}}' "$id"; exit 3 ;;
esac
BR
chmod +x "$WORK/br"
export AC2_BR_CMD="$WORK/br"

# The declared commands, scoped to the fixture dir so their counts cannot drift with the
# registry: the target is referenced by both siblings (2), ref-one by ref-two alone (1).
CMD_TARGET="rg -l -F \"touchers/tchr-target\" $FIXDIR_REL -g \"!$TARGET\""
CMD_REFONE="rg -l -F \"touchers/ref-one\" $FIXDIR_REL -g \"!$REFONE\""

write_desc() { printf '%s' "$2" >"$WORK/$1"; printf '%s' "$WORK/$1"; }
run_check() { OUT=$(bash "$TOOL" check "$1" "${2:-fx}" 2>&1); RC=$?; }

# --- Case 1: a well-formed line whose command reproduces something -> OK ---------------
D=$(write_desc ok.md "## Delivers
- \`$TARGET\` — the fixture artifact
  touchers: \`$CMD_TARGET\` · owned by: bd-fixture-refs
")
run_check "$D" ok
if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q "touchers: OK"; then
  pass "Case 1: a touchers line whose command reproduces its referrers is accepted (touchers: OK, exit 0)"
else
  fail "Case 1: expected exit 0 + 'touchers: OK', got $RC. Output: $OUT"
fi

# --- Case 2: an existing, referenced path with NO line -> REFUSED ----------------------
D=$(write_desc missing.md "## Delivers
- \`$TARGET\` — the fixture artifact
")
run_check "$D" missing
if [ "$RC" -eq 1 ] && echo "$OUT" | grep -q "touchers: REFUSED" \
   && echo "$OUT" | grep -q "unowned-touchers" && echo "$OUT" | grep -q "referenced by"; then
  pass "Case 2: a referenced Delivers path with no touchers line is REFUSED [unowned-touchers] (exit 1)"
else
  fail "Case 2: expected exit 1 + unowned-touchers, got $RC. Output: $OUT"
fi

# --- Case 3: a command that reproduces ZERO referrers -> REFUSED -----------------------
# No stored count survives to go stale — the command IS the check, re-run live every time.
# What still refuses is a command that owns nothing: rotted or mistyped, indistinguishable
# from an honest zero unless it actually runs.
D=$(write_desc zero.md "## Delivers
- \`$TARGET\` — the fixture artifact
  touchers: \`rg -l -F \"no-such-string-xyz\" $FIXDIR_REL\` · owned by: bd-fixture-refs
")
run_check "$D" zero
if [ "$RC" -eq 1 ] && echo "$OUT" | grep -q "reproduces ZERO referrers"; then
  pass "Case 3: a touchers command that reproduces zero referrers is REFUSED, naming the zero"
else
  fail "Case 3: expected exit 1 naming zero referrers, got $RC. Output: $OUT"
fi

# --- Case 4: a path that appears ONLY inside a touchers disposition owes NOTHING --------
# The measured defect (2026-09-06): the path regex ran over the whole Delivers section,
# touchers lines included, so a path named inside a command's -g glob or inside the reason
# grew a phantom obligation that no bullet could ever satisfy.
D=$(write_desc phantom.md "## Delivers
- \`$TARGET\` — the fixture artifact
  touchers: \`$CMD_TARGET\` · owned by: bd-fixture-refs (which also owns $REFONE)
")
run_check "$D" phantom
if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q "touchers: OK"; then
  pass "Case 4: a path named only inside a touchers disposition creates NO obligation (exit 0)"
else
  fail "Case 4: expected exit 0 — the disposition's own text is not a delivery, got $RC. Output: $OUT"
fi

# --- Case 5: TWO existing paths under one bullet -> REFUSED (one path per bullet) -------
# One touchers line cannot own two paths: the old reader answered for the second path with
# the FIRST line's count, so the second went silently unchecked. Refuse the shape instead.
D=$(write_desc multi.md "## Delivers
- \`$TARGET\` and \`$REFONE\` — two artifacts under one bullet
  touchers: \`$CMD_TARGET\` · owned by: bd-fixture-refs
")
run_check "$D" multi
if [ "$RC" -eq 1 ] && echo "$OUT" | grep -q "one path per Delivers bullet"; then
  pass "Case 5: a bullet naming two existing paths is REFUSED by the one-path-per-bullet rule"
else
  fail "Case 5: expected exit 1 naming the one-path rule, got $RC. Output: $OUT"
fi

# --- Case 6: a path that does not exist yet owes nothing --------------------------------
D=$(write_desc new.md "## Delivers
- \`$FIXDIR_REL/not-yet-written.md\` — an artifact this bead creates
")
run_check "$D" new
if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q "touchers: OK"; then
  pass "Case 6: a Delivers path absent from the tree is a NEW artifact and owes no line (exit 0)"
else
  fail "Case 6: expected exit 0 for a new artifact, got $RC. Output: $OUT"
fi

# --- Case 7: derive prints the stem and a verified-runnable command, NO stored count ----
DER=$(bash "$TOOL" derive "$TARGET" 2>&1); RC=$?
D_STEM=$(printf '%s' "$DER" | cut -f1)
D_CMD=$(printf '%s' "$DER" | cut -f2-)
D_HITS=$(bash -c "$D_CMD" 2>/dev/null)
D_N=$(printf '%s\n' "$D_HITS" | grep -c .)
if [ "$RC" -eq 0 ] && [ "$D_STEM" = "touchers/tchr-target" ] && [ "$(printf '%s' "$DER" | awk -F'\t' '{print NF}')" -eq 2 ] \
   && [ "${D_N:-0}" -ge 2 ] \
   && printf '%s\n' "$D_HITS" | grep -q "$REFONE" && printf '%s\n' "$D_HITS" | grep -q "$REFTWO"; then
  pass "Case 7: derive on an existing referenced path prints stem+command with NO stored count (2 tab-fields), and the command finds both fixture referrers live ($D_N)"
else
  fail "Case 7: expected a count-free 2-field derivation, rc=$RC stem='$D_STEM'. Output: $DER"
fi

# --- Case 8: derive on a path that does not exist prints `new` --------------------------
DER=$(bash "$TOOL" derive "$FIXDIR_REL/not-yet-written.md" 2>&1); RC=$?
if [ "$RC" -eq 0 ] && [ "$DER" = "new" ]; then
  pass "Case 8: derive on a not-yet-existing path prints 'new' (exit 0) — a new artifact owes nothing"
else
  fail "Case 8: expected 'new' with exit 0, got rc=$RC output '$DER'"
fi

# --- Case 9: the SECOND bullet's obligation is judged against its OWN line --------------
# The per-bullet scoping, stated as a test: bullet 1 carries a valid line, bullet 2 carries
# none. A reader that searches the whole section finds bullet 1's line for bullet 2 and
# passes this description — which is exactly the silent hole.
D=$(write_desc second.md "## Delivers
- \`$TARGET\` — the fixture artifact
  touchers: \`$CMD_TARGET\` · owned by: bd-fixture-refs
- \`$REFONE\` — a second delivered file, referenced by its sibling
")
run_check "$D" second
if [ "$RC" -eq 1 ] && echo "$OUT" | grep -q "unowned-touchers" && echo "$OUT" | grep -Fq "$REFONE"; then
  pass "Case 9: a second bullet with no line of its own is REFUSED — the line is read per bullet, not per section"
else
  fail "Case 9: expected exit 1 naming $REFONE, got $RC. Output: $OUT"
fi

# --- Case 9b: the same two bullets, each with its own line -> OK ------------------------
# The negative pole of Case 9: per-bullet reading must still ACCEPT a fully-owned pair, or
# Case 9 would be satisfied by a checker that refuses every multi-bullet Delivers.
D=$(write_desc secondok.md "## Delivers
- \`$TARGET\` — the fixture artifact
  touchers: \`$CMD_TARGET\` · owned by: bd-fixture-refs
- \`$REFONE\` — a second delivered file, referenced by its sibling
  touchers: \`$CMD_REFONE\` · out-of-scope: ref-two is a fixture and is rewritten wholesale
")
run_check "$D" secondok
if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q "touchers: OK"; then
  pass "Case 9b: two bullets, each with its own reproducing line, are ACCEPTED (exit 0)"
else
  fail "Case 9b: expected exit 0, got $RC. Output: $OUT"
fi

# --- Case 10: NOT-GATED — when rg cannot run, nothing is read as zero -------------------
# A missing or broken rg reads as "zero references" only if the tool ignores its exit code.
# That is the silent pass this case pins shut; the shim lives in its own dir so every other
# case keeps the real rg.
NORG="$WORK/norg"; mkdir -p "$NORG"
printf '#!/usr/bin/env bash\nexit 127\n' >"$NORG/rg"; chmod +x "$NORG/rg"
D=$(write_desc notgated.md "## Delivers
- \`$TARGET\` — the fixture artifact
  touchers: \`$CMD_TARGET\` · owned by: bd-fixture-refs
")
OUT=$(PATH="$NORG:$PATH" bash "$TOOL" check "$D" notgated 2>&1); RC=$?
if [ "$RC" -eq 2 ] && echo "$OUT" | grep -q "NOT-GATED" && echo "$OUT" | grep -q "rg exited 127"; then
  pass "Case 10: NOT-GATED (exit 2) when rg cannot run — the count is unknown, never zero"
else
  fail "Case 10: expected exit 2 + NOT-GATED naming rg's exit code, got $RC. Output: $OUT"
fi

# --- Case 11: a malformed line (no owned-by / out-of-scope) -> REFUSED ------------------
D=$(write_desc malformed.md "## Delivers
- \`$TARGET\` — the fixture artifact
  touchers: \`$CMD_TARGET\`
")
run_check "$D" malformed
if [ "$RC" -eq 1 ] && echo "$OUT" | grep -q "malformed"; then
  pass "Case 11: a touchers line naming no owner and no out-of-scope reason is REFUSED as malformed"
else
  fail "Case 11: expected exit 1 + malformed, got $RC. Output: $OUT"
fi

# --- Case 12: the worked example shipped in bead-schema.md is VALID under this gate -----
# Case 12 runs against a fixture tree, never the live registry: touchers_check resolves its
# `root` via `git rev-parse --show-toplevel` from the CURRENT PROCESS's cwd and re-runs each
# declared command from there, so the only way to stop its verdict drifting with every future
# referrer anywhere in the registry is a throwaway git repo whose referrer set is fixed at
# fixture-build time. The example TEXT a human reads in the schema is unchanged — only WHERE
# Case 12 executes its commands moves. (Measured: ac-4y7l.5 added five hand-close referrers to
# `scripts/close-gate` and the live count moved from 8 to 13 with no edit to this bead or the
# schema — a flake, not evidence, exactly what fixture-scoping every other case here avoids.)
SCHEMA="$ROOT/skills/beads-standards/reference/bead-schema.md"
if [ ! -f "$SCHEMA" ]; then
  fail "Case 12: $SCHEMA is missing — the schema whose example this gate judges does not exist"
else
  EXFIX="$WORK/schema-example-fixture"
  mkdir -p "$EXFIX/skills/ac-implement/scripts" "$EXFIX/refs"
  git -C "$EXFIX" init -q
  # The three Delivers paths must be TRACKED BY GIT at the same relative location
  # touchers_derive checks against — existence is a git fact, so an unstaged placeholder
  # would read as `new` and this case would pass vacuously. Empty placeholders; their own
  # content is never searched (they are excluded from every command's `-g` glob by
  # construction, same as the shipped example excludes itself).
  : >"$EXFIX/skills/ac-implement/scripts/close-gate.sh"
  : >"$EXFIX/skills/ac-implement/scripts/close-gate.test.sh"
  : >"$EXFIX/skills/ac-implement/SKILL.md"
  ( cd "$EXFIX" && git add skills/ac-implement/scripts/close-gate.sh skills/ac-implement/scripts/close-gate.test.sh skills/ac-implement/SKILL.md )
  # 3 referrers naming "scripts/close-gate" alone, plus 1 naming "scripts/close-gate.test"
  # (an `-F` substring match on "scripts/close-gate" too — same overlap the live registry's
  # own count carries) -> gate 4, harness 1. 2 referrers naming "ac-implement/SKILL" -> wiring 2.
  for i in 1 2 3; do printf 'refers to scripts/close-gate here\n' >"$EXFIX/refs/gate-ref$i.md"; done
  printf 'refers to scripts/close-gate.test here\n' >"$EXFIX/refs/harness-ref1.md"
  for i in 1 2; do printf 'refers to ac-implement/SKILL here\n' >"$EXFIX/refs/wiring-ref$i.md"; done

  sed -n '/ac-example-bead:start/,/ac-example-bead:end/p' "$SCHEMA" >"$WORK/schema-example.md"
  OUT=$(cd "$EXFIX" && bash "$TOOL" check "$WORK/schema-example.md" bead-schema-example 2>&1); RC=$?
  if [ "$RC" -eq 0 ]; then
    pass "Case 12: the worked example in bead-schema.md passes touchers_check against a fixture tree (exit 0)"
  else
    fail "Case 12: the shipped example bead was REFUSED against the fixture, got $RC. Output: $OUT"
  fi
fi

# --- Case 13: a path ON DISK but UNTRACKED is still NEW — git decides existence ----------
# A bead's own new artifact sits on disk once the worker writes it but before it is committed;
# reading "on disk" as "exists" makes the stamp re-gate DEMAND a touchers line for the bead's
# own new file and strip `refined`. Case 6 covers the absent path; this covers the
# present-but-uncommitted one, which is the one a worker actually hits mid-flight.
UNTRACKED_FIX="$WORK/untracked-fixture"
mkdir -p "$UNTRACKED_FIX/skills/_tools"
git -C "$UNTRACKED_FIX" init -q
: >"$UNTRACKED_FIX/skills/_tools/still-new.md"
# A referrer is ON DISK too, so only the git-tracked test can spare this path an obligation:
# if the reader ever falls back to disk existence, the count becomes 1, a touchers line is
# demanded, and this case goes red — which is the point.
printf 'refers to _tools/still-new here\n' >"$UNTRACKED_FIX/skills/_tools/referrer.md"
D=$(write_desc untracked.md "## Delivers
- \`skills/_tools/still-new.md\` — an artifact this bead has written but not committed
")
OUT=$(cd "$UNTRACKED_FIX" && bash "$TOOL" check "$D" untracked 2>&1); RC=$?
if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q "touchers: OK"; then
  pass "Case 13: a Delivers path on disk but UNTRACKED by git is still NEW and owes no line (exit 0)"
else
  fail "Case 13: expected exit 0 — untracked is not existing, got $RC. Output: $OUT"
fi

# --- Case 14: _touchers_stem widens the container so two packages don't collapse --------
# `packages/a/src/index.ts` and `packages/b/src/index.ts` used to both reduce to `src/index`
# (last two path segments), inflating one count for two distinct artifacts. The stem must
# widen for a `packages/`/`apps/` path with a generic container directly above the file, and
# stay narrow (last two segments) everywhere else — including a container-named directory
# that is NOT directly above the file (`packages/a/src/sub/x.ts`).
STEM_FAILS=0
check_stem() {
  local path="$1" want="$2" got noext
  got=$(_touchers_stem "$path")
  if [ "$got" != "$want" ]; then
    echo "  FAIL: Case 14: _touchers_stem '$path' => '$got', want '$want'"
    STEM_FAILS=$((STEM_FAILS + 1))
  fi
  noext="${path%.*}"  # extension dropped, same as the stem itself drops it
  case "$noext" in
    *"$got") ;;
    *)
      echo "  FAIL: Case 14: stem '$got' is not a contiguous suffix of path '$path' (ext-dropped: '$noext')"
      STEM_FAILS=$((STEM_FAILS + 1))
      ;;
  esac
}
check_stem "packages/a/src/index.ts"     "a/src/index"
check_stem "apps/w/lib/x.ts"             "w/lib/x"
check_stem "packages/a/b/src/x.ts"       "b/src/x"
check_stem "packages/a/src/sub/x.ts"     "sub/x"
check_stem "src/index.ts"                "src/index"
check_stem "lib/db/foods.ts"             "db/foods"
if [ "$STEM_FAILS" -eq 0 ]; then
  pass "Case 14: _touchers_stem widens the container above a packages/apps file, and every stem is a contiguous suffix of its path"
else
  fail "Case 14: $STEM_FAILS stem mismatch(es) above"
fi

# --- Case 15: derive's command widens to a BARE-NAME caller (ac-db1y) -------------------
# A stem-only search (`scripts/close-gate`) misses a caller that cites the script by bare
# filename alone (`close-gate.sh`) — measured 2026-09-26: worker.md, refly.sh and
# flight-check.sh all cite touchers.sh's own subjects this way and the old derive command
# found none of them. A throwaway git fixture, never the live registry, so the referrer set
# is fixed at fixture-build time.
BARE_FIX="$WORK/bare-name-fixture"
mkdir -p "$BARE_FIX/scripts"
git -C "$BARE_FIX" init -q
printf 'export function run() {}\n' >"$BARE_FIX/scripts/close-gate.sh"
git -C "$BARE_FIX" add scripts/close-gate.sh
# Never spells the stem path "scripts/close-gate" — only the bare filename, same as a
# worker.md prose citation.
printf 'run close-gate.sh from the loop\n' >"$BARE_FIX/bare-referrer.md"
DER=$(cd "$BARE_FIX" && bash "$TOOL" derive "scripts/close-gate.sh" 2>&1); RC=$?
D_CMD=$(printf '%s' "$DER" | cut -f2-)
D_HITS=$(cd "$BARE_FIX" && bash -c "$D_CMD" 2>/dev/null)
STEM_ONLY_HITS=$(cd "$BARE_FIX" && rg -l -F "scripts/close-gate" . -g '!scripts/close-gate.sh' 2>/dev/null)
if [ "$RC" -eq 0 ] && printf '%s\n' "$D_HITS" | grep -q "bare-referrer.md" \
   && ! printf '%s\n' "$STEM_ONLY_HITS" | grep -q "bare-referrer.md"; then
  pass "Case 15: derive's command widens to a bare-name caller — a referrer naming only 'close-gate.sh' is counted, though a stem-only search would have missed it"
else
  fail "Case 15: expected the bare-name referrer counted by derive but missed by a stem-only search, rc=$RC. derive cmd: $D_CMD / hits: $D_HITS / stem-only hits: $STEM_ONLY_HITS"
fi

# --- Case 16: a shared basename gets NO bare-name alternative (ac-dovy) ------------------
# A basename many tracked files share (SKILL.md, MAINTENANCE.md, README.md in the live
# registry) identifies no single artifact — adding it as a bare-name alternative would count
# every unrelated file of that name as a "referrer" (measured 2026-09-27: ~174 for any
# SKILL.md). Two tracked files sharing one basename prove the alternative is DROPPED here;
# Case 7 and Case 15 already prove it is kept when the basename is unique.
SHARED_FIX="$WORK/shared-basename-fixture"
mkdir -p "$SHARED_FIX/skills/a" "$SHARED_FIX/skills/b"
git -C "$SHARED_FIX" init -q
printf 'a\n' >"$SHARED_FIX/skills/a/SKILL.md"
printf 'b\n' >"$SHARED_FIX/skills/b/SKILL.md"
git -C "$SHARED_FIX" add skills/a/SKILL.md skills/b/SKILL.md
DER=$(cd "$SHARED_FIX" && bash "$TOOL" derive "skills/a/SKILL.md" 2>&1); RC=$?
D_CMD=$(printf '%s' "$DER" | cut -f2-)
if [ "$RC" -eq 0 ] && ! printf '%s' "$D_CMD" | grep -qF '"SKILL.md"'; then
  pass "Case 16: derive's command drops the bare-name alternative for a shared basename"
else
  fail "Case 16: expected the bare-name alternative omitted for a shared basename, rc=$RC. derive cmd: $D_CMD"
fi

# --- Case 18: derive's command never counts a `_scratch/` scratch artifact as a referrer -
# (checker recheck 2026-09-27). `_scratch/<run-id>/` is an agent's session scratch (the
# CLAUDE.md convention) and routinely holds a COPY of a tracked file's own text. Excluding
# it must be derive's OWN exclusion, never borrowed from the consuming repo's `.gitignore` —
# this fixture carries NO ignore rule for `_scratch/` at all (measured: without the fix, a
# plain `rg` run with derive's old glob set matched `_scratch/leak.md` against a tracked
# file's stem).
SCRATCH_FIX="$WORK/scratch-fixture"
mkdir -p "$SCRATCH_FIX/_scratch"
git -C "$SCRATCH_FIX" init -q
printf 'abc-target content\n' >"$SCRATCH_FIX/abc-target.md"
git -C "$SCRATCH_FIX" add abc-target.md
printf 'a reference to abc-target here\n' >"$SCRATCH_FIX/_scratch/leak.md"
DER=$(cd "$SCRATCH_FIX" && bash "$TOOL" derive "abc-target.md" 2>&1); RC=$?
D_CMD=$(printf '%s' "$DER" | cut -f2-)
D_HITS=$(cd "$SCRATCH_FIX" && bash -c "$D_CMD" 2>/dev/null)
if [ "$RC" -eq 0 ] && ! printf '%s\n' "$D_HITS" | grep -q "_scratch/leak.md"; then
  pass "Case 18: derive's command never counts a _scratch/ scratch artifact as a referrer, even with no .gitignore rule for it"
else
  fail "Case 18: expected _scratch/leak.md excluded from derive's referrer command, rc=$RC. derive cmd: $D_CMD / hits: $D_HITS"
fi

# --- Case 17: a crashing bead.py is NOT-GATED, never a silent pass (ac-m9y4.10) ----------
# `BEAD_MODULE_PATH` pointing nowhere drives the crash-path fixture without ever touching
# the real file in a shared checkout (the same seam plan-approve.test.sh and
# planned-layer.test.sh already use). A bullet whose Delivers path exists and is
# referenced must refuse, not silently read the crash as "no paths, nothing owed".
D=$(write_desc beadcrash.md "## Delivers
- \`$TARGET\` — the fixture artifact
  touchers: \`$CMD_TARGET\` · owned by: bd-fixture-refs
")
OUT=$(BEAD_MODULE_PATH="$WORK/no-such-bead.py" bash "$TOOL" check "$D" beadcrash 2>&1); RC=$?
if [ "$RC" -eq 2 ] && echo "$OUT" | grep -q "NOT-GATED"; then
  pass "Case 17: a crashing bead.py (BEAD_MODULE_PATH override) is NOT-GATED, never a silent pass"
else
  fail "Case 17: expected exit 2 + NOT-GATED, got $RC. Output: $OUT"
fi

# --- Case 19: an owner id that is not on the board is REFUSED [owner-unknown] ------------
# A typo or an invented id passed the stamp before: nothing resolved `owned by:`. Open and
# closed owners both pass (a closed owner already did its work); an unreadable board is
# NOT-GATED, never a pass and never a false refusal.
D=$(write_desc owner-unknown.md "## Delivers
- \`$TARGET\` — the fixture artifact
  touchers: \`$CMD_TARGET\` · owned by: bd-no-such-owner
")
run_check "$D" owner-unknown
if [ "$RC" -eq 1 ] && echo "$OUT" | grep -q "owner-unknown" && echo "$OUT" | grep -q "bd-no-such-owner"; then
  pass "Case 19: owner-unknown — an owned-by id absent from the board is REFUSED, naming the id (exit 1)"
else
  fail "Case 19: owner-unknown — expected exit 1 naming bd-no-such-owner, got $RC. Output: $OUT"
fi

D=$(write_desc owner-closed.md "## Delivers
- \`$TARGET\` — the fixture artifact
  touchers: \`$CMD_TARGET\` · owned by: bd-fixture-refs, bd-closed-owner
")
run_check "$D" owner-closed
if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q "touchers: OK"; then
  pass "Case 19: owner-unknown — an open and a closed owner both resolve and pass (exit 0)"
else
  fail "Case 19: owner-unknown — expected exit 0 for open + closed owners, got $RC. Output: $OUT"
fi

D=$(write_desc owner-second.md "## Delivers
- \`$TARGET\` — the fixture artifact
  touchers: \`$CMD_TARGET\` · owned by: bd-fixture-refs, bd-second-typo
")
run_check "$D" owner-second
if [ "$RC" -eq 1 ] && echo "$OUT" | grep -q "bd-second-typo"; then
  pass "Case 19: owner-unknown — every id in a list is resolved, not only the first (exit 1)"
else
  fail "Case 19: owner-unknown — expected exit 1 naming bd-second-typo, got $RC. Output: $OUT"
fi

D=$(write_desc owner-oos.md "## Delivers
- \`$TARGET\` — the fixture artifact
  touchers: \`$CMD_TARGET\` · out-of-scope: referrers cite the path only
")
run_check "$D" owner-oos
if [ "$RC" -eq 0 ]; then
  pass "Case 19: owner-unknown — an out-of-scope line names no owner and resolves nothing (exit 0)"
else
  fail "Case 19: owner-unknown — expected exit 0 for an out-of-scope line, got $RC. Output: $OUT"
fi

D=$(write_desc owner-down.md "## Delivers
- \`$TARGET\` — the fixture artifact
  touchers: \`$CMD_TARGET\` · owned by: bd-fixture-refs
")
OUT=$(BR_STUB_DOWN=1 bash "$TOOL" check "$D" owner-down 2>&1); RC=$?
if [ "$RC" -eq 2 ] && echo "$OUT" | grep -q "NOT-GATED"; then
  pass "Case 19: owner-unknown — an unreadable board is NOT-GATED, never a pass (exit 2)"
else
  fail "Case 19: owner-unknown — expected exit 2 + NOT-GATED for a dead board, got $RC. Output: $OUT"
fi

# --- Case 20: a TS/JS target gains a RELATIVE-IMPORT leg ---------------------------------
# The stem (`components/Widget`) and basename (`Widget.tsx`) never match `from './Widget'` or
# `from '../components/Widget'`. A throwaway git fixture, never the live registry.
IMP_FIX="$WORK/import-fixture"
mkdir -p "$IMP_FIX/components" "$IMP_FIX/app/lib" "$IMP_FIX/app/(auth)/[slug]" "$IMP_FIX/a" "$IMP_FIX/b"
git -C "$IMP_FIX" init -q
printf 'export function Widget() {}\n// components/Widget\n' >"$IMP_FIX/components/Widget.tsx"
printf "import Widget from './Widget'\n" >"$IMP_FIX/components/Sibling.tsx"
printf 'import { Widget } from "../components/Widget"\n' >"$IMP_FIX/app/lib/Up.ts"
printf "export * from '../../components/Widget/index'\n" >"$IMP_FIX/app/lib/Reexport.ts"
printf "const W = lazy(() => import('./Widget'))\n" >"$IMP_FIX/components/Lazy.tsx"
printf "import WL from './WidgetList'\nimport N from './NotWidget'\nimport D from './Widget.helpers'\nimport X from './WidgetXtsx'\n" >"$IMP_FIX/components/Decoys.tsx"
printf 'export function WidgetList() {}\n' >"$IMP_FIX/components/WidgetList.tsx"
# Shared leaf: two tracked `types.ts`.
printf 'export type A = 1\n' >"$IMP_FIX/a/types.ts"
printf 'export type B = 2\n' >"$IMP_FIX/b/types.ts"
printf "import { A } from './types'\n" >"$IMP_FIX/a/user.ts"
# Next.js segments in the path.
printf 'export function Panel() {}\n// app/(auth)/[slug]/Panel\n' >"$IMP_FIX/app/(auth)/[slug]/Panel.tsx"
printf "import { Panel } from './Panel'\n" >"$IMP_FIX/app/(auth)/[slug]/Shell.tsx"
printf 'export default function Page() {}\n' >"$IMP_FIX/app/(auth)/[slug]/page.tsx"
git -C "$IMP_FIX" add -- components app a b

DER=$(cd "$IMP_FIX" && bash "$TOOL" derive "components/Widget.tsx" 2>&1); RC=$?
W_CMD=$(printf '%s' "$DER" | cut -f2-)
W_HITS=$(cd "$IMP_FIX" && bash -c "$W_CMD" 2>&1); W_RC=$?
if [ "$RC" -eq 0 ] && [ "$W_RC" -eq 0 ] \
   && printf '%s\n' "$W_HITS" | grep -qx "./components/Sibling.tsx" \
   && printf '%s\n' "$W_HITS" | grep -qx "./components/Lazy.tsx" \
   && printf '%s\n' "$W_HITS" | grep -qx "./app/lib/Up.ts" \
   && printf '%s\n' "$W_HITS" | grep -qx "./app/lib/Reexport.ts" \
   && ! printf '%s\n' "$W_HITS" | grep -q "Decoys.tsx"; then
  pass "Case 20: derive finds a sibling './Widget', a '../components/Widget', a re-export '/index' and a dynamic import('./Widget') importer — and none of the near-miss names"
else
  fail "Case 20: expected Sibling/Lazy/Up/Reexport found and Decoys not, rc=$RC/$W_RC. cmd: $W_CMD / hits: $W_HITS"
fi
if ! printf '%s\n' "$W_HITS" | grep -qx "./components/Widget.tsx"; then
  pass "Case 20: the target never counts itself, though its own text names its stem"
else
  fail "Case 20: the target appears among its own referrers: $W_HITS"
fi
# Output shape is unchanged: still `<stem>\t<command>`, the stem still the two-segment one.
if [ "$(printf '%s' "$DER" | awk -F'\t' '{print NF}')" -eq 2 ] && [ "$(printf '%s' "$DER" | cut -f1)" = "components/Widget" ]; then
  pass "Case 20: derive keeps its two-field '<stem>\\t<command>' output with the two-segment stem"
else
  fail "Case 20: derive output shape changed: $DER"
fi

# --- Case 21: the relative-import command survives backticks + `bash -c` -----------------
# A bead stores the command inside backticks under a touchers: line, and the gate re-runs it
# after extracting it (touchers_check: sed between backticks, then the `\|` rewrite, then
# `bash -c`; diff-closure: grep -o between backticks, then `bash -c`). A leg that carries a raw
# quote or `(` / `)` / `?` and is mis-quoted reads as ZERO referrers there. Round-trip through
# BOTH real extractors, not through the string derive printed.
RT=$(write_desc roundtrip.md "## Delivers
- \`components/Widget.tsx\` — the widget
  touchers: \`$W_CMD\` · out-of-scope: importers are rewritten wholesale
")
OUT=$(cd "$IMP_FIX" && bash "$TOOL" check "$RT" roundtrip 2>&1); RC=$?
if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q "touchers: OK"; then
  pass "Case 21: touchers_check accepts the stored relative-import command (backtick extraction + bash -c reproduce its referrers)"
else
  fail "Case 21: touchers_check refused the stored command, rc=$RC. Output: $OUT"
fi
DC_CMD=$(grep -oE 'touchers:[[:space:]]*`[^`]+`' "$RT" | sed -E 's/^touchers:[[:space:]]*`//; s/`$//')
DC_N=$( (cd "$IMP_FIX" && bash -c "$DC_CMD" 2>/dev/null) | grep -c . )
if [ "$DC_CMD" = "$W_CMD" ] && [ "$DC_N" -eq 4 ]; then
  pass "Case 21: diff-closure's extraction (grep -o between backticks, no \\| rewrite) returns the command intact and it finds all 4 importers"
else
  fail "Case 21: diff-closure-style extraction mangled the command or lost referrers (n=$DC_N). extracted: $DC_CMD"
fi
# The command is also safe through the check's `\|` rewrite: it must carry no `\|` at all.
case "$W_CMD" in
  *'\|'*) fail "Case 21: the command carries a '\\|' that touchers_check would rewrite to an alternation" ;;
  *) pass "Case 21: the command carries no '\\|' for touchers_check's markdown-table rewrite to alter" ;;
esac

# --- Case 22: a shared LEAF gets NO relative-import leg ----------------------------------
# `types`, `index`, `page`: two tracked `types.ts` — a leg keyed on `types` would count every
# importer of either. The guard mirrors Case 16's shared basename; derive falls back to the
# original -F shape.
DER=$(cd "$IMP_FIX" && bash "$TOOL" derive "a/types.ts" 2>&1); RC=$?
T_CMD=$(printf '%s' "$DER" | cut -f2-)
if [ "$RC" -eq 0 ] && ! printf '%s' "$T_CMD" | grep -qF 'from\s' && ! printf '%s' "$T_CMD" | grep -qF 'import\(' \
   && printf '%s' "$T_CMD" | grep -q '^rg -l -F '; then
  pass "Case 22: a shared-leaf object (two types.ts) gains no relative-import leg and keeps the -F shape"
else
  fail "Case 22: expected no import leg for a shared leaf, rc=$RC. cmd: $T_CMD"
fi

# --- Case 23: Next.js '[slug]' / '(auth)' segments derive without an rg error ------------
# `-F` covers a whole rg run, so a regex leg puts the stem in regex mode: unescaped `[slug]`
# matches one letter and `(auth)` is a group. The stem must be escaped, and the self-exclusion
# glob must treat `[slug]` as a literal too.
DER=$(cd "$IMP_FIX" && bash "$TOOL" derive "app/(auth)/[slug]/Panel.tsx" 2>&1); RC=$?
P_CMD=$(printf '%s' "$DER" | cut -f2-)
P_HITS=$(cd "$IMP_FIX" && bash -c "$P_CMD" 2>&1); P_RC=$?
if [ "$RC" -eq 0 ] && [ "$P_RC" -eq 0 ] && printf '%s\n' "$P_HITS" | grep -qF "Shell.tsx" \
   && ! printf '%s\n' "$P_HITS" | grep -qF "Panel.tsx" && printf '%s' "$P_CMD" | grep -qF '\[slug\]'; then
  pass "Case 23: a path with [slug] and (auth) segments derives (rc 0), finds its './Panel' importer, escapes the stem and never counts itself"
else
  fail "Case 23: expected Shell.tsx found, Panel.tsx not, rc=$RC/$P_RC. cmd: $P_CMD / hits: $P_HITS"
fi
# The shared-leaf Next.js file (`page.tsx`) keeps the -F shape and still derives cleanly.
DER=$(cd "$IMP_FIX" && bash "$TOOL" derive "app/(auth)/[slug]/page.tsx" 2>&1); RC=$?
if [ "$RC" -eq 0 ] && [ "$DER" != "new" ]; then
  pass "Case 23: a Next.js 'page.tsx' with [slug] and (auth) segments derives without an rg error (rc 0)"
else
  fail "Case 23: derive of the page.tsx path failed, rc=$RC. Output: $DER"
fi
# A '.' in a name is a literal dot, not a wildcard: 'use.thing' must not match './useXthing'.
printf 'export const a = 1\n' >"$IMP_FIX/components/use.thing.ts"
printf "import a from './use.thing'\nimport b from './useXthing'\n" >"$IMP_FIX/components/Dots.tsx"
git -C "$IMP_FIX" add -- components
DER=$(cd "$IMP_FIX" && bash "$TOOL" derive "components/use.thing.ts" 2>&1); RC=$?
U_CMD=$(printf '%s' "$DER" | cut -f2-)
U_HITS=$(cd "$IMP_FIX" && bash -c "$U_CMD" 2>&1)
if [ "$RC" -eq 0 ] && printf '%s\n' "$U_HITS" | grep -qF "Dots.tsx"; then
  pass "Case 23: a dotted leaf (use.thing) is found by its exact relative import"
else
  fail "Case 23: expected Dots.tsx found for './use.thing', rc=$RC. cmd: $U_CMD / hits: $U_HITS"
fi
printf "import b from './useXthing'\n" >"$IMP_FIX/components/Dots.tsx"
U_HITS=$(cd "$IMP_FIX" && bash -c "$U_CMD" 2>&1)
if ! printf '%s\n' "$U_HITS" | grep -qF "Dots.tsx"; then
  pass "Case 23: the leaf's '.' is escaped — './useXthing' is not a referrer of use.thing"
else
  fail "Case 23: an unescaped '.' matched './useXthing'. cmd: $U_CMD / hits: $U_HITS"
fi

# --- Case 24: dot-directories (.claude/, .github/) are searched while .git/ is excluded ---
# Without --hidden, rg skips hidden directories like .claude/, silently dropping referrers
# under .claude/skills/... while still needing -g '!.git/**' so .git/ internals never match.
HID_FIX="$WORK/hidden-fixture"
mkdir -p "$HID_FIX/.claude/skills/CORE/workflows"
git -C "$HID_FIX" init -q
printf '# Catalogue\n' >"$HID_FIX/.claude/skills/CORE/catalogue.md"
printf 'See CORE/catalogue.md for details.\n' >"$HID_FIX/.claude/skills/CORE/workflows/check-in.md"
git -C "$HID_FIX" add -- .claude
git -C "$HID_FIX" -c user.email=t@t -c user.name=t commit -q -m "add CORE/catalogue.md"
DER=$(cd "$HID_FIX" && bash "$TOOL" derive ".claude/skills/CORE/catalogue.md" 2>&1); RC=$?
H_CMD=$(printf '%s' "$DER" | cut -f2-)
H_HITS=$(cd "$HID_FIX" && bash -c "$H_CMD" 2>&1); H_RC=$?
if [ "$RC" -eq 0 ] && [ "$H_RC" -eq 0 ] \
   && printf '%s\n' "$H_HITS" | grep -qx "./.claude/skills/CORE/workflows/check-in.md" \
   && ! printf '%s\n' "$H_HITS" | grep -q "^\./\.git/"; then
  pass "Case 24: derive searches dot-directories (.claude/) and excludes .git/"
else
  fail "Case 24: expected .claude/skills/CORE/workflows/check-in.md found and .git/ excluded, rc=$RC/$H_RC. cmd: $H_CMD / hits: $H_HITS"
fi

echo
if [ "$FAILURES" -eq 0 ]; then
  echo "All touchers fixture tests passed."
  exit 0
else
  echo "$FAILURES fixture test(s) FAILED."
  exit 1
fi
