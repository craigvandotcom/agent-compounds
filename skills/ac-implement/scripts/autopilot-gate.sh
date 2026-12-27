#!/usr/bin/env bash
# autopilot-gate.sh — the autopilot gate. Plain shell decides; the model starts ONLY when work
# at or above max_priority exists, and every run, started or not, leaves one line in the run ledger.
#
#   PROBE:      bash skills/ac-implement/scripts/autopilot-gate.test.sh — stub br, model and gh
#   SCHEDULE:   the app's scheduler job or manager check-in · run-all-proofs.sh
#   MODE:       blocking
#   ON-FAILURE: closed — a gate that cannot tell never starts the model; non-zero is a Slack alert
#
# Order: flock · AC2_AUTOPILOT=1 exported and `autopilot.sh active` · HEAD on the default branch
# (`_tools/trunk.sh`) · work = open unrefined beads at or above the block's max_priority (minus
# human-gated ones and ones held by an open DECISION / human-gate blocker), plus `pick.sh --count`
# only when autopilot.implement is true (else READY is 0) · else one ledger line and exit 0.
# Work → unless the open P0–max_priority pool is byte-for-byte what the last EMPTY run left
# (`$STATE/pool.fp`, one `pool-unchanged` line) → `agy --model gemini-4-neon -p` on
# workflows/scheduled.md, then the session's last-run.json is appended to the ledger.
#
# State: ${XDG_STATE_HOME:-~/.local/state}/ac-autopilot/<repo>/, exported to the session as
# AC2_AUTOPILOT_STATE.
#   ledger.jsonl   one JSON line per run — the liveness record. Gate fields: ts · start · end ·
#                  exit · outcome (ran · no-work · pool-unchanged · lock-held · disabled ·
#                  wrong-branch · not-gated · trunk-unresolved · br-failed · pick-failed) · base (HEAD before the
#                  session) · closed (number, 0 when absent) · pushed (SHA array, [] when absent).
#                  Everything else the session wrote to last-run.json is carried along unchanged.
#   pool.fp        sha256 of the sorted `id · updated_at · labels` of every open P0–max_priority
#                  bead, written after a run that was EMPTY (exit 0, a valid report, closed 0,
#                  polished 0 or absent, no degraded) and removed after any other run — a failed,
#                  degraded or productive run never arms the skip. Work counted and the pool equal
#                  to pool.fp: the pool is stuck for the reasons the last empty run already spent a
#                  session on, so no session starts.
#   last-run.json  written by the session; removed before each run so a stale one is never reused.
#                  `closed` (beads closed this run) and `pushed` (head SHA of each push.sh
#                  push) are the two fields --verdict reads.
#
# Usage:  autopilot-gate.sh                 one gate pass
#         autopilot-gate.sh --verdict <days>  PASS iff the ledger holds >= 10 closes in the window
#                                           and no pushed head that ci.yml triggers on is red: a head
#                                           is green when its own run, or a later green run whose
#                                           commit contains it, passed; red when its own run failed
#                                           or no green run covers it (a push whose changed files all
#                                           match ci.yml `paths-ignore`, base..head, is not counted). Last line: `PASS closes=<N> red=0` /
#                                           `FAIL closes=<N> red=<R>`.
# Env:    AUTOPILOT_GATE_STATE       state dir (default as above)
#         AUTOPILOT_GATE_MODEL       command run instead of the default agy session (the test seam)
#         AUTOPILOT_GATE_MODEL_NAME  agy model override (default: gemini-4-neon)
#         AC2_BR_CMD                 the br binary (br-call.sh)
# Exit:   0  no work · disabled · wrong branch · lock held · session handled (incl. push pending);
#            --verdict PASS
#         1  a real failure (the session failed or wrote no report; trunk or a br/pick read failed);
#            --verdict FAIL
#         2  NOT-GATED — the autopilot block is misconfigured; --verdict could not be judged
#         64 usage

MIN_CLOSES=10

usage() { echo "usage: autopilot-gate.sh [--verdict <days>]" >&2; exit 64; }
VERDICT=""
case ${1-} in
  "") ;;
  --verdict) [ "$#" -eq 2 ] && [[ $2 =~ ^[0-9]+$ ]] && [ "$2" -gt 0 ] || usage; VERDICT=$2 ;;
  *) usage ;;
esac

ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "autopilot-gate: not in a git repo" >&2; exit 64; }
cd "$ROOT" || exit 64
STATE="${AUTOPILOT_GATE_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/ac-autopilot/$(basename "$ROOT")}"
LEDGER="$STATE/ledger.jsonl"
TOOLS="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../../_tools" && pwd)"
HERE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
WORKFLOW=".claude/skills/ac-implement/workflows/scheduled.md"
. "$TOOLS/br-call.sh" || exit 64
command -v jq >/dev/null || { echo "autopilot-gate: jq not found" >&2; exit 64; }

