#!/usr/bin/env bash
# swarm-commit.sh — compatibility shim for `ac commit` (repo-global commit lane;
# lock lives in `git rev-parse --git-common-dir` as `ac-swarm-commit.lock`).
#
# ASSURANCE (skills/ac-pipeline/references/assurance-declarations.md § The four fields):
#   PROBE:      skills/ac-implement/scripts/swarm-commit.test.sh — RED/GREEN over every
#               refusal rule, the lock, the scoping, the lint-staged repair and the
#               non-worker second-process case
#   SCHEDULE:   on every commit taken through the lane; and on every CI run via
#               scripts/run-all-proofs.sh (registry-lint `proofs` job)
#   MODE:       blocking
#   ON-FAILURE: closed — a refusal exits non-zero BEFORE the commit. Silence is never
#               success here: every refusal names the rule it broke.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
exec python3 "$SCRIPT_DIR/../../_tools/ac" commit "$@"
