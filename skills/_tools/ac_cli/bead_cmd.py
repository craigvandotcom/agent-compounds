"""Bead stamping gate (`ac bead stamp`, shimmed by `stamp-refined.sh`)."""
import json
import os
import re
import subprocess
import sys

from ac_cli.core import TOOLS_DIR, repo_root, run_br

_HELP_TEXT = """ac bead — bead gate commands.

Usage:
  ac bead stamp <bead-id> [<bead-id>...] [--path-label <label>]

Exit 0  stamped (every bead passed and verified on read-back)
Exit 1  refused (content gate unmet; stale `refined` stripped if held)
Exit 2  cannot-check / WRITE-FAILED (nothing mutated)
"""

_DECISION_RE = re.compile(r"^DECISION \([^)]+\):")
_FIXPOINT_START_RE = re.compile(r"^POLISH-FIXPOINT:")
_FIXPOINT_FULL_RE = re.compile(r"^POLISH-FIXPOINT:\s.*rounds=(\d+).*sha256=[0-9a-f]{8,}")
_PROBE_RE = re.compile(r"Probe: `([^`]*)`")


def _show_one(bead_id):
    r = run_br(["show", "--json", bead_id])
    if r.returncode != 0 or not r.stdout.strip():
        return None
    try:
        data = json.loads(r.stdout)
    except ValueError:
        return None
    if isinstance(data, list):
        return data[0] if data and isinstance(data[0], dict) else None
    return data if isinstance(data, dict) else None


def _downgrade(bead_id, why):
    row = _show_one(bead_id)
    if row is None:
        print(
            f"stamp_refined: WRITE-FAILED {bead_id} — cannot re-read the board before the downgrade",
            file=sys.stderr,
        )
        return 2
    labels = row.get("labels") or []
    if "refined" not in labels:
        return 0
    run_br(["label", "remove", bead_id, "refined"])
    run_br(["label", "add", bead_id, "unrefined"])
    row_now = _show_one(bead_id)
    if row_now is None:
        print(
            f"stamp_refined: WRITE-FAILED {bead_id} — cannot re-read the board after the downgrade",
            file=sys.stderr,
        )
        return 2
    labels_now = [str(lb) for lb in (row_now.get("labels") or []) if isinstance(lb, str)]
    if "refined" in labels_now or "unrefined" not in labels_now:
        print(
            f"stamp_refined: WRITE-FAILED {bead_id} — the board holds: [{','.join(labels_now)}]",
            file=sys.stderr,
        )
        return 2
    print(
        f"stamp_refined: DOWNGRADED {bead_id} — stripped a stale 'refined' stamp ({why}); "
        "it returns to the refine lane.",
        file=sys.stderr,
    )
    return 0


