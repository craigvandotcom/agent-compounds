"""Local build-slot mutex (`ac build`) and trunk-direct chore landing (`ac chore land`)."""
import os
import re
import subprocess
import sys
import tempfile

from .core import LockBusyError, SKILLS_DIR, repo_lock, repo_root, resolve_trunk, run_git
from .ledger import sync_ledger

BUILD_USAGE = """\
build-slot.sh / ac build — real repo-global local build/test mutex (`$COMMON_DIR/ac-build*.lock`).

Usage:
  ac build [--slot <name>] [--timeout <sec>] -- <cmd> [args...]

Exit codes:
  <cmd exit code>   command ran under the lock
  1                 REFUSED [build-slot-busy] — lock timeout expired
  2                 usage or NOT-GATED (not in a git repo, invalid slot name, missing cmd)"""

CHORE_USAGE = """\
chore-land.sh / ac chore land — single trunk-direct landing lane for scheduled/chore jobs.

Usage:
  ac chore land --actor <name> --message <subject> [--body <text>] [--branch <name>]
                [--no-ledger] [--no-push] --path <file> [--path <file> ...]

Exit codes:
  0  landed (or nothing changed to commit)
  1  REFUSED (branch-guard, ledger-sync, swarm-commit, push, or SHA verify failed)
  2  usage or NOT-GATED (not in a git repo, missing required flags)"""

SLOT_RE = re.compile(r"^[a-zA-Z0-9._-]+$")


def cmd_build(args):
    """CLI handler for `ac build`."""
    slot = "default"
    timeout_str = os.environ.get("AC2_BUILD_SLOT_TIMEOUT") or "300"
    i = 0
    cmd = []
    while i < len(args):
        a = args[i]
        if a in ("-h", "--help"):
            print(BUILD_USAGE)
            return 0
        if a == "--slot" and i + 1 < len(args):
            slot = args[i + 1]
            i += 2
        elif a == "--timeout" and i + 1 < len(args):
            timeout_str = args[i + 1]
            i += 2
        elif a == "--":
            cmd = args[i + 1:]
            break
        elif a.startswith("-"):
            print(f"build-slot.sh: unknown option '{a}' (use -- before command)", file=sys.stderr)
            return 2
        else:
            cmd = args[i:]
            break

    if not cmd:
        print(
            "build-slot.sh: missing command (usage: build-slot.sh [--slot NAME] [--timeout SEC] -- <cmd...>)",
            file=sys.stderr,
        )
        return 2
    if not SLOT_RE.match(slot):
        print(f"build-slot.sh: invalid slot name '{slot}' (allowed: [a-zA-Z0-9._-])", file=sys.stderr)
        return 2
    if not timeout_str.isdigit():
        print(
            f"build-slot.sh: invalid timeout '{timeout_str}' (must be non-negative integer seconds)",
            file=sys.stderr,
        )
        return 2

    root = repo_root()
    if not root:
        print("NOT-GATED: not inside a git repository", file=sys.stderr)
        return 2

    timeout = int(timeout_str)
    lock_name = "ac-build.lock" if slot == "default" else f"ac-build-{slot}.lock"
    try:
        with repo_lock(lock_name, timeout=timeout, env_var="_AC2_BUILD_SLOT_LOCKED"):
            return subprocess.run(cmd).returncode
    except LockBusyError as exc:
        print(
            f"REFUSED [build-slot-busy]: slot '{slot}' ({exc}) held for {timeout}s by another session. "
            "NEXT: fix-forward — wait for the active build to finish and re-run.",
            file=sys.stderr,
        )
        return 1


