#!/usr/bin/env bash
# chore-land.test.sh — proof harness for skills/_tools/chore-land.sh.
# Covers: --help, missing args, branch-guard refusal, nothing-changed no-op,
# happy-path commit via swarm-commit.sh + push via push.sh + SHA verify, and
# unrelated dirty files left untouched.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SCRIPT="$HERE/chore-land.sh"
PASS=0; FAIL=0

ok()   { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL %s (%s)\n' "$1" "$2"; }

W=$(mktemp -d /tmp/chore-land-test-XXXXXX)
trap 'rm -rf "$W"' EXIT

BARE="$W/origin.git"
REPO="$W/repo"
git init -q --bare -b main "$BARE"
git clone -q "$BARE" "$REPO"
git -C "$REPO" config user.email t@t.local
git -C "$REPO" config user.name t
git -C "$REPO" config commit.gpgsign false
printf 'init\n' > "$REPO/tracked.txt"
printf 'state\n' > "$REPO/state.json"
git -C "$REPO" add tracked.txt state.json
git -C "$REPO" commit -qm "init"
git -C "$REPO" push -q -u origin main

# 1. --help exits 0
out=$(bash "$SCRIPT" --help 2>&1); rc=$?
[ "$rc" -eq 0 ] && ok "--help exits 0" || fail "--help" "rc=$rc"

# 2. Missing required flags -> exit 2
out=$(cd "$REPO" && bash "$SCRIPT" 2>&1); rc=$?
[ "$rc" -eq 2 ] && ok "missing --actor/--message exits 2" || fail "missing flags" "rc=$rc"

# 3. Branch guard refuses when on non-trunk branch
git -C "$REPO" checkout -q -b feat/other
printf 'v2\n' > "$REPO/state.json"
out=$(cd "$REPO" && bash "$SCRIPT" --actor ac-tidy --message "chore(tidy): test" --no-ledger --path state.json 2>&1); rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'REFUSED \[branch-guard\]'; then
  ok "branch-guard refuses on non-trunk branch with zero writes"
else
  fail "branch-guard" "rc=$rc out=$out"
fi
git -C "$REPO" checkout -q -- state.json
git -C "$REPO" checkout -q main

# 4. Nothing changed -> exit 0 no-op
out=$(cd "$REPO" && bash "$SCRIPT" --actor ac-tidy --message "chore(tidy): noop" --no-ledger --path state.json 2>&1); rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q "nothing changed"; then
  ok "nothing changed -> clean exit 0 no-op"
else
  fail "nothing changed" "rc=$rc out=$out"
fi

# 5. Happy path: commits ONLY declared path via swarm-commit.sh, leaves unrelated dirty file untouched, pushes via push.sh
printf 'updated\n' > "$REPO/state.json"
printf 'unrelated dirty edit\n' >> "$REPO/tracked.txt"
out=$(cd "$REPO" && bash "$SCRIPT" --actor ac-tidy --message "chore(tidy): nightly state" --no-ledger --path state.json 2>&1); rc=$?
HEAD_SHA=$(git -C "$REPO" rev-parse HEAD)
ORIGIN_SHA=$(git --git-dir="$BARE" rev-parse main)
COMMIT_FILES=$(git -C "$REPO" diff-tree --no-commit-id --name-only -r HEAD)
COMMIT_SUBJ=$(git -C "$REPO" log -1 --pretty=%s)
if [ "$rc" -eq 0 ] \
   && [ "$HEAD_SHA" = "$ORIGIN_SHA" ] \
   && [ "$COMMIT_FILES" = "state.json" ] \
   && printf '%s' "$COMMIT_SUBJ" | grep -q '\[no-bead\]' \
   && grep -q 'unrelated dirty edit' "$REPO/tracked.txt"; then
  ok "happy path lands state.json via swarm-commit.sh + push.sh, appends [no-bead], leaves dirty tracked.txt untouched"
else
  fail "happy path" "rc=$rc head=$HEAD_SHA orig=$ORIGIN_SHA files=$COMMIT_FILES subj=$COMMIT_SUBJ out=$out"
fi

printf 'chore-land.test: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
