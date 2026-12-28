#!/usr/bin/env bash
# scripts/mcp-local-overlay.test.sh — proves engine/sync.sh render_mcp_root()
# merges an optional machine-local overlay ($AC_MCP_LOCAL / ~/.config/agent-compounds/mcp.local.json)
# into Claude (.mcp.json), OpenCode (opencode.json) and Antigravity (mcp_config.json),
# preserves non-overridden servers, and sets mode 600 when headers are rendered.
#
# ASSURANCE
#   PROBE:    bash scripts/mcp-local-overlay.test.sh
#   SCHEDULE: scripts/run-all-proofs.sh + CI harness job
#   MODE:     blocking
#   ON-FAILURE: closed
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
SYNC="$ROOT/engine/sync.sh"

fails=0
ok()  { echo "  ok    $1"; }
bad() { echo "  FAIL  $1"; fails=$((fails + 1)); }

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/fakehome"
FIXTURE_ORG="$HOME/org"
FIXTURE_MACHINE="$WORK/machine.json"
mkdir -p "$HOME/.claude" "$HOME/.config/opencode" "$HOME/.gemini/config" "$HOME/.gemini/antigravity" \
         "$FIXTURE_ORG/infrastructure/harness-config/claude"
printf 'machine-global floor fixture\n' > "$FIXTURE_ORG/infrastructure/harness-config/claude/CLAUDE.md"
while IFS= read -r cmd; do
  for tok in $cmd; do
    case "$tok" in *=*) continue ;; *'{INFRA}'*/*) ;; *) continue ;; esac
    rel="${tok#\{INFRA\}}"
    p="$FIXTURE_ORG/infrastructure/${rel#/}"
    mkdir -p "$(dirname "$p")"
    printf '#!/bin/sh\n' > "$p"
  done
done < <(jq -r '.wiring[] | select((.scope // ["org"]) | index("machine")) | .command' "$ROOT/engine/hooks.wiring.json")
printf '{"org_root": "%s"}\n' "$FIXTURE_ORG" > "$FIXTURE_MACHINE"
export AC_MACHINE_FILE="$FIXTURE_MACHINE"

OVERLAY="$WORK/mcp.local.json"
cat > "$OVERLAY" <<'EOF'
{
  "mcp-agent-mail": {
    "url": "https://example.ts.net:8765/api/",
    "headers": {
      "Authorization": "Bearer fixture-token"
    }
  }
}
EOF

out="$(AC_MCP_LOCAL="$OVERLAY" bash "$SYNC" --root --opencode-home "$HOME/.config/opencode" 2>&1)"
rc=$?
[ "$rc" -eq 0 ] && ok "sync.sh --root exited 0" || { bad "sync.sh --root failed (rc=$rc): $out"; exit 1; }

assert_eq() {
  local label="$1" got="$2" want="$3"
  if [ "$got" = "$want" ]; then ok "$label"; else bad "$label (got='$got', want='$want')"; fi
}

assert_eq "claude url overridden" "$(jq -r '.mcpServers["mcp-agent-mail"].url' "$FIXTURE_ORG/.mcp.json")" "https://example.ts.net:8765/api/"
assert_eq "claude auth header present" "$(jq -r '.mcpServers["mcp-agent-mail"].headers.Authorization' "$FIXTURE_ORG/.mcp.json")" "Bearer fixture-token"
assert_eq "claude qmd preserved" "$(jq -r '.mcpServers.qmd.command' "$FIXTURE_ORG/.mcp.json")" "qmd"

assert_eq "opencode url overridden" "$(jq -r '.mcp["mcp-agent-mail"].url' "$HOME/.config/opencode/opencode.json")" "https://example.ts.net:8765/api/"
assert_eq "opencode auth header present" "$(jq -r '.mcp["mcp-agent-mail"].headers.Authorization' "$HOME/.config/opencode/opencode.json")" "Bearer fixture-token"

assert_eq "antigravity url overridden" "$(jq -r '.mcpServers["mcp-agent-mail"].url' "$HOME/.gemini/config/mcp_config.json")" "https://example.ts.net:8765/api/"
assert_eq "antigravity auth header present" "$(jq -r '.mcpServers["mcp-agent-mail"].headers.Authorization' "$HOME/.gemini/config/mcp_config.json")" "Bearer fixture-token"

for f in "$FIXTURE_ORG/.mcp.json" "$HOME/.config/opencode/opencode.json" "$HOME/.gemini/config/mcp_config.json"; do
  mode="$(stat -c '%a' "$f" 2>/dev/null || stat -f '%OLp' "$f")"
  assert_eq "mode 600 on $(basename "$f")" "$mode" "600"
done

[ "$fails" -eq 0 ] || exit 1
echo "PASS: mcp-local-overlay.test.sh"
