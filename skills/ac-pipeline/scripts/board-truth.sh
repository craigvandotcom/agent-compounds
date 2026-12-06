#!/usr/bin/env bash
# board-truth.sh — Scan F: flag open beads whose work may already have merged.
#
# An open bead whose work has landed keeps its `refined` label and keeps appearing in
# `br ready`, so a conductor selects it as ordinary implement work and spends a child
# discovering the code already exists. No other scan catches it: ac-tidy's reconcile staleness is
# age-based, and Scans A-E never read a commit message.
#
# ADVISORY ONLY. Prints a shortlist and exits 0 WHEN IT RAN; a board it could not
# examine is a NOT-GATED (exit 2), never a clean shortlist. It must never close, label
# or defer a bead: a false stale makes the conductor skip real work, which is worse
# than the wasted child this exists to prevent.
#
# Usage:  board-truth.sh [--cov-base <ref>] [--repo <dir>]
# Output: `board-truth: N open bead(s) ...` then one `<id>\t<epoch>` line per flag.
set -uo pipefail

COV_BASE=""
REPO="."
while [ $# -gt 0 ]; do
  case "$1" in
    --cov-base) COV_BASE="${2:-}"; shift 2 ;;
    --repo)     REPO="${2:-.}"; shift 2 ;;
    *) echo "board-truth.sh: unknown arg '$1'" >&2; exit 64 ;;
  esac
done
# The ONE br_call invocation shape (ac-heyt.3). Sourced before any cd: BASH_SOURCE
# may be relative, so the absolute helper path must be computed from the original cwd.
# Missing helper = undefined br_call = NOT-GATED at the read site below, never silence.
# shellcheck source=br-call.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../_tools" 2>/dev/null && pwd)/br-call.sh" 2>/dev/null || true

# A scan that examined nothing is indistinguishable from a scan that found nothing —
# the unexaminable board says so, never a "0 open bead(s)" clean exit.
cd "$REPO" 2>/dev/null || { echo "board-truth: NOT-GATED — repo '$REPO' unreadable" >&2; exit 2; }

# Window anchored on the last release tag, never on the review mark: a moving anchor
# shrinks the window every time a batch closes.
if [ -z "$COV_BASE" ]; then
  COV_BASE=$(git describe --tags --match 'v*' --abbrev=0 2>/dev/null)
  [ -n "$COV_BASE" ] || COV_BASE=$(git rev-list --max-parents=0 HEAD 2>/dev/null | tail -1)
fi
[ -n "$COV_BASE" ] || { echo "board-truth: 0 open bead(s) — no git history"; exit 0; }

if [ -n "${ARTIFACTS_DIR:-}" ]; then
  D="$ARTIFACTS_DIR"
  mkdir -p "$D"
else
  D=$(mktemp -d "${TMPDIR:-/tmp}/ac_board_truth.XXXXXX") \
    || { echo "board-truth: NOT-GATED — cannot create scratch directory" >&2; exit 2; }
  trap 'rm -rf "$D"' EXIT
fi

# Flatten to one record per commit; bodies span lines.
git log "$COV_BASE..HEAD" --format='%ct|%H|%s|%b' 2>/dev/null \
  | awk '/^[0-9]+\|/{if(r)print r; r=$0; next}{r=r" "$0} END{if(r)print r}' \
  | tee "$D/commits-flat" >/dev/null

