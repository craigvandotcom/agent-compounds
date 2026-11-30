#!/usr/bin/env bash
# diff-closure.test.sh — RED/GREEN proof harness for diff-closure.sh.
#
# ASSURANCE-ROLE: test-harness
# CALLER: scripts/run-all-proofs.sh (discovered by its *.test.sh glob) and any local run.
#
# Every case builds a fresh fixture repo with KNOWN callers, applies one working-tree change,
# and asserts the verdict token and the named files:
#   lib/db/foods.ts    exports updateFood (called by lib/api.ts + a test) and deleteFood
#                      (called by features/x.ts); helper() is not exported
#   lib/old-module.ts  imported by lib/consumer.ts
# Exit 0 = all cases pass.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/diff-closure.sh"
[ -x "$SCRIPT" ] || { echo "HARNESS FAIL: $SCRIPT missing or not executable"; exit 1; }
W=$(mktemp -d "${TMPDIR:-/tmp}/diff-closure-t-XXXXXX"); trap 'rm -rf "$W"' EXIT
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL+1)); printf 'FAIL %s\n     %s\n' "$1" "${2:-}"; }

mkrepo() {  # <dir> — base commit with the known callers
  local R="$1"; mkdir -p "$R/lib/db" "$R/features" "$R/__tests__"
  git -C "$R" init -q
  printf 'export function updateFood(id: string) { return id }\nexport function deleteFood(id: string) { return id }\nfunction helper() { return 1 }\n' > "$R/lib/db/foods.ts"
  printf 'import { updateFood } from "./db/foods"\nexport const save = (id: string) => updateFood(id)\n' > "$R/lib/api.ts"
  printf 'import { deleteFood } from "../lib/db/foods"\nexport const del = (id: string) => deleteFood(id)\n' > "$R/features/x.ts"
  printf 'import { updateFood } from "../lib/db/foods"\ntest("u", () => updateFood("1"))\n' > "$R/__tests__/foods.test.ts"
  printf 'export const old = 1\n' > "$R/lib/old-module.ts"
  printf 'import { old } from "./old-module"\nexport const c = old\n' > "$R/lib/consumer.ts"
  git -C "$R" add -A >/dev/null
  git -C "$R" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m base >/dev/null
}
run() { local R="$1"; shift; out=$("$SCRIPT" --base HEAD -C "$R" "$@" 2>&1); rc=$?; }

# --- 0. NOT-GATED ------------------------------------------------------------------------
out=$("$SCRIPT" --base HEAD -C "$W" 2>&1); rc=$?
[ "$rc" = 2 ] && printf '%s' "$out" | grep -q NOT-GATED && ok "not a repo -> NOT-GATED" || fail "not a repo" "$out"
printf '%s' "$out" | grep -q 'NEXT: handback' \
  && ok "a NOT-GATED refusal tells the worker what to do next (NEXT: handback)" || fail "not a repo NEXT" "$out"
R0="$W/r0"; mkrepo "$R0"
out=$("$SCRIPT" --base HEAD --bead x --declared /dev/null -C "$R0" 2>&1); rc=$?
[ "$rc" = 2 ] && ok "--bead with --declared -> NOT-GATED" || fail "exclusive flags" "$out"
out=$("$SCRIPT" --base nope -C "$R0" 2>&1); rc=$?
[ "$rc" = 2 ] && printf '%s' "$out" | grep -q "not a commit" && ok "bad base -> NOT-GATED" || fail "bad base" "$out"

# --- 1. a changed export with an undeclared caller outside the diff -> REFUSED, test not blamed
R1="$W/r1"; mkrepo "$R1"
sed -i.bak 's/updateFood(id: string)/updateFood(id: string, opts: {})/' "$R1/lib/db/foods.ts"; rm -f "$R1/lib/db/foods.ts.bak"
run "$R1"
if [ "$rc" = 1 ] && printf '%s' "$out" | grep -q "REFUSED \[unowned-callers\] symbols=1 undeclared=1 declared=0 tests-outside=1" \
   && printf '%s' "$out" | grep -q "updateFood  <- lib/api.ts" && ! printf '%s' "$out" | grep -q "<- __tests__"; then
  ok "changed export, caller outside diff, nothing declared -> REFUSED naming lib/api.ts; the test is reported, not refused"
