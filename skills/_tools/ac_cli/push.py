"""Whole-tree gated push (`ac push`) under repo-global `ac-push.lock`."""
import os
import shutil
import subprocess
import sys
import tempfile

from .core import LockBusyError, repo_lock, repo_root, resolve_trunk, run_git

USAGE = """\
push.sh / ac push — the one push step that gates the whole committed tree.

Usage:
  ac push [--branch <name>] [--remote <name>] [--check-only]

Options:
  --branch       branch to push (default: resolved via trunk.sh, fallback main)
  --remote       remote to push to (default: origin)
  --check-only   run the gate (dirty-tree note + whole-tree checks) and exit; never fetch, merge or push

Exit codes:
  0  pushed (with --check-only: gate passed, nothing pushed)
  1  REFUSED — whole-tree check failed, merge conflict, push-busy, or push rejected
  2  usage or NOT-GATED"""


def _dirty_allow_prefixes(root):
    prefixes = [".beads/"]
    allow_file = os.path.join(root, ".push-dirty-allow")
    if os.path.isfile(allow_file):
        with open(allow_file, "r", encoding="utf-8", errors="replace") as fh:
            for raw in fh:
                line = raw.split("#", 1)[0].strip()
                if line:
                    prefixes.extend(line.split())
    extra = (os.environ.get("PUSH_DIRTY_ALLOW") or "").strip()
    if extra:
        prefixes.extend(extra.split())
    return prefixes


def _is_exempt(path, prefixes):
    return any(path.startswith(pref) for pref in prefixes)


