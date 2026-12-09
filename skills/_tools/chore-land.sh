#!/usr/bin/env bash
#
# chore-land.sh — single trunk-direct landing lane for scheduled/chore jobs (ac-align, ac-tidy, ac-triage).
#
# WHY: scheduled jobs used to copy-paste 7 steps of git plumbing in markdown and call raw
# `git commit -- <paths>`, bypassing `swarm-commit.sh`'s `ac-commit.lock` and drifting apart.
# This script unifies: trunk resolution -> branch guard -> ledger-sync.sh -> swarm-commit.sh
# (under ac-commit.lock) -> push.sh (under ac-push.lock) -> origin SHA verification.
#
# Usage:
#   chore-land.sh --actor <name> --message <subject> [--body <text>] [--branch <name>]
#                 [--no-ledger] [--no-push] --path <file> [--path <file> ...]
#
# Exit codes:
#   0  landed (or nothing changed to commit)
#   1  REFUSED (branch-guard, ledger-sync, swarm-commit, push, or SHA verify failed)
#   2  usage or NOT-GATED (not in a git repo, missing required flags)
#
# ASSURANCE
#   PROBE:      bash skills/_tools/chore-land.test.sh
#   SCHEDULE:   ac-align · ac-tidy · ac-triage · run-all-proofs.sh
#   MODE:       blocking
#   ON-FAILURE: closed
#
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)"
SKILLS_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
TRUNK_SH="$SCRIPT_DIR/trunk.sh"
LEDGER_SYNC="$SCRIPT_DIR/ledger-sync.sh"
SWARM_COMMIT="$SKILLS_DIR/ac-implement/scripts/swarm-commit.sh"
PUSH_SH="$SKILLS_DIR/ac-pipeline/scripts/push.sh"

usage() {
  sed -n '2,20p' "${BASH_SOURCE[0]}"
}

ACTOR=""
MESSAGE=""
BODY=""
BRANCH=""
NO_LEDGER=0
NO_PUSH=0
PATHS=()

while [ $# -gt 0 ]; do
  case "$1" in
    --actor)     ACTOR="${2:-}"; shift 2 ;;
    --message)   MESSAGE="${2:-}"; shift 2 ;;
    --body)      BODY="${2:-}"; shift 2 ;;
    --branch)    BRANCH="${2:-}"; shift 2 ;;
    --path)      PATHS+=("${2:-}"); shift 2 ;;
    --no-ledger) NO_LEDGER=1; shift ;;
    --no-push)   NO_PUSH=1; shift ;;
    -h|--help)   usage; exit 0 ;;
    *)           echo "chore-land.sh: unknown argument '$1'" >&2; exit 2 ;;
  esac
done

[ -n "$ACTOR" ]   || { echo "chore-land.sh: --actor is required" >&2; exit 2; }
[ -n "$MESSAGE" ] || { echo "chore-land.sh: --message is required" >&2; exit 2; }

ROOT=$(git rev-parse --show-toplevel 2>/dev/null) \
  || { echo "NOT-GATED: not inside a git repository" >&2; exit 2; }
cd "$ROOT" || { echo "NOT-GATED: cannot enter repo root '$ROOT'" >&2; exit 2; }

if [ -z "$BRANCH" ]; then
  if [ -f "$TRUNK_SH" ]; then
    BRANCH=$(bash "$TRUNK_SH" 2>/dev/null || true)
  fi
  [ -n "$BRANCH" ] || BRANCH="main"
fi

# 1. Branch guard — never land a scheduled chore on a feature branch or detached HEAD.
CUR_BRANCH=$(git branch --show-current 2>/dev/null || true)
if [ "$CUR_BRANCH" != "$BRANCH" ]; then
  echo "REFUSED [branch-guard]: checked out on '${CUR_BRANCH:-DETACHED}', expected '$BRANCH'; zero writes." >&2
  exit 1
fi

