"""Autonomy & ops commands (`ac recover`, `ac doctor`, `ac rule`, `ac propose`, `ac land`)."""
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

from ac_cli.chore import cmd_chore
from ac_cli.close import _human_is_authorized, _read_humans, cmd_close
from ac_cli.core import TOOLS_DIR, repo_root, resolve_trunk, run_br, run_git


def _norm_tokens(text):
    return set(re.findall(r"[a-z0-9]+", (text or "").lower()))


def _title_similar(a, b):
    na = " ".join(sorted(_norm_tokens(a)))
    nb = " ".join(sorted(_norm_tokens(b)))
    if not na or not nb:
        return False
    if na == nb:
        return True
    ta, tb = _norm_tokens(a), _norm_tokens(b)
    if not ta or not tb:
        return False
    return (len(ta & tb) / len(ta | tb)) >= 0.75


def _coordination_snapshot(root):
    """Run agent-roster.py --snapshot and read coordination status.

    Returns (status_dict, error_message). Fail-closed on any missing/bad read.
    """
    roster_py = os.path.join(TOOLS_DIR, "agent-roster.py")
    if not os.path.isfile(roster_py):
        return None, f"agent-roster.py missing at {roster_py}"

    snap_dir = tempfile.mkdtemp(prefix="ac-recover-snap.")
    try:
        r = subprocess.run(
            [sys.executable, roster_py, "--snapshot", snap_dir],
            cwd=root,
            capture_output=True,
            text=True,
        )
        if r.returncode != 0:
            detail = (r.stderr or r.stdout).strip()
            return None, f"agent-roster.py --snapshot failed (rc={r.returncode}): {detail}"

        agents_path = ""
        res_path = ""
        for line in r.stdout.splitlines():
            s = line.strip()
            if s.endswith("agents.json") and os.path.isfile(s):
                agents_path = s
            elif s.endswith("reservations.json") and os.path.isfile(s):
                res_path = s
        if not agents_path or not res_path:
            # Fallback to canonical filenames inside snap_dir
            for fn in os.listdir(snap_dir):
                fp = os.path.join(snap_dir, fn)
                if "agent" in fn and fn.endswith(".json"):
                    agents_path = agents_path or fp
                elif "reserv" in fn and fn.endswith(".json"):
                    res_path = res_path or fp
        if not agents_path or not res_path:
            return None, f"snapshot files not found in {snap_dir}"

        c = run_br(
            [
                "coordination",
                "status",
                "--json",
                "--agents",
                agents_path,
                "--reservations",
                res_path,
            ],
            cwd=root,
        )
        if c.returncode != 0 or not c.stdout.strip():
            detail = (c.stderr or c.stdout).strip()
            return None, f"br coordination status failed (rc={c.returncode}): {detail}"
        try:
            data = json.loads(c.stdout)
        except ValueError as exc:
            return None, f"br coordination status returned invalid JSON: {exc}"
        return data, None
    finally:
        shutil.rmtree(snap_dir, ignore_errors=True)


def _classify_claims(coord_data):
    """Return (fresh, reclaimable, observe) lists of claim dicts."""
    claims = coord_data.get("claims") if isinstance(coord_data, dict) else []
    if not isinstance(claims, list):
        claims = []
    fresh, reclaimable, observe = [], [], []
    for cl in claims:
        if not isinstance(cl, dict):
            continue
        assessment = str(cl.get("assessment") or cl.get("state") or "").lower()
        can_reclaim = bool(cl.get("reclaim_allowed_by_policy")) and not bool(
            cl.get("required_human_confirmation")
        )
        if assessment == "fresh":
            fresh.append(cl)
        elif can_reclaim:
            reclaimable.append(cl)
        else:
            observe.append(cl)
    return fresh, reclaimable, observe


