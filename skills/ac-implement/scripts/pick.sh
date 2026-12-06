#!/usr/bin/env bash
# pick.sh — the next bead a swarm worker may claim. Read-only: it selects, never claims.
#
# Eligibility is the whole filter: status `open` · label `refined` · type not `decision` · none
# of the labels epic / human-gate / device / unrefined · assignee unset or --actor · title not
# prefixed `PREMISE-FAILED:` · no `## Delivers` path shared with an in_progress bead (OVERLAP —
# held, never picked nor counted; one `br list --status in_progress` read).
# Order: bugs, then other work, then epics — an epic surfaces only when no child is left, so it
# is the terminal pick — each by priority, then age.
#
# The prod-write gate is claim-time eligibility: a bead labelled `sensitive-prod` (ac-polish's
# stamp for beads-standards' prod-write predicate) is eligible only with a CLOSED `blocks` edge
# to a DECISION bead. An open DECISION edge → GATED; no DECISION edge → MALFORMED. Both skip.
# The edge itself is read through bead.py's own public reader (`read_bead` + `blocking_ids`,
# ac-m9y4.3) — never a second inline edge-axis/title select of pick's own.
#
# Usage:  pick.sh [--actor NAME] [--burned "id id …"]   → `<id>`, `EPIC <id>`, or `DRY`
#         pick.sh --count [--actor NAME]               → the eligible pool size
# Stderr: `GATED <id>` / `MALFORMED <id>: no DECISION blocks edge` / `PROTECTED <id>` / `OVERLAP <id>`, one per skipped bead.
# Autopilot: with AC2_AUTOPILOT=1 and an enabled factory.json autopilot block (autopilot.sh), a priority
#         above max_priority is never offered and a bead delivering a protect-matched path is PROTECTED;
#         pick and --count agree. A misconfigured block exits 2 NOT-GATED.
# Exit:   0 picked or counted · 1 DRY · 2 NOT-GATED (a br read failed — never read as DRY)
# Env:    AC2_BR_CMD — the br binary (br-call.sh) · AC2_AUTOPILOT — the autopilot switch
#
#   PROBE:      bash skills/ac-implement/scripts/pick.test.sh — stub br, filter/order/gate/fail cases
#   SCHEDULE:   worker §1 every iteration · conductor Phase 0 (--count) · run-all-proofs.sh
#   MODE:       blocking
#   ON-FAILURE: closed — a failed read exits 2 NOT-GATED, never DRY and never a pick

ACTOR=""; BURNED=""; COUNT=0
while [ $# -gt 0 ]; do
  case $1 in
    --actor)  ACTOR=${2-}; shift 2 ;;
    --burned) BURNED=${2-}; shift 2 ;;
    --count)  COUNT=1; shift ;;
    *) echo "pick.sh: unknown argument: $1" >&2; exit 2 ;;
  esac
done

_TOOLS_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../../_tools" && pwd)"
. "$_TOOLS_DIR/br-call.sh"
export RUST_LOG=error
BEAD_PY_TOOL="${BEAD_PY_TOOL:-$_TOOLS_DIR/bead.py}"

ready=$(br_call ready --json -l refined --limit 0) || { echo "NOT-GATED: br ready failed" >&2; echo "NEXT: handback" >&2; exit 2; }

# Autopilot (AC2_AUTOPILOT=1 + the project's factory.json block, read only through autopilot.sh):
# a priority above max_priority is dropped in the jq filter, and a bead delivering a protected
# path is dropped in the loop with `PROTECTED <id>`. Inactive, neither exists.
AUTOPILOT_TOOL="${AUTOPILOT_TOOL:-$_TOOLS_DIR/autopilot.sh}"
CAP=null; PROTECTED_IDS=""
bash "$AUTOPILOT_TOOL" active; arc=$?
case $arc in
  0) CAP=$(bash "$AUTOPILOT_TOOL" get max_priority) \
       || { echo "NOT-GATED: autopilot max_priority unreadable" >&2; echo "NEXT: handback" >&2; exit 2; }
     # Every Delivers path of every ready row, as `<id>\t<path>`; the protect ERE runs once, in autopilot.sh.
     dpaths=$(printf '%s' "$ready" | python3 -c '
import json, os, sys
sys.path.insert(0, os.path.dirname(sys.argv[1]))
import bead

for r in json.load(sys.stdin):
    for d in bead.delivers(r.get("description") or ""):
        for p in d["paths"]:
            print(r["id"] + "\t" + p)
' "$BEAD_PY_TOOL") \
       || { echo "NOT-GATED: bead Delivers paths unreadable" >&2; echo "NEXT: handback" >&2; exit 2; }
     if [ -n "$dpaths" ]; then
       allpaths=()
       while IFS= read -r ap; do allpaths+=("$ap"); done <<EOF
$(printf '%s\n' "$dpaths" | cut -f2- | sort -u)
EOF
       hits=$(bash "$AUTOPILOT_TOOL" protected "${allpaths[@]}"); hrc=$?
       if [ "$hrc" -gt 1 ]; then echo "NOT-GATED: autopilot protect could not be applied" >&2; echo "NEXT: handback" >&2; exit 2; fi
       if [ "$hrc" -eq 0 ]; then
         while IFS=$'\t' read -r pid ppath; do
           if printf '%s\n' "$hits" | grep -qxF -- "$ppath"; then PROTECTED_IDS="$PROTECTED_IDS $pid "; fi
         done <<EOF
$dpaths
EOF
       fi
     fi ;;
  1) ;;
  *) echo "NOT-GATED: autopilot config unreadable" >&2; echo "NEXT: handback" >&2; exit 2 ;;
