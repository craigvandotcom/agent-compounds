"""Semantic JSONL ledger merge and locked repo-global ledger sync (`ac ledger`)."""
import filecmp
import json
import os
import shutil
import sys
import tempfile

from .core import LockBusyError, repo_lock, repo_root, resolve_trunk, run_br, run_git

USAGE = """\
ledger-sync.sh / ac ledger — locked, semantic JSONL ledger sync for `.beads/issues.jsonl`.

Usage:
  ac ledger merge <ours.jsonl> <theirs.jsonl> <out.jsonl>
  ac ledger sync [--remote <remote>] [--branch <branch>]

Exit codes:
  0  merged / synced cleanly
  1  REFUSED — br sync or git read failed
  2  usage, or NOT-GATED (malformed JSONL, duplicate id in input, or lock timeout)"""


def _load_jsonl(path, label):
    records = {}
    with open(path, "r", encoding="utf-8") as fh:
        for lineno, raw in enumerate(fh, 1):
            line = raw.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except json.JSONDecodeError as exc:
                print(
                    f"NOT-GATED: {label} ({path}) line {lineno} invalid JSON: {exc}",
                    file=sys.stderr,
                )
                return None
            if not isinstance(obj, dict) or not obj.get("id"):
                print(
                    f"NOT-GATED: {label} ({path}) line {lineno} missing bead id",
                    file=sys.stderr,
                )
                return None
            bid = str(obj["id"])
            if bid in records:
                print(
                    f"NOT-GATED: {label} ({path}) duplicate bead id '{bid}' at line {lineno}",
                    file=sys.stderr,
                )
                return None
            records[bid] = obj
    return records


def _comment_key(c):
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


def _merge_comments(c_win, c_lose):
    seen = {}
    for c in (c_win or []):
        seen[_comment_key(c)] = c
    added = 0
    for c in (c_lose or []):
        k = _comment_key(c)
        if k not in seen:
            seen[k] = c
            added += 1
    merged = list(seen.values())
    merged.sort(
        key=lambda c: (
            str(c.get("created_at", "")) if isinstance(c, dict) else "",
            str(c.get("id", "")) if isinstance(c, dict) else "",
        )
    )
    return merged, added


def merge_jsonl_files(ours_path, theirs_path, out_path):
    """Semantically merge two JSONL bead ledgers by bead id; returns exit code 0 or 2."""
    if not os.path.isfile(ours_path):
        print(f"NOT-GATED: missing ours file '{ours_path}'", file=sys.stderr)
        return 2
    if not os.path.isfile(theirs_path):
        print(f"NOT-GATED: missing theirs file '{theirs_path}'", file=sys.stderr)
        return 2

    ours = _load_jsonl(ours_path, "ours")
    if ours is None:
        return 2
    theirs = _load_jsonl(theirs_path, "theirs")
    if theirs is None:
        return 2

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
            winner, loser = (t, o) if tu > ou else (o, t)
            rec = dict(winner)
            if not (rec.get("description") or "").strip() and (loser.get("description") or "").strip():
                rec["description"] = loser["description"]
            if "comments" in winner or "comments" in loser:
                mc, added = _merge_comments(winner.get("comments"), loser.get("comments"))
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
    return 0


def sync_ledger(remote="origin", branch="", cwd=None):
    """Locked flush -> semantic merge with upstream -> re-import."""
    root = repo_root(cwd=cwd)
    if not root:
        print("NOT-GATED: not inside a git repository", file=sys.stderr)
        return 2

    timeout = int(os.environ.get("AC2_LEDGER_TIMEOUT") or "60")
    try:
        with repo_lock("ac-ledger.lock", timeout=timeout, env_var="_AC2_LEDGER_LOCKED", cwd=root):
            if not branch:
                b, _ = resolve_trunk(cwd=root, quiet=True)
                branch = b or "main"

            ledger = os.path.join(root, ".beads", "issues.jsonl")
            if run_br(["sync", "--flush-only"], cwd=root).returncode != 0:
                r_imp = run_br(["sync", "--import-only"], cwd=root)
                r_fl = run_br(["sync", "--flush-only"], cwd=root)
                if r_imp.returncode != 0 or r_fl.returncode != 0:
                    print("REFUSED [ledger-flush]: br sync --flush-only failed", file=sys.stderr)
                    return 1
            if not os.path.isfile(ledger):
                print(f"NOT-GATED: {ledger} not found after br sync --flush-only", file=sys.stderr)
                return 2

            upstream_ref = f"{remote}/{branch}:.beads/issues.jsonl"
            if run_git(["cat-file", "-e", upstream_ref], cwd=root).returncode == 0:
                tmp_dir = tempfile.mkdtemp(prefix="ac-ledger-sync-")
                try:
                    tmp_up = os.path.join(tmp_dir, "upstream.jsonl")
                    tmp_merged = os.path.join(tmp_dir, "merged.jsonl")
                    show = run_git(["show", upstream_ref], cwd=root)
                    with open(tmp_up, "w", encoding="utf-8") as fh:
                        fh.write(show.stdout)
                    rc = merge_jsonl_files(ledger, tmp_up, tmp_merged)
                    if rc != 0:
                        return rc
                    if not filecmp.cmp(ledger, tmp_merged, shallow=False):
                        shutil.move(tmp_merged, ledger)
                        if run_br(["sync", "--import-only"], cwd=root).returncode != 0:
                            print(
                                "REFUSED [ledger-import]: br sync --import-only failed after semantic merge",
                                file=sys.stderr,
                            )
                            return 1
                finally:
                    shutil.rmtree(tmp_dir, ignore_errors=True)
            else:
                print(f"ledger-sync: flushed local ledger (no upstream {upstream_ref})")
            return 0
    except LockBusyError as exc:
        print(f"NOT-GATED: ledger lock busy ({exc}) for {timeout}s", file=sys.stderr)
        return 2


def cmd_ledger(args):
    """CLI handler for `ac ledger`."""
    if not args:
        print("ledger-sync.sh: mode required: merge | sync", file=sys.stderr)
        return 2
    mode, rest = args[0], args[1:]
    if mode in ("-h", "--help"):
        print(USAGE)
        return 0
    if mode == "merge":
        if len(rest) != 3:
            print("ledger-sync.sh: merge requires <ours.jsonl> <theirs.jsonl> <out.jsonl>", file=sys.stderr)
            return 2
        return merge_jsonl_files(rest[0], rest[1], rest[2])
    if mode == "sync":
        remote = "origin"
        branch = ""
        i = 0
        while i < len(rest):
            a = rest[i]
            if a in ("-h", "--help"):
                print(USAGE)
                return 0
            if a == "--remote" and i + 1 < len(rest):
                remote = rest[i + 1]
                i += 2
            elif a == "--branch" and i + 1 < len(rest):
                branch = rest[i + 1]
                i += 2
            else:
                print(f"ledger-sync.sh: unknown sync argument '{a}'", file=sys.stderr)
                return 2
        return sync_ledger(remote=remote, branch=branch)
    print(f"ledger-sync.sh: unknown mode '{mode}'", file=sys.stderr)
    return 2
