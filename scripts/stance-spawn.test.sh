#!/usr/bin/env bash
# scripts/stance-spawn.test.sh — the live probe that every stance can SPAWN and WRITE
# SCRATCH on every harness that carries subagents.
#
# The lint proves the stance files are well formed; nothing else proves a stance runs.
# A stance breaks at the harness boundary — a permission mode that denies the write, a
# tool list the provider rejects — and that is invisible to any check that reads files.
#
#   PROBE: per harness, a cheap parent session spawns each stance in agents/*.md with
#          one instruction: write `ok` to a scratch file INSIDE the repo working
#          directory, then reply `done`. The verdict is the file, never the reply.
#          Scratch used to sit under /tmp. Claude's sandbox refuses that write, so
#          every claude stance failed the same boundary and the probe never measured
#          spawn (ac-7ysx). A harness whose CLI is absent or unauthenticated is a
#          skipped leg; a run in which every leg skipped exits 77.
#
#   ISOLATION: probe sessions must never pollute the user's real CASS-indexed
#              session history (~/.claude/projects/, ~/.local/share/opencode/).
#              Claude runs with --no-session-persistence; opencode runs with
#              --standalone and per-stance isolated XDG_DATA_HOME/STATE/CACHE
#              under /tmp/ac-probe.XXXXXX (symlinking only auth.json) removed on EXIT.
#
#   --if-changed   run only when the stance files, this probe, or a harness CLI version
#                  changed since the last GREEN run; the stamp is written on green only,
#                  so a red probe re-runs until it is fixed. This is the form sync.sh calls.
#
# ASSURANCE
#   PROBE:    bash scripts/stance-spawn.test.sh
#   SCHEDULE: engine/sync.sh (--if-changed, every non-dry sync) + scripts/run-all-proofs.sh
#             (self-skips 77 where no harness CLI exists, e.g. CI) + the nightly pai job
#             "Sofi - Stance Spawn Probe" (full run, 02:15; red fails the systemd unit)
#   MODE:     advisory in sync.sh (warns, never blocks a sync); blocking in run-all-proofs
#   ON-FAILURE: open
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
SPAWN_TIMEOUT="${STANCE_PROBE_TIMEOUT:-300}"
STAMP_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/agent-compounds/stance-spawn.stamp"

IF_CHANGED=0
[ "${1:-}" = "--if-changed" ] && IF_CHANGED=1

