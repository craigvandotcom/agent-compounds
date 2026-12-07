#!/usr/bin/env python3
"""audit-sample.test.py — proof harness for skills/wiki/scripts/audit-sample.py."""
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "audit-sample.py")
PASS = FAIL = 0


def ok(msg):
    global PASS
    PASS += 1
    print(f"  ok   {msg}")


def fail(msg, detail=""):
    global FAIL
    FAIL += 1
    print(f"  FAIL {msg}: {detail}")


with tempfile.TemporaryDirectory(prefix="audit-sample-test-") as w:
    wiki = os.path.join(w, "wiki")
    os.makedirs(wiki)

    with open(os.path.join(wiki, "canon.md"), "w") as fh:
        fh.write("---\nstatus: canonical\n---\n# Canon\nClaim one [[src-a]].\nClaim two [[src-b|label]].\n")
    with open(os.path.join(wiki, "draft.md"), "w") as fh:
        fh.write("---\nstatus: draft\n---\n# Draft\nDraft claim [[src-c#sec]].\n")
    with open(os.path.join(wiki, "archived.md"), "w") as fh:
        fh.write("---\nstatus: archived\n---\n# Archived\nIgnored [[src-old]].\n")

    # 1. Deterministic seeded sample ignores archived pages
    r1 = subprocess.run([sys.executable, SCRIPT, "sample", "--wiki-dir", wiki, "--n", "2", "--seed", "2026-12-07"],
                        capture_output=True, text=True)
    r2 = subprocess.run([sys.executable, SCRIPT, "sample", "--wiki-dir", wiki, "--n", "2", "--seed", "2026-12-07"],
                        capture_output=True, text=True)
    d1 = json.loads(r1.stdout) if r1.returncode == 0 else {}
    if r1.returncode == 0 and r1.stdout == r2.stdout and d1.get("pool_size") == 3 and d1.get("sampled") == 2:
        ok("sample: deterministic for same seed, excludes archived, pool_size=3 sampled=2")
    else:
        fail("sample determinism", f"rc={r1.returncode} out={r1.stdout} err={r1.stderr}")

    # 2. Missing wiki dir -> exit 2 NOT-GATED
    r_miss = subprocess.run([sys.executable, SCRIPT, "sample", "--wiki-dir", os.path.join(w, "nope")],
                            capture_output=True, text=True)
    if r_miss.returncode == 2 and "NOT-GATED" in r_miss.stderr:
        ok("sample: missing wiki dir exits 2 NOT-GATED")
    else:
        fail("sample missing dir", f"rc={r_miss.returncode} err={r_miss.stderr}")

    # 3. Record appends valid JSONL entry
    log = os.path.join(w, ".compounds/state/wiki-audit-runs.jsonl")
    r_rec = subprocess.run([
        sys.executable, SCRIPT, "record",
        "--log", log, "--seed", "2026-12-07",
        "--sampled", "5", "--traceable", "4", "--overstated", "1", "--untraceable", "0",
        "--beads", "bd-1,bd-2",
    ], capture_output=True, text=True)
    lines = open(log).read().splitlines() if os.path.exists(log) else []
    rec = json.loads(lines[0]) if lines else {}
    if r_rec.returncode == 0 and rec.get("sampled") == 5 and rec.get("beads") == ["bd-1", "bd-2"]:
        ok("record: appends valid JSONL run entry")
    else:
        fail("record", f"rc={r_rec.returncode} out={r_rec.stdout} err={r_rec.stderr} rec={rec}")

print(f"audit-sample.test: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
