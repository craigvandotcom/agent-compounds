#!/usr/bin/env bash
# proposal-dedup.test.sh — proof harness for skills/ac-align/scripts/proposal-dedup.sh.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SCRIPT="$HERE/proposal-dedup.sh"
PASS=0; FAIL=0

ok()   { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL %s (%s)\n' "$1" "$2"; }

W=$(mktemp -d /tmp/proposal-dedup-test-XXXXXX)
trap 'rm -rf "$W"' EXIT
FIX="$W/fix"; mkdir -p "$FIX"
export FIX AC2_BR_CMD="$W/br-stub"

cat > "$AC2_BR_CMD" <<'STUB'
#!/usr/bin/env bash
[ -f "$FIX/fail" ] && exit 1
cat "$FIX/list.json"
STUB
chmod +x "$AC2_BR_CMD"

# 1. --help exits 0
out=$(bash "$SCRIPT" --help 2>&1); rc=$?
[ "$rc" -eq 0 ] && ok "--help exits 0" || fail "--help" "rc=$rc"

# 2. Missing args -> exit 2
out=$(bash "$SCRIPT" 2>&1); rc=$?
[ "$rc" -eq 2 ] && ok "missing --slug/--title exits 2" || fail "missing args" "rc=$rc"

# 3. Empty board -> CLEAR (exit 0)
echo '[]' > "$FIX/list.json"
out=$(bash "$SCRIPT" --slug weekly-2026-12 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "CLEAR" ]; then
  ok "empty board -> CLEAR (exit 0)"
else
  fail "empty board" "rc=$rc out=$out"
fi

# 4. Matching open origin:ac-align proposal -> DUPLICATE <id> (exit 1)
cat > "$FIX/list.json" <<'EOF'
[
  {"id":"app-10","status":"open","labels":["origin:ac-tidy","pipeline-proposal"],"title":"Weekly slate weekly-2026-12","description":""},
  {"id":"app-11","status":"open","labels":["origin:ac-align","human-gate","pipeline-proposal"],"title":"Promote auth + billing","description":"file: _plans/_proposals/2026-12-07/01-auth-billing.md"}
]
EOF
out=$(bash "$SCRIPT" --slug auth-billing 2>&1); rc=$?
if [ "$rc" -eq 1 ] && [ "$out" = "DUPLICATE app-11" ]; then
  ok "matching open origin:ac-align slug -> DUPLICATE app-11 (exit 1)"
else
  fail "dup slug" "rc=$rc out=$out"
fi

# 5. Non-ac-align proposal with matching slug is ignored -> CLEAR (exit 0)
out=$(bash "$SCRIPT" --slug weekly-2026-12 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "CLEAR" ]; then
  ok "origin:ac-tidy proposal is ignored -> CLEAR (exit 0)"
else
  fail "ignore tidy" "rc=$rc out=$out"
fi

# 6. Failed br read -> NOT-GATED (exit 2)
: > "$FIX/fail"
out=$(bash "$SCRIPT" --slug auth-billing 2>&1); rc=$?
rm -f "$FIX/fail"
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q "NOT-GATED"; then
  ok "failed br read -> NOT-GATED (exit 2)"
else
  fail "br fail" "rc=$rc out=$out"
fi

printf 'proposal-dedup.test: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