# ---------------------------------------------------------------------------------------------
# --verdict
# ---------------------------------------------------------------------------------------------
glob_to_ere() {  # GitHub path glob -> anchored ERE
  printf '%s' "$1" | sed -E \
    -e 's/[.+^${}()|\\]/\\&/g' -e 's/\[/\\[/g' -e 's/\]/\\]/g' \
    -e 's#\*\*/#\x01#g' -e 's#\*\*#\x02#g' -e 's#\*#[^/]*#g' -e 's#\?#[^/]#g' \
    -e 's#\x01#(.*/)?#g' -e 's#\x02#.*#g' -e 's#^#^#' -e 's#$#$#'
}
ci_ignore_globs() {  # on.push.paths-ignore of ci.yml, one glob per line
  awk '/^  push:/ {p=1; next} p && /^  [A-Za-z_-]+:/ {p=0}
       p && /paths-ignore:/ {i=1; next}
       i && /^[[:space:]]*- / {sub(/^[[:space:]]*- /, ""); gsub(/^['"'"'"]|['"'"'"][[:space:]]*$/, ""); print; next}
       i && !/^[[:space:]]*(#|$)/ {i=0}' "$1"
}
push_triggers_ci() {  # push_triggers_ci <base> <sha> — a changed path outside paths-ignore exists
  local base=$1 sha=$2 files f ere ignored
  files=$(git -c core.quotepath=off diff --name-only "$base" "$sha" 2>/dev/null) || return 2
  [ -n "$files" ] || { files=$(git -c core.quotepath=off diff --name-only "$sha^" "$sha" 2>/dev/null) || return 2; }
  [ -n "$files" ] || return 1
  while IFS= read -r f; do
    ignored=0
    while IFS= read -r g; do
      [ -n "$g" ] || continue
      ere=$(glob_to_ere "$g")
      if printf '%s\n' "$f" | grep -qE -- "$ere"; then ignored=1; break; fi
    done <<EOF
$IGNORES
EOF
    [ "$ignored" -eq 1 ] || return 0
  done <<EOF
$files
EOF
  return 1
}

if [ -n "$VERDICT" ]; then
  [ -f "$LEDGER" ] || { echo "autopilot-gate: no ledger at $LEDGER — the verdict cannot be judged" >&2; echo "UNKNOWN"; exit 2; }
  CI=".github/workflows/ci.yml"
  [ -f "$CI" ] || { echo "autopilot-gate: $CI not found — CI runs cannot be judged" >&2; echo "UNKNOWN"; exit 2; }
  command -v gh >/dev/null || { echo "autopilot-gate: gh not found — CI runs cannot be read" >&2; echo "UNKNOWN"; exit 2; }
  IGNORES=$(ci_ignore_globs "$CI")
  SINCE=$(( $(date -u +%s) - VERDICT * 86400 ))
  CLOSES=$(jq -s --argjson since "$SINCE" '[.[] | select((.ts | fromdateiso8601) >= $since) | .closed // 0 | numbers] | add // 0' "$LEDGER") \
    || { echo "autopilot-gate: ledger unreadable" >&2; echo "UNKNOWN"; exit 2; }
  PUSHES=$(jq -r --argjson since "$SINCE" 'select((.ts | fromdateiso8601) >= $since)
      | (.base // "") as $b | (.pushed // [])[] | strings | [., $b] | @tsv' "$LEDGER") \
    || { echo "autopilot-gate: ledger unreadable" >&2; echo "UNKNOWN"; exit 2; }
  runs=$(gh run list --workflow ci.yml --limit 500 --json headSha,status,conclusion 2>/dev/null) \
    || { echo "autopilot-gate: gh run list failed — CI cannot be judged" >&2; echo "UNKNOWN"; exit 2; }
  FAILED=$(jq -r '.[] | select(.conclusion == "failure") | .headSha' <<<"$runs")
  GREENS=$(jq -r '.[] | select(.status == "completed" and .conclusion == "success") | .headSha' <<<"$runs" | sort -u)
  green_covers() { local g; for g in $GREENS; do git merge-base --is-ancestor "$1" "$g" 2>/dev/null && return 0; done; return 1; }
  RED=0; COUNTED=0
  while IFS=$'\t' read -r sha base; do
    [ -n "$sha" ] || continue
    push_triggers_ci "${base:-$sha^}" "$sha"; trc=$?
    if [ "$trc" -eq 2 ]; then echo "autopilot-gate: cannot diff pushed head $sha" >&2; echo "UNKNOWN"; exit 2; fi
    [ "$trc" -eq 0 ] || { echo "skip  $sha (bookkeeping-only push; ci.yml paths-ignore)"; continue; }
    COUNTED=$((COUNTED + 1))
    if grep -qxF "$sha" <<<"$FAILED"; then echo "red   $sha (CI run failed)"; RED=$((RED + 1))
    elif green_covers "$sha"; then echo "green $sha"
    else echo "red   $sha (uncovered: no later green CI run includes it)"; RED=$((RED + 1)); fi
  done <<EOF
$PUSHES
EOF
  echo "window=${VERDICT}d pushes-counted=$COUNTED"
  if [ "$CLOSES" -ge "$MIN_CLOSES" ] && [ "$RED" -eq 0 ]; then echo "PASS closes=$CLOSES red=$RED"; exit 0; fi
  echo "FAIL closes=$CLOSES red=$RED"; exit 1
fi

# ---------------------------------------------------------------------------------------------
# one gate pass
# ---------------------------------------------------------------------------------------------
command -v flock >/dev/null || { echo "autopilot-gate: flock not found" >&2; exit 64; }
mkdir -p "$STATE" || exit 64

now_iso() { date -u +%FT%TZ; }
ledger() {  # ledger <outcome> [extra-json-object] — one line; closed defaults to 0
  local extra=${2-}
  [ -n "$extra" ] || extra='{}'
  jq -nc --arg ts "$(now_iso)" --arg outcome "$1" --argjson extra "$extra" \
    '{closed: 0, pushed: []} + $extra + {ts: $ts, outcome: $outcome}' >>"$LEDGER"
}

exec 9>"$STATE/lock"
flock -n 9 || { echo "autopilot-gate: another run holds $STATE/lock — skipped"; ledger lock-held; exit 0; }

export AC2_AUTOPILOT=1 AC2_AUTOPILOT_STATE="$STATE"
bash "$TOOLS/autopilot.sh" active; arc=$?
case $arc in
  0) ;;
  1) echo "autopilot-gate: autopilot not enabled for this project — skipped"; ledger disabled; exit 0 ;;
  *) ledger not-gated; exit 2 ;;
