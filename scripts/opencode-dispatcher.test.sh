#!/usr/bin/env bash
# scripts/opencode-dispatcher.test.sh — the probe for the opencode dispatcher render
# and its fail-closed wiring load (ac-heyt.12, decision D-1).
#
# opencode observation (ac-heyt.12, A2, 2026-09-10, worker PinkBay): renamed the live
# ~/.config/opencode/ac-hooks.wiring.json and ran one bash tool call in a RUNNING
# opencode session. The call succeeded and the session's hooks kept working — the
# dispatcher caches the wiring at plugin LOAD, so a mid-session rename is invisible to
# the running session. The fail-closed BLOCK therefore engages at SESSION START, not
# mid-flight: a fresh session with an absent/corrupt wiring gets `ac-hooks: wiring
# unreadable at <path> — run harness-sync.sh` on every dispatched tool call, which the
# node driver below proves against the rendered plugin directly. Whether opencode
# surfaces the thrown BLOCK message to the model in a fresh session is the pending
# follow-up (a fresh-session live check); the render-time assert on every sync is the
# standing sensor meanwhile.
#
#   PROBE: render the opencode dispatcher + wiring into a TEMP home via
#          `harness-sync.sh --root --opencode-home <dir>`, then drive the rendered
#          plugins/ac-hooks.js with node against a PRESENT, an ABSENT and a CORRUPT
#          wiring file. The absent and corrupt states must BLOCK every dispatched tool
#          call with the `ac-hooks: wiring unreadable at` message; the present state
#          must not block. No real opencode home is ever touched.
#
# ASSURANCE
#   PROBE:    bash scripts/opencode-dispatcher.test.sh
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
# sync.sh writes under $HOME (hooks, the ~/.claude/CLAUDE.md floor link): run it against a
# scratch home, never the real one — a link into this suite's deleted fixture would dangle.
export DCG_UNDER_TEST="${DCG_UNDER_TEST:-$HOME/.local/bin/dcg}"  # the dcg gate runs for real; keep resolving the real binary
export MISE_DATA_DIR="${MISE_DATA_DIR:-$HOME/.local/share/mise}"
export MISE_CONFIG_DIR="${MISE_CONFIG_DIR:-$HOME/.config/mise}"
export HOME="$WORK/fakehome"
mkdir -p "$HOME/.claude"
HOME_DIR="$WORK/home"
DRIVER="$WORK/drive.mjs"

