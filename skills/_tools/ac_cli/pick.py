"""Atomic bead selection & claim (`ac pick`) with overlap, dirty-tree, and Agent Mail checks."""
import datetime
import fnmatch
import importlib.util
import json
import os
import sqlite3
import subprocess
import sys

from .core import LockBusyError, TOOLS_DIR, repo_lock, repo_root, run_br, run_git

USAGE = """\
pick.sh / ac pick — select (and optionally atomically claim) the next eligible bead.

Usage:
  ac pick [--actor NAME] [--burned "id id …"] [--claim]   -> `<id>`, `EPIC <id>`, or `DRY`
  ac pick --count [--actor NAME]                          -> eligible pool size

Exit codes:
  0  picked or counted
  1  DRY (no eligible bead)
  2  NOT-GATED (a br read, autopilot config, or lock failed — never read as DRY)"""

EXCLUDED_LABELS = {"epic", "human-gate", "device", "unrefined", "conductor"}


def _load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _load_bead():
    bead_path = os.environ.get("BEAD_PY_TOOL") or os.path.join(TOOLS_DIR, "bead.py")
    if os.path.realpath(bead_path) == os.path.realpath(os.path.join(TOOLS_DIR, "bead.py")):
        if TOOLS_DIR not in sys.path:
            sys.path.insert(0, TOOLS_DIR)
        import bead
        return bead
    return _load_module("bead_custom", bead_path)


def _br_json(args):
    r = run_br(args)
    if r.returncode != 0:
        return None
    out = (r.stdout or "").strip()
    if not out:
        return None
    try:
        data = json.loads(out)
    except json.JSONDecodeError:
        return None
    if isinstance(data, dict) and data.get("error"):
        return None
    return data


def _rows_of(data):
    if isinstance(data, dict) and isinstance(data.get("issues"), list):
        return data["issues"]
    if isinstance(data, list):
        return data
    return None


def _norm_path(p):
    p = p.strip()
    while p.startswith("./"):
        p = p[2:]
    return p


def _delivers_paths(bead_mod, row):
    return {
        _norm_path(p)
        for d in bead_mod.delivers(row.get("description") or "")
        for p in d["paths"]
        if p
    }


def _dirty_tracked_files():
    if os.environ.get("AC2_PICK_IGNORE_DIRTY") == "1":
        return set()
    if run_git(["rev-parse", "--is-inside-work-tree"]).stdout.strip() != "true":
        return set()
    r = run_git(["status", "--porcelain", "--untracked-files=no"])
    if r.returncode != 0:
        return set()
    dirty = set()
    for line in r.stdout.splitlines():
        if len(line) < 4:
            continue
        p = line[3:]
        if " -> " in p:
            p = p.split(" -> ", 1)[1]
        p = _norm_path(p)
        if p and not p.startswith(".beads/"):
            dirty.add(p)
    return dirty


def _agent_mail_reserved_patterns(actor):
    """Read active, unexpired exclusive Agent Mail reservations held by OTHER agents.

    Degrades silently to empty set if Agent Mail DB or project key is absent or unreadable.
    """
    if os.environ.get("AC2_PICK_IGNORE_MAIL") == "1":
        return []
    db = os.environ.get("AC2_MAIL_DB") or ""
    key = os.environ.get("AC2_MAIL_PROJECT_KEY") or ""
    if not db or not key:
        roster_path = os.path.join(TOOLS_DIR, "agent-roster.py")
        if not os.path.isfile(roster_path):
            return []
        try:
            roster = _load_module("ac_agent_roster", roster_path)
            if not db:
                db = roster.db_path()
            if not key:
                root = repo_root()
                if root:
                    key, _ = roster.project_key(root)
        except Exception:
            return []
    if not db or not key or not os.path.isfile(db):
        return []

    base = os.path.basename(key.rstrip("/")) or key
    now = datetime.datetime.now(datetime.timezone.utc)
    patterns = []
    con = None
    try:
        con = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=2)
        rows = con.execute(
            "SELECT a.name, r.path_pattern, r.expires_ts "
            "FROM file_reservations r "
            "JOIN agents a ON a.id = r.agent_id "
            "JOIN projects p ON p.id = r.project_id "
            "WHERE (p.human_key = ? OR p.human_key = ? OR p.human_key LIKE ?) "
            "  AND r.released_ts IS NULL AND r.exclusive = 1",
            (key, base, f"%/{base}"),
        ).fetchall()
        for holder, pat, exp in rows:
            if actor and holder == actor:
                continue
            if exp:
                try:
                    ts = datetime.datetime.fromisoformat(str(exp).replace("Z", "+00:00"))
                    if ts.tzinfo is None:
                        ts = ts.replace(tzinfo=datetime.timezone.utc)
                    if ts <= now:
                        continue
                except ValueError:
                    pass
            norm = _norm_path(str(pat or ""))
            if norm:
                patterns.append(norm)
    except sqlite3.Error:
        return []
    finally:
        if con is not None:
            con.close()
    return patterns


