#!/usr/bin/env bash
# ledger-sync.test.sh — proof harness for skills/_tools/ledger-sync.sh.
# Covers: semantic JSONL merge (ours-only, theirs-only, newer-wins, comment union without
# duplicates, non-empty description preservation, malformed JSONL / duplicate ID -> exit 2),
# locked sync with upstream merge + re-import, and busy ac-ledger.lock timeout.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SCRIPT="$HERE/ledger-sync.sh"
PASS=0; FAIL=0

ok()   { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL %s (%s)\n' "$1" "$2"; }

W=$(mktemp -d /tmp/ledger-sync-test-XXXXXX)
trap 'rm -rf "$W"' EXIT

# 1. --help exits 0
out=$(bash "$SCRIPT" --help 2>&1); rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q "ledger-sync.sh"; then
  ok "--help exits 0"
else
  fail "--help" "rc=$rc out=$out"
fi

# 2. Semantic merge: ours-only, theirs-only, shared newer-wins + comment union + non-empty desc
cat > "$W/ours.jsonl" <<'EOF'
{"id":"bd-1","title":"Ours newer","description":"ours desc","status":"in_progress","updated_at":"2026-12-06T12:00:00Z","comments":[{"id":"c1","created_at":"2026-12-06T10:00:00Z","text":"shared"},{"id":"c2","created_at":"2026-12-06T11:00:00Z","text":"ours comment"}]}
{"id":"bd-2","title":"Theirs newer","description":"kept desc","status":"open","updated_at":"2026-12-06T10:00:00Z","comments":[{"id":"c3","created_at":"2026-12-06T09:00:00Z","text":"ours note"}]}
{"id":"bd-ours","title":"Only ours","description":"only ours","status":"open","updated_at":"2026-12-06T12:00:00Z"}
EOF

cat > "$W/theirs.jsonl" <<'EOF'
{"id":"bd-1","title":"Theirs older","description":"theirs desc","status":"open","updated_at":"2026-12-06T11:00:00Z","comments":[{"id":"c1","created_at":"2026-12-06T10:00:00Z","text":"shared"},{"id":"c4","created_at":"2026-12-06T10:30:00Z","text":"theirs comment"}]}
{"id":"bd-2","title":"Theirs newer","description":"","status":"closed","updated_at":"2026-12-06T13:00:00Z","comments":[{"id":"c5","created_at":"2026-12-06T12:30:00Z","text":"theirs close"}]}
{"id":"bd-theirs","title":"Only theirs","description":"only theirs","status":"open","updated_at":"2026-12-06T12:00:00Z"}
EOF

out=$(bash "$SCRIPT" merge "$W/ours.jsonl" "$W/theirs.jsonl" "$W/merged.jsonl" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q "merged 4 ids"; then
  ok "merge combines 4 unique ids cleanly"
else
  fail "merge 4 ids" "rc=$rc out=$out"
fi

# Verify merged content semantically
if python3 - "$W/merged.jsonl" <<'PY'
import json, sys
recs = {}
with open(sys.argv[1]) as fh:
    for line in fh:
        r = json.loads(line)
        assert r["id"] not in recs, f"dup {r['id']}"
        recs[r["id"]] = r
assert set(recs) == {"bd-1", "bd-2", "bd-ours", "bd-theirs"}
# bd-1: ours newer wins, comments unioned (c1, c4, c2)
assert recs["bd-1"]["status"] == "in_progress"
assert [c["id"] for c in recs["bd-1"]["comments"]] == ["c1", "c4", "c2"]
# bd-2: theirs newer wins status=closed, preserves non-empty description from ours, unions comments (c3, c5)
assert recs["bd-2"]["status"] == "closed"
assert recs["bd-2"]["description"] == "kept desc"
assert [c["id"] for c in recs["bd-2"]["comments"]] == ["c3", "c5"]
PY
then
  ok "merge preserves newer status, unions comments losslessly, keeps non-empty description"
else
  fail "merge semantics" "python assertion failed"
fi

# 3. Duplicate ID in input -> exit 2 NOT-GATED
cat > "$W/dup.jsonl" <<'EOF'
{"id":"bd-dup","title":"one"}
{"id":"bd-dup","title":"two"}
EOF
out=$(bash "$SCRIPT" merge "$W/dup.jsonl" "$W/theirs.jsonl" "$W/out-dup.jsonl" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q "duplicate bead id"; then
  ok "duplicate id in input -> exit 2 NOT-GATED"
else
  fail "dup id" "rc=$rc out=$out"
fi

# 4. Malformed JSON in input -> exit 2 NOT-GATED
printf '{not-json\n' > "$W/bad.jsonl"
out=$(bash "$SCRIPT" merge "$W/bad.jsonl" "$W/theirs.jsonl" "$W/out-bad.jsonl" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q "invalid JSON"; then
  ok "malformed JSONL -> exit 2 NOT-GATED"
else
  fail "malformed json" "rc=$rc out=$out"
fi

# 5. sync mode with upstream origin/main:.beads/issues.jsonl + stub br
BARE="$W/repo.git"
REPO="$W/repo"
git init -q --bare "$BARE"
git clone -q "$BARE" "$REPO"
git -C "$REPO" config user.email t@t.local
git -C "$REPO" config user.name t
git -C "$REPO" checkout -q -b main
mkdir -p "$REPO/.beads"
printf '{"id":"bd-up","title":"upstream","updated_at":"2026-12-06T12:00:00Z"}\n' > "$REPO/.beads/issues.jsonl"
git -C "$REPO" add .beads/issues.jsonl
git -C "$REPO" commit -qm "upstream ledger"
git -C "$REPO" push -q -u origin main

# Local uncommitted DB flush has bd-local only (simulating diverged local flush)
STUB_BR="$W/br-stub"
LOG="$W/br.log"
cat > "$STUB_BR" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$LOG"
if [ "\$1" = "sync" ] && [ "\$2" = "--flush-only" ]; then
  printf '{"id":"bd-local","title":"local","updated_at":"2026-12-06T12:05:00Z"}\n' > "$REPO/.beads/issues.jsonl"
  exit 0
fi
if [ "\$1" = "sync" ] && [ "\$2" = "--import-only" ]; then
  exit 0
fi
exit 1
EOF
chmod +x "$STUB_BR"

out=$(cd "$REPO" && AC2_BR_CMD="$STUB_BR" bash "$SCRIPT" sync --branch main 2>&1); rc=$?
if [ "$rc" -eq 0 ] \
   && grep -q '"id":"bd-up"' "$REPO/.beads/issues.jsonl" \
   && grep -q '"id":"bd-local"' "$REPO/.beads/issues.jsonl" \
   && grep -q '^sync --import-only$' "$LOG"; then
  ok "sync merges local flush with upstream origin/main and re-imports merged superset"
else
  fail "sync merge" "rc=$rc out=$out log=$(cat "$LOG" 2>/dev/null)"
fi

# 6. Busy ac-ledger.lock exits 2 NOT-GATED
if command -v flock >/dev/null 2>&1; then
  cdir=$(git -C "$REPO" rev-parse --git-common-dir)
  case "$cdir" in /*) ;; *) cdir="$REPO/$cdir" ;; esac
  ( flock -x 9; sleep 4 ) 9>"$cdir/ac-ledger.lock" &
  lpid=$!
  sleep 0.2
  out=$(cd "$REPO" && AC2_BR_CMD="$STUB_BR" AC2_LEDGER_TIMEOUT=1 bash "$SCRIPT" sync --branch main 2>&1); rc=$?
  kill "$lpid" 2>/dev/null || true; wait "$lpid" 2>/dev/null || true
  if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q "ledger lock busy"; then
    ok "busy ac-ledger.lock exits 2 NOT-GATED"
  else
    fail "busy lock" "rc=$rc out=$out"
  fi
fi

printf 'ledger-sync.test: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