else
  fail "undeclared caller" "rc=$rc $out"
fi
printf '%s' "$out" | grep -q 'NEXT: pick' \
  && ok "an unowned-callers REFUSED tells the worker what to do next (NEXT: pick)" || fail "undeclared caller NEXT" "$out"

# --- 2. the same change with a declaration that covers the caller -> PASS -------------------
printf 'rg -l -w updateFood lib\n' > "$W/decl1"
run "$R1" --declared "$W/decl1"
[ "$rc" = 0 ] && printf '%s' "$out" | grep -q "PASS symbols=1 callers=2 declared=2 tests-outside=1" \
  && ok "declared touchers command covers the caller -> PASS (the declaration was true)" || fail "declared pass" "rc=$rc $out"

# --- 3. drift: a second export changed that the declaration never covered -> REFUSED --------
sed -i.bak 's/deleteFood(id: string)/deleteFood(id: string, hard: boolean)/' "$R1/lib/db/foods.ts"; rm -f "$R1/lib/db/foods.ts.bak"
run "$R1" --declared "$W/decl1"
[ "$rc" = 1 ] && printf '%s' "$out" | grep -q "deleteFood  <- features/x.ts" && ! printf '%s' "$out" | grep -q "updateFood  <-" \
  && ok "drift: the undeclared second symbol is refused by name; the declared one is not" || fail "drift" "rc=$rc $out"

# --- 4. a non-exported change -> PASS symbols=0 --------------------------------------------
R4="$W/r4"; mkrepo "$R4"
sed -i.bak 's/return 1/return 2/' "$R4/lib/db/foods.ts"; rm -f "$R4/lib/db/foods.ts.bak"
run "$R4"
[ "$rc" = 0 ] && printf '%s' "$out" | grep -q "PASS symbols=0" && ok "change to a non-exported helper -> PASS, nothing to close over" || fail "helper" "rc=$rc $out"

# --- 5. a deleted file with an importer -> REFUSED by import stem ---------------------------
R5="$W/r5"; mkrepo "$R5"
rm -f "$R5/lib/old-module.ts"
run "$R5"
[ "$rc" = 1 ] && printf '%s' "$out" | grep -q "deleted:old-module  <- lib/consumer.ts" \
  && ok "deleted file with a live importer -> REFUSED (the stamp-refined.sh class)" || fail "deleted file" "rc=$rc $out"

# --- 5a-5d. a deleted file's stem is its basename minus the FINAL extension only -------------
# Deleting x.test.ts stems to x.test, so a live `./x` import of the surviving x.ts is not its caller.
mkdotted() {  # <dir> <importer-specifier> — x.ts, x.test.ts, x.d.ts and one importer of <specifier>
  local R="$1"; mkrepo "$R"
  printf 'export const x = 1\n' > "$R/lib/x.ts"
  printf 'import { x } from "./x"\ntest("x", () => x)\n' > "$R/lib/x.test.ts"
  printf 'export declare const x: number\n' > "$R/lib/x.d.ts"
  printf 'import "%s"\nexport const cli = 1\n' "$2" > "$R/lib/cli.ts"
  git -C "$R" add -A >/dev/null
  git -C "$R" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m dotted >/dev/null
}
R5A="$W/r5a"; mkdotted "$R5A" ./x; rm -f "$R5A/lib/x.test.ts"
run "$R5A"
[ "$rc" = 0 ] && printf '%s' "$out" | grep -q "PASS" \
  && ok "deleting x.test.ts while a survivor imports ./x -> PASS (stem is x.test, not x)" || fail "dotted test delete" "rc=$rc $out"
R5B="$W/r5b"; mkdotted "$R5B" ./x; rm -f "$R5B/lib/x.ts"
run "$R5B"
[ "$rc" = 1 ] && printf '%s' "$out" | grep -q "deleted:x  <- lib/cli.ts" \
  && ok "deleting x.ts with a live ./x importer still -> REFUSED" || fail "plain delete beside dotted siblings" "rc=$rc $out"
R5C="$W/r5c"; mkdotted "$R5C" ./x.test; rm -f "$R5C/lib/x.test.ts"
run "$R5C"
[ "$rc" = 1 ] && printf '%s' "$out" | grep -q "deleted:x.test  <- lib/cli.ts" \
  && ok "deleting x.test.ts with a genuine ./x.test importer -> REFUSED" || fail "importer of x.test" "rc=$rc $out"
