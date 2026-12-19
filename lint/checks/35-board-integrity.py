#!/usr/bin/env python3
# ---
# prevents: a duplicate board record (rule 2); a line that is not JSON (rule 1); an OPEN
#   post-cutover implementable bead sitting origin-less or probe-less (rule 3); a closed bead
#   whose landing record cites no evidence (rule 6); a post-cutover epic titled with no
#   `<Name> — <what it implements>` (rule 7) — the board shows only the Name — the create-time guards fail open on
#   unparseable shell (a body passed as `-d "$(cat file)"` or a heredoc blinds the born-probe
#   check) and close-gate.sh's bypass leaves no other sensor, so the committed board itself is
#   the backstop every one of these rules reads.
# fixture: lint/fixtures/35-board-integrity
# ---
"""35-board-integrity — the board stays well-formed, origin-tagged and receipt-honest.

Five FAIL rules (1, 2, 3, 6, 7 — rules 4 "status outside the canon set" and 5 "malformed
worker-identity receipt" were cut, 2026-09-24: `br` validates status on write, so only a
hand-edited JSONL broke rule 4, and the worker-identity stamp itself is retired, so rule 5
guarded a shape nobody writes anymore), all scanning the WHOLE board on every run (no staged-vs-HEAD
diff — the board is adopter-local and gitignored, so there is nothing to diff against):

  1. a line that is not JSON.
  2. an `id` that appears more than once.
  3. an OPEN bead created on or after the origin cutover (`CUTOVER` below) carrying no
     `origin:` label, or an OPEN implementable bead (task/bug/feature) carrying no
     `Probe:` line. Forward-only, no backfill: closed beads and beads created before the
     cutover are never scanned.
  6. a CLOSED bead whose `closed_at` is on or after `RULE56_CUTOVER` and which carries no
     comment naming its evidence: `GATE: receipt` must cite `receipt-at: <stamp>` matching
     an `at: <stamp>` line on another comment of the same row; `GATE: decided` must cite
     `ruling-comment: #<id>` matching a same-row comment with that id whose text starts
     `DECISION (`; `FRESH-VERIFY:`/`TRIAGE-CLOSE:` must self-cite `tree: <sha>`. A bare
     landing comment with no citation resolving against the row is RED, not a pass — the
     record cites its evidence, or it is refused. Forward-only by the bead's own
     `closed_at`: a close that happened before the cutover is never re-judged.
  7. an OPEN epic created on or after `RULE7_CUTOVER` whose title is not
     `<Name> — <what it implements>`: a Name of at most 32 characters, then ` — `, then a
     clause of at least six words (beads-standards/reference/bead-schema.md § Epic title).

Rules 1 and 2 scan every row unconditionally — they catch corruption at any lifecycle
stage. Rules 3 and 6 are each forward-only by their own cutover and their own timestamp
field (a bead's `created_at` for rule 3, a bead's `closed_at` for rule 6) —
enforcement started at each cutover and the past is not relitigated. An empty or
unreadable board exits 2 NOT-GATED, because a check that read nothing has proved
nothing. The check REPORTS; it never repairs — mutating the board would make this a
second writer of the axes it enforces.

Exit: 0 clean (at least one record scanned), 1 findings, 2 read nothing,
77 skipped (no board file — adopter-local, gitignored).
"""

import importlib.util
import json
import os
import re
import sys

_HERE = os.path.dirname(os.path.abspath(__file__))
_REGISTRY_ROOT = os.path.dirname(os.path.dirname(_HERE))  # lint/checks -> lint -> root


