#!/usr/bin/env bash
#
# proposal-dedup.sh — deterministic dedup check for ac-align `pipeline-proposal` beads.
#
# WHY: weekly-align used to rely on LLM prose to skip duplicate proposals. This script reads
# open `pipeline-proposal` beads through `br_call` and checks whether an open `origin:ac-align`
# proposal already covers the target slug or title.
#
# Usage:
#   proposal-dedup.sh --slug <slug> [--title <title>]
#
# Exit codes:
#   0  CLEAR — no open ac-align pipeline-proposal matches
#   1  DUPLICATE <id> — an open proposal already covers this slate
#   2  usage or NOT-GATED (br read failed)
#
# ASSURANCE
#   PROBE:      bash skills/ac-align/scripts/proposal-dedup.test.sh
#   SCHEDULE:   ac-align weekly-align.md § 2-4 · run-all-proofs.sh
#   MODE:       blocking
#   ON-FAILURE: closed
#
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)"
TOOLS_DIR="$(cd "$SCRIPT_DIR/../../_tools" && pwd -P)"
. "$TOOLS_DIR/br-call.sh"
export RUST_LOG=error

SLUG=""
TITLE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --slug)  SLUG="${2:-}"; shift 2 ;;
    --title) TITLE="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,20p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "proposal-dedup.sh: unknown argument '$1'" >&2; exit 2 ;;
  esac
done

if [ -z "$SLUG" ] && [ -z "$TITLE" ]; then
  echo "proposal-dedup.sh: --slug or --title is required" >&2
  exit 2
fi

raw=$(br_call list --status open --label pipeline-proposal --json --limit 0) \
  || { echo "NOT-GATED: br list --label pipeline-proposal failed" >&2; exit 2; }

match=$(printf '%s' "$raw" | SLUG="$SLUG" TITLE="$TITLE" python3 -c '
import json, os, sys

data = json.load(sys.stdin)
issues = data.get("issues", []) if isinstance(data, dict) else data
slug = (os.environ.get("SLUG") or "").strip().lower()
title = (os.environ.get("TITLE") or "").strip().lower()

for r in issues:
    if (r.get("status") or "").lower() == "closed":
        continue
    labels = set(r.get("labels") or [])
    if "origin:ac-align" not in labels:
        continue
    blob = ((r.get("title") or "") + "\n" + (r.get("description") or "")).lower()
    if (slug and slug in blob) or (title and title in (r.get("title") or "").lower()):
        print(r.get("id") or "")
        sys.exit(0)
') || { echo "NOT-GATED: failed to parse proposal list" >&2; exit 2; }

if [ -n "$match" ]; then
  echo "DUPLICATE $match"
  exit 1
fi
echo "CLEAR"
exit 0
