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
    # --- cp/mv destination-only matching ---
    (ALLOW, "cp skills/x/SKILL.md /tmp/backup.md", "cp reading FROM skills/ to /tmp"),
    (ALLOW, "mv skills/x/old.md /tmp/old.md", "mv with skills/ as source, not destination"),
    (ALLOW, "cp -r skills/x/references /tmp/ref-copy", "cp -r reading FROM skills/"),
    (BLOCK, "cp -t skills/x/ a b", "cp -t targeting skills/"),
]

failed = 0
total = 0
for want, command, label in cases:
    total += 1
    with tempfile.TemporaryDirectory(prefix="skill-edit-guard-test-") as flags:
        env = dict(os.environ, SKILL_EDIT_GUARD_FLAG_DIR=flags, CLAUDE_CODE_SESSION_ID="skill-edit-guard-test")
        r = subprocess.run([sys.executable, G], input=json.dumps({"tool_input": {"command": command}}),
                           capture_output=True, text=True, env=env, timeout=30)
    if r.returncode == want:
        print(f"ok   {label}")
    else:
        failed += 1
        print(f"FAIL {label}: want exit {want}, got {r.returncode} for {command!r}\n     {r.stderr[:200]}")

# --- Edit/Write path matching: actual skill/registry paths only ---
with tempfile.TemporaryDirectory(prefix="skill-edit-guard-tree-") as tree:
    skill_dir = os.path.join(tree, "skills", "real-skill")
    os.makedirs(os.path.join(skill_dir, "references"))
    with open(os.path.join(skill_dir, "SKILL.md"), "w") as fh:
        fh.write("# real-skill\n")
    app_dir = os.path.join(tree, "src", "skills")
    os.makedirs(app_dir)

    edit_cases = [
        (BLOCK, "skills/x/SKILL.md", "Edit/Write on SKILL.md"),
        (BLOCK, ".claude/skills/x/references/a.md", "Edit/Write under .claude/skills/"),
        (BLOCK, ".agents/skills/x/references/a.md", "Edit/Write under .agents/skills/"),
        (BLOCK, os.path.join(skill_dir, "FRICTIONS.md"), "Edit/Write beside sibling SKILL.md"),
        (BLOCK, os.path.join(skill_dir, "references", "a.md"), "Edit/Write under skill dir with SKILL.md"),
        (ALLOW, "src/skills/SkillCard.tsx", "Edit/Write on app code src/skills/SkillCard.tsx"),
        (ALLOW, os.path.join(app_dir, "SkillCard.tsx"), "Edit/Write on real app dir without SKILL.md"),
    ]
    for want, fpath, label in edit_cases:
        total += 1
        with tempfile.TemporaryDirectory(prefix="skill-edit-guard-test-") as flags:
            env = dict(os.environ, SKILL_EDIT_GUARD_FLAG_DIR=flags, CLAUDE_CODE_SESSION_ID="skill-edit-guard-test")
            r = subprocess.run([sys.executable, G], input=json.dumps({"tool_input": {"file_path": fpath}}),
                               capture_output=True, text=True, env=env, timeout=30)
        if r.returncode == want:
            print(f"ok   {label}")
        else:
            failed += 1
            print(f"FAIL {label}: want exit {want}, got {r.returncode} for {fpath!r}")

# --- once-per-session dedupe keyed on session_id alone (not per skill_dir) ---
total += 1
with tempfile.TemporaryDirectory(prefix="skill-edit-guard-test-") as flags:
    env = dict(os.environ, SKILL_EDIT_GUARD_FLAG_DIR=flags, CLAUDE_CODE_SESSION_ID="sess-once-test")
    r1 = subprocess.run([sys.executable, G], input=json.dumps({"tool_input": {"file_path": "skills/alpha/SKILL.md"}}),
                        capture_output=True, text=True, env=env, timeout=30)
    r2 = subprocess.run([sys.executable, G], input=json.dumps({"tool_input": {"file_path": "skills/beta/SKILL.md"}}),
                        capture_output=True, text=True, env=env, timeout=30)
if r1.returncode == BLOCK and r2.returncode == ALLOW and "skill-diet-conservation.mjs" not in r1.stderr:
    print("ok   once-per-session dedupe spans different skills and omits stale conservation script")
else:
    failed += 1
    print(f"FAIL once-per-session dedupe: r1={r1.returncode} r2={r2.returncode}")

print(f"{total - failed} passed, {failed} failed")
sys.exit(1 if failed else 0)