def _load_guard(registry_root):
    spec = importlib.util.spec_from_file_location(
        "bead_capture_guard", os.path.join(registry_root, "hooks", "bead-capture-guard.py")
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


guard = _load_guard(_REGISTRY_ROOT)
PROBE = guard.PROBE  # the same shape the runtime capture guard scans for

CUTOVER = "2026-08-23"  # rule 3: origin axis became a hard gate (engine/hooks.wiring.json _doc)
RULE56_CUTOVER = "2026-09-23"  # rule 6: forward-only from this date — earlier closes are never re-judged
RULE7_CUTOVER = "2026-09-26"  # rule 7: epic title shape — earlier epics are never re-judged
EPIC_TITLE_RE = re.compile(r"^(\S.{0,31}?) — (.+)$")
IMPLEMENTABLE = ("task", "bug", "feature")  # element4's non-exempt types
# rule 6's evidence citations — the exact tokens close-gate.sh's landing text carries
RECEIPT_CITE_RE = re.compile(r"receipt-at:\s*([^\s;]+)")
DECIDED_CITE_RE = re.compile(r"ruling-comment:\s*#(\d+)")
TREE_CITE_RE = re.compile(r"tree:\s*([0-9a-f]{4,40})")
DECISION_LINE_RE = re.compile(r"^DECISION \(")

RULE_LABELS = {
    1: "rule 1 — line is not JSON",
    2: "rule 2 — duplicate id",
    3: f"rule 3 — open bead missing origin:/Probe: (created on/after {CUTOVER})",
    6: f"rule 6 — closed bead with no cited landing record (closed on/after {RULE56_CUTOVER})",
    7: f"rule 7 — open epic title is not `<Name> — <what it implements>` (created on/after {RULE7_CUTOVER})",
}
RULE_HINTS = {
    1: "repair: fix the line to valid JSON, or remove the row",
    2: "repair: give the row a unique id — ids must be unique across the whole board",
    3: "repair: br update <id> --add-label origin:<skill>  (and add a `Probe: `...`` line "
       "to the description for an implementable bead)",
    6: "repair: close through skills/ac-implement/scripts/close-gate.sh — a GATE:/"
       "FRESH-VERIFY:/TRIAGE-CLOSE: comment must cite its evidence (receipt-at / "
       "ruling-comment / tree)",
    7: "repair: br update <id> --title '<Name ≤32> — <what the system does after it, ≥6 words>'",
}


def board_path(root):
    return os.path.join(root, ".beads", "issues.jsonl")


def _landing_cited(landing, all_comments):
    """True when a single landing comment's citation resolves against another
    comment on the SAME row — the exact cross-check close-gate.sh's own landing
    text supports (receipt-at / ruling-comment / tree)."""
    if landing.startswith("GATE: receipt"):
        m = RECEIPT_CITE_RE.search(landing)
        if not m:
            return False
        stamp = m.group(1)
        return any(
            isinstance(c, dict)
            and re.search(rf"(?m)^at:\s*{re.escape(stamp)}\s*$", str(c.get("text") or ""))
            for c in all_comments
        )
    if landing.startswith("GATE: decided"):
        m = DECIDED_CITE_RE.search(landing)
        if not m:
            return False
        return any(
            isinstance(c, dict) and str(c.get("id")) == m.group(1)
            and DECISION_LINE_RE.match(str(c.get("text") or "").strip())
            for c in all_comments
        )
    if landing.startswith(("FRESH-VERIFY:", "TRIAGE-CLOSE:")):
        return bool(TREE_CITE_RE.search(landing))
    return False


def main():
    args = sys.argv[1:]
    rule6_cutover = RULE56_CUTOVER
    root = None
    i = 0
    while i < len(args):
        if args[i] == "--rule6-cutover" and i + 1 < len(args):
            rule6_cutover = args[i + 1]
            i += 2
        elif args[i].startswith("--rule6-cutover="):
            rule6_cutover = args[i].split("=", 1)[1]
            i += 1
        elif root is None:
            root = args[i]
            i += 1
        else:
            i += 1
    if root is None:
        root = os.environ.get("LINT_ROOT", os.getcwd())
    board = board_path(root)
    rel = os.path.relpath(board, root)
    if not os.path.isfile(board):
        # The board is adopter-local and gitignored (it is each deployment's own work
        # ledger, not shipped registry content), so a checkout carrying none has
        # nothing to gate. Skip, never claim a pass. A board that EXISTS but is
        # unreadable or empty stays fail-closed below.
        print("35-board-integrity skipped: no board at .beads/issues.jsonl — the board is "
              "adopter-local (gitignored), nothing to gate")
        return 77
    try:
        with open(board, encoding="utf-8", errors="replace") as fh:
            lines = fh.read().splitlines()
    except OSError as exc:
        print(f"NOT-GATED: board unreadable: {exc} — a check that read nothing has proved nothing", file=sys.stderr)
        return 2
    if not lines:
        print("NOT-GATED: board is empty — a check that read nothing has proved nothing", file=sys.stderr)
        return 2

    violations = {n: [] for n in RULE_LABELS}
    seen_ids = {}
    scanned = 0
    for lineno, raw in enumerate(lines, 1):
        line = raw.strip()
        if not line:
            continue
        try:
            rec = json.loads(line)
        except ValueError:
            violations[1].append(f"{rel}:{lineno} — line is not JSON")
            continue
        if not isinstance(rec, dict) or "id" not in rec:
            violations[1].append(f"{rel}:{lineno} — record carries no 'id'")
            continue
        scanned += 1
        rid = rec.get("id")
        if rid in seen_ids:
            violations[2].append(f"{rel}:{lineno} — duplicate id '{rid}' (first seen at line {seen_ids[rid]})")
        else:
            seen_ids[rid] = lineno

        status = rec.get("status")

        # rule 6 — a close whose own closed_at is on/after rule6_cutover carries a
        # landing comment (GATE:/FRESH-VERIFY:/TRIAGE-CLOSE:) that cites its evidence.
        # Forward-only by the bead's own closed_at: a close that happened before the
        # cutover is never re-judged.
        if status == "closed" and str(rec.get("closed_at") or "")[:10] >= rule6_cutover:
            all_comments = rec.get("comments") or []
            landings = [
                str(c.get("text") or "").strip() for c in all_comments
                if isinstance(c, dict)
                and str(c.get("text") or "").strip().startswith(("GATE:", "FRESH-VERIFY:", "TRIAGE-CLOSE:"))
            ]
            if not landings:
                violations[6].append(
                    f"{rel}:{lineno} — closed bead '{rid}' carries no landing record; "
                    "close through skills/ac-implement/scripts/close-gate.sh — see "
                    "ac-human/references/action-loop.md")
            elif not any(_landing_cited(landing, all_comments) for landing in landings):
                violations[6].append(
                    f"{rel}:{lineno} — closed bead '{rid}' landing record cites no "
                    "evidence resolving against the row; close-gate.sh's own landing "
                    "text is bypassed — close through skills/ac-implement/scripts/close-gate.sh")

        # rules 3 & 7 — active beads (open / in_progress / blocked), forward-only by
        # created_at, never scans closed rows.
        if status not in ("open", "in_progress", "blocked"):
            continue
        created = str(rec.get("created_at") or "")[:10]
        if rec.get("issue_type") == "epic" and created >= RULE7_CUTOVER:
            m = EPIC_TITLE_RE.match(str(rec.get("title") or ""))
            if not m or len(m.group(2).split()) < 6:
                violations[7].append(
                    f"{rel}:{lineno} — {status} epic '{rid}' created {created} is titled "
                    f"'{rec.get('title')}'")
        if created >= CUTOVER:
            labels = [str(label) for label in (rec.get("labels") or [])]
            if not any(label.startswith("origin:") for label in labels):
                violations[3].append(
                    f"{rel}:{lineno} — {status} bead '{rid}' created {created} (on/after origin "
                    f"cutover {CUTOVER}) carries no origin: label")
            if (rec.get("issue_type") in IMPLEMENTABLE and "human-gate" not in labels
                    and not PROBE.search(rec.get("description") or "")):
                violations[3].append(
                    f"{rel}:{lineno} — {status} {rec.get('issue_type')} bead '{rid}' created "
                    f"{created} carries no Probe: line")

    if not any(violations.values()):
        print(f"35-board-integrity: {scanned} record(s) scanned — well-formed, ids unique, open "
              "post-cutover beads origin-tagged, implementable beads probe-bearing, close "
              "landing records clean since their cutover, post-cutover epics titled Name — clause")
        return 0

    print("FAIL 35-board-integrity: committed board violates a board-integrity rule:")
    for n in sorted(violations):
        items = violations[n]
        if not items:
            continue
        label = (
            f"rule 6 — closed bead with no cited landing record (closed on/after {rule6_cutover})"
            if n == 6
            else RULE_LABELS[n]
        )
        print(f"\n{label}:")
        for v in items:
            print(f"  - {v}")
        print(f"  {RULE_HINTS[n]}")
    return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # fail loud: a crashed check is never a pass
        print(f"FAIL 35-board-integrity: crashed: {exc}", file=sys.stderr)
        sys.exit(1)