# 2. Ledger sync (when a beads board is present and --no-ledger not set).
LEDGER_PATH=".beads/issues.jsonl"
if [ "$NO_LEDGER" -eq 0 ] && [ -d "$ROOT/.beads" ] && [ -f "$LEDGER_SYNC" ]; then
  if ! bash "$LEDGER_SYNC" sync --branch "$BRANCH"; then
    echo "REFUSED [ledger-sync]: ledger-sync.sh sync failed" >&2
    exit 1
  fi
  if [ -f "$ROOT/$LEDGER_PATH" ] && ! git check-ignore -q "$LEDGER_PATH" 2>/dev/null; then
    _has_ledger=0
    for p in "${PATHS[@]}"; do
      [ "$p" = "$LEDGER_PATH" ] && _has_ledger=1
    done
    [ "$_has_ledger" -eq 1 ] || PATHS+=("$LEDGER_PATH")
  fi
fi

if [ "${#PATHS[@]}" -eq 0 ]; then
  echo "chore-land.sh: at least one --path is required (or a tracked .beads/issues.jsonl)" >&2
  exit 2
fi

# 3. Filter to paths that actually differ from HEAD (avoid empty-commit refusals).
CHANGED_PATHS=()
for p in "${PATHS[@]}"; do
  if [ -n "$(git status --porcelain -- "$p" 2>/dev/null)" ]; then
    CHANGED_PATHS+=("$p")
  fi
done

if [ "${#CHANGED_PATHS[@]}" -eq 0 ]; then
  echo "chore-land: nothing changed across ${#PATHS[@]} path(s) — skipping commit"
  exit 0
fi

# 4. Commit through swarm-commit.sh (holds repo-global ac-commit.lock).
SUBJECT="$MESSAGE"
case "$SUBJECT" in
  *"[no-bead]"*) ;;
  *) SUBJECT="$SUBJECT [no-bead]" ;;
esac

MSG_FILE=$(mktemp "${TMPDIR:-/tmp}/chore-land-msg.XXXXXX")
trap 'rm -f "$MSG_FILE"' EXIT
if [ -n "$BODY" ]; then
  printf '%s\n\n%s\n' "$SUBJECT" "$BODY" > "$MSG_FILE"
else
  printf '%s\n\nScheduled chore landing by %s via chore-land.sh.\n' "$SUBJECT" "$ACTOR" > "$MSG_FILE"
fi

COMMIT_ARGS=(--identity "$ACTOR" --branch "$BRANCH" --message-file "$MSG_FILE")
for p in "${CHANGED_PATHS[@]}"; do
  COMMIT_ARGS+=(--path "$p")
done

if ! bash "$SWARM_COMMIT" "${COMMIT_ARGS[@]}"; then
  echo "REFUSED [commit]: swarm-commit.sh refused the chore commit" >&2
  exit 1
fi

# 5. Push through push.sh (holds repo-global ac-push.lock) and verify origin/$BRANCH == HEAD.
if [ "$NO_PUSH" -eq 1 ]; then
  echo "chore-land: committed $(git rev-parse --short HEAD) (--no-push)"
  exit 0
fi

if ! bash "$PUSH_SH" --branch "$BRANCH"; then
  echo "REFUSED [push]: push.sh failed; local commit $(git rev-parse HEAD) is stranded" >&2
  exit 1
fi

LOCAL_SHA=$(git rev-parse HEAD 2>/dev/null || true)
REMOTE_SHA=$(git rev-parse "origin/$BRANCH" 2>/dev/null || true)
if [ -z "$LOCAL_SHA" ] || [ "$LOCAL_SHA" != "$REMOTE_SHA" ]; then
  echo "REFUSED [push-verify]: origin/$BRANCH ($REMOTE_SHA) != HEAD ($LOCAL_SHA)" >&2
  exit 1
fi

echo "chore-land: landed $LOCAL_SHA on origin/$BRANCH (${#CHANGED_PATHS[@]} path(s))"
exit 0