R5D="$W/r5d"; mkdotted "$R5D" ./x; rm -f "$R5D/lib/x.d.ts"
run "$R5D"
[ "$rc" = 1 ] && printf '%s' "$out" | grep -q "deleted:x  <- lib/cli.ts" \
  && ok "deleting x.d.ts stems to x (importers say ./x, never ./x.d) -> REFUSED on a live ./x importer" || fail "d.ts delete" "rc=$rc $out"

# --- 6. a new export nobody calls yet -> PASS ------------------------------------------------
R6="$W/r6"; mkrepo "$R6"
printf 'export function brandNew() { return 0 }\n' >> "$R6/lib/db/foods.ts"
run "$R6"
[ "$rc" = 0 ] && printf '%s' "$out" | grep -q "PASS symbols=1 callers=0" && ok "new export with no callers -> PASS" || fail "new export" "rc=$rc $out"

# --- 7. a change with no bead and no outside callers pays nothing ----------------------------
R7="$W/r7"; mkrepo "$R7"
printf 'export const lonely = 1\n' > "$R7/lib/lonely.ts"; sed -i.bak 's/lonely = 1/lonely = 2/' "$R7/lib/lonely.ts"; rm -f "$R7/lib/lonely.ts.bak"
git -C "$R7" add lib/lonely.ts >/dev/null; git -C "$R7" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m add >/dev/null
sed -i.bak 's/lonely = 2/lonely = 3/' "$R7/lib/lonely.ts"; rm -f "$R7/lib/lonely.ts.bak"
run "$R7"
[ "$rc" = 0 ] && ok "self-contained change, no declaration -> PASS (a hotfix pays nothing)" || fail "self-contained" "rc=$rc $out"

# --- 8. SQL: an altered column with a reader outside the diff -> REFUSED --------------------
R8="$W/r8"; mkrepo "$R8"; mkdir -p "$R8/supabase/migrations"
printf 'select image_urls from foods;\n' > "$R8/lib/db/read.sql"; git -C "$R8" add -A >/dev/null; git -C "$R8" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m sql >/dev/null
printf 'alter table foods drop column image_urls;\n' > "$R8/supabase/migrations/002.sql"; git -C "$R8" add -A >/dev/null
run "$R8"
[ "$rc" = 1 ] && printf '%s' "$out" | grep -q "image_urls  <- lib/db/read.sql" && ok "SQL: dropped column with a reader outside the diff -> REFUSED" || fail "sql" "rc=$rc $out"

# --- 9. a change confined to .beads/issues.jsonl carrying unanchored SQL-shaped probe prose
# must never surface a phantom symbol/caller: the ledger stores bead descriptions verbatim,
# and the SQL alter-table pattern is not line-anchored, so literal probe text embedded in a
# bead's description can match it with no code change behind it -> false REFUSED
# [unowned-callers] on every bead in a run without the exclude.
R9="$W/r9"; mkrepo "$R9"; mkdir -p "$R9/.beads"
printf 'select image_urls from foods;\n' > "$R9/lib/db/read.sql"
printf '{"id":"bd-1","description":"seed"}\n' > "$R9/.beads/issues.jsonl"
git -C "$R9" add -A >/dev/null; git -C "$R9" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m beads-base >/dev/null
printf '{"id":"bd-1","description":"seed"}\n{"id":"bd-2","description":"Migration bead - probe: alter table foods drop column image_urls"}\n' > "$R9/.beads/issues.jsonl"
run "$R9"
[ "$rc" = 0 ] && printf '%s' "$out" | grep -q "PASS symbols=0" \
  && ok ".beads/issues.jsonl change carrying SQL-shaped probe prose -> PASS symbols=0 (excluded, not a phantom caller refusal)" \
  || fail "beads jsonl excluded" "rc=$rc $out"

