#!/usr/bin/env bash
# touchers.test.sh — fixture tests for skills/_tools/touchers.sh.
#
# The tree the referrers come from is a FIXTURE, not the live registry: three small files under
# skills/_tools/fixtures/touchers/ make "exists in the tree" and "is referenced by another
# file" true and stable. A harness whose expected counts move whenever an unrelated file
# mentions a path is a flake, and a flake is not evidence.
#
# Derive only: touchers.sh no longer checks beads (no `touchers:` line is required of any
# bead). Each case asserts what `derive` prints for a fixture or a throwaway repo.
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

# --- Case 10: NOT-GATED — when rg cannot run, derive never reads that as "no referrers" -----
NORG="$WORK/norg"; mkdir -p "$NORG"
printf '#!/usr/bin/env bash\nexit 127\n' >"$NORG/rg"; chmod +x "$NORG/rg"
OUT=$(PATH="$NORG:$PATH" bash "$TOOL" derive "$TARGET" 2>&1); RC=$?
if [ "$RC" -eq 2 ] && echo "$OUT" | grep -q "NOT-GATED" && echo "$OUT" | grep -q "rg exited 127"; then
  pass "Case 10: derive is NOT-GATED (exit 2) when rg cannot run — never an empty derivation"
else
  fail "Case 10: expected exit 2 + NOT-GATED naming rg's exit code, got $RC. Output: $OUT"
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

# --- Case 21: the relative-import command is safe to paste and re-run ---------------------
# A pasted command is re-run with `bash -c`. A leg that carries a raw quote or `(` / `)` / `?`
# and is mis-quoted reads as ZERO referrers there. Re-run the printed string through a
# fresh `bash -c` and require it carries no backtick and no `\|`.
case "$W_CMD" in
  *'`'*|*'\|'*) fail "Case 21: the command carries a backtick or '\\|' that breaks pasting: $W_CMD" ;;
  *) pass "Case 21: the command carries no backtick and no '\\|'" ;;
esac
DC_N=$( (cd "$IMP_FIX" && bash -c "$W_CMD" 2>/dev/null) | grep -c . )
if [ "$DC_N" -eq 4 ]; then
  pass "Case 21: re-running the printed command through a fresh bash -c finds all 4 importers"
else
  fail "Case 21: bash -c re-run lost referrers (n=$DC_N). cmd: $W_CMD"
fi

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