def _stamp_one(bead_id, path_label):
    if not bead_id:
        print("stamp_refined: no bead id given", file=sys.stderr)
        return 2

    bead_py_tool = os.environ.get("BEAD_PY_TOOL") or os.path.join(TOOLS_DIR, "bead.py")
    bead_py_check_tool = os.environ.get("BEAD_PY_CHECK_TOOL") or bead_py_tool
    try:
        check_timeout = float(os.environ.get("BEAD_PY_CHECK_TIMEOUT", "600"))
    except ValueError:
        check_timeout = 600.0

    if not os.path.isfile(bead_py_tool):
        print(
            f"stamp_refined: FATAL — bead.py not found at '{bead_py_tool}'; refusing to stamp {bead_id}",
            file=sys.stderr,
        )
        return 2

    meta = _show_one(bead_id)
    if meta is None:
        print(
            f"stamp_refined: REFUSED {bead_id} — could not re-read the bead; refusing rather than "
            "guessing. No label written.",
            file=sys.stderr,
        )
        return 2

    labels = meta.get("labels")
    if labels is None:
        labels = []
    if not isinstance(labels, list):
        print(
            f"stamp_refined: REFUSED {bead_id} — could not read labels to check for human-gate; "
            "refusing rather than guessing. No label written.",
            file=sys.stderr,
        )
        return 2

    # 1. HUMAN-GATE leg
    if "human-gate" in labels:
        print(
            f"stamp_refined: REFUSED {bead_id} — human-gate: co-present with a stamp attempt; "
            "a human-gate bead is a decision/action for a human and never carries refined. "
            "No label written.",
            file=sys.stderr,
        )
        dg = _downgrade(bead_id, "human-gate co-present")
        return dg if dg != 0 else 1

    # 2. RULING-STALENESS leg
    comments = meta.get("comments")
    if comments is None:
        comments = []
    if not isinstance(comments, list):
        print(
            f"stamp_refined: REFUSED {bead_id} — could not read comments to check for a ruling; "
            "refusing rather than guessing. No label written.",
            file=sys.stderr,
        )
        return 2

    ruling_idx = -1
    receipt_idx = -1
    for idx, c in enumerate(comments):
        if not isinstance(c, dict):
            continue
        txt = c.get("text")
        if not isinstance(txt, str):
            continue
        if _DECISION_RE.search(txt):
            ruling_idx = idx
        if _FIXPOINT_START_RE.search(txt):
            receipt_idx = idx

    if ruling_idx >= 0 and receipt_idx < ruling_idx:
        print(
            f"stamp_refined: REFUSED {bead_id} — STALE-RULING: a DECISION ruling is newer than "
            "the bead's last polish receipt (or no receipt exists at all); the ruled text has not "
            "been re-graded. Re-polish the bead against the ruling, then re-stamp. No label written.",
            file=sys.stderr,
        )
        dg = _downgrade(bead_id, "DECISION ruling newer than the last fixpoint receipt")
        return dg if dg != 0 else 1

    # 3. DEVICE-UNLABELLED leg
    desc = meta.get("description") or ""
    all_probes = _PROBE_RE.findall(desc) if isinstance(desc, str) else []
    if any("DEVICE VERDICT" in p for p in all_probes) and "device" not in labels:
        print(
            f"stamp_refined: REFUSED {bead_id} — DEVICE-UNLABELLED: a probe waits on a DEVICE "
            f"VERDICT but the bead lacks the 'device' label. Add it: br update {bead_id} "
            "--add-label device. No label written.",
            file=sys.stderr,
        )
        dg = _downgrade(bead_id, "device verdict without device label")
        return dg if dg != 0 else 1

    # 4. FIXPOINT RECEIPT leg
    last_rounds = None
    for c in comments:
        if not isinstance(c, dict) or not isinstance(c.get("text"), str):
            continue
        for line in c["text"].splitlines():
            m = _FIXPOINT_FULL_RE.match(line)
            if m:
                last_rounds = int(m.group(1))
    if last_rounds is None:
        print(
            f"stamp_refined: REFUSED {bead_id} — no conforming fixpoint receipt (expected a "
            "'POLISH-FIXPOINT: … rounds=<n> sha256=<digest>' comment from "
            "skills/_tools/polish-fixpoint.sh). No label written.",
            file=sys.stderr,
        )
        dg = _downgrade(bead_id, "no conforming fixpoint receipt")
        return dg if dg != 0 else 1
    if last_rounds < 2:
        print(
            f"stamp_refined: REFUSED {bead_id} — fixpoint receipt records rounds={last_rounds}; "
            "a clean FIRST round proves nothing, so a fixpoint needs a clean round >= 2. "
            "No label written.",
            file=sys.stderr,
        )
        dg = _downgrade(bead_id, "fixpoint receipt below rounds=2")
        return dg if dg != 0 else 1

    # 5. ONE-BEAD CHECK GATE via `bead.py check <id>` from caller's repo root
    bpc_root = repo_root()
    if not bpc_root:
        print(
            f"stamp_refined: REFUSED {bead_id} — could not resolve the caller's own repo root "
            "(not inside a git repo?) to run bead.py check; refusing rather than guessing. "
            "No label written.",
            file=sys.stderr,
        )
        return 2

    try:
        r = subprocess.run(
            [sys.executable, bead_py_check_tool, "check", bead_id],
            cwd=bpc_root,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
            timeout=check_timeout,
        )
        bpc_rc = r.returncode
        bpc_out = r.stdout or ""
    except subprocess.TimeoutExpired:
        bpc_rc = 124
        bpc_out = ""
    except OSError as exc:
        bpc_rc = 127
        bpc_out = str(exc)

    if bpc_rc == 1:
        if bpc_out:
            sys.stderr.write(bpc_out if bpc_out.endswith("\n") else bpc_out + "\n")
        print(
            f"stamp_refined: REFUSED {bead_id} — bead.py check refused (above); no label written.",
            file=sys.stderr,
        )
        dg = _downgrade(bead_id, "bead.py check refused")
        return dg if dg != 0 else 1
    if bpc_rc != 0:
        if bpc_out:
            sys.stderr.write(bpc_out if bpc_out.endswith("\n") else bpc_out + "\n")
        print(
            f"stamp_refined: REFUSED {bead_id} — bead.py check could not be run (exit {bpc_rc}: "
            "NOT-GATED or timed out); refusing rather than guessing. No label written.",
            file=sys.stderr,
        )
        return 2

    # 6. STAMP + READ-BACK
    run_br(["label", "remove", bead_id, "unrefined"])
    run_br(["label", "add", bead_id, "refined"])
    run_br(["label", "add", bead_id, path_label])

    row_now = _show_one(bead_id)
    if row_now is None:
        print(
            f"stamp_refined: WRITE-FAILED {bead_id} — cannot re-read the board after the stamp",
            file=sys.stderr,
        )
        return 2
    labels_now = [str(lb) for lb in (row_now.get("labels") or []) if isinstance(lb, str)]
    if "refined" not in labels_now or "unrefined" in labels_now or path_label not in labels_now:
        print(
            f"stamp_refined: WRITE-FAILED {bead_id} — the board holds: [{','.join(labels_now)}]",
            file=sys.stderr,
        )
        return 2

    print(f"stamp_refined: STAMPED {bead_id} ({path_label})")
    return 0


def cmd_bead(args):
    """CLI handler for `ac bead`."""
    if not args or args[0] in ("-h", "--help"):
        print(_HELP_TEXT.strip())
        return 0
    sub, rest = args[0], args[1:]
    if sub != "stamp":
        print(f"ac bead: unknown subcommand '{sub}' (expected: stamp)", file=sys.stderr)
        return 2
    if rest and rest[0] in ("-h", "--help"):
        print(_HELP_TEXT.strip())
        return 0

    path_label = os.environ.get("REFINE_PATH") or "refine-full"
    ids = []
    i = 0
    while i < len(rest):
        if rest[i] == "--path-label":
            if i + 1 < len(rest) and rest[i + 1]:
                path_label = rest[i + 1]
            i += 2
        else:
            ids.append(rest[i])
            i += 1

    if not ids:
        print("stamp_refined: no bead id given", file=sys.stderr)
        return 2

    rc = 0
    for bid in ids:
        r = _stamp_one(bid, path_label)
        if r != 0 and rc == 0:
            rc = r
    return rc