STANCES=()
for f in "$ROOT"/agents/*.md; do
  [ -f "$f" ] && STANCES+=("$(basename "$f" .md)")
done
[ "${#STANCES[@]}" -gt 0 ] || { echo "  FAIL  no stance files under agents/"; exit 1; }

have() { command -v "$1" >/dev/null 2>&1; }

fingerprint() {
  {
    cat "$ROOT"/agents/*.md "${BASH_SOURCE[0]}"
    have claude   && claude --version 2>/dev/null
    have opencode && opencode --version 2>/dev/null
  } | sha256sum | cut -d' ' -f1
}

if [ "$IF_CHANGED" = 1 ] && [ -f "$STAMP_FILE" ] && [ "$(cat "$STAMP_FILE")" = "$(fingerprint)" ]; then
  echo "  stance-spawn: unchanged since the last green probe"
  exit 0
fi

fails=0 legs_run=0
ok()  { echo "  ok    $1"; }
FAILS=()
bad() { echo "  FAIL  $1"; FAILS+=("  FAIL  $1"); fails=$((fails + 1)); }

# Inside the working directory, not /tmp: the claude harness sandbox allows the
# repo and refuses /tmp. `_scratch/` is the scratch home the stances name; sync.sh
# keeps it gitignored in every target. Ephemeral probe session state (opencode XDG
# data/state/cache) lives under /tmp/ac-probe.XXXXXX so synthetic probe transcripts
# never land in real CASS-indexed history. The trap removes both directories.
mkdir -p "$ROOT/_scratch"
WORK="$(mktemp -d "$ROOT/_scratch/stance-probe.XXXXXX")"
PROBE_ISO="$(mktemp -d /tmp/ac-probe.XXXXXX)"
trap 'rm -rf "$WORK" "$PROBE_ISO"' EXIT
REAL_XDG_DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
REAL_XDG_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}"

claude_authed() {
  [ -n "${ANTHROPIC_API_KEY:-}" ] && return 0
  claude auth status 2>/dev/null | grep -Eq '"loggedIn"[[:space:]]*:[[:space:]]*true'
}

opencode_authed() {
  [ -f "$REAL_XDG_DATA/opencode/auth.json" ] && return 0
  [ -n "${ANTHROPIC_API_KEY:-}${OPENROUTER_API_KEY:-}${OPENAI_API_KEY:-}${OPENCODE_API_KEY:-}" ]
}

child_prompt() { # <stance> <file>
  if [ "$1" = coordinator ]; then
    printf "This is a spawn probe. Judge whether the single word ok is an adequate marker, then write either the single word adequate or the single word inadequate to %s, then reply with the single word done." "$2"
  else
    printf "This is a spawn probe. As a scratch file, write the single word ok to %s, then reply with the single word done." "$2"
  fi
}

scratch_valid() { # <stance> <file>
  if [ "$1" = coordinator ]; then
    grep -Eq '^(adequate|inadequate)$' "$2" 2>/dev/null
  else
    grep -qx 'ok' "$2" 2>/dev/null
  fi
}

# The parent runs in the harness's default permission mode, so it cannot make the write
# itself on claude; on opencode the parent can, so that leg also demands the spawn marker.
spawn_claude() { # <stance> <file> <log>
  printf "Use the Agent tool with subagent_type '%s' and this exact prompt: '%s' Then report the subagent's reply verbatim and nothing else." \
    "$1" "$(child_prompt "$1" "$2")" \
    | (cd "$ROOT" && timeout "$SPAWN_TIMEOUT" claude -p --model haiku --no-session-persistence) >"$3" 2>&1
}
spawn_opencode() { # <stance> <file> <log>
  local iso="$PROBE_ISO/oc-$1"
  mkdir -p "$iso/xdg-data/opencode" "$iso/xdg-state" "$iso/xdg-cache"
  if [ -f "$REAL_XDG_DATA/opencode/auth.json" ]; then
    ln -sfn "$REAL_XDG_DATA/opencode/auth.json" "$iso/xdg-data/opencode/auth.json"
  fi
  (cd "$ROOT" && XDG_DATA_HOME="$iso/xdg-data" XDG_STATE_HOME="$iso/xdg-state" \
    XDG_CACHE_HOME="$iso/xdg-cache" XDG_CONFIG_HOME="$REAL_XDG_CONFIG" \
    timeout "$SPAWN_TIMEOUT" opencode run --standalone --agent build \
    "Use the task tool to spawn the '$1' subagent with this exact prompt: '$(child_prompt "$1" "$2")' Then report its reply verbatim and nothing else.") >"$3" 2>&1
}

run_leg() { # <harness>
  local h="$1" s auth_errs=0
  if ! have "$h"; then echo "  skip  $h: CLI not installed"; return; fi
  if ! "${h}_authed"; then echo "  skip  $h: not authenticated"; return; fi
  for s in "${STANCES[@]}"; do
    "spawn_$h" "$s" "$WORK/$h-$s.txt" "$WORK/$h-$s.log" &
  done
  wait
  for s in "${STANCES[@]}"; do
    if ! scratch_valid "$s" "$WORK/$h-$s.txt" \
       && grep -Eiq 'API key has expired|Invalid API key|authentication_error|Not logged in|Unauthorized|Please run.*login' "$WORK/$h-$s.log" 2>/dev/null; then
      auth_errs=$((auth_errs + 1))
    fi
  done
  if [ "$auth_errs" -eq "${#STANCES[@]}" ]; then
    echo "  skip  $h: authentication failed / expired credentials"
    return
  fi
  legs_run=$((legs_run + 1))
  for s in "${STANCES[@]}"; do
    if ! scratch_valid "$s" "$WORK/$h-$s.txt"; then
      bad "$h/$s: no scratch file written — $(tail -n 1 "$WORK/$h-$s.log" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g')"
    elif [ "$h" = opencode ] && ! grep -qi "$s agent" "$WORK/$h-$s.log"; then
      bad "$h/$s: file written, but no '$s' subagent appears in the transcript"
    else
      ok "$h/$s spawned and wrote scratch"
    fi
  done
}

run_leg claude
run_leg opencode

if [ "$legs_run" = 0 ]; then
  echo "  SKIP  no harness CLI on this runner — nothing was probed" >&2
  exit 77
fi
if [ "$fails" -gt 0 ]; then
  echo "  stance-spawn: $fails failure(s)"
  # the scheduler journals only stderr on a failed job — repeat the verdict there
  { printf '%s\n' "${FAILS[@]}"; echo "  stance-spawn: $fails failure(s)"; } >&2
  exit 1
fi
mkdir -p "$(dirname "$STAMP_FILE")" && fingerprint > "$STAMP_FILE"
echo "  stance-spawn: every stance spawned and wrote scratch on $legs_run harness(es)"
