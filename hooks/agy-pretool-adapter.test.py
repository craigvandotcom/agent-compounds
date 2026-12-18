#!/usr/bin/env python3
# ASSURANCE-ROLE: test-harness
# CALLER: scripts/run-all-proofs.sh
"""Proof harness for hooks/agy-pretool-adapter.py."""
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.realpath(__file__))
ADAPTER = os.path.join(HERE, "agy-pretool-adapter.py")
BEAD_GUARD = os.path.join(HERE, "bead-capture-guard.py")
PASS = FAIL = 0


def ok(msg):
    global PASS
    PASS += 1
    print(f"  ok   {msg}")


def fail(msg, detail=""):
    global FAIL
    FAIL += 1
    print(f"  FAIL {msg}: {detail}")


def run_adapter(target_args, payload):
    return subprocess.run(
        [sys.executable, ADAPTER, "--", *target_args],
        input=json.dumps(payload),
        capture_output=True,
        text=True,
    )


# 1. Translates Antigravity run_command -> Claude Bash and blocks unlabelled br create via bead-capture-guard
r = run_adapter(
    [sys.executable, BEAD_GUARD],
    {"toolName": "run_command", "toolInput": {"CommandLine": "br create 'no origin'"}, "cwd": "/tmp"},
)
if r.returncode == 2 and "origin:" in r.stderr:
    ok("run_command -> Bash triggers bead-capture-guard block (exit 2)")
else:
    fail("bead-capture-guard block", f"rc={r.returncode} err={r.stderr}")

# 2. Allows clean run_command
r = run_adapter(
    [sys.executable, BEAD_GUARD],
    {"toolName": "run_command", "toolInput": {"CommandLine": "git status"}, "cwd": "/tmp"},
)
if r.returncode == 0:
    ok("clean run_command allowed (exit 0)")
else:
    fail("clean run_command", f"rc={r.returncode} err={r.stderr}")

# 3. Translates stdout JSON block (dcg dialect) into exit 2 + stderr
r = run_adapter(
    [sys.executable, "-c", 'import json; print(json.dumps({"decision":"block","reason":"destructive rm"}))'],
    {"toolName": "run_command", "toolInput": {"CommandLine": "rm -rf /"}},
)
if r.returncode == 2 and "destructive rm" in r.stderr:
    ok("dcg JSON block translated to exit 2 + stderr")
else:
    fail("dcg JSON block", f"rc={r.returncode} err={r.stderr}")

# 4. Translates hookSpecificOutput deny into exit 2 + stderr
r = run_adapter(
    [
        sys.executable,
        "-c",
        'import json; print(json.dumps({"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"no worktree"}}))',
    ],
    {"toolName": "run_command", "toolInput": {"CommandLine": "echo hi"}},
)
if r.returncode == 2 and "no worktree" in r.stderr:
    ok("hookSpecificOutput deny translated to exit 2 + stderr")
else:
    fail("hookSpecificOutput deny", f"rc={r.returncode} err={r.stderr}")

# 5. Translates edit_file -> Edit with file_path
r = run_adapter(
    [
        sys.executable,
        "-c",
        'import json,sys; d=json.load(sys.stdin); assert d["tool_name"]=="Edit" and d["tool_input"]["file_path"]=="/tmp/a.md"',
    ],
    {"toolName": "edit_file", "toolInput": {"Path": "/tmp/a.md"}, "conversationId": "c-1"},
)
if r.returncode == 0:
    ok("edit_file -> Edit with file_path mapped cleanly")
else:
    fail("edit_file mapping", f"rc={r.returncode} err={r.stderr}")

print(f"agy-pretool-adapter.test: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
