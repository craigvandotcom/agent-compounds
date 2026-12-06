#!/usr/bin/env bash
#
# build-slot.sh — real repo-global local build/test mutex (`$COMMON_DIR/ac-build*.lock`).
#
# WHY: Agent Mail's build slots are advisory (always-grant). Two concurrent sessions in the
# same repo running `next build`, `cargo test`, or `tsc` at once corrupt shared build caches
# (`.next/`, `target/`, `dist/`). This script wraps any build/test command in an OS-level
# `flock` scoped to the git common dir so concurrent sessions and worktrees serialize cleanly.
#
# Usage:
#   build-slot.sh [--slot <name>] [--timeout <sec>] -- <cmd> [args...]
#
# Options:
#   --slot <name>     slot name (default: default -> ac-build.lock; named -> ac-build-<name>.lock)
#   --timeout <sec>   seconds to wait for the lock (default: AC2_BUILD_SLOT_TIMEOUT or 300)
#
# Exit codes:
#   <cmd exit code>   command ran under the lock
#   1                 REFUSED [build-slot-busy] — lock timeout expired
#   2                 usage or NOT-GATED (not in a git repo, invalid slot name, missing cmd)
#
# ASSURANCE
#   PROBE:      bash skills/_tools/build-slot.test.sh
#   SCHEDULE:   run-all-proofs.sh · concurrent build/test lanes
#   MODE:       blocking
#   ON-FAILURE: closed
#
set -uo pipefail

usage() {
  sed -n '2,23p' "${BASH_SOURCE[0]}"
}

SLOT="default"
TIMEOUT="${AC2_BUILD_SLOT_TIMEOUT:-300}"

while [ $# -gt 0 ]; do
  case "$1" in
    --slot)    SLOT="${2:-}"; shift 2 ;;
    --timeout) TIMEOUT="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    --)        shift; break ;;
    -*)        echo "build-slot.sh: unknown option '$1' (use -- before command)" >&2; exit 2 ;;
    *)         break ;;
  esac
done

if [ $# -eq 0 ]; then
  echo "build-slot.sh: missing command (usage: build-slot.sh [--slot NAME] [--timeout SEC] -- <cmd...>)" >&2
  exit 2
fi

case "$SLOT" in
  ''|*[!a-zA-Z0-9._-]*)
    echo "build-slot.sh: invalid slot name '$SLOT' (allowed: [a-zA-Z0-9._-])" >&2
    exit 2 ;;
esac

case "$TIMEOUT" in
  ''|*[!0-9]*)
    echo "build-slot.sh: invalid timeout '$TIMEOUT' (must be non-negative integer seconds)" >&2
    exit 2 ;;
esac

COMMON_DIR=$(git rev-parse --git-common-dir 2>/dev/null) \
  || { echo "NOT-GATED: not inside a git repository" >&2; exit 2; }
case "$COMMON_DIR" in /*) ;; *) COMMON_DIR="$(cd "$COMMON_DIR" && pwd)" ;; esac

if [ "$SLOT" = "default" ]; then
  LOCK_FILE="$COMMON_DIR/ac-build.lock"
else
  LOCK_FILE="$COMMON_DIR/ac-build-${SLOT}.lock"
fi

# Re-entry guard scoped to this exact lockfile (nested call inside an already-locked build).
if [ "${_AC2_BUILD_SLOT_LOCKED:-}" = "$LOCK_FILE" ] || ! command -v flock >/dev/null 2>&1; then
  "$@"
  exit $?
fi

_AC2_BUILD_SLOT_LOCKED="$LOCK_FILE" flock -w "$TIMEOUT" -E 4 "$LOCK_FILE" "$@"
rc=$?
if [ "$rc" -eq 4 ]; then
  echo "REFUSED [build-slot-busy]: slot '$SLOT' ($LOCK_FILE) held for ${TIMEOUT}s by another session. NEXT: fix-forward — wait for the active build to finish and re-run." >&2
  exit 1
fi
exit "$rc"