# --- 10. a sibling's dirty files and documentation prose stay outside a HEAD/Territory closure
# The own symbol is a real uncommitted change. The sibling modifies tracked files and calls
# the own symbol, while _docs/_plans/memory carry SQL-shaped prose. A scoped closure must
# measure the bead's Territory, not the shared working tree or the documentation map.
R11="$W/r11"; mkdir -p "$R11/lib" "$R11/_docs/seams/foods.status" "$R11/_plans" "$R11/memory"
git -C "$R11" init -q
printf 'export function ownSymbol() { return 1 }\n' > "$R11/lib/territory.ts"
printf 'export function siblingWip() { return 1 }\n' > "$R11/lib/sibling.ts"
printf 'import { siblingWip } from "./sibling"\nexport const siblingCall = siblingWip()\n' > "$R11/lib/sibling-caller.ts"
printf 'title="ALTER TABLE foods ALTER COLUMN %s"\n' sibling_status > "$R11/_docs/seams/foods.status/map.html"
printf 'alter table foods add column %s text\n' plan_status > "$R11/_plans/schema.md"
printf 'alter table foods add column %s text\n' memory_status > "$R11/memory/schema.md"
git -C "$R11" add -A >/dev/null
git -C "$R11" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m sibling-base >/dev/null
printf 'export function ownSymbol() { return 2 }\n' > "$R11/lib/territory.ts"
printf 'export function siblingWip() { return 2 }\nexport function siblingOnly() { return 3 }\n' > "$R11/lib/sibling.ts"
printf 'import { siblingWip } from "./sibling"\nimport { ownSymbol } from "./territory"\nexport const siblingCall = siblingWip() + ownSymbol()\n' > "$R11/lib/sibling-caller.ts"
printf 'title="ALTER TABLE foods ALTER COLUMN %s"\n' sibling_status_v2 > "$R11/_docs/seams/foods.status/map.html"
printf 'alter table foods add column %s text\n' plan_status_v2 > "$R11/_plans/schema.md"
printf 'alter table foods add column %s text\n' memory_status_v2 > "$R11/memory/schema.md"
out=$("$SCRIPT" --base HEAD --territory lib/territory.ts -C "$R11" 2>&1); rc=$?
if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q 'PASS symbols=1 callers=0' \
   && ! printf '%s' "$out" | grep -q 'sibling'; then
  ok "HEAD/Territory scope ignores sibling WIP and _docs/_plans/memory prose"
else
  fail "sibling-WIP scope" "rc=$rc $out"
fi

# --- 11. a scoped caller committed at HEAD still closes against its declaration ---------------
R12="$W/r12"; mkdir -p "$R12/lib"; git -C "$R12" init -q
printf 'export function scopedCallerSymbol() { return 1 }\n' > "$R12/lib/source.ts"
printf 'import { scopedCallerSymbol } from "./source"\nexport const call = scopedCallerSymbol()\n' > "$R12/lib/caller.ts"
git -C "$R12" add -A >/dev/null; git -C "$R12" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m scoped-base >/dev/null
printf 'export function scopedCallerSymbol() { return 2 }\n' > "$R12/lib/source.ts"
out=$("$SCRIPT" --base HEAD --territory lib/source.ts -C "$R12" 2>&1); rc=$?
[ "$rc" = 1 ] && printf '%s' "$out" | grep -q 'scopedCallerSymbol  <- lib/caller.ts' \
  && ok "HEAD-scoped caller remains visible" || fail "scoped caller" "rc=$rc $out"
printf 'rg -l -w scopedCallerSymbol lib\n' > "$W/decl-scoped"
out=$("$SCRIPT" --base HEAD --territory lib/source.ts --declared "$W/decl-scoped" -C "$R12" 2>&1); rc=$?
[ "$rc" = 0 ] && printf '%s' "$out" | grep -q 'PASS symbols=1 callers=1 declared=2' \
  && ok "declared HEAD-scoped caller passes" || fail "scoped declaration" "rc=$rc $out"