# Bookkeeping is decided by the diff, never a self-declared subject tag: a commit whose
# EVERY touched file is bookkeeping (under .beads/, _archive/ or .compounds/reviews/, or
# named FRICTIONS.md/MAINTENANCE.md at any depth) names beads without implementing them.
# A commit that touches zero files is not bookkeeping. Mixed diffs (one bookkeeping file
# plus one real file) are NOT dropped — the real file is the claim that matters.
git log "$COV_BASE..HEAD" --format='%H' --name-only 2>/dev/null \
  | awk '
      function is_bookkeeping(f,    n, parts, base) {
        n = split(f, parts, "/"); base = parts[n]
        if (base == "FRICTIONS.md" || base == "MAINTENANCE.md") return 1
        if (f ~ /^\.beads\//) return 1
        if (f ~ /^_archive\//) return 1
        if (f ~ /^\.compounds\/reviews\//) return 1
        return 0
      }
      /^[0-9a-f]{40}$/ {
        if (sha != "" && files > 0 && files == book) print sha
        sha = $0; files = 0; book = 0
        next
      }
      NF == 0 { next }
      { files++; if (is_bookkeeping($0)) book++ }
      END { if (sha != "" && files > 0 && files == book) print sha }
    ' \
  | tee "$D/bookkeeping-shas" >/dev/null

# A bead id is `<prefix>-<suffix>` on ANY board (bd-, ac-, artstill-app-): the matcher takes
# every hyphenated token and the join against the open-bead ids below keeps only real ones,
# so no prefix is hardcoded here.
ID_RE='^[A-Za-z][A-Za-z0-9]*-[A-Za-z0-9._-]+$'
# The `[no-bead]` commit tag is hyphenated but never an id.
NOT_ID='no-bead'

# Only two shapes count as a claim that a bead was WORKED: an id in the SUBJECT, or an id
# introduced by a `Bead:`/`Beads:` trailer. A bare mention in prose does not count — ledger
# and report commits list dozens of ids they never touched.
awk -F'|' -v idre="$ID_RE" -v noid="$NOT_ID" '
    NR == FNR { bk[$1] = 1; next }
    { ct=$1+0; subj=$3
      if ($2 in bk) next
      body=""; for(i=4;i<=NF;i++) body=body "|" $i
      n=split(subj, t, /[^A-Za-z0-9._-]/)
      for(i=1;i<=n;i++) if (t[i] ~ idre && t[i] != noid) if (ct>seen[t[i]]+0) seen[t[i]]=ct
      # Split on the field separator too: the flattener prefixes each body field with `|`,
      # so a trailer that STARTS the body arrives as `|Bead:` and would never match.
      m=split(body, w, /[|[:space:]]+/)
      for(i=1;i<m;i++) if (w[i] ~ /^[Bb]eads?:$/ && w[i+1] ~ idre) if (ct>seen[w[i+1]]+0) seen[w[i+1]]=ct
    } END { for (k in seen) printf "%s\t%d\n", k, seen[k] }' "$D/bookkeeping-shas" "$D/commits-flat" \
  | tee "$D/cited" >/dev/null

# --- the unexaminable board is a NOT-GATED, never a clean shortlist (D6) -------------
# A non-zero `br doctor health` (the schema tripwire — it exits 1 on a board this binary
# refuses), a refused list read, a response without `.issues[]`, or a row missing the
# timestamps the flag needs all exit 2 with the named line. The FLAG-ONLY contract is
# untouched: this scan still closes, labels and defers nothing.
if command -v br >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  br doctor health >/dev/null 2>&1 \
    || { echo "board-truth: NOT-GATED — 'br doctor health' failed; this binary refuses the board" >&2; exit 2; }
  OPEN_JSON=$(br_call list --status open --limit 0 --json) \
    || { echo "board-truth: NOT-GATED — the br list read refused; the board is unreadable" >&2; exit 2; }
  if ! printf '%s' "$OPEN_JSON" | jq -e 'type == "object" and has("issues")' >/dev/null 2>&1; then
    echo "board-truth: NOT-GATED — the br list read returned no .issues[]; the board shape is unreadable" >&2
    exit 2
  fi
  MISSING=$(printf '%s' "$OPEN_JSON" | jq -r '[.issues[] | select((.updated_at // "") == "" or (.created_at // "") == "")] | length' 2>/dev/null)
  if [ -z "${MISSING:-}" ] || [ "${MISSING:-0}" -gt 0 ]; then
    if [ -z "${MISSING:-}" ]; then
      echo "board-truth: NOT-GATED — the open-bead rows are unreadable; the flag would be silent" >&2
    else
      echo "board-truth: NOT-GATED — ${MISSING} open bead(s) lack updated_at/created_at; the flag would be silent" >&2
    fi
    exit 2
  fi
  printf '%s' "$OPEN_JSON" \
    | jq -r '.issues[] | [.id, .updated_at, .created_at] | @tsv' 2>/dev/null \
    | tee "$D/open-beads" >/dev/null
else
  echo "board-truth: NOT-GATED — br/jq unavailable; the board cannot be read" >&2
  exit 2
fi

to_epoch() { s=${1%.*}; s=${s%Z}
  date -u -j -f '%Y-%m-%dT%H:%M:%S' "$s" +%s 2>/dev/null || date -u -d "$1" +%s 2>/dev/null; }

: | tee "$D/board-truth" >/dev/null
while IFS="$(printf '\t')" read -r id upd crt; do
  [ -n "$id" ] || continue
  cit=$(awk -F'\t' -v k="$id" '$1==k{print $2}' "$D/cited"); [ -n "$cit" ] || continue
  ue=$(to_epoch "$upd"); ce=$(to_epoch "$crt")
  [ -n "$ue" ] && [ -n "$ce" ] || continue
  # Must post-date the last touch AND not be the commit that FILED the bead: a review
  # commit cites the beads it creates, which is never evidence the work is done.
  [ "$cit" -gt "$ue" ] && [ "$cit" -gt $(( ce + 7200 )) ] \
    && printf '%s\t%s\n' "$id" "$cit" >> "$D/board-truth"
done < "$D/open-beads"

N=$(wc -l < "$D/board-truth" | xargs)
echo "board-truth: ${N:-0} open bead(s) cited by a later non-bookkeeping commit — VERIFY, never auto-close"
# App commits since the last v* tag, for the board's full view. A tagless repo prints nothing:
# COV_BASE's root-commit fallback above is a scan window, never a release the count could be since.
TAG=$(git describe --tags --match 'v*' --abbrev=0 2>/dev/null)
if [ -n "$TAG" ]; then
  CS=$(git rev-list --count "$TAG..HEAD" -- . ':(exclude).beads' ':(exclude)_plans' ':(exclude)_docs' ':(exclude).claude' 2>/dev/null)
  [ -n "$CS" ] && echo "commits-since-tag: $CS $TAG"
fi
cat "$D/board-truth"
exit 0