[ -f "$SYNC" ] || { echo "HARNESS FAIL: missing $SYNC"; exit 1; }
command -v node >/dev/null 2>&1 || { echo "HARNESS FAIL: node not on PATH — the dispatcher cannot be driven"; exit 77; }
# ac-vlje.5 + Deliverable 10: the installer reads its machine facts from
# engine/machine.sh and requires the settings file (exit 4 when absent) — CI has
# none, so the reader is pointed at a FIXTURE machine.json whose org_root is a
# fixture org tree this suite builds: a floor file (floor_body fails the sync when
# it is missing) and every {INFRA} path the manifest's machine-scope opencode
# wiring spells, as empty executables. Derived from the manifest, never spelled:
# a new {INFRA} entry brings its own fixture. The render assert checks existence;
# the gate driven below reads the wiring JSON and never runs the scripts.
FIXTURE_ORG="$HOME/org"
FIXTURE_MACHINE="$WORK/machine.json"
mkdir -p "$FIXTURE_ORG/infrastructure/harness-config/claude"
printf 'machine-global floor fixture\n' > "$FIXTURE_ORG/infrastructure/harness-config/claude/CLAUDE.md"
while IFS= read -r cmd; do
  for tok in $cmd; do
    case "$tok" in *=*) continue ;; *'{INFRA}'*/*) ;; *) continue ;; esac
    rel="${tok#\{INFRA\}}"
    p="$FIXTURE_ORG/infrastructure/${rel#/}"
    mkdir -p "$(dirname "$p")"
    printf '#!/bin/sh\n' > "$p"
  done
done < <(jq -r '.wiring[]
  | select((.harnesses | index("opencode")) and ((.scope // ["org"]) | index("machine")))
  | .command' "$ROOT/engine/hooks.wiring.json")
printf '{"org_root": "%s"}\n' "$FIXTURE_ORG" > "$FIXTURE_MACHINE"
export AC_MACHINE_FILE="$FIXTURE_MACHINE"

cat > "$DRIVER" <<'EOF'
// Drive the rendered plugin's tool-call gate for one wiring state; print RESULT.
const mod = await import(process.argv[2])
if (!mod.default || mod.default.id !== "ac-hooks" || typeof mod.default.setup !== "function") {
  console.log("RESULT: BAD-EXPORT")
  process.exit(1)
}
let beforeHook = null
await mod.default.setup({
  location: { directory: process.cwd() },
  session: {
    get: async () => ({}),
    hook: async () => {},
  },
  tool: {
    hook: async (name, fn) => {
      if (name === "execute.before") beforeHook = fn
    },
  },
})
try {
  await beforeHook({ tool: "shell", sessionID: "t1", input: {} })
  console.log("RESULT: no-block")
} catch (e) {
  console.log("RESULT: BLOCKED: " + e.message)
}
EOF

# Render into the temp home (the real opencode home is never touched). The home dir
# must exist first — harness-sync skips a missing opencode home by design. The exit
# is CONSUMED (deliverable 10): a failed render is this suite's failure, named loud.
mkdir -p "$HOME_DIR"
if ! out="$(bash "$SYNC" --root --opencode-home "$HOME_DIR" 2>&1)"; then
  bad "sync --root render failed:"; printf '%s\n' "$out" | tail -10
  echo "FAILURES: $fails"; exit 1
fi
[ -f "$HOME_DIR/ac-hooks.wiring.json" ] || { echo "HARNESS FAIL: render produced no wiring"; exit 1; }
[ -f "$HOME_DIR/plugins/ac-hooks.js" ] || { echo "HARNESS FAIL: render produced no dispatcher"; exit 1; }

DRIVE="node $DRIVER file://$HOME_DIR/plugins/ac-hooks.js"

# PRESENT: hooks wired -> a plain bash call must NOT be blocked.
OUT="$($DRIVE 2>&1 | grep -E '^RESULT' || true)"
case "$OUT" in
  *no-block*) ok "present wiring: plain tool call passes (no block)" ;;
  *) bad "present wiring: expected no-block, got: $OUT" ;;
esac

# ABSENT: the wiring vanishes -> every dispatched call BLOCKS with the repair message.
rm "$HOME_DIR/ac-hooks.wiring.json"
OUT="$($DRIVE 2>&1 | grep -E '^RESULT' || true)"
case "$OUT" in
  *"BLOCKED: ac-hooks: wiring unreadable at"*) ok "absent wiring: tool call blocked with the unreadable message" ;;
  *) bad "absent wiring: expected BLOCKED message, got: $OUT" ;;
esac

# CORRUPT: unparseable wiring -> same fail-closed block.
printf 'not json{{{\n' > "$HOME_DIR/ac-hooks.wiring.json"
OUT="$($DRIVE 2>&1 | grep -E '^RESULT' || true)"
case "$OUT" in
  *"BLOCKED: ac-hooks: wiring unreadable at"*) ok "corrupt wiring: tool call blocked with the unreadable message" ;;
  *) bad "corrupt wiring: expected BLOCKED message, got: $OUT" ;;
esac

# GUARD: a fixture org outside $HOME aimed at a home must be refused, not linked
# (a link into a deleted fixture dangles). Dry-run, scratch home: nothing is written.
GUARD_ORG="$WORK/guard-org"; GUARD_HOME="$WORK/guard-home"
cp -r "$FIXTURE_ORG" "$GUARD_ORG"; mkdir -p "$GUARD_HOME/.claude" "$WORK/guard-oc"
printf '{"org_root": "%s"}\n' "$GUARD_ORG" > "$WORK/guard-machine.json"
if OUT="$(HOME="$GUARD_HOME" AC_MACHINE_FILE="$WORK/guard-machine.json" bash "$SYNC" --root --check --opencode-home "$WORK/guard-oc" 2>&1)"; then
  bad "home-link guard: sync accepted an org outside \$HOME"
else
  case "$OUT" in
    *"refusing to link"*) ok "home-link guard: org outside \$HOME refused loudly" ;;
    *) bad "home-link guard: failed without the refusal message: $(printf '%s' "$OUT" | tail -2)" ;;
  esac
fi

echo
if [ "$fails" -eq 0 ]; then
  echo "OK: every opencode-dispatcher case passed ($(basename "$0"))"
  exit 0
else
  echo "FAILURES: $fails — the dispatcher behaves outside its contract ($(basename "$0"))"
  exit 1
fi