# --- 12. prose exclusions apply to the unscoped symbol leg too ----------------------------------
R13="$W/r13"; mkrepo "$R13"; mkdir -p "$R13/_docs/seams/foods.status" "$R13/_plans" "$R13/memory"
printf 'title="ALTER TABLE foods ALTER COLUMN %s"\n' status > "$R13/_docs/seams/foods.status/map.html"
printf 'alter table foods add column %s text\n' plan_status > "$R13/_plans/schema.md"
printf 'alter table foods add column %s text\n' memory_status > "$R13/memory/schema.md"
git -C "$R13" add -A >/dev/null; git -C "$R13" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m prose-base >/dev/null
printf 'title="ALTER TABLE foods ALTER COLUMN %s"\n' status_v2 > "$R13/_docs/seams/foods.status/map.html"
printf 'alter table foods add column %s text\n' plan_status_v2 > "$R13/_plans/schema.md"
printf 'alter table foods add column %s text\n' memory_status_v2 > "$R13/memory/schema.md"
out=$("$SCRIPT" --base HEAD -C "$R13" 2>&1); rc=$?
[ "$rc" = 0 ] && printf '%s' "$out" | grep -q 'PASS symbols=0' \
  && ok "unscoped symbol diff excludes _docs/_plans/memory prose" || fail "prose exclusions" "rc=$rc $out"

# --- 12a. default base: branch upstream first -------------------------------------------------
# origin/main is one commit behind the feature's upstream. The old origin/main default would
# see both exports; the upstream default sees only the feature commit.
R14="$W/r14"; mkdir -p "$R14/lib"; git -C "$R14" init -q -b main
git -C "$R14" remote add origin "$R14"
printf 'root\n' >"$R14/README.md"; git -C "$R14" add README.md
git -C "$R14" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm root
ROOT_SHA=$(git -C "$R14" rev-parse HEAD)
git -C "$R14" checkout -q -b feature
printf 'export const upstreamOnly = 1\n' >"$R14/lib/upstream.ts"; git -C "$R14" add lib/upstream.ts
git -C "$R14" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm upstream
UPSTREAM_SHA=$(git -C "$R14" rev-parse HEAD)
printf 'export const featureOnly = 1\n' >"$R14/lib/feature.ts"; git -C "$R14" add lib/feature.ts
git -C "$R14" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm feature
git -C "$R14" update-ref refs/remotes/origin/main "$ROOT_SHA"
git -C "$R14" update-ref refs/remotes/origin/feature "$UPSTREAM_SHA"
git -C "$R14" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git -C "$R14" branch --set-upstream-to=origin/feature feature >/dev/null
out=$("$SCRIPT" -C "$R14" 2>&1); rc=$?
if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q 'PASS symbols=1 callers=0'; then
  ok "default base uses the feature upstream, not the older origin/main"
else
  fail "upstream default base" "rc=$rc $out"
fi

# --- 12b. default base: no upstream falls back to the shared trunk resolver --------------------
# The remote trunk is named `trunk`, not main, so a hard-coded origin/main cannot pass this case.
R15="$W/r15"; mkdir -p "$R15/lib"; git -C "$R15" init -q -b main
printf 'base\n' >"$R15/README.md"; git -C "$R15" add README.md
git -C "$R15" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm base
BASE_SHA=$(git -C "$R15" rev-parse HEAD)
git -C "$R15" update-ref refs/remotes/origin/trunk "$BASE_SHA"
git -C "$R15" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
git -C "$R15" checkout -q -b solo
printf 'export const soloOnly = 1\n' >"$R15/lib/solo.ts"; git -C "$R15" add lib/solo.ts
git -C "$R15" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm solo
out=$("$SCRIPT" -C "$R15" 2>&1); rc=$?
if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q 'PASS symbols=1 callers=0'; then
  ok "no-upstream default falls back to the shared trunk resolver"
else
  fail "trunk fallback base" "rc=$rc $out"
fi

# --- 13. --bead reads a bead's own ## Delivers paths as its scope (through a stub br), with no
# --territory and no --base: BASE must default to HEAD, and a sibling's dirty file plus
# _docs/_plans/memory prose must stay outside the closure -> PASS. Same fixture shape as case 10,
# proving the Delivers-derived scope is the SAME oracle the explicit --territory path already is.
BINDIR="$W/bin"; mkdir -p "$BINDIR"
cat > "$BINDIR/br" <<'BREOF'
#!/usr/bin/env bash
if [ "$1" = "show" ]; then cat "${BR_STUB_JSON:?BR_STUB_JSON unset}"; exit 0; fi
printf '{"error":{"message":"stub br: unsupported"}}\n'; exit 1
BREOF
chmod +x "$BINDIR/br"

