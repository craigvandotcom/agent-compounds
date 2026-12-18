#!/usr/bin/env python3
"""Proof harness for `ac ship` (check, semver ordering, prove, promote, tag)."""
import json
import os
import shutil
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


WORK = tempfile.mkdtemp(prefix="ac-ship-test.")
try:
    REPO = os.path.join(WORK, "repo")
    os.makedirs(os.path.join(REPO, ".claude"), exist_ok=True)
    subprocess.run(["git", "init", "-q", "-b", "main", REPO], check=True)
    subprocess.run(["git", "-C", REPO, "config", "user.email", "t@t"], check=True)
    subprocess.run(["git", "-C", REPO, "config", "user.name", "Tester"], check=True)
    with open(os.path.join(REPO, "VERSION"), "w") as f:
        f.write("2.0.0\n")

    factory = {
        "ship": {
            "preflight": ["test -f VERSION"],
            "version": {"read": "cat VERSION", "bump": "echo 2.0.1 > VERSION"},
            "prove": "echo PROVING; git rev-parse HEAD",
            "targets": [
                {"name": "web", "beta": True, "promote": "echo PROMOTE_WEB", "verify": "echo VERIFY_WEB"},
                {"name": "ios", "beta": False, "promote": None, "verify": None},
            ],
        }
    }
    with open(os.path.join(REPO, ".claude", "factory.json"), "w") as f:
        json.dump(factory, f)
    subprocess.run(["git", "-C", REPO, "add", "."], check=True)
    subprocess.run(["git", "-C", REPO, "commit", "-qm", "init"], check=True)
    # Tag prerelease 2.0.0-ws2 (semver: 2.0.0 > 2.0.0-ws2, so VERSION=2.0.0 should be REUSED!)
    subprocess.run(["git", "-C", REPO, "tag", "v2.0.0-ws2"], check=True)
    head_sha = subprocess.check_output(["git", "-C", REPO, "rev-parse", "HEAD"], text=True).strip()

    # 1. ac ship check
    r = subprocess.run([sys.executable, AC, "ship", "check"], cwd=REPO, capture_output=True, text=True)
    if r.returncode == 0 and "routes=release,beta" in r.stdout:
        ok("ac ship check validates schema and detects beta route")
    else:
        fail("ac ship check", f"rc={r.returncode} out={r.stdout} err={r.stderr}")

    # 2. ac ship prove reuses 2.0.0 over prerelease tag v2.0.0-ws2 and emits PROVEN_SHA
    r = subprocess.run(
        [sys.executable, AC, "ship", "prove", "--route", "release", "--no-push"],
        cwd=REPO,
        capture_output=True,
        text=True,
    )
    if r.returncode == 0 and "reusing version 2.0.0" in r.stdout and f"PROVEN_SHA: {head_sha}" in r.stdout:
        ok("ac ship prove compares semver prerelease < release and emits PROVEN_SHA")
    else:
        fail("ac ship prove", f"rc={r.returncode} out={r.stdout} err={r.stderr}")

    # 3. ac ship promote runs promote+verify, skips declared null steps, and tags v2.0.0
    r = subprocess.run(
        [sys.executable, AC, "ship", "promote", "--route", "release", "--sha", head_sha, "--targets", "all", "--no-tag-push"],
        cwd=REPO,
        capture_output=True,
        text=True,
    )
    if r.returncode == 0 and "SKIP (declared): promote (ios)" in r.stdout and f"TAGGED: v2.0.0 -> {head_sha}" in r.stdout:
        ok("ac ship promote runs targets, logs declared skips, and tags proven SHA")
    else:
        fail("ac ship promote", f"rc={r.returncode} out={r.stdout} err={r.stderr}")

    # 4. null prove is NOT-GATED (exit 2)
    factory["ship"]["prove"] = None
    with open(os.path.join(REPO, ".claude", "factory.json"), "w") as f:
        json.dump(factory, f)
    r = subprocess.run([sys.executable, AC, "ship", "check"], cwd=REPO, capture_output=True, text=True)
    if r.returncode == 2 and "NOT-GATED" in r.stderr:
        ok("null ship.prove is refused NOT-GATED (exit 2)")
    else:
        fail("null prove", f"rc={r.returncode} out={r.stdout} err={r.stderr}")
finally:
    shutil.rmtree(WORK, ignore_errors=True)

print(f"ac_ship.test: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
