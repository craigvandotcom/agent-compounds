"""Repo-global commit lane (`ac commit`, shimmed by `swarm-commit.sh`)."""
import fcntl
import fnmatch
import json
import os
import re
import subprocess
import sys

import bead

from ac_cli.core import (
    LockBusyError,
    TOOLS_DIR,
    git_common_dir,
    repo_lock,
    repo_root,
    resolve_trunk,
    run_br,
)

_CONVENTIONAL_RE = re.compile(r"^[a-z]+(\([^)]*\))?!?: .")
_BEAD_TOKEN_RE = re.compile(r"[A-Za-z]+-[A-Za-z0-9][A-Za-z0-9._-]*")
_DRY_RUN_RE = re.compile(r"^(?:add|remove) '(.*)'$")


def _refuse(rule, msg):
    print(f"REFUSED [{rule}]: {msg}", file=sys.stderr)
    print(f"NEXT: repair {rule}", file=sys.stderr)
    return 3


def _usage():
    print(
        "usage: swarm-commit.sh --identity <name> --message-file <f> --path <p> [--path <p>...]",
        file=sys.stderr,
    )
    print("NEXT: handback", file=sys.stderr)
    return 2


def _not_gated(rule, msg):
    print(f"NOT-GATED [{rule}]: {msg}", file=sys.stderr)
    print("NEXT: handback", file=sys.stderr)
    return 6


def _is_test_path(path):
    return (
        fnmatch.fnmatch(path, "*.test.*")
        or fnmatch.fnmatch(path, "*.spec.*")
        or "__tests__" in path
        or "/tests/" in path
    )


def _norm_ts(ts):
    return re.sub(r"\.[0-9]+", "", ts).rstrip("Z")


def _normalize_lexical_path(p):
    """Lexical path normalization matching swarm-commit.sh's segment stack.

    Preserves leading `..` (never resolves parent-repo paths into `.beads/`).
    """
    is_abs = p.startswith("/")
    out = []
    for seg in p.split("/"):
        if seg in ("", "."):
            continue
        if seg == "..":
            if out and out[-1] != "..":
                out.pop()
            elif not is_abs:
                out.append("..")
        else:
            out.append(seg)
    res = "/".join(out)
    return f"/{res}" if is_abs else res


def _run_git_lane(args, env, stdin_text=None):
    return subprocess.run(
        ["git", *args],
        env=env,
        input=stdin_text,
        capture_output=True,
        text=True,
    )