esac

TRUNK=$(bash "$TOOLS/trunk.sh") || { echo "autopilot-gate: default branch unresolved" >&2; ledger trunk-unresolved; exit 1; }
CUR=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
if [ "$CUR" != "$TRUNK" ]; then
  echo "autopilot-gate: HEAD is on '$CUR', not '$TRUNK' — skipped"; ledger wrong-branch; exit 0
fi

MAXP=$(bash "$TOOLS/autopilot.sh" get max_priority) || { ledger not-gated; exit 2; }
listed=$(br_call list --status open --label unrefined --priority "0-$MAXP" --limit 0 --json) \
  || { echo "autopilot-gate: br list failed — work cannot be counted" >&2; ledger br-failed; exit 1; }
# Work the run cannot touch is not work (ac-ln8l): a human-gated unrefined bead, and one held by
# an open blocking decision or human-gate bead, never wake the model.
cands=$(jq -c 'if type == "object" then .issues else . end
  | [.[] | select(((.labels // []) | index("human-gate")) == null) | .id]' <<<"$listed") \
  || { echo "autopilot-gate: br list unparseable" >&2; ledger br-failed; exit 1; }
UNREFINED=$(jq -r 'length' <<<"$cands") \
  || { echo "autopilot-gate: br list unparseable" >&2; ledger br-failed; exit 1; }
if [ "$UNREFINED" -gt 0 ]; then
  blocked=$(br_call blocked --json --limit 0) \
    || { echo "autopilot-gate: br blocked failed — work cannot be counted" >&2; ledger br-failed; exit 1; }
  pairs=$(jq -r --argjson c "$cands" 'if type == "object" then .issues else . end
    | .[] | select(.id as $i | $c | index($i)) | .id as $id | (.blocked_by // [])[] | [$id, .] | @tsv' <<<"$blocked") \
    || { echo "autopilot-gate: br blocked unparseable" >&2; ledger br-failed; exit 1; }
  held=" "
  while IFS=$'\t' read -r bid blk; do
    [ -n "$bid" ] || continue
    case "$held" in *" $bid "*) continue ;; esac
    shown=$(br_call show "$blk" --json) \
      || { echo "autopilot-gate: br show $blk failed — work cannot be counted" >&2; ledger br-failed; exit 1; }
    if jq -e 'if type == "array" then .[0] else . end
      | select(.status != "closed"
               and (.issue_type == "decision" or ((.title // "") | startswith("DECISION"))
                    or ((.labels // []) | index("human-gate")) != null))' <<<"$shown" >/dev/null; then
      held="$held$bid "; UNREFINED=$((UNREFINED - 1))
    fi
  done <<<"$pairs"
fi
# The run implements only when the project's block says so; READY is work it may not touch otherwise.
IMPL=$(bash "$TOOLS/autopilot.sh" get implement); irc=$?
[ "$irc" -le 1 ] || { ledger not-gated; exit 2; }
READY=0
if [ "$IMPL" = true ]; then
  READY=$(bash "$HERE/pick.sh" --count 2>"$STATE/pick.err"); prc=$?
  if [ "$prc" -ne 0 ]; then
    cat "$STATE/pick.err" >&2; echo "autopilot-gate: pick.sh --count failed (exit $prc)" >&2
    ledger pick-failed; exit 1
  fi
fi
if [ $((UNREFINED + READY)) -eq 0 ]; then
  echo "autopilot-gate: no P0–$MAXP work — skipped"; ledger no-work; exit 0
fi

pool_fp() {  # the pool's fingerprint on stdout; non-zero when the board cannot be read
  local pool rows
  pool=$(br_call list --status open --priority "0-$MAXP" --limit 0 --json) || return 1
  rows=$(jq -r 'if type == "object" then .issues else . end
    | map("\(.id)\t\(.updated_at)\t\((.labels // []) | sort | join(","))") | sort | .[]' <<<"$pool") || return 1
  printf '%s\n' "$rows" | sha256sum | cut -d' ' -f1
}
if [ -f "$STATE/pool.fp" ]; then
  FP=$(pool_fp) || { echo "autopilot-gate: br list failed — the pool cannot be fingerprinted" >&2; ledger br-failed; exit 1; }
  if [ "$FP" = "$(cat "$STATE/pool.fp")" ]; then
    echo "autopilot-gate: the pool is unchanged since the last empty run — skipped"; ledger pool-unchanged; exit 0
  fi
fi

# Default runner: Antigravity (`agy`) on gemini-4-neon (matching triage-gate.sh).
# Flags precede `-p "<prompt>"` because `agy -p` consumes the immediately following arg as its prompt.
default_model() {
  agy --dangerously-skip-permissions --model "${AUTOPILOT_GATE_MODEL_NAME:-gemini-4-neon}" \
    -p "Execute $WORKFLOW now"
}
rm -f "$STATE/last-run.json"
BASE=$(git rev-parse HEAD)
START=$(now_iso)
AC2_RUN_ID="ap-$(date -u +%Y%m%dT%H%M%SZ)-$$"
export AC2_RUN_ID RUN_ID="$AC2_RUN_ID"
echo "autopilot-gate: $UNREFINED unrefined · $READY ready · run=$AC2_RUN_ID — starting the session"
${AUTOPILOT_GATE_MODEL:-default_model} 9>&-; mrc=$?
END=$(now_iso)

report='{}'; haverep=1
if [ -f "$STATE/last-run.json" ] && jq -e 'type == "object"' "$STATE/last-run.json" >/dev/null 2>&1; then
  report=$(jq -c '. + {closed: (if (.closed | type) == "number" then .closed else 0 end),
                       pushed: (if (.pushed | type) == "array" then .pushed else [] end)}' "$STATE/last-run.json")
else
  haverep=0
fi
ledger ran "$(jq -nc --argjson r "$report" --arg run_id "$AC2_RUN_ID" --arg start "$START" --arg end "$END" --arg base "$BASE" --argjson exit "$mrc" \
  '$r + {run_id: $run_id, start: $start, end: $end, base: $base, exit: $exit} + (if $r == {} then {report: "missing"} else {} end)')"

# Only an EMPTY run arms the skip, and the fingerprint is taken after the session so its own
# edits are part of what "unchanged" means.
rm -f "$STATE/pool.fp"
if [ "$mrc" -eq 0 ] && [ "$haverep" -eq 1 ] \
   && jq -e '.closed == 0 and (.polished // 0) == 0 and (.degraded // null) == null' <<<"$report" >/dev/null; then
  if FP=$(pool_fp); then printf '%s\n' "$FP" >"$STATE/pool.fp"; fi
fi

if [ "$mrc" -ne 0 ]; then echo "autopilot-gate: the session exited $mrc" >&2; exit 1; fi
if [ "$haverep" -eq 0 ]; then echo "autopilot-gate: the session wrote no valid $STATE/last-run.json" >&2; exit 1; fi
echo "autopilot-gate: run handled"
exit 0
