#!/usr/bin/env bash
# build-slot.test.sh — proof harness for skills/_tools/build-slot.sh.
# Covers: command execution + exit-code propagation, busy slot timeout -> exit 1 REFUSED,
# independent named slots run in parallel without blocking, nested re-entry on same lock
# does not deadlock, invalid slot/args -> exit 2.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SCRIPT="$HERE/build-slot.sh"
PASS=0; FAIL=0

ok()   { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL %s (%s)\n' "$1" "$2"; }

W=$(mktemp -d /tmp/build-slot-test-XXXXXX)
trap 'rm -rf "$W"' EXIT
REPO="$W/repo"
mkdir -p "$REPO"
git -C "$REPO" init -q

# 1. --help exits 0
out=$(bash "$SCRIPT" --help 2>&1); rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q "build-slot.sh"; then
  ok "--help exits 0"
else
  fail "--help" "rc=$rc out=$out"
fi

# 2. Normal execution + exit code propagation
out=$(cd "$REPO" && bash "$SCRIPT" -- echo "built-ok" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "built-ok" ]; then
  ok "runs command under default build slot and returns 0"
else
  fail "normal exec" "rc=$rc out=$out"
fi

rc=0
(cd "$REPO" && bash "$SCRIPT" -- bash -c 'exit 7') >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 7 ]; then
  ok "propagates command non-zero exit code (7)"
else
  fail "exit code propagation" "want 7 got $rc"
fi

# 3. Invalid slot / missing command -> exit 2
rc=0
(cd "$REPO" && bash "$SCRIPT" --slot "bad/slot" -- echo hi) >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 2 ]; then
  ok "invalid slot name exits 2"
else
  fail "invalid slot" "want 2 got $rc"
fi

rc=0
(cd "$REPO" && bash "$SCRIPT") >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 2 ]; then
  ok "missing command exits 2"
else
  fail "missing cmd" "want 2 got $rc"
fi

# 4. Busy slot times out with exit 1 REFUSED [build-slot-busy]; different named slot runs immediately
if command -v flock >/dev/null 2>&1; then
  cdir=$(git -C "$REPO" rev-parse --git-common-dir)
  case "$cdir" in /*) ;; *) cdir="$REPO/$cdir" ;; esac
  ( flock -x 9; sleep 4 ) 9>"$cdir/ac-build.lock" &
  lpid=$!
  sleep 0.2

  out=$(cd "$REPO" && bash "$SCRIPT" --timeout 1 -- echo nope 2>&1); rc=$?
  if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'REFUSED \[build-slot-busy\]'; then
    ok "busy default slot refuses (exit 1, REFUSED [build-slot-busy])"
  else
    fail "busy slot" "rc=$rc out=$out"
  fi

  out2=$(cd "$REPO" && bash "$SCRIPT" --slot other --timeout 1 -- echo other-ok 2>&1); rc2=$?
  if [ "$rc2" -eq 0 ] && [ "$out2" = "other-ok" ]; then
    ok "different named slot (--slot other) does not block on default slot"
  else
    fail "named slot" "rc=$rc2 out=$out2"
  fi

  kill "$lpid" 2>/dev/null || true; wait "$lpid" 2>/dev/null || true

  # 5. Nested re-entry on same slot does not deadlock
  out3=$(cd "$REPO" && bash "$SCRIPT" --timeout 1 -- bash "$SCRIPT" --timeout 1 -- echo nested-ok 2>&1); rc3=$?
  if [ "$rc3" -eq 0 ] && [ "$out3" = "nested-ok" ]; then
    ok "nested re-entry on same slot does not deadlock"
  else
    fail "nested re-entry" "rc=$rc3 out=$out3"
  fi
fi

printf 'build-slot.test: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
