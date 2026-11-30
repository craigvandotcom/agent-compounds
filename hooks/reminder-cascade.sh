#!/usr/bin/env bash
# ASSURANCE-ROLE: advisory-hook
# CALLER: engine/hooks.wiring.json `pre-prompt-reminder` (UserPromptSubmit, via defer-to-project.sh)
# reminder-cascade.sh — one per-prompt reminder, assembled from layer files.
#
# Walks from $HOME down to the session folder (CLAUDE_PROJECT_DIR, else $PWD). At each level,
# $HOME included, it reads <dir>/.agents/reminder.md. Every file found is emitted outermost
# first inside ONE <reminder> block, each layer headed by `# <label>`: `machine` for $HOME,
# the directory's basename otherwise. A level with no file (or an empty one) is skipped; a file
# reached twice (same realpath) is emitted once; no file at all prints nothing. A session
# outside $HOME gets only the $HOME layer. Symlinked layer files are read through the link.
# This script carries no reminder text of its own — the layers do. Format: hooks/reminder.example.md.
# Advisory and fail-open: always exits 0.
#   PROBE: bash hooks/reminder-cascade.test.sh
set -u

phys() { (cd -- "$1" 2>/dev/null && pwd -P); }

main() {
  local home sess proj dir rel part f rp label body seen out="" dirs=() parts=()
  home="$(phys "${HOME:-}")" || return 0
  [ -n "$home" ] || return 0
  proj="${CLAUDE_PROJECT_DIR:-$PWD}"
  sess="$(phys "$proj")" || sess=""

  dirs=("$home")
  case "$sess" in
    "$home"/*)
      rel="${sess#"$home"/}"
      dir="$home"
      IFS=/ read -r -a parts <<<"$rel"
      for part in "${parts[@]}"; do
        [ -n "$part" ] || continue
        dir="${dir%/}/$part"
        dirs+=("$dir")
      done
      ;;
  esac

  seen=$'\n'
  for dir in "${dirs[@]}"; do
    f="$dir/.agents/reminder.md"
    [ -f "$f" ] && [ -r "$f" ] || continue
    rp="$(realpath "$f" 2>/dev/null || printf '%s' "$f")"
    case "$seen" in *$'\n'"$rp"$'\n'*) continue ;; esac
    seen+="$rp"$'\n'
    body="$(cat -- "$f" 2>/dev/null)"
    [ -n "${body//[[:space:]]/}" ] || continue
    if [ "$dir" = "$home" ]; then label="machine"; else label="${dir##*/}"; fi
    out+="# $label"$'\n'"$body"$'\n'
  done

  [ -n "$out" ] && printf '<reminder>\n%s</reminder>\n' "$out"
  return 0
}

main 2>/dev/null
exit 0
