#!/usr/bin/env bash
# br-call.test.sh — fixture tests for skills/_tools/br-call.sh (ac-heyt.3).
#
# The mock `br` stands in for the real binary and drives BOTH failure shapes the helper
# must refuse — (a) a non-zero exit, (b) rc 0 with a `.error` envelope on stdout — plus
# the happy path. A real br invocation is never made: the helper's contract is shape-only.
#
# Run directly:  bash skills/_tools/br-call.test.sh
# Discovered automatically by scripts/run-all-proofs.sh (glob over *.test.sh).
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
TOOL="$DIR/br-call.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

FAILURES=0
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1"; FAILURES=$((FAILURES + 1)); }

# Precondition: the helper under test must exist — a missing helper makes every case
# below vacuous (this harness exists precisely to prove the helper refuses).
[ -f "$TOOL" ] || { echo "HARNESS FAIL: missing $TOOL"; exit 1; }

# The helper is SOURCED — that is its contract (a sourced helper exposing br_call); a
# harness that invoked it without sourcing would test nothing.
# shellcheck disable=SC1090
. "$TOOL"

# The mock br, on PATH for the duration: the three shapes its callers see in the wild.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/br" <<'MOCK'
#!/usr/bin/env bash
# mock br — mirrors the measured shapes of the real binary with --json:
#   env BR_MOCK=err-exit  -> non-zero exit with an error envelope on stdout
#   env BR_MOCK=err-zero  -> rc 0 with a .error envelope on stdout (the measured trap)
#   env BR_MOCK=ok        -> rc 0 with a payload array on stdout (happy path)
if [ "${BR_MOCK:-ok}" = "err-exit" ]; then
  printf '%s' '{"error":{"code":"BR_CRASH","message":"mock non-zero failure","retryable":false}}'
  exit 7
elif [ "${BR_MOCK:-ok}" = "err-zero" ]; then
  printf '%s' '{"error":{"code":"ISSUE_NOT_FOUND","message":"Issue not found: ac-missing","hint":"Run br list","retryable":false}}'
  exit 0
elif [ "${BR_MOCK:-ok}" = "wrapped" ]; then
  printf '%s' '{"issues":[{"id":"ac-1","title":"wrapped"}]}'
  exit 0
elif [ "${BR_MOCK:-ok}" = "bare-obj" ]; then
  printf '%s' '{"id":"ac-2","title":"bare"}'
  exit 0
elif [ "${BR_MOCK:-ok}" = "empty" ]; then
  printf '%s' '[]'
  exit 0
elif [ "${BR_MOCK:-ok}" = "blank" ]; then
  exit 0
elif [ "${BR_MOCK:-ok}" = "non-json" ]; then
  printf '%s\n' 'Error: plain text warning, not json'
  exit 0
else
  printf '%s' '[{"id":"ac-demo","title":"mock happy path","labels":["refined"]}]'
  exit 0
fi
MOCK
chmod +x "$WORK/bin/br"
PATH="$WORK/bin:$PATH" export PATH

# Happy path: the payload must pass through unchanged, so a caller's jq pipeline works.
OUT="$(BR_MOCK=ok br_call show ac-demo --json)"
RC=$?
[ "$RC" -eq 0 ] || { fail "happy path returns $RC, expected 0"; }
[ "$OUT" = '[{"id":"ac-demo","title":"mock happy path","labels":["refined"]}]' ] \
  && pass "happy path passes the payload through unchanged" \
  || fail "happy path payload changed: $OUT"

# Failure shape (a): non-zero exit -> return 2, message on stderr.
ERR_OUT="$(BR_MOCK=err-exit br_call show ac-x --json 2>"$WORK/err-a")"
RC=$?
[ "$RC" -eq 2 ] || { fail "non-zero exit returns $RC, expected 2"; }
grep -q 'mock non-zero failure' "$WORK/err-a" \
  && pass "non-zero exit: envelope message surfaced on stderr" \
  || fail "non-zero exit: message missing from stderr ($(cat "$WORK/err-a"))"
[ -z "$ERR_OUT" ] || fail "non-zero exit: stdout not silent, got $ERR_OUT"

# Failure shape (b): rc 0 with a .error envelope -> return 2, message on stderr. This is
# the exact shape that made the old `_show_json` read labels null at rc 0 and proceed.
ERR_ZERO="$(BR_MOCK=err-zero br_call show ac-missing --json 2>"$WORK/err-b")"
RC=$?
[ "$RC" -eq 2 ] || { fail "rc-0 envelope returns $RC, expected 2"; }
grep -q 'Issue not found: ac-missing' "$WORK/err-b" \
  && pass "rc-0 envelope: error message surfaced on stderr" \
  || fail "rc-0 envelope: message missing from stderr ($(cat "$WORK/err-b"))"
[ -z "$ERR_ZERO" ] || fail "rc-0 envelope: stdout not silent, got $ERR_ZERO"

# br_issues normalizes wrapped {"issues":[...]}, bare object, and array into one array.
OUT_W="$(BR_MOCK=wrapped br_issues list --json)"
[ "$?" -eq 0 ] && [ "$(printf '%s' "$OUT_W" | jq -r '.[0].id')" = "ac-1" ] \
  && pass "br_issues unwraps {issues:[...]} into array" \
  || fail "br_issues wrapped failed: $OUT_W"

OUT_B="$(BR_MOCK=bare-obj br_issues show ac-2 --json)"
[ "$?" -eq 0 ] && [ "$(printf '%s' "$OUT_B" | jq -r '.[0].id')" = "ac-2" ] \
  && pass "br_issues wraps bare object into array" \
  || fail "br_issues bare-obj failed: $OUT_B"

# br_one normalizes array-of-one and bare object into a single object; empty returns 2.
OUT_O="$(BR_MOCK=ok br_one show ac-demo --json)"
[ "$?" -eq 0 ] && [ "$(printf '%s' "$OUT_O" | jq -r '.id')" = "ac-demo" ] \
  && pass "br_one unwraps [{...}] into single object" \
  || fail "br_one array failed: $OUT_O"

OUT_E="$(BR_MOCK=empty br_one show ac-none --json 2>/dev/null)"
[ "$?" -eq 2 ] && [ -z "$OUT_E" ] \
  && pass "br_one returns 2 on empty array" \
  || fail "br_one empty should return 2, got $OUT_E"

# Failure shape (c): rc 0 with empty stdout -> return 2, silent stdout.
OUT_BLANK="$(BR_MOCK=blank br_call show ac-blank --json 2>"$WORK/err-blank")"
RC=$?
[ "$RC" -eq 2 ] && [ -z "$OUT_BLANK" ] \
  && pass "empty stdout returns 2 with silent stdout" \
  || fail "empty stdout should return 2 with silent stdout (rc=$RC out=$OUT_BLANK)"

# Failure shape (d): rc 0 with non-JSON stdout -> return 2, silent stdout.
OUT_NJ="$(BR_MOCK=non-json br_call show ac-nj --json 2>"$WORK/err-nj")"
RC=$?
[ "$RC" -eq 2 ] && [ -z "$OUT_NJ" ] \
  && pass "non-JSON stdout returns 2 with silent stdout" \
  || fail "non-JSON stdout should return 2 with silent stdout (rc=$RC out=$OUT_NJ)"

echo
if [ "$FAILURES" -eq 0 ]; then
  echo "OK: every br-call case passed ($(basename "$0"))"
  exit 0
else
  echo "FAILURES: $FAILURES — br-call behaves outside its contract ($(basename "$0"))"
  exit 1
fi