def cmd_recover(args):
    """CLI handler for `ac recover`."""
    actor = os.environ.get("AC_CHORE_IDENTITY") or "ac-recover"
    dry_run = False
    as_json = False
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-h", "--help"):
            print("Usage: ac recover [--actor <name>] [--dry-run] [--json]")
            return 0
        if a == "--actor":
            actor = args[i + 1] if i + 1 < len(args) else actor
            i += 2
        elif a == "--dry-run":
            dry_run = True
            i += 1
        elif a == "--json":
            as_json = True
            i += 1
        else:
            print(f"ac recover: unknown argument '{a}'", file=sys.stderr)
            return 2

    root = repo_root()
    if not root:
        print("NOT-GATED: ac recover must run inside a git repository", file=sys.stderr)
        return 2

    coord, err = _coordination_snapshot(root)
    if err:
        print(f"UNKNOWN: {err}", file=sys.stderr)
        return 2

    fresh, reclaimable, observe = _classify_claims(coord)
    reclaimed = []
    failed = []
    for cl in reclaimable:
        bid = str(cl.get("issue_id") or cl.get("id") or "")
        if not bid:
            continue
        if dry_run:
            reclaimed.append(bid)
            continue
        u = run_br(["update", bid, "--status", "open", "--assignee", "", "--actor", actor], cwd=root)
        if u.returncode == 0:
            run_br(
                [
                    "comments",
                    "add",
                    bid,
                    f"RECOVERED: dead/stale claim released by ac recover ({actor})",
                ],
                cwd=root,
            )
            reclaimed.append(bid)
        else:
            failed.append(bid)

    summary = {
        "fresh": len(fresh),
        "reclaimable": len(reclaimable),
        "observe": len(observe),
        "reclaimed": reclaimed,
        "failed": failed,
        "dry_run": dry_run,
    }
    if as_json:
        print(json.dumps(summary))
    else:
        verb = "would reclaim" if dry_run else "reclaimed"
        print(
            f"ac recover: fresh={len(fresh)} reclaimable={len(reclaimable)} "
            f"observe={len(observe)} {verb}={len(reclaimed)}"
        )
        for bid in reclaimed:
            print(f"  {verb}: {bid}")
        for bid in failed:
            print(f"  FAILED: {bid}", file=sys.stderr)
    return 2 if failed else 0


def cmd_doctor(args):
    """CLI handler for `ac doctor` — one-shot factory preflight."""
    as_json = False
    for a in args:
        if a in ("-h", "--help"):
            print("Usage: ac doctor [--json] — one-shot factory health & preflight check.")
            return 0
        if a == "--json":
            as_json = True
        else:
            print(f"ac doctor: unknown argument '{a}'", file=sys.stderr)
            return 2

    root = repo_root()
    if not root:
        print("NOT-GATED: ac doctor must run inside a git repository", file=sys.stderr)
        return 2

    trunk, terr = resolve_trunk(cwd=root, quiet=True)
    branch = run_git(["rev-parse", "--abbrev-ref", "HEAD"], cwd=root).stdout.strip()
    dirty_lines = [
        ln
        for ln in run_git(["status", "--porcelain", "--untracked-files=no"], cwd=root).stdout.splitlines()
        if ln.strip()
    ]

    list_r = run_br(["list", "--status", "open", "--limit", "0", "--json"], cwd=root)
    open_count = None
    human_gates = None
    if list_r.returncode == 0 and list_r.stdout.strip():
        try:
            raw = json.loads(list_r.stdout)
            issues = raw.get("issues", []) if isinstance(raw, dict) else (raw if isinstance(raw, list) else [])
            open_count = len(issues)
            human_gates = sum(
                1
                for iss in issues
                if isinstance(iss, dict) and "human-gate" in (iss.get("labels") or [])
            )
        except ValueError:
            pass

    coord, cerr = _coordination_snapshot(root)
    if coord is not None:
        fresh, reclaimable, observe = _classify_claims(coord)
        coord_summary = {
            "status": "ok",
            "fresh": len(fresh),
            "reclaimable": len(reclaimable),
            "observe": len(observe),
        }
    else:
        coord_summary = {"status": "unknown", "error": cerr}

    branch_ok = bool(trunk and branch == trunk)
    report = {
        "root": root,
        "branch": branch,
        "trunk": trunk or terr,
        "branch_ok": branch_ok,
        "dirty_tracked": len(dirty_lines),
        "open_beads": open_count,
        "human_gates": human_gates,
        "coordination": coord_summary,
    }
    if as_json:
        print(json.dumps(report))
    else:
        print(f"ac doctor: {os.path.basename(root)} ({branch} vs trunk={trunk or 'UNKNOWN'})")
        print(f"  tree:         {'clean' if not dirty_lines else f'{len(dirty_lines)} dirty tracked'}")
        print(f"  board:        open={open_count if open_count is not None else 'UNKNOWN'} human-gate={human_gates if human_gates is not None else 'UNKNOWN'}")
        if coord_summary["status"] == "ok":
            print(
                f"  coordination: fresh={coord_summary['fresh']} "
                f"reclaimable={coord_summary['reclaimable']} observe={coord_summary['observe']}"
            )
        else:
            print(f"  coordination: UNKNOWN ({coord_summary['error']})")

    if open_count is None or coord_summary["status"] != "ok":
        return 2
    if not branch_ok or coord_summary["reclaimable"] > 0:
        return 1
    return 0