esac

rows=$(printf '%s' "$ready" | jq -r --arg me "$ACTOR" --argjson cap "$CAP" '
  [ .[]
    | select(.status == "open")
    | select($cap == null or (.priority // 99) <= $cap)
    | select(.issue_type != "decision")
    | select(((.labels // []) | any(. == "epic" or . == "human-gate"
                or . == "device" or . == "unrefined" or . == "conductor")) | not)
    | select((.assignee // "") == "" or (.assignee // "") == $me)
    | select((.title | startswith("PREMISE-FAILED:")) | not)
  ]
  | sort_by(if .issue_type == "bug" then 0 elif .issue_type == "epic" then 2 else 1 end,
            .priority, .created_at)
  | .[] | [.id, .issue_type, ((.labels // []) | index("sensitive-prod") != null)] | @tsv') \
  || { echo "NOT-GATED: ready rows unparseable" >&2; echo "NEXT: handback" >&2; exit 2; }

# Overlap: a candidate whose `## Delivers` shares a path with an in_progress bead is held back
# (one `br list --status in_progress` read), so two workers never edit one file at once. Held
# beads are neither picked nor counted; the holder's close frees them on a later pick.
inprog=$(br_call list --status in_progress --json --limit 0) \
  || { echo "NOT-GATED: br list --status in_progress failed" >&2; echo "NEXT: handback" >&2; exit 2; }
OVERLAP_IDS=$(printf '%s\n%s\n' "$inprog" "$ready" | python3 -c '
import json, os, sys
sys.path.insert(0, os.path.dirname(sys.argv[1]))
import bead

def rows(d):
    return d["issues"] if isinstance(d, dict) else d

def norm(p):
    return p[2:] if p.startswith("./") else p

def paths(r):
    return {norm(p) for d in bead.delivers(r.get("description") or "") for p in d["paths"]}

# two JSON documents on stdin (in_progress, then ready) — piped, never argv (128 KB per-arg cap)
dec, text, pos, docs = json.JSONDecoder(), sys.stdin.read(), 0, []
while len(docs) < 2:
    while text[pos].isspace():
        pos += 1
    d, pos = dec.raw_decode(text, pos)
    docs.append(rows(d))
held = set()
for r in docs[0]:
    if r.get("status") == "in_progress":
        held |= paths(r)
for r in docs[1]:
    if held & paths(r):
        print(r["id"])
' "$BEAD_PY_TOOL") \
  || { echo "NOT-GATED: bead Delivers overlap unreadable" >&2; echo "NEXT: handback" >&2; exit 2; }

# Batch all sensitive-prod DECISION-edge checks into ONE python3 call with a memoized
# read_bead cache (eliminates N Python startups and redundant br show calls on shared blockers).
PROD_IDS=$(printf '%s\n' "$rows" | awk -F'\t' '$3 == "true" { print $1 }')
declare -A PROD_EDGES=()
if [ -n "$PROD_IDS" ]; then
  _prod_out=$(printf '%s\n' "$PROD_IDS" | python3 -c '
import os, sys
sys.path.insert(0, os.path.dirname(sys.argv[1]))
import bead

cache = {}
def cached_read(bid):
    if bid not in cache:
        cache[bid] = bead.read_bead(bid)
    return cache[bid]

for line in sys.stdin:
    bid = line.strip()
    if not bid:
        continue
    canon, err = cached_read(bid)
    if err:
        print(f"ERR\t{bid}\t{err}")
        sys.exit(2)
    total = 0
    closed_n = 0
    for blocker in bead.blocking_ids(canon):
        bcanon, berr = cached_read(blocker)
        if berr:
            print(f"ERR\t{bid}\t{berr}")
            sys.exit(2)
        if bcanon["title"].startswith("DECISION"):
            total += 1
            if bcanon["status"] == "closed":
                closed_n += 1
    print(f"OK\t{bid}\t{total} {closed_n}")
' "$BEAD_PY_TOOL")
  _prod_rc=$?
  if [ "$_prod_rc" -ne 0 ]; then
    echo "NOT-GATED: bead.py could not read the DECISION edges — $_prod_out" >&2
    echo "NEXT: handback" >&2
    exit 2
  fi
  while IFS=$'\t' read -r _st _pid _ec; do
    [ "$_st" = "OK" ] && PROD_EDGES["$_pid"]="$_ec"
  done <<EOF
$_prod_out
EOF
fi

n=0
while IFS=$'\t' read -r id type prod; do
  [ -n "$id" ] || continue
  case " $BURNED " in *" $id "*) continue ;; esac
  case $'\n'"$OVERLAP_IDS"$'\n' in *$'\n'"$id"$'\n'*) echo "OVERLAP $id" >&2; continue ;; esac
  case "$PROTECTED_IDS" in *" $id "*) echo "PROTECTED $id" >&2; continue ;; esac
  if [ "$prod" = true ]; then
    edges="${PROD_EDGES[$id]:-0 0}"
    if [ "${edges#* }" -eq 0 ]; then
      if [ "${edges% *}" -gt 0 ]; then echo "GATED $id" >&2
      else echo "MALFORMED $id: no DECISION blocks edge" >&2; fi
      continue
    fi
  fi
  if [ "$COUNT" = 1 ]; then n=$((n + 1)); continue; fi
  if [ "$type" = epic ]; then echo "EPIC $id"; else echo "$id"; fi
  exit 0
done <<EOF
$rows
EOF

if [ "$COUNT" = 1 ]; then echo "$n"; exit 0; fi
echo DRY; exit 1
