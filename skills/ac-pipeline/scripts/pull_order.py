"""pull_order.py — the pull order: the next move is always the one closest to implement.

Imported by ac-board (🎯 NEXT) and ac-human (the docket) so both rank alike.
The rationale lives in ac-pipeline/references/stage-table.md § Pull order.
"""
import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.realpath(__file__)), "../../_tools"))
import bead  # noqa: E402

# Each rung of the ladder, most mature first. A move's rank is its index here.
LADDER = ("red-pr",        # interrupt: a red PR poisons whatever lands next
          "reclaim",       # in-progress beads no live agent holds
          "implement",     # ready beads
          "gate",          # human gates that block beads, most freed first
          "refine-bead",   # unrefined beads
          "beadify",       # bead-ready, needs-a-ruling and polished plans
          "polish-plan",   # approved plans not yet polished
          "approve-plan",  # draft plans
          "idle-gate",     # human gates that block nothing
          "pool",          # backlog pool → a plan
          "wait-gate")     # human gates still waiting on loop work: after every step before them
rank = LADDER.index

# Plan stages, most mature first. `refined` is ac-beadify's refusal: a fork only a human settles.
PLAN_ORDER = ("bead-ready", "refined", "polished", "approved", "draft")
PLAN_RUNG = {"bead-ready": "beadify", "refined": "beadify", "polished": "beadify",
             "approved": "polish-plan", "draft": "approve-plan"}


def front(text):
    """A plan's frontmatter as {key: value}; {} when it has none."""
    m = re.match(r"---\n(.*?)\n---", text, re.S)
    fm = {}
    for line in (m.group(1).splitlines() if m else []):
        k = re.match(r"^([A-Za-z_][\w-]*):\s*(.*?)\s*$", line)
        if k: fm[k.group(1)] = k.group(2).strip("'\"")
    return fm


def plan_stage(fm):
    """The frontmatter status, unified on ac-plan's polish-then-approve state machine:
    a `draft` (or legacy `approved`) plan carrying the polish stamp (`polish_*` keys) is
    reported as `polished` (ready for final approval). None when there is no status."""
    st = fm.get("status")
    if st in ("draft", "approved") and any(k.startswith("polish_") for k in fm):
        return "polished"
    return st


def blocks_counts(recs):
    """{id: open beads waiting on it through a `blocks` edge} from the jsonl records —
    bead.py's `is_open` is the sole open/closed axis (its own docstring: `closed` is the
    only terminal state)."""
    n = {}
    for r in recs.values():
        if not bead.is_open(r.get("status")): continue
        for d in r.get("dependencies") or []:
            t = d.get("depends_on_id")
            if d.get("type") == "blocks" and bead.is_open(recs.get(t, {}).get("status")):
                n[t] = n.get(t, 0) + 1
    return n


def waits_on_loop(gid, recs, is_gate):
    """The open `blocks` targets of gate `gid` when ALL of them are non-gate work — the gate
    waits on the loop, not on the human, so it ranks after its prior steps. None when it
    waits on nothing, on any gate (a human unblocks a human), or when edges are unreadable."""
    if recs is None: return None
    w = sorted(d["depends_on_id"] for d in recs.get(gid, {}).get("dependencies") or []
               if d.get("type") == "blocks" and bead.is_open(recs.get(d["depends_on_id"], {}).get("status")))
    return w if w and not any(is_gate(i) for i in w) else None
