# ASSURANCE-ROLE: test-harness
# CALLER: scripts/run-all-proofs.sh (glob-discovered, executed by the registry-lint
# `proofs` CI job).
# Deliberately UNWIRED in engine/hooks.wiring.json: it is the PROOF for skill-edit-guard.py,
# not a hook itself. Declared so orphan detection (lint Check 21) does not read a live
# proof harness as a dead executable.
#
# The defect: BASH_WRITES_SKILLS used `[^|;&]*`, which also matches a newline, so a harmless
# multi-line command (a copy on one line, a skills/ path on a later one) was blocked about
# once a session. A write is one command line; a backslash-continued line is still one.
# Every case gets a fresh SKILL_EDIT_GUARD_FLAG_DIR, so the once-per-session flag never
# turns a block into an allow and hides a regression.
import json
import os
import subprocess
import sys
import tempfile

G = os.path.join(os.path.dirname(os.path.abspath(__file__)), "skill-edit-guard.py")
BLOCK, ALLOW = 2, 0

cases = [
    # --- the fix: a newline ends the command ---
    (ALLOW, "cp a b\ncat skills/x/SKILL.md", "cp on one line, a skills/ path read on the next"),
    (ALLOW, "sed -i s/a/b/ f\ncat skills/x/y", "sed -i on one line, a skills/ path on the next"),
    (ALLOW, "perl -pi -e s/a/b/ f\ncat skills/x/y", "perl -pi on one line, a skills/ path on the next"),
    (ALLOW, "mv a b\nls skills/x", "mv on one line, a skills/ path on the next"),
    (ALLOW, "install -m 644 a b\ngrep foo skills/x/y", "install on one line, a skills/ path on the next"),
    (ALLOW, "truncate -s 0 a\ncat skills/x/y", "truncate on one line, a skills/ path on the next"),
    # --- a backslash continuation is still one command ---
    (BLOCK, "cp a \\\nskills/x/y", "cp split across a backslash continuation"),
    (BLOCK, "mv a \\\n  skills/x/y", "mv split across an indented continuation"),
    (BLOCK, "sed -i \\\n s/a/b/ skills/x/y", "sed -i split across a continuation"),
    (BLOCK, "perl -pi \\\n -e s/a/b/ skills/x/y", "perl -pi split across a continuation"),
    (BLOCK, "cp a \\\r\nskills/x/y", "cp split across a CRLF continuation"),
    (BLOCK, "cp a \\\n b \\\n skills/x/y", "cp split across two continuations"),
    # --- unchanged: single-line writes still block, single-line reads still pass ---
    (BLOCK, "cp a skills/x/y", "single-line cp into skills/"),
    (BLOCK, "perl -0pi -e s/a/b/ skills/y/references/z.md", "single-line perl -0pi (lint Check 18's probe)"),
    (BLOCK, "echo hi > skills/x/y.md", "redirect into skills/"),
    (BLOCK, "echo hi | tee skills/x/y.md", "tee into skills/"),
    (BLOCK, "echo ok\ncp a b && cp c skills/x/y", "a real cp into skills/ on a later line"),
    (ALLOW, "grep -rn foo skills/", "read-only grep (lint Check 18's negative)"),
    (ALLOW, "cp a b", "cp touching no skills/ path"),
]

failed = 0
for want, command, label in cases:
    with tempfile.TemporaryDirectory(prefix="skill-edit-guard-test-") as flags:
        env = dict(os.environ, SKILL_EDIT_GUARD_FLAG_DIR=flags, CLAUDE_CODE_SESSION_ID="skill-edit-guard-test")
        r = subprocess.run([sys.executable, G], input=json.dumps({"tool_input": {"command": command}}),
                           capture_output=True, text=True, env=env, timeout=30)
    if r.returncode == want:
        print(f"ok   {label}")
    else:
        failed += 1
        print(f"FAIL {label}: want exit {want}, got {r.returncode} for {command!r}\n     {r.stderr[:200]}")

# An Edit/Write under skills/ is the other entry point and is untouched by the command regex.
with tempfile.TemporaryDirectory(prefix="skill-edit-guard-test-") as flags:
    env = dict(os.environ, SKILL_EDIT_GUARD_FLAG_DIR=flags, CLAUDE_CODE_SESSION_ID="skill-edit-guard-test")
    r = subprocess.run([sys.executable, G], input=json.dumps({"tool_input": {"file_path": "skills/x/SKILL.md"}}),
                       capture_output=True, text=True, env=env, timeout=30)
if r.returncode == BLOCK:
    print("ok   Edit/Write under skills/ still blocks the first attempt")
else:
    failed += 1
    print(f"FAIL Edit/Write under skills/: want exit 2, got {r.returncode}")

print(f"{len(cases) + 1 - failed} passed, {failed} failed")
sys.exit(1 if failed else 0)