def cmd_rule(args):
    """CLI handler for `ac rule` — record an authorized human ruling, close, and land."""
    if not args or args[0] in ("-h", "--help"):
        print(
            "Usage: ac rule <bead-id> --human <name> --decision \"<choice — why>\" "
            "--reason \"<close reason>\" [--no-land]"
        )
        return 0

    bead_id = ""
    human = ""
    decision = ""
    reason = ""
    no_land = False
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--human":
            human = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--decision":
            decision = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--reason":
            reason = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--no-land":
            no_land = True
            i += 1
        elif a.startswith("-"):
            print(f"ac rule: unknown option '{a}'", file=sys.stderr)
            return 2
        else:
            if not bead_id:
                bead_id = a
            else:
                print(f"ac rule: unexpected argument '{a}'", file=sys.stderr)
                return 2
            i += 1

    if not bead_id or not human or not decision or not reason:
        print("ac rule: <bead-id>, --human, --decision, and --reason are all required", file=sys.stderr)
        return 2

    root = repo_root() or os.getcwd()
    humans_csv = _read_humans(root)
    if not _human_is_authorized(human, humans_csv):
        print(
            f"REFUSED [unauthorized-human]: '{human}' is not in this board's humans: list ({humans_csv or '<empty>'})",
            file=sys.stderr,
        )
        return 1

    tf = ""
    try:
        fd, tf = tempfile.mkstemp(prefix="ac-rule.")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(f"DECISION ({human}): {decision}\n")
        c = run_br(["comments", "add", bead_id, "-f", tf], cwd=root)
        if c.returncode != 0:
            print(f"ac rule: failed to post DECISION comment: {c.stderr.strip()}", file=sys.stderr)
            return 2
    finally:
        if tf:
            try:
                os.unlink(tf)
            except OSError:
                pass

    rc = cmd_close([bead_id, "--reason", reason, "--actor", human, "--root", root])
    if rc != 0:
        return rc

    if not no_land:
        return cmd_chore(
            ["land", "--actor", human, "--message", f"chore(beads): human ruling on {bead_id}"]
        )
    return 0


