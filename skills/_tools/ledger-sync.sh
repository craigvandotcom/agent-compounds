#!/usr/bin/env bash
#
# ledger-sync.sh — locked, semantic JSONL ledger sync for `.beads/issues.jsonl`.
#
# WHY: concurrent sessions flushing or merging `.beads/issues.jsonl` hit two failure modes:
#   1. git line-merge duplicates bead IDs across concurrent commits;
#   2. `br sync --merge` has dropped descriptions, labels, and comments from concurrent runs.
# This script provides one repo-global locked primitive (`$COMMON_DIR/ac-ledger.lock`) and
# a deterministic semantic JSONL merger keyed by bead `id` (newer `updated_at` wins, with
# lossless comment union and non-empty description preservation). Never pushes.
#
# Usage:
#   ledger-sync.sh merge <ours.jsonl> <theirs.jsonl> <out.jsonl>
#   ledger-sync.sh sync [--remote <remote>] [--branch <branch>]
#
# Exit codes:
#   0  merged / synced cleanly
#   1  REFUSED — br sync or git read failed
#   2  usage, or NOT-GATED (malformed JSONL, duplicate id in input, or lock timeout)
#
# ASSURANCE
#   PROBE:      bash skills/_tools/ledger-sync.test.sh
#   SCHEDULE:   run-all-proofs.sh · coordinator / session ledger flush
#   MODE:       blocking
#   ON-FAILURE: closed
#
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ORIG_ARGS=("$@")

usage() {
  sed -n '2,22p' "${BASH_SOURCE[0]}"
}

