"""Core git, br, trunk, and OS-level flock primitives for the `ac` CLI."""
from contextlib import contextmanager
import fcntl
import importlib.util
import os
import subprocess
import sys
import time

TOOLS_DIR = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
SKILLS_DIR = os.path.dirname(TOOLS_DIR)


class LockBusyError(Exception):
    """Raised when an OS flock times out."""


def run_git(args, cwd=None, check=False):
    """Run a git command and return CompletedProcess."""
    return subprocess.run(
        ["git", *args],
        cwd=cwd,
        capture_output=True,
        text=True,
        check=check,
    )


def repo_root(cwd=None):
    """Return absolute git repository toplevel, or None if not in a work tree."""
    r = run_git(["rev-parse", "--show-toplevel"], cwd=cwd)
    if r.returncode != 0:
        return None
    return r.stdout.strip() or None


def git_common_dir(cwd=None):
    """Return absolute git common dir (shared across main checkout & worktrees)."""
    r = run_git(["rev-parse", "--git-common-dir"], cwd=cwd)
    if r.returncode != 0:
        return None
    raw = r.stdout.strip()
    if not raw:
        return None
    if os.path.isabs(raw):
        return raw
    base = cwd or os.getcwd()
    return os.path.realpath(os.path.join(base, raw))


def br_cmd():
    """Return the configured br executable (honoring AC2_BR_CMD)."""
    return os.environ.get("AC2_BR_CMD") or "br"


def run_br(args, cwd=None):
    """Run br with RUST_LOG=error and return CompletedProcess."""
    env = dict(os.environ, RUST_LOG="error")
    return subprocess.run(
        [br_cmd(), *args],
        cwd=cwd,
        env=env,
        capture_output=True,
        text=True,
    )


@contextmanager
def repo_lock(lock_name, timeout=300, env_var=None, cwd=None):
    """Acquire an OS-level flock on `<git-common-dir>/<lock_name>`.

    Re-entry safe when `env_var` is provided and matches the exact resolved lockfile path.
    Raises `LockBusyError` if the lock cannot be acquired within `timeout` seconds.
    """
    cdir = git_common_dir(cwd=cwd)
    if not cdir:
        yield None
        return

    lock_file = os.path.join(cdir, lock_name)
    if env_var and os.environ.get(env_var) == lock_file:
        yield lock_file
        return

    os.makedirs(cdir, exist_ok=True)
    fd = os.open(lock_file, os.O_CREAT | os.O_RDWR, 0o666)
    deadline = time.monotonic() + max(0, float(timeout))
    acquired = False
    try:
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                acquired = True
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise LockBusyError(lock_file) from None
                time.sleep(0.05)

        prev_env = os.environ.get(env_var) if env_var else None
        if env_var:
            os.environ[env_var] = lock_file
        try:
            yield lock_file
        finally:
            if env_var:
                if prev_env is None:
                    os.environ.pop(env_var, None)
                else:
                    os.environ[env_var] = prev_env
    finally:
        if acquired:
            try:
                fcntl.flock(fd, fcntl.LOCK_UN)
            except OSError:
                pass
        os.close(fd)


def _read_origin_head(root):
    r = run_git(["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"], cwd=root)
    if r.returncode != 0:
        return ""
    ref = r.stdout.strip()
    if ref.startswith("origin/") and len(ref) > len("origin/"):
        return ref[len("origin/"):]
    return ""


def _read_tracking_fallback(root):
    for branch in ("main", "master"):
        r = run_git(["show-ref", "--verify", "--quiet", f"refs/remotes/origin/{branch}"], cwd=root)
        if r.returncode == 0:
            return branch
    return ""


def resolve_trunk(cwd=None, quiet=False):
    """Resolve remote trunk branch name (origin/HEAD -> repair -> origin/main|master).

    Returns (branch, error_message). On failure, branch is None.
    """
    root = repo_root(cwd=cwd)
    if not root:
        return None, "trunk.sh: cannot resolve trunk; not inside a git work tree"

    trunk = _read_origin_head(root)
    if not trunk:
        has_origin = run_git(["remote", "get-url", "origin"], cwd=root).returncode == 0
        if has_origin and run_git(["remote", "set-head", "origin", "-a"], cwd=root).returncode == 0:
            trunk = _read_origin_head(root)
            if not trunk and not quiet:
                print(
                    "trunk.sh: origin/HEAD remained unset after repair; "
                    "falling back to origin/main, origin/master",
                    file=sys.stderr,
                )
        elif not quiet:
            print(
                "trunk.sh: origin/HEAD repair unavailable; "
                "falling back to origin/main, origin/master",
                file=sys.stderr,
            )

    if not trunk:
        trunk = _read_tracking_fallback(root)
        if not trunk:
            return None, "trunk.sh: cannot resolve trunk; tried origin/HEAD, origin/main, origin/master"
    return trunk, None


def load_bead_module(override_path=None):
    """Load `bead.py`, honoring `BEAD_MODULE_PATH` (or an explicit override) and failing closed."""
    target = override_path or os.environ.get("BEAD_MODULE_PATH") or os.path.join(TOOLS_DIR, "bead.py")
    if not os.path.isfile(target):
        raise FileNotFoundError(f"bead.py missing at {target}")
    spec = importlib.util.spec_from_file_location("_ac_cli_bead_mod", target)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load bead.py from {target}")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def cmd_trunk(args):
    """CLI handler for `ac trunk`."""
    if args and args[0] in ("-h", "--help"):
        print("Usage: ac trunk — resolve the repository's remote trunk branch name.")
        return 0
    if args:
        print(f"ac trunk: unknown argument '{args[0]}'", file=sys.stderr)
        return 2
    branch, err = resolve_trunk()
    if err:
        print(err, file=sys.stderr)
        return 2
    print(branch)
    return 0
