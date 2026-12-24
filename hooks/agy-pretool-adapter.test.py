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
SKILL_GUARD = os.path.join(HERE, "skill-edit-guard.py")
PASS = FAIL = 0


def ok(msg):
    global PASS
    PASS += 1
    print(f"  ok   {msg}")


def fail(msg, detail=""):
    global FAIL
    FAIL += 1
    print(f"  FAIL {msg}: {detail}")


def run_adapter(target_args, payload, env=None):
    return subprocess.run(
        [sys.executable, ADAPTER, "--", *target_args],
        input=json.dumps(payload),
        capture_output=True,
        text=True,
        env=env,
    )


def parse_out(r):
    try:
        return json.loads(r.stdout.strip())
    except Exception:
        return {}


# 1. Translates real Antigravity toolCall (run_command -> Bash) and emits decision=deny (exit 0)
r = run_adapter(
    [sys.executable, BEAD_GUARD],
    {
        "toolCall": {"id": "t1", "name": "run_command", "args": {"CommandLine": "br create 'no origin'"}},
        "conversationId": "conv-1",
        "cwd": "/tmp",
    },
)
out = parse_out(r)
if r.returncode == 0 and out.get("decision") == "deny" and "origin:" in out.get("reason", ""):
    ok("toolCall run_command -> Bash triggers bead-capture-guard deny (exit 0 + JSON)")
else:
    fail("bead-capture-guard block", f"rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")

# 2. Allows clean run_command (exit 0 + decision=allow)
r = run_adapter(
    [sys.executable, BEAD_GUARD],
    {"toolCall": {"id": "t2", "name": "run_command", "args": {"CommandLine": "git status"}}, "cwd": "/tmp"},
)
out = parse_out(r)
if r.returncode == 0 and out.get("decision") == "allow":
    ok("clean run_command allowed (exit 0 + decision=allow)")
else:
    fail("clean run_command", f"rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")

# 3. Translates stdout JSON block (dcg dialect) into exit 0 + decision=deny
r = run_adapter(
    [sys.executable, "-c", 'import json; print(json.dumps({"decision":"block","reason":"destructive rm"}))'],
    {"toolCall": {"id": "t3", "name": "run_command", "args": {"CommandLine": "rm -rf /"}}},
)
out = parse_out(r)
if r.returncode == 0 and out.get("decision") == "deny" and "destructive rm" in out.get("reason", ""):
    ok("dcg JSON block translated to exit 0 + decision=deny")
else:
    fail("dcg JSON block", f"rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")

# 4. Translates hookSpecificOutput deny into exit 0 + decision=deny
r = run_adapter(
    [
        sys.executable,
        "-c",
        'import json; print(json.dumps({"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"no worktree"}}))',
    ],
    {"toolCall": {"id": "t4", "name": "run_command", "args": {"CommandLine": "echo hi"}}},
)
out = parse_out(r)
if r.returncode == 0 and out.get("decision") == "deny" and "no worktree" in out.get("reason", ""):
    ok("hookSpecificOutput deny translated to exit 0 + decision=deny")
else:
    fail("hookSpecificOutput deny", f"rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")

# 5. Translates real Antigravity toolCall edit_file -> Edit with file_path + triggers skill-edit-guard flag
import tempfile

with tempfile.TemporaryDirectory() as td:
    env = os.environ.copy()
    env["SKILL_EDIT_GUARD_FLAG_DIR"] = td
    r = run_adapter(
        [sys.executable, SKILL_GUARD],
        {
            "toolCall": {"id": "t5", "name": "edit_file", "args": {"Path": "/tmp/repo/.claude/skills/io/SKILL.md"}},
            "conversationId": "conv-skill-1",
            "cwd": "/tmp/repo",
        },
        env=env,
    )
    out = parse_out(r)
    flag_exists = os.path.exists(os.path.join(td, "conv-skill-1"))
    if r.returncode == 0 and out.get("decision") == "deny" and "skill-edit-guard" in out.get("reason", "") and flag_exists:
        ok("toolCall edit_file -> Edit triggers skill-edit-guard deny and writes liveness flag")
    else:
        fail("skill-edit-guard edit_file", f"rc={r.returncode} out={r.stdout!r} flag={flag_exists}")

# 6. Legacy top-level toolName/toolInput fallback still works
r = run_adapter(
    [
        sys.executable,
        "-c",
        'import json,sys; d=json.load(sys.stdin); assert d["tool_name"]=="Edit" and d["tool_input"]["file_path"]=="/tmp/a.md"',
    ],
    {"toolName": "edit_file", "toolInput": {"Path": "/tmp/a.md"}, "conversationId": "c-1"},
)
out = parse_out(r)
if r.returncode == 0 and out.get("decision") == "allow":
    ok("legacy toolName/toolInput fallback mapped cleanly")
else:
    fail("legacy fallback", f"rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")

print(f"agy-pretool-adapter.test: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