mode_merge() {
  if [ $# -ne 3 ]; then
    echo "ledger-sync.sh: merge requires <ours.jsonl> <theirs.jsonl> <out.jsonl>" >&2
    exit 2
  fi
  local ours="$1" theirs="$2" out="$3"
  [ -f "$ours" ] || { echo "NOT-GATED: missing ours file '$ours'" >&2; exit 2; }
  [ -f "$theirs" ] || { echo "NOT-GATED: missing theirs file '$theirs'" >&2; exit 2; }

  python3 - "$ours" "$theirs" "$out" <<'PY'
import json, os, sys, tempfile

ours_path, theirs_path, out_path = sys.argv[1], sys.argv[2], sys.argv[3]

def load_jsonl(path, label):
    records = {}
    with open(path, "r", encoding="utf-8") as fh:
        for lineno, raw in enumerate(fh, 1):
            line = raw.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except json.JSONDecodeError as exc:
                print(f"NOT-GATED: {label} ({path}) line {lineno} invalid JSON: {exc}", file=sys.stderr)
                sys.exit(2)
            if not isinstance(obj, dict) or not obj.get("id"):
                print(f"NOT-GATED: {label} ({path}) line {lineno} missing bead id", file=sys.stderr)
                sys.exit(2)
            bid = str(obj["id"])
            if bid in records:
                print(f"NOT-GATED: {label} ({path}) duplicate bead id '{bid}' at line {lineno}", file=sys.stderr)
                sys.exit(2)
            records[bid] = obj
    return records

def comment_key(c):
    if isinstance(c, dict):
        cid = c.get("id")
        if cid is not None and str(cid) != "":
            return ("id", str(cid))
        return (
            "sig",
            str(c.get("author", "")),
            str(c.get("created_at", "")),
            str(c.get("text", c.get("body", ""))),
        )
    return ("raw", json.dumps(c, sort_keys=True))

def merge_comments(c_win, c_lose):
    seen = {}
    for c in (c_win or []):
        seen[comment_key(c)] = c
    added = 0
    for c in (c_lose or []):
        k = comment_key(c)
        if k not in seen:
            seen[k] = c
            added += 1
    merged = list(seen.values())
    merged.sort(key=lambda c: (
        str(c.get("created_at", "")) if isinstance(c, dict) else "",
        str(c.get("id", "")) if isinstance(c, dict) else "",
    ))
    return merged, added

ours = load_jsonl(ours_path, "ours")
theirs = load_jsonl(theirs_path, "theirs")

all_ids = sorted(set(ours.keys()) | set(theirs.keys()))
merged_records = []
ours_only = theirs_only = shared = comments_unioned = 0

for bid in all_ids:
    in_o = bid in ours
    in_t = bid in theirs
    if in_o and not in_t:
        ours_only += 1
        merged_records.append(ours[bid])
    elif in_t and not in_o:
        theirs_only += 1
        merged_records.append(theirs[bid])
    else:
        shared += 1
        o, t = ours[bid], theirs[bid]
        ou = str(o.get("updated_at") or "")
        tu = str(t.get("updated_at") or "")
        # Tie-break to ours (the current local session's record).
        winner, loser = (t, o) if tu > ou else (o, t)
        rec = dict(winner)
        if not (rec.get("description") or "").strip() and (loser.get("description") or "").strip():
            rec["description"] = loser["description"]
        if "comments" in winner or "comments" in loser:
            mc, added = merge_comments(winner.get("comments"), loser.get("comments"))
            rec["comments"] = mc
            if added:
                comments_unioned += added
        merged_records.append(rec)

out_dir = os.path.dirname(os.path.abspath(out_path))
os.makedirs(out_dir, exist_ok=True)
fd, tmp_path = tempfile.mkstemp(prefix=".ledger-sync-", suffix=".jsonl", dir=out_dir)
try:
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        for rec in merged_records:
            fh.write(json.dumps(rec, separators=(",", ":"), ensure_ascii=False) + "\n")
    os.replace(tmp_path, out_path)
except Exception:
    if os.path.exists(tmp_path):
        os.unlink(tmp_path)
    raise

print(
    f"ledger-sync: merged {len(merged_records)} ids "
    f"(ours-only={ours_only} theirs-only={theirs_only} shared={shared} comments-unioned={comments_unioned})"
)
PY
}

mode_sync() {
  local remote="origin" branch=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --remote) remote="${2:-}"; shift 2 ;;
      --branch) branch="${2:-}"; shift 2 ;;
      -h|--help) usage; exit 0 ;;
      *) echo "ledger-sync.sh: unknown sync argument '$1'" >&2; exit 2 ;;
    esac
  done

  local root
  root=$(git rev-parse --show-toplevel 2>/dev/null) \
    || { echo "NOT-GATED: not inside a git repository" >&2; exit 2; }
  cd "$root" || { echo "NOT-GATED: cannot enter repo root '$root'" >&2; exit 2; }

  if command -v flock >/dev/null 2>&1; then
    local cdir lock_file self lrc
    cdir=$(git rev-parse --git-common-dir 2>/dev/null || true)
    if [ -n "$cdir" ]; then
      case "$cdir" in /*) ;; *) cdir="$(cd "$cdir" && pwd)" ;; esac
      lock_file="$cdir/ac-ledger.lock"
      if [ "${_AC2_LEDGER_LOCKED:-}" != "$lock_file" ]; then
        self="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
        _AC2_LEDGER_LOCKED="$lock_file" flock -w "${AC2_LEDGER_TIMEOUT:-60}" -E 4 "$lock_file" bash "$self" "${ORIG_ARGS[@]}"
        lrc=$?
        if [ "$lrc" -eq 4 ]; then
          echo "NOT-GATED: ledger lock busy ($lock_file) for ${AC2_LEDGER_TIMEOUT:-60}s" >&2
          exit 2
        fi
        exit "$lrc"
      fi
    fi
  fi

  local br_cmd="${AC2_BR_CMD:-br}"
  if [ -z "$branch" ]; then
    if [ -f "$SCRIPT_DIR/trunk.sh" ]; then
      branch=$(bash "$SCRIPT_DIR/trunk.sh" 2>/dev/null || true)
    fi
    [ -n "$branch" ] || branch="main"
  fi

  local ledger="$root/.beads/issues.jsonl"
  if ! "$br_cmd" sync --flush-only >/dev/null 2>&1; then
    # If local DB is behind JSONL after a pull, import first then flush.
    if ! "$br_cmd" sync --import-only >/dev/null 2>&1 || ! "$br_cmd" sync --flush-only >/dev/null 2>&1; then
      echo "REFUSED [ledger-flush]: br sync --flush-only failed" >&2
      exit 1
    fi
  fi
  [ -f "$ledger" ] || { echo "NOT-GATED: $ledger not found after br sync --flush-only" >&2; exit 2; }

  # If remote tracking ref carries .beads/issues.jsonl, semantically merge with it and re-import.
  local upstream_ref="$remote/$branch:.beads/issues.jsonl"
  if git cat-file -e "$upstream_ref" 2>/dev/null; then
    local tmp_dir tmp_up tmp_merged
    tmp_dir=$(mktemp -d)
    trap 'rm -rf "$tmp_dir"' RETURN
    tmp_up="$tmp_dir/upstream.jsonl"
    tmp_merged="$tmp_dir/merged.jsonl"
    git show "$upstream_ref" > "$tmp_up"
    mode_merge "$ledger" "$tmp_up" "$tmp_merged" || return $?
    if ! cmp -s "$ledger" "$tmp_merged"; then
      mv "$tmp_merged" "$ledger"
      if ! "$br_cmd" sync --import-only >/dev/null 2>&1; then
        echo "REFUSED [ledger-import]: br sync --import-only failed after semantic merge" >&2
        exit 1
      fi
    fi
  else
    echo "ledger-sync: flushed local ledger (no upstream $upstream_ref)"
  fi
}

case "${1:-}" in
  merge) shift; mode_merge "$@" ;;
  sync)  shift; mode_sync "$@" ;;
  -h|--help) usage; exit 0 ;;
  '') echo "ledger-sync.sh: mode required: merge | sync" >&2; exit 2 ;;
  *)  echo "ledger-sync.sh: unknown mode '${1}'" >&2; exit 2 ;;
esac