def _matches_any_pattern(path, patterns):
    for pat in patterns:
        if path == pat or fnmatch.fnmatch(path, pat):
            return True
    return False


def _autopilot_gate(ready_rows, bead_mod):
    """Return (cap, protected_ids, error_msg). error_msg is None on success."""
    ap_tool = os.environ.get("AUTOPILOT_TOOL") or os.path.join(TOOLS_DIR, "autopilot.sh")
    r_act = subprocess.run(["bash", ap_tool, "active"], capture_output=True, text=True)
    if r_act.returncode == 1:
        return None, set(), None
    if r_act.returncode != 0:
        return None, set(), "NOT-GATED: autopilot config unreadable"

    r_cap = subprocess.run(["bash", ap_tool, "get", "max_priority"], capture_output=True, text=True)
    if r_cap.returncode != 0:
        return None, set(), "NOT-GATED: autopilot max_priority unreadable"
    try:
        cap = int(r_cap.stdout.strip())
    except ValueError:
        return None, set(), "NOT-GATED: autopilot max_priority unreadable"

    by_id = {}
    all_paths = set()
    for r in ready_rows:
        ps = [p for d in bead_mod.delivers(r.get("description") or "") for p in d["paths"] if p]
        if ps:
            by_id[r["id"]] = ps
            all_paths.update(ps)

    protected_ids = set()
    if all_paths:
        r_prot = subprocess.run(
            ["bash", ap_tool, "protected", *sorted(all_paths)],
            capture_output=True,
            text=True,
        )
        if r_prot.returncode > 1:
            return None, set(), "NOT-GATED: autopilot protect could not be applied"
        if r_prot.returncode == 0:
            hits = set(r_prot.stdout.splitlines())
            for bid, ps in by_id.items():
                if any(p in hits for p in ps):
                    protected_ids.add(bid)

    return cap, protected_ids, None


def _not_gated(msg):
    print(msg, file=sys.stderr)
    print("NEXT: handback", file=sys.stderr)
    return 2