def cmd_propose(args):
    """CLI handler for `ac propose` — deduped finding/proposal bead filer."""
    if not args or args[0] in ("-h", "--help"):
        print(
            "Usage: ac propose --title <t> --origin <skill> --body-file <f> "
            "[--type task|bug] [--priority 2] [--parent <id>] [--label <l>...]"
        )
        return 0

    title = ""
    origin = ""
    body_file = ""
    issue_type = "task"
    priority = "2"
    parent = ""
    labels = []
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--title":
            title = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--origin":
            origin = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--body-file":
            body_file = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--type":
            issue_type = args[i + 1] if i + 1 < len(args) else "task"
            i += 2
        elif a == "--priority":
            priority = args[i + 1] if i + 1 < len(args) else "2"
            i += 2
        elif a == "--parent":
            parent = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--label":
            if i + 1 < len(args) and args[i + 1]:
                labels.append(args[i + 1])
            i += 2
        else:
            print(f"ac propose: unknown option '{a}'", file=sys.stderr)
            return 2

    if not title or not origin or not body_file:
        print("ac propose: --title, --origin, and --body-file are required", file=sys.stderr)
        return 2
    if not os.path.isfile(body_file):
        print(f"ac propose: body file not found: {body_file}", file=sys.stderr)
        return 2

    # Dedup against open beads
    list_r = run_br(["list", "--status", "open", "--limit", "0", "--json"])
    if list_r.returncode != 0 or not list_r.stdout.strip():
        print("NOT-GATED: br list refused — cannot dedup proposal", file=sys.stderr)
        return 2
    try:
        raw = json.loads(list_r.stdout)
        issues = raw.get("issues", []) if isinstance(raw, dict) else (raw if isinstance(raw, list) else [])
    except ValueError:
        print("NOT-GATED: br list returned invalid JSON", file=sys.stderr)
        return 2

    for iss in issues:
        if not isinstance(iss, dict):
            continue
        existing_title = str(iss.get("title") or "")
        if _title_similar(title, existing_title):
            print(f"DUPLICATE {iss.get('id')}: {existing_title}")
            return 0

    all_labels = [f"origin:{origin}"] + [lb for lb in labels if not lb.startswith("origin:")]
    create_args = [
        "create",
        "--title",
        title,
        "--type",
        issue_type,
        "--priority",
        str(priority),
        "--labels",
        ",".join(all_labels),
        "--description-file",
        body_file,
        "--json",
    ]
    if parent:
        create_args += ["--parent", parent]

    cr = run_br(create_args)
    if cr.returncode != 0:
        print(f"ac propose: br create failed: {(cr.stderr or cr.stdout).strip()}", file=sys.stderr)
        return 2
    new_id = ""
    try:
        out = json.loads(cr.stdout)
        if isinstance(out, dict):
            new_id = str(out.get("id") or "")
        elif isinstance(out, list) and out and isinstance(out[0], dict):
            new_id = str(out[0].get("id") or "")
    except ValueError:
        new_id = cr.stdout.strip()
    print(f"FILED {new_id or '<created>'}: {title}")
    return 0


def cmd_land(args):
    """CLI handler for `ac land` — zsh-safe session teardown & close-out."""
    if not args or args[0] in ("-h", "--help"):
        print("Usage: ac land --run <run-id> --actor <name> [--message <subj>] [--path <p>...] [--no-push]")
        return 0

    run_id = ""
    actor = ""
    message = ""
    paths = []
    no_push = False
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--run":
            run_id = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--actor":
            actor = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--message":
            message = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--path":
            if i + 1 < len(args) and args[i + 1]:
                paths.append(args[i + 1])
            i += 2
        elif a == "--no-push":
            no_push = True
            i += 1
        else:
            print(f"ac land: unknown option '{a}'", file=sys.stderr)
            return 2

    if not actor:
        print("ac land: --actor is required", file=sys.stderr)
        return 2

    # 1. Sweep run-scoped temp files without zsh nomatch failure
    removed = 0
    if run_id:
        tmp_dir = os.environ.get("TMPDIR") or "/tmp"
        for fp in glob.glob(os.path.join(tmp_dir, f"ac-*{run_id}*")):
            try:
                if os.path.isdir(fp):
                    shutil.rmtree(fp, ignore_errors=True)
                else:
                    os.unlink(fp)
                removed += 1
            except OSError:
                pass

    # 2. Check for orphan in_progress claims held by this actor
    list_r = run_br(["list", "--status", "in_progress", "--limit", "0", "--json"])
    if list_r.returncode == 0 and list_r.stdout.strip():
        try:
            raw = json.loads(list_r.stdout)
            issues = raw.get("issues", []) if isinstance(raw, dict) else (raw if isinstance(raw, list) else [])
            orphans = [
                str(iss.get("id"))
                for iss in issues
                if isinstance(iss, dict) and iss.get("assignee") == actor
            ]
            if orphans:
                print(
                    f"REFUSED [orphan-claims]: {actor} still holds in_progress bead(s): {' '.join(orphans)}",
                    file=sys.stderr,
                )
                return 1
        except ValueError:
            pass

    # 3. Land paths if provided
    if paths:
        chore_args = [
            "land",
            "--actor",
            actor,
            "--message",
            message or f"chore(land): session {run_id or actor} close-out",
        ]
        if no_push:
            chore_args.append("--no-push")
        for p in paths:
            chore_args += ["--path", p]
        rc = cmd_chore(chore_args)
        if rc != 0:
            return rc

    print(f"ac land: clean teardown for {actor} (swept {removed} temp file(s))")
    return 0