def _load_board(board_path):
    """Read `.beads/issues.jsonl` into `{id: row_dict}`.

    Returns (rows_by_id, bad_rows_by_id) where bad_rows_by_id holds raw lines
    that failed JSON decoding if any.
    """
    rows = {}
    with open(board_path, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            s = line.strip()
            if not s:
                continue
            try:
                obj = json.loads(s)
            except ValueError:
                continue
            if isinstance(obj, dict):
                bid = obj.get("id")
                if isinstance(bid, str) and bid and bid not in rows:
                    rows[bid] = obj
    return rows


def _extract_delivers_section(desc):
    lines = []
    on = False
    for line in desc.splitlines():
        if line.startswith("## Delivers"):
            on = True
            continue
        if line.startswith("## "):
            on = False
            continue
        if on:
            if not re.match(r"^\s*touchers:", line):
                lines.append(line)
    return "\n".join(lines)


def _last_flight_receipt_at(recv_path):
    if not os.path.isfile(recv_path):
        return ""
    try:
        with open(recv_path, "r", encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError:
        return ""
    buf = []
    for line in text.splitlines():
        if line.startswith("FLIGHT-RECEIPT v1"):
            buf = [line]
        else:
            buf.append(line)
    for line in buf:
        if line.startswith("at:"):
            return line[3:].strip()
    return ""


def _untracked_in_paths(paths, env):
    r = _run_git_lane(
        ["ls-files", "--others", "--exclude-standard", "-z", "--", *paths],
        env=env,
    )
    if r.returncode != 0 or not r.stdout:
        return []
    return [f for f in r.stdout.split("\0") if f]


def _check_autopilot(paths, env):
    autopilot_tool = os.environ.get("AUTOPILOT_TOOL") or os.path.join(TOOLS_DIR, "autopilot.sh")
    ap_act = subprocess.run(
        ["bash", autopilot_tool, "active"],
        env=env,
        capture_output=True,
        text=True,
    )
    if ap_act.returncode == 1:
        return 0
    if ap_act.returncode != 0:
        return _not_gated(
            "autopilot-protected",
            f"autopilot.sh active exited {ap_act.returncode} — the autopilot config could not be read",
        )

    ap_dry = _run_git_lane(["add", "--dry-run", "--", *paths], env=env)
    if ap_dry.returncode != 0:
        detail = (ap_dry.stdout + ap_dry.stderr).strip()
        return _not_gated(
            "autopilot-protected",
            f"git add --dry-run failed, the staged set cannot be resolved: {detail}",
        )

    ap_diff = _run_git_lane(
        ["diff", "--name-status", "-z", "--no-renames", "HEAD", "--", *paths],
        env=env,
    )
    if ap_diff.returncode != 0:
        return _not_gated(
            "autopilot-protected",
            "git diff against HEAD failed, the staged set cannot be resolved",
        )

    changed = set()
    for line in ap_dry.stdout.splitlines():
        m = _DRY_RUN_RE.match(line)
        if m:
            changed.add(m.group(1))
    parts = ap_diff.stdout.split("\0")
    for idx in range(0, len(parts) - 1, 2):
        if parts[idx] and parts[idx + 1]:
            changed.add(parts[idx + 1])

    if not changed:
        return 0

    ap_prot = subprocess.run(
        ["bash", autopilot_tool, "protected", *sorted(changed)],
        env=env,
        capture_output=True,
        text=True,
    )
    if ap_prot.returncode == 0:
        hits = " ".join(ap_prot.stdout.splitlines())
        print(
            f"REFUSED [autopilot-protected]: this commit touches protected path(s): {hits}",
            file=sys.stderr,
        )
        print("NEXT: handback", file=sys.stderr)
        return 3
    if ap_prot.returncode == 1:
        return 0
    return _not_gated(
        "autopilot-protected",
        f"autopilot.sh protected failed (exit {ap_prot.returncode}) — the protect list could not be applied",
    )


def _check_board_legs(subject, identity, paths, common_dir, root):
    flight_dir = os.environ.get("AC2_FLIGHT_DIR") or os.path.join(common_dir, "ac-flight")
    board_path = os.path.join(root, ".beads", "issues.jsonl")
    tokens = sorted(set(_BEAD_TOKEN_RE.findall(subject))) if subject else []

    board_rows = None
    if subject:
        if os.path.isfile(board_path):
            board_rows = _load_board(board_path)
            for tok in tokens:
                row = board_rows.get(tok)
                if not row:
                    continue
                title = row.get("title") or ""
                if isinstance(title, str) and title.startswith("PREMISE-FAILED:"):
                    comments = row.get("comments") or []
                    pf_times = [
                        c.get("created_at")
                        for c in comments
                        if isinstance(c, dict)
                        and isinstance(c.get("text"), str)
                        and c["text"].startswith("Premise failure:")
                        and isinstance(c.get("created_at"), str)
                    ]
                    refusal_ts = max(pf_times) if pf_times else (row.get("updated_at") or "")
                    last_at = _last_flight_receipt_at(
                        os.path.join(flight_dir, f"{tok}.flight-receipt")
                    )
                    if not refusal_ts or not last_at or _norm_ts(last_at) < _norm_ts(refusal_ts):
                        return _refuse(
                            "no-claim-receipt",
                            f"subject names '{tok}', whose claim flight-check refused, and no "
                            f"flight receipt dated after the refusal is on record — re-claim the "
                            f"bead and bank a fresh RED, or re-refine it",
                        )
        else:
            print(
                f"swarm-commit: no-claim-receipt NOT-CHECKED — no board at '{board_path}' "
                "or jq unavailable; a refused-claim subject cannot be verified "
                "(this gate reports the skip; it never implies clean)"
            )

    if subject and "[no-bead]" not in subject and board_rows is not None:
        for tok in tokens:
            row = board_rows.get(tok)
            if not row:
                continue
            assignee = row.get("assignee")
            if assignee is None:
                assignee = ""
            if not isinstance(assignee, str):
                return _not_gated(
                    "unclaimed",
                    f"subject names '{tok}' but its board row's assignee could not be read — "
                    "the claim cannot be verified",
                )
            if assignee != identity:
                return _refuse(
                    "unclaimed",
                    f"subject names '{tok}', currently claimed by '{assignee or 'nobody'}', "
                    f"not '{identity}' — this identity does not hold that claim",
                )
            desc = row.get("description")
            if desc is None:
                desc = ""
            if not isinstance(desc, str):
                return _not_gated(
                    "outside-scope",
                    f"subject names '{tok}' but its board row's description could not be read — "
                    "scope cannot be verified",
                )
            delivers_section = _extract_delivers_section(desc)
            scope_paths = set(bead.extract_paths(delivers_section))
            if not scope_paths:
                continue
            for p in paths:
                pn = p[2:] if p.startswith("./") else p
                if pn in scope_paths:
                    continue
                if _is_test_path(pn):
                    print(
                        f"swarm-commit: scope — test file '{pn}' is outside '{tok}''s "
                        "## Delivers; in scope"
                    )
                    continue
                return _refuse(
                    "outside-scope",
                    f"path '{p}' is not in '{tok}''s own ## Delivers scope — own it in this "
                    "change, or split the commit",
                )
    return 0


def _check_ledger_behind_upstream(paths, env):
    ledger_in_paths = any(
        _normalize_lexical_path(p) in (".beads/issues.jsonl", ".beads") for p in paths
    )
    if not ledger_in_paths:
        return 0
    r = _run_git_lane(
        ["rev-list", "--count", "HEAD..@{upstream}", "--", ".beads/issues.jsonl"],
        env=env,
    )
    ahead_s = r.stdout.strip() if r.returncode == 0 else ""
    if not ahead_s:
        print(
            "swarm-commit: ledger-behind-upstream NOT-CHECKED — no upstream configured for the "
            "ledger path; a stale tracking ref cannot be compared (this gate reports the skip; "
            "it never implies clean)"
        )
        return 0
    try:
        ahead = int(ahead_s)
    except ValueError:
        return 0
    if ahead <= 0:
        return 0

    witness = ""
    if os.path.isfile(".beads/issues.jsonl"):
        try:
            br_r = run_br(["sync", "--witness", "--json"])
            if br_r.returncode == 0 and br_r.stdout.strip():
                data = json.loads(br_r.stdout)
                if isinstance(data, dict):
                    w = data.get("witness")
                    if isinstance(w, dict):
                        witness = w.get("root_hash") or ""
        except (OSError, ValueError):
            witness = ""
    remedy = (
        f"upstream is {ahead} ledger commit(s) ahead of HEAD — run "
        "'python3 skills/_tools/ac ledger sync', commit .beads/issues.jsonl alone, then "
        "git merge the upstream (taking the merged superset) and re-run"
    )
    if witness:
        remedy = f"{remedy}. Sync witness root_hash: {witness}"
    return _refuse("ledger-behind-upstream", remedy)


def _execute_in_lane(identity, msg_text, paths, branch, common_dir, root):
    env = dict(os.environ)
    env["AGENT_NAME"] = identity
    env["BR_AGENT_NAME"] = identity
    env["GIT_LITERAL_PATHSPECS"] = "1"

    if not branch:
        resolved, _ = resolve_trunk(cwd=root, quiet=True)
        branch = resolved or "main"

    cur_r = _run_git_lane(["rev-parse", "--abbrev-ref", "HEAD"], env=env)
    cur = cur_r.stdout.strip()
    if cur != branch:
        print(
            f"REFUSED [foreign-branch]: HEAD is on '{cur}', this commit was written for "
            f"'{branch}'; stop and touch nothing",
            file=sys.stderr,
        )
        print("NEXT: handback", file=sys.stderr)
        return 9

    rc = _check_autopilot(paths, env)
    if rc != 0:
        return rc

    subject = msg_text.splitlines()[0] if msg_text else ""
    rc = _check_board_legs(subject, identity, paths, common_dir, root)
    if rc != 0:
        return rc

    rc = _check_ledger_behind_upstream(paths, env)
    if rc != 0:
        return rc

    new_files = _untracked_in_paths(paths, env)
    if new_files:
        add_r = _run_git_lane(["add", "--", *new_files], env=env)
        if add_r.returncode != 0:
            _run_git_lane(["rm", "-q", "--cached", "--ignore-unmatch", "--", *new_files], env=env)
            print("swarm-commit: git add failed; nothing committed", file=sys.stderr)
            print("NEXT: handback", file=sys.stderr)
            return 5

    commit_r = _run_git_lane(["commit", "-F", "-", "--", *paths], env=env, stdin_text=msg_text)
    if commit_r.stdout:
        sys.stdout.write(commit_r.stdout)
    if commit_r.stderr:
        sys.stderr.write(commit_r.stderr)
    if commit_r.returncode != 0:
        if new_files:
            _run_git_lane(["rm", "-q", "--cached", "--ignore-unmatch", "--", *new_files], env=env)
        print("swarm-commit: commit REJECTED (hook or guard); nothing was committed", file=sys.stderr)
        print("NEXT: repair hook", file=sys.stderr)
        return 5

    div_r = _run_git_lane(["diff", "--name-only", "HEAD", "--", *paths], env=env)
    diverged = [line for line in div_r.stdout.splitlines() if line.strip()]
    if diverged:
        print("swarm-commit: lint-staged divergence, re-adding post-lint bytes:")
        for d in diverged:
            print(f"  {d}")
        new_files = _untracked_in_paths(paths, env)
        if new_files:
            readd_r = _run_git_lane(["add", "--", *new_files], env=env)
            if readd_r.returncode != 0:
                print("swarm-commit: re-add failed", file=sys.stderr)
                print("NEXT: handback", file=sys.stderr)
                return 5
        amend_r = _run_git_lane(
            ["commit", "--amend", "--no-edit", "--no-verify", "--", *paths],
            env=env,
        )
        if amend_r.returncode != 0:
            sha = _run_git_lane(["rev-parse", "--short", "HEAD"], env=env).stdout.strip()
            err = (amend_r.stdout + amend_r.stderr).strip()
            print(
                f"swarm-commit: amend REJECTED (commit already landed at {sha}): {err}",
                file=sys.stderr,
            )
            print("NEXT: handback", file=sys.stderr)
            return 5
        still_r = _run_git_lane(["diff", "--name-only", "HEAD", "--", *paths], env=env)
        if still_r.stdout.strip():
            sha = _run_git_lane(["rev-parse", "--short", "HEAD"], env=env).stdout.strip()
            print(
                f"REFUSED [lint-staged-unstable]: worktree still diverges after one repair pass "
                f"(HEAD already moved to {sha})",
                file=sys.stderr,
            )
            print("NEXT: repair lint-staged-unstable", file=sys.stderr)
            return 5

    sha = _run_git_lane(["rev-parse", "--short", "HEAD"], env=env).stdout.strip()
    print(f"swarm-commit: committed {sha} as {identity}")
    return 0


def cmd_commit(args):
    """CLI handler for `ac commit`."""
    locked = False
    identity = os.environ.get("AC2_COMMIT_IDENTITY", "")
    msgfile = ""
    branch = ""
    timeout = 600
    paths = []

    i = 0
    while i < len(args):
        a = args[i]
        if a == "--_locked":
            locked = True
            i += 1
        elif a == "--identity":
            identity = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a in ("--message-file", "-F"):
            msgfile = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--path":
            paths.append(args[i + 1] if i + 1 < len(args) else "")
            i += 2
        elif a == "--branch":
            branch = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--remote":
            i += 2
        elif a == "--timeout":
            raw_t = args[i + 1] if i + 1 < len(args) else "600"
            try:
                timeout = int(raw_t)
            except ValueError:
                timeout = 600
            i += 2
        elif a in ("-m", "--message"):
            return _refuse(
                "inline-message",
                "-m/--message is not accepted; write the body to a file and pass --message-file",
            )
        elif a in ("-a", "-A", "--all"):
            return _refuse(
                "unscoped-pathspec",
                f"{a} sweeps the shared index; name every path with --path",
            )
        elif a in ("-h", "--help"):
            return _usage()
        else:
            print(f"swarm-commit: unknown argument '{a}'", file=sys.stderr)
            return _usage()

    if not identity:
        return _refuse(
            "no-identity",
            "--identity (or AC2_COMMIT_IDENTITY) is required; the ambient AGENT_NAME is never trusted",
        )

    if not msgfile:
        return _refuse("no-message-file", "--message-file is required")
    if not os.path.isfile(msgfile) or not os.access(msgfile, os.R_OK):
        return _refuse("no-message-file", f"message file '{msgfile}' is missing or unreadable")
    if os.path.getsize(msgfile) == 0:
        return _refuse("no-message-file", f"message file '{msgfile}' is empty")

    # Snapshot message bytes BEFORE waiting on the repo-global lock.
    try:
        with open(msgfile, "r", encoding="utf-8", errors="replace") as f:
            msg_text = f.read()
    except OSError:
        return _refuse("no-message-file", f"message file '{msgfile}' is missing or unreadable")

    lines = msg_text.splitlines()
    msg_subject = lines[0] if lines else ""
    msg_body = "\n".join(line for line in lines[1:] if line.strip())
    subj_words = len(msg_subject.split())
    body_words = len(msg_body.split())
    subj_placeholder = not _CONVENTIONAL_RE.match(msg_subject) and subj_words < 4
    if subj_placeholder and body_words < 3:
        return _refuse(
            "placeholder-message",
            f"subject '{msg_subject}' names no conventional type (a lowercase 'type:' or "
            f"'type(scope):' prefix) and is under four words, and the body is under three words "
            f"— this looks like fcc88b3's placeholder ('test' / 'body'), not a message naming "
            f"the failure this commit prevents",
        )

    if not paths:
        return _refuse(
            "unscoped-pathspec",
            "no --path given; a bare commit publishes the whole shared index",
        )
    for p in paths:
        if p in ("", ".", "./", "..", "/", ":/") or p.startswith(":/") or p.startswith("-"):
            return _refuse("unscoped-pathspec", f"path '{p}' is not a scoped path")
        if p.startswith(":!"):
            return _refuse("unscoped-pathspec", f"path '{p}' is an exclude pathspec, not a named path")
        if any(ch in p for ch in ("*", "?", "[")):
            if not os.path.exists(p) or os.path.isdir(p):
                return _refuse(
                    "unscoped-pathspec",
                    f"path '{p}' is a pattern, not a named file on disk; patterns match a sibling's files too",
                )

    root = repo_root()
    common_dir = git_common_dir()
    if not root or not common_dir:
        print("swarm-commit: not inside a git repository", file=sys.stderr)
        print("NEXT: handback", file=sys.stderr)
        return 2

    lockfile = os.path.join(common_dir, "ac-swarm-commit.lock")
    if locked:
        os.makedirs(common_dir, exist_ok=True)
        fd = os.open(lockfile, os.O_CREAT | os.O_RDWR, 0o666)
        acquired = False
        try:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                acquired = True
            except BlockingIOError:
                acquired = False
        finally:
            if acquired:
                try:
                    fcntl.flock(fd, fcntl.LOCK_UN)
                except OSError:
                    pass
            os.close(fd)
        if acquired:
            return _refuse(
                "outside-lock",
                f"the lane at {lockfile} is not held; re-invoke without --_locked so the lock is taken",
            )
        return _execute_in_lane(identity, msg_text, paths, branch, common_dir, root)

    try:
        with repo_lock("ac-swarm-commit.lock", timeout=timeout):
            return _execute_in_lane(identity, msg_text, paths, branch, common_dir, root)
    except LockBusyError:
        print(
            f"swarm-commit: LANE-BUSY — another writer held {lockfile} for {timeout}s; nothing was committed",
            file=sys.stderr,
        )
        print("NEXT: pick", file=sys.stderr)
        return 4