R16="$W/r16"; mkdir -p "$R16/lib" "$R16/_docs/seams/foods.status" "$R16/_plans" "$R16/memory"
git -C "$R16" init -q
printf 'export function ownSymbol() { return 1 }\n' > "$R16/lib/territory.ts"
printf 'export function siblingWip() { return 1 }\n' > "$R16/lib/sibling.ts"
printf 'import { siblingWip } from "./sibling"\nexport const siblingCall = siblingWip()\n' > "$R16/lib/sibling-caller.ts"
printf 'title="ALTER TABLE foods ALTER COLUMN %s"\n' sibling_status > "$R16/_docs/seams/foods.status/map.html"
printf 'alter table foods add column %s text\n' plan_status > "$R16/_plans/schema.md"
printf 'alter table foods add column %s text\n' memory_status > "$R16/memory/schema.md"
git -C "$R16" add -A >/dev/null
git -C "$R16" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m sibling-base >/dev/null
printf 'export function ownSymbol() { return 2 }\n' > "$R16/lib/territory.ts"
printf 'export function siblingWip() { return 2 }\nexport function siblingOnly() { return 3 }\n' > "$R16/lib/sibling.ts"
printf 'import { siblingWip } from "./sibling"\nimport { ownSymbol } from "./territory"\nexport const siblingCall = siblingWip() + ownSymbol()\n' > "$R16/lib/sibling-caller.ts"
printf 'title="ALTER TABLE foods ALTER COLUMN %s"\n' sibling_status_v2 > "$R16/_docs/seams/foods.status/map.html"
printf 'alter table foods add column %s text\n' plan_status_v2 > "$R16/_plans/schema.md"
printf 'alter table foods add column %s text\n' memory_status_v2 > "$R16/memory/schema.md"

jq -n '[{description: "## Delivers\n- own change: lib/territory.ts\n"}]' > "$W/bead-delivers-1.json"
out=$(BR_STUB_JSON="$W/bead-delivers-1.json" PATH="$BINDIR:$PATH" "$SCRIPT" --bead bd-delivers-1 -C "$R16" 2>&1); rc=$?
if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q 'PASS symbols=1 callers=0' \
   && ! printf '%s' "$out" | grep -q 'sibling'; then
  ok "--bead scope reads ## Delivers (stub br), base defaults to HEAD; sibling WIP and doc prose stay outside"
else
  fail "bead-delivers scope" "rc=$rc $out"
fi

# --- 13a. the same --bead/Delivers oracle refuses an undeclared caller outside its scope -------
R17="$W/r17"; mkdir -p "$R17/lib"; git -C "$R17" init -q
printf 'export function scopedCallerSymbol() { return 1 }\n' > "$R17/lib/source.ts"
printf 'import { scopedCallerSymbol } from "./source"\nexport const call = scopedCallerSymbol()\n' > "$R17/lib/caller.ts"
git -C "$R17" add -A >/dev/null; git -C "$R17" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m scoped-base >/dev/null
printf 'export function scopedCallerSymbol() { return 2 }\n' > "$R17/lib/source.ts"

jq -n '[{description: "## Delivers\n- own change: lib/source.ts\n"}]' > "$W/bead-delivers-2.json"
out=$(BR_STUB_JSON="$W/bead-delivers-2.json" PATH="$BINDIR:$PATH" "$SCRIPT" --bead bd-delivers-2 -C "$R17" 2>&1); rc=$?
[ "$rc" = 1 ] && printf '%s' "$out" | grep -q 'scopedCallerSymbol  <- lib/caller.ts' \
  && ok "--bead Delivers scope refuses an undeclared caller outside scope (base defaults to HEAD)" \
  || fail "bead-delivers refused" "rc=$rc $out"

# --- 13b. a bead with an empty ## Delivers stays UNSCOPED (today's behaviour, unchanged) -----
R18="$W/r18"; mkdir -p "$R18/lib"; git -C "$R18" init -q
printf 'export function fallbackSymbol() { return 1 }\n' > "$R18/lib/source.ts"
printf 'import { fallbackSymbol } from "./source"\nexport const call = fallbackSymbol()\n' > "$R18/lib/caller.ts"
git -C "$R18" add -A >/dev/null; git -C "$R18" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m fallback-base >/dev/null
printf 'export function fallbackSymbol() { return 2 }\n' > "$R18/lib/source.ts"

