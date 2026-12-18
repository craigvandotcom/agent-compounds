#!/usr/bin/env python3
"""ac.test.py — proof harness for the unified `skills/_tools/ac` CLI (Phase 1)."""
import os
import subprocess
import sys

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


def run(*args):
    return subprocess.run([sys.executable, AC, *args], capture_output=True, text=True)


# 1. --help lists all 11 commands
r = run("--help")
if r.returncode == 0 and all(
    k in r.stdout
    for k in (
        "ac trunk",
        "ac build",
        "ac ledger",
        "ac chore land",
        "ac pick",
        "ac flight",
        "ac commit",
        "ac close",
        "ac plan",
        "ac bead stamp",
        "ac push",
    )
):
    ok("ac --help exits 0 and lists all 11 commands")
else:
    fail("ac --help", f"rc={r.returncode} out={r.stdout}")

# 2. Unknown command exits 2
r = run("bogus-cmd")
if r.returncode == 2 and "unknown command" in r.stderr:
    ok("ac unknown command exits 2")
else:
    fail("ac bogus", f"rc={r.returncode} err={r.stderr}")

# 3. Subcommand --help exits 0 across every command (commit --help prints usage and exits 2)
for sub in (
    ["trunk", "--help"],
    ["build", "--help"],
    ["ledger", "--help"],
    ["chore", "--help"],
    ["chore", "land", "--help"],
    ["pick", "--help"],
    ["flight", "--help"],
    ["close", "--help"],
    ["plan", "--help"],
    ["bead", "--help"],
    ["bead", "stamp", "--help"],
    ["push", "--help"],
):
    r = run(*sub)
    if r.returncode == 0:
        ok(f"ac {' '.join(sub)} exits 0")
    else:
        fail(f"ac {' '.join(sub)}", f"rc={r.returncode} err={r.stderr}")

r = run("commit", "--help")
if r.returncode == 2 and "usage:" in r.stderr:
    ok("ac commit --help prints usage and exits 2")
else:
    fail("ac commit --help", f"rc={r.returncode} err={r.stderr}")

# 4. ac trunk resolves main in this live repo
r = run("trunk")
if r.returncode == 0 and r.stdout.strip() == "main":
    ok("ac trunk resolves 'main' in this repo")
else:
    fail("ac trunk", f"rc={r.returncode} out={r.stdout} err={r.stderr}")

print(f"ac.test: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