def _run_push_inner(root, branch, remote, check_only):
    if not branch:
        b, _ = resolve_trunk(cwd=root, quiet=True)
        branch = b or "main"

    # 1. NOTE dirty tracked files (never blocks push; triggers clean export for checks).
    prefixes = _dirty_allow_prefixes(root)
    dirty_lines = []
    dirty_paths = []
    st = run_git(["status", "--porcelain", "--untracked-files=no"], cwd=root)
    for line in st.stdout.splitlines():
        if len(line) < 4:
            continue
        status_path = line[3:]
        if not _is_exempt(status_path, prefixes):
            dirty_lines.append(line)
            dirty_paths.append(status_path.split(" -> ", 1)[-1])

    # 2. Bring origin's history in with a merge (never rebase).
    push_src = branch
    local_sha = ""
    remote_sha = ""
    if not check_only:
        if run_git(["fetch", remote, branch], cwd=root).returncode != 0:
            print(
                f"push.sh: warn — fetch failed; comparing against the last-known {remote}/{branch}",
                file=sys.stderr,
            )
        sym = run_git(["symbolic-ref", "-q", "HEAD"], cwd=root)
        push_src = branch if sym.returncode == 0 else "HEAD"
        local_sha = run_git(["rev-parse", push_src], cwd=root).stdout.strip()
        r_rem = run_git(["rev-parse", "--verify", "-q", f"{remote}/{branch}^{{commit}}"], cwd=root)
        remote_sha = r_rem.stdout.strip() if r_rem.returncode == 0 else ""

        if (
            remote_sha
            and local_sha != remote_sha
            and run_git(["merge-base", "--is-ancestor", remote_sha, local_sha], cwd=root).returncode != 0
        ):
            print(
                f"push.sh: {remote}/{branch} has commits this branch does not — "
                "bringing them in with a merge (every existing commit keeps its own identity)"
            )
            mg = subprocess.run(["git", "merge", "--no-edit", f"{remote}/{branch}"], cwd=root)
            if mg.returncode != 0:
                print(
                    f"REFUSED [merge-conflict]: bringing in {remote}/{branch} left conflicts, "
                    "or would overwrite a modified file in the working tree; resolve or commit it by hand, "
                    "then re-run push.sh. NEXT: fix-forward — this is a fix, never a retry-as-is.",
                    file=sys.stderr,
                )
                return 1

    # 3. Whole-tree checks against the committed tree (in a clean export if dirty).
    check_root = root
    export_dir = None
    try:
        if dirty_lines:
            print(
                "push.sh: tracked file(s) modified in the working tree are NOT part of this push; "
                "the whole-tree checks run against a clean export of HEAD:"
            )
            for dl in dirty_lines:
                print(f"  {dl}")
            r_base = run_git(["rev-parse", "--verify", "-q", f"{remote}/{branch}^{{commit}}"], cwd=root)
            base = r_base.stdout.strip() if r_base.returncode == 0 else ""
            if base:
                committed = set(
                    ln.strip()
                    for ln in run_git(["log", "--format=", "--name-only", f"{base}..HEAD"], cwd=root).stdout.splitlines()
                    if ln.strip()
                )
                overlap = sorted(set(dirty_paths) & committed)
                if overlap:
                    print(
                        "push.sh: also touched by an unpushed commit — the commit is pushed as committed, "
                        "the working-tree edit stays local:"
                    )
                    for ov in overlap:
                        print(f"  {ov}")
            # Skip the clean-worktree export when HEAD has neither executable
            # lint.sh nor executable scripts/run-all-proofs.sh (no checks to run).
            ls_checks = run_git(
                ["ls-tree", "HEAD", "--", "lint.sh", "scripts/run-all-proofs.sh"],
                cwd=root,
            )
            has_head_checks = any(
                ln.startswith("100755 ") for ln in ls_checks.stdout.splitlines()
            )
            if not has_head_checks:
                print(
                    "push.sh: skipping clean export — HEAD has neither executable ./lint.sh nor "
                    "scripts/run-all-proofs.sh"
                )
                check_root = None
            else:
                try:
                    export_dir = tempfile.mkdtemp(prefix="push-sh-export.")
                except OSError:
                    print("NOT-GATED: cannot create a scratch directory for the clean export", file=sys.stderr)
                    return 2
                wt_env = dict(os.environ, GIT_LFS_SKIP_SMUDGE="1")
                wt = subprocess.run(
                    ["git", "-c", "core.hooksPath=/dev/null", "worktree", "add", "-q", "--detach", export_dir, "HEAD"],
                    cwd=root,
                    env=wt_env,
                    capture_output=True,
                    text=True,
                )
                if wt.returncode != 0:
                    detail = (wt.stderr or wt.stdout or "").strip()
                    suffix = f": {detail}" if detail else ""
                    print(
                        "NOT-GATED: cannot export HEAD to a clean worktree — the checks cannot run against the "
                        f"committed tree{suffix}",
                        file=sys.stderr,
                    )
                    return 2
                check_root = export_dir

        checks_failed = False
        checks_ran = 0
        if check_root:
            lint_sh = os.path.join(check_root, "lint.sh")
            if os.path.isfile(lint_sh) and os.access(lint_sh, os.X_OK):
                checks_ran += 1
                print("push.sh: running ./lint.sh", flush=True)
                if subprocess.run(["./lint.sh"], cwd=check_root).returncode != 0:
                    checks_failed = True

            proofs_sh = os.path.join(check_root, "scripts", "run-all-proofs.sh")
            if not checks_failed and os.path.isfile(proofs_sh) and os.access(proofs_sh, os.X_OK):
                checks_ran += 1
                print("push.sh: running scripts/run-all-proofs.sh", flush=True)
                if subprocess.run(["scripts/run-all-proofs.sh"], cwd=check_root).returncode != 0:
                    checks_failed = True

        if checks_ran == 0:
            print(
                "push.sh: ran 0 whole-tree checks (neither ./lint.sh nor scripts/run-all-proofs.sh is present — "
                "batch CI must run the project's own checks)"
            )

        if checks_failed:
            print(
                "REFUSED [red-check]: a whole-tree check failed; nothing was pushed. "
                "NEXT: fix-forward — fix the failure and commit it, then re-run push.sh.",
                file=sys.stderr,
            )
            return 1
    finally:
        if export_dir:
            if run_git(["worktree", "remove", "--force", export_dir], cwd=root).returncode != 0:
                shutil.rmtree(export_dir, ignore_errors=True)
            run_git(["worktree", "prune"], cwd=root)

    # 4. Push (never in --check-only).
    if check_only:
        print("push.sh: whole-tree gate passed (--check-only); nothing pushed here — the calling push transfers")
        return 0

    if subprocess.run(["git", "push", remote, f"{push_src}:refs/heads/{branch}"], cwd=root).returncode != 0:
        print(
            f"REFUSED [push-rejected]: git push to {remote}/{branch} was rejected; the commit is safe locally. "
            "NEXT: fix-forward — reconcile by hand (never discard history), then re-run push.sh.",
            file=sys.stderr,
        )
        return 1

    sha = run_git(["rev-parse", "HEAD"], cwd=root).stdout.strip()
    print(f"push.sh: pushed {sha} to {remote}/{branch}")
    return 0


def cmd_push(args):
    """CLI handler for `ac push`."""
    branch = ""
    remote = "origin"
    check_only = False
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-h", "--help"):
            print(USAGE)
            return 0
        if a == "--branch" and i + 1 < len(args):
            branch = args[i + 1]
            i += 2
        elif a == "--remote" and i + 1 < len(args):
            remote = args[i + 1]
            i += 2
        elif a == "--check-only":
            check_only = True
            i += 1
        else:
            print(f"push.sh: unknown argument '{a}'", file=sys.stderr)
            return 2

    root = repo_root()
    if not root:
        print("NOT-GATED: not inside a git repository", file=sys.stderr)
        return 2

    if check_only:
        return _run_push_inner(root, branch, remote, check_only=True)

    timeout = int(os.environ.get("AC2_PUSH_TIMEOUT") or "300")
    try:
        with repo_lock("ac-push.lock", timeout=timeout, env_var="_AC2_PUSH_LOCKED", cwd=root):
            return _run_push_inner(root, branch, remote, check_only=False)
    except LockBusyError as exc:
        print(
            f"REFUSED [push-busy]: another session held {exc} for {timeout}s; nothing pushed. "
            "NEXT: fix-forward — re-run push.sh once the other push finishes.",
            file=sys.stderr,
        )
        return 1