jq -n '[{description: "## Delivers\nnone\n"}]' > "$W/bead-delivers-3.json"
out=$(BR_STUB_JSON="$W/bead-delivers-3.json" PATH="$BINDIR:$PATH" "$SCRIPT" --bead bd-delivers-3 -C "$R18" 2>&1); rc=$?
[ "$rc" = 1 ] && printf '%s' "$out" | grep -q 'fallbackSymbol  <- lib/caller.ts' \
  && ok "an empty ## Delivers stays unscoped, not checked at all, unchanged from today" \
  || fail "delivers-empty stays-unscoped" "rc=$rc $out"

# --- 14. a caller under a hidden folder is found; the excluded folders stay excluded ----------
R19="$W/r19"; mkdir -p "$R19/lib" "$R19/.github/scripts" "$R19/_scratch"; git -C "$R19" init -q
printf 'export function hiddenSymbol() { return 1 }\n' > "$R19/lib/source.ts"
printf 'import { hiddenSymbol } from "../../lib/source"\nexport const call = hiddenSymbol()\n' > "$R19/.github/scripts/caller.ts"
git -C "$R19" add -A >/dev/null; git -C "$R19" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m hidden-base >/dev/null
printf 'export function hiddenSymbol() { return 2 }\n' > "$R19/lib/source.ts"
printf 'import { hiddenSymbol } from "../lib/source"\nexport const call = hiddenSymbol()\n' > "$R19/_scratch/probe.ts"
printf 'const note = hiddenSymbol\n' > "$R19/CHANGELOG.js"
run "$R19"
[ "$rc" = 1 ] && printf '%s' "$out" | grep -q 'hiddenSymbol  <- .github/scripts/caller.ts' \
  && ok "a .ts caller under .github/ is found (hidden folders are searched)" || fail "hidden caller" "rc=$rc $out"
! printf '%s' "$out" | grep -qE '_scratch|CHANGELOG' \
  && ok "_scratch and CHANGELOG* callers stay excluded" || fail "scratch exclusion" "rc=$rc $out"

# --- 15. an untracked new module with exports is measured, the index stays empty -------------
R20="$W/r20"; mkdir -p "$R20/lib"; git -C "$R20" init -q
printf 'export const keep = 1\n' > "$R20/lib/keep.ts"
printf 'import { freshExport } from "./fresh"\nexport const use = freshExport()\n' > "$R20/lib/user.ts"
git -C "$R20" add -A >/dev/null; git -C "$R20" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m untracked-base >/dev/null
printf 'export function freshExport() { return 1 }\n' > "$R20/lib/fresh.ts"
run "$R20" --territory lib/fresh.ts
if [ "$rc" = 1 ] && printf '%s' "$out" | grep -q 'freshExport  <- lib/user.ts' && ! printf '%s' "$out" | grep -q 'symbols=0'; then
  ok "an untracked new module's exports are measured (not symbols=0 PASS)"
else fail "untracked module measured" "rc=$rc $out"; fi
[ -z "$(git -C "$R20" diff --cached --name-only)" ] && [ -z "$(git -C "$R20" ls-files lib/fresh.ts)" ] \
  && ok "measuring it leaves the index untouched" || fail "index touched" "$(git -C "$R20" diff --cached --name-only)"
printf 'rg -l -w freshExport lib\n' > "$W/decl20"
run "$R20" --territory lib/fresh.ts --declared "$W/decl20"
[ "$rc" = 0 ] && printf '%s' "$out" | grep -q 'PASS symbols=1 callers=1 declared=' \
  && ok "an untracked module's caller can be declared, like any changed export's" || fail "untracked declared" "rc=$rc $out"

# --- 13. spawns nothing; assurance declared ---------------------------------------------------
if grep -nE '(^|[^[:alnum:]_-])(claude|codex|droid)[[:space:]]|subagent' "$SCRIPT" >/dev/null; then fail "script invokes an agent"; else ok "diff-closure spawns nothing"; fi
miss=""; for f in PROBE: SCHEDULE: MODE: ON-FAILURE:; do grep -q "$f" "$SCRIPT" || miss="$miss $f"; done
[ -z "$miss" ] && ok "4-field assurance declaration present" || fail "assurance declaration missing:$miss"

echo "---"; echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