def cmd_chore_land(args):
    """CLI handler for `ac chore land`."""
    actor = ""
    message = ""
    body = ""
    branch = ""
    no_ledger = False
    no_push = False
    paths = []

    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-h", "--help"):
            print(CHORE_USAGE)
            return 0
        if a == "--actor" and i + 1 < len(args):
            actor = args[i + 1]
            i += 2
        elif a == "--message" and i + 1 < len(args):
            message = args[i + 1]
            i += 2
        elif a == "--body" and i + 1 < len(args):
            body = args[i + 1]
            i += 2
        elif a == "--branch" and i + 1 < len(args):
            branch = args[i + 1]
            i += 2
        elif a == "--path" and i + 1 < len(args):
            paths.append(args[i + 1])
            i += 2
        elif a == "--no-ledger":
            no_ledger = True
            i += 1
        elif a == "--no-push":
            no_push = True
            i += 1
        else:
            print(f"chore-land.sh: unknown argument '{a}'", file=sys.stderr)
            return 2

    if not actor:
        print("chore-land.sh: --actor is required", file=sys.stderr)
        return 2
    if not message:
        print("chore-land.sh: --message is required", file=sys.stderr)
        return 2

    root = repo_root()
    if not root:
        print("NOT-GATED: not inside a git repository", file=sys.stderr)
        return 2

    if not branch:
        b, _ = resolve_trunk(cwd=root, quiet=True)
        branch = b or "main"

    cur = run_git(["branch", "--show-current"], cwd=root).stdout.strip()
    if cur != branch:
        print(
            f"REFUSED [branch-guard]: checked out on '{cur or 'DETACHED'}', expected '{branch}'; zero writes.",
            file=sys.stderr,
        )
        return 1

    ledger_rel = ".beads/issues.jsonl"
    if not no_ledger and os.path.isdir(os.path.join(root, ".beads")):
        if sync_ledger(branch=branch, cwd=root) != 0:
            print("REFUSED [ledger-sync]: ledger-sync.sh sync failed", file=sys.stderr)
            return 1
        if (
            os.path.isfile(os.path.join(root, ledger_rel))
            and run_git(["check-ignore", "-q", ledger_rel], cwd=root).returncode != 0
            and ledger_rel not in paths
        ):
            paths.append(ledger_rel)

    if not paths:
        print("chore-land.sh: at least one --path is required (or a tracked .beads/issues.jsonl)", file=sys.stderr)
        return 2

    changed = [
        p for p in paths
        if run_git(["status", "--porcelain", "--", p], cwd=root).stdout.strip()
    ]
    if not changed:
        print(f"chore-land: nothing changed across {len(paths)} path(s) — skipping commit")
        return 0

    subject = message if "[no-bead]" in message else f"{message} [no-bead]"
    msg_text = (
        f"{subject}\n\n{body}\n"
        if body
        else f"{subject}\n\nScheduled chore landing by {actor} via chore-land.sh.\n"
    )

    swarm_commit = os.path.join(SKILLS_DIR, "ac-implement", "scripts", "swarm-commit.sh")
    push_sh = os.path.join(SKILLS_DIR, "ac-pipeline", "scripts", "push.sh")

    fd, msg_file = tempfile.mkstemp(prefix="chore-land-msg.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(msg_text)
        commit_cmd = [
            "bash", swarm_commit,
            "--identity", actor,
            "--branch", branch,
            "--message-file", msg_file,
        ]
        for p in changed:
            commit_cmd += ["--path", p]
        if subprocess.run(commit_cmd, cwd=root).returncode != 0:
            print("REFUSED [commit]: swarm-commit.sh refused the chore commit", file=sys.stderr)
            return 1
    finally:
        if os.path.exists(msg_file):
            os.unlink(msg_file)

    if no_push:
        short = run_git(["rev-parse", "--short", "HEAD"], cwd=root).stdout.strip()
        print(f"chore-land: committed {short} (--no-push)")
        return 0

    if subprocess.run(["bash", push_sh, "--branch", branch], cwd=root).returncode != 0:
        head = run_git(["rev-parse", "HEAD"], cwd=root).stdout.strip()
        print(f"REFUSED [push]: push.sh failed; local commit {head} is stranded", file=sys.stderr)
        return 1

    local_sha = run_git(["rev-parse", "HEAD"], cwd=root).stdout.strip()
    remote_sha = run_git(["rev-parse", f"origin/{branch}"], cwd=root).stdout.strip()
    if not local_sha or local_sha != remote_sha:
        print(f"REFUSED [push-verify]: origin/{branch} ({remote_sha}) != HEAD ({local_sha})", file=sys.stderr)
        return 1

    print(f"chore-land: landed {local_sha} on origin/{branch} ({len(changed)} path(s))")
    return 0


def cmd_chore(args):
    """CLI handler for `ac chore`."""
    if not args or args[0] in ("-h", "--help"):
        print(CHORE_USAGE)
        return 0 if args else 2
    if args[0] == "land":
        return cmd_chore_land(args[1:])
    print(f"ac chore: unknown subcommand '{args[0]}' (expected: land)", file=sys.stderr)
    return 2