def _run_pick(actor, burned, count_only, do_claim):
    ready_raw = _br_json(["ready", "--json", "-l", "refined", "--limit", "0"])
    ready_rows = _rows_of(ready_raw)
    if ready_rows is None:
        return _not_gated("NOT-GATED: br ready failed")

    try:
        bead_mod = _load_bead()
    except Exception as exc:
        return _not_gated(f"NOT-GATED: bead.py unreadable — {exc}")

    cap, protected_ids, ap_err = _autopilot_gate(ready_rows, bead_mod)
    if ap_err:
        return _not_gated(ap_err)

    inprog_raw = _br_json(["list", "--status", "in_progress", "--json", "--limit", "0"])
    inprog_rows = _rows_of(inprog_raw)
    if inprog_rows is None:
        return _not_gated("NOT-GATED: br list --status in_progress failed")

    held_paths = set()
    for r in inprog_rows:
        if r.get("status") == "in_progress":
            held_paths |= _delivers_paths(bead_mod, r)
    dirty_paths = _dirty_tracked_files()
    mail_patterns = _agent_mail_reserved_patterns(actor)

    # Filter and sort eligible candidates (bugs -> other work -> epics; priority -> age).
    candidates = []
    for r in ready_rows:
        if r.get("status") != "open":
            continue
        prio = r.get("priority")
        if prio is None:
            prio = 99
        if cap is not None and prio > cap:
            continue
        itype = r.get("issue_type") or ""
        if itype == "decision":
            continue
        labels = set(r.get("labels") or [])
        if labels & EXCLUDED_LABELS:
            continue
        assignee = r.get("assignee") or ""
        if assignee and assignee != actor:
            continue
        if (r.get("title") or "").startswith("PREMISE-FAILED:"):
            continue
        candidates.append(r)

    def _sort_key(r):
        itype = r.get("issue_type") or ""
        bucket = 0 if itype == "bug" else (2 if itype == "epic" else 1)
        return (bucket, r.get("priority") if r.get("priority") is not None else 99, r.get("created_at") or "")

    candidates.sort(key=_sort_key)

    # Memoized read_bead cache for sensitive-prod DECISION-edge checks.
    bead_cache = {}

    def cached_read(bid):
        if bid not in bead_cache:
            bead_cache[bid] = bead_mod.read_bead(bid)
        return bead_cache[bid]

    eligible_count = 0
    for r in candidates:
        bid = r["id"]
        if bid in burned:
            continue
        rp = _delivers_paths(bead_mod, r)
        if held_paths & rp:
            print(f"OVERLAP {bid}", file=sys.stderr)
            continue
        if dirty_paths & rp:
            print(f"DIRTY {bid}", file=sys.stderr)
            continue
        if mail_patterns and any(_matches_any_pattern(p, mail_patterns) for p in rp):
            print(f"RESERVED {bid}", file=sys.stderr)
            continue
        if bid in protected_ids:
            print(f"PROTECTED {bid}", file=sys.stderr)
            continue

        labels = set(r.get("labels") or [])
        if "sensitive-prod" in labels:
            canon, err = cached_read(bid)
            if err:
                return _not_gated(f"NOT-GATED: bead.py could not read the DECISION edges — ERR\t{bid}\t{err}")
            total = closed_n = 0
            for blocker in bead_mod.blocking_ids(canon):
                bcanon, berr = cached_read(blocker)
                if berr:
                    return _not_gated(f"NOT-GATED: bead.py could not read the DECISION edges — ERR\t{bid}\t{berr}")
                if (bcanon.get("title") or "").startswith("DECISION"):
                    total += 1
                    if bcanon.get("status") == "closed":
                        closed_n += 1
            if closed_n == 0:
                if total > 0:
                    print(f"GATED {bid}", file=sys.stderr)
                else:
                    print(f"MALFORMED {bid}: no DECISION blocks edge", file=sys.stderr)
                continue

        if count_only:
            eligible_count += 1
            continue

        if do_claim:
            cl = run_br(["update", bid, "--claim", "--actor", actor, "--json"])
            combined = (cl.stdout or "") + (cl.stderr or "")
            if cl.returncode != 0 or "VALIDATION_FAILED" in combined or '"error"' in combined:
                print(f"CLAIM-LOST {bid}", file=sys.stderr)
                continue

        if r.get("issue_type") == "epic":
            print(f"EPIC {bid}")
        else:
            print(bid)
        return 0

    if count_only:
        print(eligible_count)
        return 0
    print("DRY")
    return 1


def cmd_pick(args):
    """CLI handler for `ac pick`."""
    actor = ""
    burned_str = ""
    count_only = False
    do_claim = False
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-h", "--help"):
            print(USAGE)
            return 0
        if a == "--actor" and i + 1 < len(args):
            actor = args[i + 1]
            i += 2
        elif a == "--burned" and i + 1 < len(args):
            burned_str = args[i + 1]
            i += 2
        elif a == "--count":
            count_only = True
            i += 1
        elif a == "--claim":
            do_claim = True
            i += 1
        else:
            print(f"pick.sh: unknown argument: {a}", file=sys.stderr)
            return 2

    if do_claim:
        if count_only:
            print("pick.sh: --claim cannot be combined with --count", file=sys.stderr)
            return 2
        if not actor:
            print("pick.sh: --claim requires --actor NAME", file=sys.stderr)
            return 2

    burned = {tok for tok in burned_str.split() if tok}

    if do_claim:
        timeout = int(os.environ.get("AC2_PICK_TIMEOUT") or "30")
        try:
            with repo_lock("ac-pick.lock", timeout=timeout, env_var="_AC2_PICK_LOCKED"):
                return _run_pick(actor, burned, count_only, do_claim)
        except LockBusyError:
            return _not_gated(f"NOT-GATED: pick lock busy for {timeout}s")

    return _run_pick(actor, burned, count_only, do_claim)
