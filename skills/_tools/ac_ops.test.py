#!/usr/bin/env python3
"""Proof harness for `ac recover`, `ac doctor`, `ac rule`, `ac propose`, `ac land`."""
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.realpath(__file__))
AC = os.path.join(HERE, "ac")
PASS = FAIL = 0


def ok(msg):
    global PASS
    PASS += 1
    print(f"  ok   {msg}")


def fail(msg, detail=""):
    global FAIL
    FAIL += 1
    print(f"  FAIL {msg}: {detail}")


WORK = tempfile.mkdtemp(prefix="ac-ops-test.")
try:
    # Build a scratch git repo + mock br binary
    REPO = os.path.join(WORK, "repo")
    os.makedirs(os.path.join(REPO, ".beads"), exist_ok=True)
    subprocess.run(["git", "init", "-q", "-b", "main", REPO], check=True)
    subprocess.run(["git", "-C", REPO, "config", "user.email", "t@t"], check=True)
    subprocess.run(["git", "-C", REPO, "config", "user.name", "Tester"], check=True)
    with open(os.path.join(REPO, ".beads", "config.yaml"), "w") as f:
        f.write("humans: Alice\n")
    with open(os.path.join(REPO, "README.md"), "w") as f:
        f.write("hi\n")
    subprocess.run(["git", "-C", REPO, "add", "."], check=True)
    subprocess.run(["git", "-C", REPO, "commit", "-qm", "init"], check=True)

    MOCK_BR = os.path.join(WORK, "mock-br")
    with open(MOCK_BR, "w") as f:
        f.write(
            """#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
if args[:2] == ["list", "--status"] and args[2] == "open":
    print(json.dumps({"issues": [{"id": "bd-1", "title": "Fix login timeout bug", "status": "open", "labels": []}]}))
    sys.exit(0)
if args[:2] == ["list", "--status"] and args[2] == "in_progress":
    mode = os.environ.get("MOCK_ORPHAN", "")
    if mode:
        print(json.dumps({"issues": [{"id": "bd-9", "assignee": mode, "status": "in_progress"}]}))
    else:
        print(json.dumps({"issues": []}))
    sys.exit(0)
if args[:1] == ["create"]:
    print(json.dumps({"id": "bd-new"}))
    sys.exit(0)
sys.exit(0)
"""
        )
    os.chmod(MOCK_BR, os.stat(MOCK_BR).st_mode | stat.S_IXUSR)
    env = dict(os.environ, AC2_BR_CMD=MOCK_BR, TMPDIR=WORK)

    # 1. ac propose deduplicates matching title
    body = os.path.join(WORK, "body.md")
    with open(body, "w") as f:
        f.write("body\n")
    r = subprocess.run(
        [sys.executable, AC, "propose", "--title", "Fix login timeout bug", "--origin", "ac-review", "--body-file", body],
        cwd=REPO,
        env=env,
        capture_output=True,
        text=True,
    )
    if r.returncode == 0 and "DUPLICATE bd-1" in r.stdout:
        ok("ac propose deduplicates matching open bead")
    else:
        fail("ac propose dedup", f"rc={r.returncode} out={r.stdout} err={r.stderr}")

    # 2. ac propose files novel bead
    r = subprocess.run(
        [sys.executable, AC, "propose", "--title", "Add dark mode toggle", "--origin", "ac-qa", "--body-file", body],
        cwd=REPO,
        env=env,
        capture_output=True,
        text=True,
    )
    if r.returncode == 0 and "FILED bd-new" in r.stdout:
        ok("ac propose files novel bead with origin label")
    else:
        fail("ac propose novel", f"rc={r.returncode} out={r.stdout} err={r.stderr}")

    # 3. ac rule refuses unauthorized human BEFORE writing
    r = subprocess.run(
        [sys.executable, AC, "rule", "bd-1", "--human", "Mallory", "--decision", "approve", "--reason", "decided: ok", "--no-land"],
        cwd=REPO,
        env=env,
        capture_output=True,
        text=True,
    )
    if r.returncode == 1 and "unauthorized-human" in r.stderr:
        ok("ac rule refuses unauthorized human fail-closed")
    else:
        fail("ac rule auth", f"rc={r.returncode} out={r.stdout} err={r.stderr}")

    # 4. ac land sweeps run-scoped temp files and succeeds when 0 orphans
    tmp_f = os.path.join(WORK, "ac-commit-run42.txt")
    with open(tmp_f, "w") as f:
        f.write("msg\n")
    r = subprocess.run(
        [sys.executable, AC, "land", "--run", "run42", "--actor", "WorkerA"],
        cwd=REPO,
        env=env,
        capture_output=True,
        text=True,
    )
    if r.returncode == 0 and not os.path.exists(tmp_f) and "swept 1" in r.stdout:
        ok("ac land sweeps run-scoped temp files cleanly (zsh-safe)")
    else:
        fail("ac land sweep", f"rc={r.returncode} out={r.stdout} err={r.stderr}")

    # 5. ac land refuses when actor still holds an orphan in_progress claim
    r = subprocess.run(
        [sys.executable, AC, "land", "--run", "run42", "--actor", "WorkerA"],
        cwd=REPO,
        env=dict(env, MOCK_ORPHAN="WorkerA"),
        capture_output=True,
        text=True,
    )
    if r.returncode == 1 and "orphan-claims" in r.stderr and "bd-9" in r.stderr:
        ok("ac land refuses orphan in_progress claims")
    else:
        fail("ac land orphan", f"rc={r.returncode} out={r.stdout} err={r.stderr}")

    # 6. --help exits 0 for recover and doctor
    for sub in ("recover", "doctor", "rule", "propose", "land"):
        r = subprocess.run([sys.executable, AC, sub, "--help"], capture_output=True, text=True)
        if r.returncode == 0:
            ok(f"ac {sub} --help exits 0")
        else:
            fail(f"ac {sub} --help", f"rc={r.returncode} err={r.stderr}")
finally:
    shutil.rmtree(WORK, ignore_errors=True)

print(f"ac_ops.test: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
