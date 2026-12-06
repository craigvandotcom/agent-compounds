#!/usr/bin/env python3
"""bead-artifact.test.py — RED/GREEN proof harness for bead-artifact.py's edge sync.

ASSURANCE-ROLE: test-harness
CALLER: scripts/run-all-proofs.sh (discovered by its *.test.py glob) and any local run.

The defect this covers: writeback landed BODIES and not EDGES, so a polish reader who added
a `## Consumes` line wrote a blocker the board never learned about (measured 2026-09-06 on
ac-wp8i.3 — three declared blockers, zero edges). Asserted here: the parser on two lines, on
`none`, on a bullet with no arrow, on a continuation line, on the unicode arrow, and past the
end of its own section · `missing_edges` in BOTH directions (an edge with no line is not a
missing edge — writeback is additive and must never remove one) · `blocking_deps` ignores
`parent-child` · end-to-end over a stubbed `br`: `dep add` is issued exactly once, for the
declared-but-unwired edge only, the unpaired edge is REPORTED and not removed, and the dry run
issues no write at all. Two further fail-closed contracts ride the same stub: a `show --json`
response that is an ERROR ENVELOPE is a refused read (br-read-failed), never "a bead with no
labels" — the writeback REFUSES and names it · and the description write goes through
`--description-file`, passing `--force` ONLY on a shrink and printing the shrink per bead.
`br` is a PATH stub throughout: this harness never touches a board.

Fixtures are typed `decision` so the RESTAMP SWEEP skips them: a proof test must not invoke
stamp-refined.sh, whose writes are the other gate's to make.

Exit 0 = all cases pass.
"""
import argparse
import atexit
import contextlib
import importlib.util
import io
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "bead-artifact.py")
PASS = FAIL = 0


def ok(n):
    global PASS; PASS += 1; print(f"ok   {n}")


def fail(n, d=""):
    global FAIL; FAIL += 1; print(f"FAIL {n}\n     {str(d)[:600]}")


def write(path, text):
    with open(path, "w") as fh:
        fh.write(text)


def read(path):
    with open(path) as fh:
        return fh.read()


def load(path):
    spec = importlib.util.spec_from_file_location("bead_artifact", path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


if not os.path.exists(SCRIPT):
    print(f"HARNESS FAIL: {SCRIPT} missing"); sys.exit(1)
ba = load(SCRIPT)

# --- 1. parse_consumes: the pure reader of the declared edges -------------------------------
TWO = """## Intent
Something.

## Consumes
- ac-a1 -> `skills/x/y.md` (the section this bead edits)
- ac-a2 -> the receipt contract
"""
if ba.parse_consumes(TWO) == ["ac-a1", "ac-a2"]:
    ok("parse_consumes: two lines -> both blocker ids, in order")
else:
    fail("parse_consumes two", ba.parse_consumes(TWO))

for label, body in (
    ("bulleted", "## Consumes\n- none\n"),
    ("bare", "## Consumes\nnone\n"),
    ("annotated", "## Consumes\n- none (both blockers are closed and landed)\n"),
):
    got = ba.parse_consumes(body)
    ok(f"parse_consumes: `none` ({label}) -> no edges") if got == [] else fail(f"none {label}", got)

STRAY = """## Consumes
- ac-b1 -> `lib/one.ts`
- skills/_shared/agent-identity.md §Tier 1
  wrapped continuation of the line above -> not a new line
- ac-b1 -> `lib/one.ts` again
"""
if ba.parse_consumes(STRAY) == ["ac-b1"]:
    ok("parse_consumes: a bullet with no arrow, a continuation, and a repeat add no edges")
else:
    fail("parse_consumes stray", ba.parse_consumes(STRAY))

if ba.parse_consumes("## Consumes\n- ac-c1 → `path/a.md`\n") == ["ac-c1"]:
    ok("parse_consumes: the unicode arrow live beads carry is read too")
else:
    fail("parse_consumes unicode", ba.parse_consumes("## Consumes\n- ac-c1 → `path/a.md`\n"))

BOUNDED = """## Consumes
- ac-d1 -> `a.md`

## Approach (advisory)
- ac-NOT-A-BLOCKER -> prose that merely looks like a line
"""
if ba.parse_consumes(BOUNDED) == ["ac-d1"]:
    ok("parse_consumes: an arrow bullet in a LATER section is not a Consumes line")
else:
    fail("parse_consumes bounded", ba.parse_consumes(BOUNDED))

if ba.parse_consumes("## Intent\nno consumes section at all\n") == [] and ba.parse_consumes("") == []:
    ok("parse_consumes: no section (and an empty body) -> no edges, no crash")
else:
    fail("parse_consumes empty")

# --- 2. missing_edges: one direction, and only one -------------------------------------------
if ba.missing_edges(["a", "b", "c"], ["b"]) == ["a", "c"]:
    ok("missing_edges: declared blockers with no edge come back, in order")
else:
    fail("missing_edges forward", ba.missing_edges(["a", "b", "c"], ["b"]))
if ba.missing_edges(["a"], ["a", "z"]) == []:
    ok("missing_edges: an EDGE with no line is not a missing edge (additive only, never a remove)")
else:
    fail("missing_edges reverse", ba.missing_edges(["a"], ["a", "z"]))
if ba.missing_edges([], ["z"]) == [] and ba.missing_edges(["z"], []) == ["z"]:
    ok("missing_edges: both empty cases behave (nothing declared vs nothing wired)")
else:
    fail("missing_edges empty")

if ba.blocking_deps({"dependencies": [
        {"id": "ac-p", "dependency_type": "parent-child"},
        {"id": "ac-r", "dependency_type": "related"},
        {"id": "ac-b", "dependency_type": "blocks"}]}) == ["ac-b"]:
    ok("blocking_deps: parent-child and related are not blockers, so they are never unpaired edges")
else:
    fail("blocking_deps", ba.blocking_deps({}))
if ba.blocking_deps({}) == []:
    ok("blocking_deps: a bead with no dependencies key -> no edges")
else:
    fail("blocking_deps empty", ba.blocking_deps({}))

SRC = read(SCRIPT)
if 'dep", "remove' in SRC or '"remove"' in SRC:
    fail("the writeback can REMOVE an edge — additive only is the contract")
else:
    ok("bead-artifact.py contains no edge-removal call at all")

# --- 3. end to end over a stubbed `br` --------------------------------------------------------
W = tempfile.mkdtemp(prefix="bead-artifact-")
atexit.register(shutil.rmtree, W, True)
# A real (if empty) git repo: certify() shells to bead.py check, which reads the repo root
# (and a probe may shell out) — keep it inside a git repo. `git init` here is the one accommodation the
# sandbox needs to exercise the certify gate for real — it never touches the actual board.
subprocess.run(["git", "init", "-q"], cwd=W, check=True)
BIN, FIX = os.path.join(W, "bin"), os.path.join(W, "fixtures")
os.makedirs(BIN); os.makedirs(FIX)
LOG = os.path.join(W, "br.log")

STUB = """#!/usr/bin/env bash
{ printf '%s' "$1"; for a in "${@:2}"; do printf ' %s' "$a"; done; printf '\\n'; } >> "$BR_LOG"
if [ "$1 $2" = "list --json" ]; then echo '[]'; exit 0; fi
if [ "$1 $2" = "show --json" ]; then cat "$BR_FIXTURES/$3.json"; exit 0; fi
exit 0
"""
stub_path = os.path.join(BIN, "br")
write(stub_path, STUB)
os.chmod(stub_path, os.stat(stub_path).st_mode | stat.S_IEXEC | stat.S_IXGRP | stat.S_IXOTH)


def bead(bead_id, title, deps, status="open"):
    return {"id": bead_id, "title": title, "issue_type": "decision", "priority": 1, "status": status,
            "labels": ["origin:ac-beadify"], "description": "stale — the artifact is the source",
            "dependencies": deps}


def base(bead_id, title):
    """The export snapshot: sha256 of live title+body, as the artifact's `base:` field carries it."""
    return ba.base_digest(bead(bead_id, title, []))


# ac-t1 carries an edge nobody declared (reported, never removed) plus its parent-child edge
# (never an edge to report). ac-t2 declares an edge nobody wired: the one dep add of this run.
# ac-t1 is a BARE OBJECT and ac-t2 a ONE-ELEMENT ARRAY — `br show --json` returns both shapes.
write(os.path.join(FIX, "ac-t1.json"),
      json.dumps(bead("ac-t1", "first", [{"id": "ac-t9", "dependency_type": "blocks"},
                                         {"id": "ac-epic", "dependency_type": "parent-child"}])))
write(os.path.join(FIX, "ac-t2.json"), json.dumps([bead("ac-t2", "second", [])]))

BLOCK = ("<!-- BEAD:{i} -->\n# {i} — {t}\ntype: decision · priority: 1 · labels: origin:ac-beadify · base: {b}\n\n"
         "## Intent\nfixture body.\n\n## Consumes\n{c}\n\n<!-- /BEAD:{i} -->\n\n")


def block(i, t, c, b=None):
    return BLOCK.format(i=i, t=t, c=c, b=b or base(i, t))


ART = os.path.join(W, "artifact.md")
write(ART, block("ac-t1", "first", "- none")
      + block("ac-t2", "second", "- ac-t1 -> `the thing ac-t1 delivers`"))

if ba.artifact_labels("type: decision · priority: 1 · labels: origin:ac-beadify,x · base: 0123456789abcdef") \
        == {"origin:ac-beadify", "x"}:
    ok("artifact_labels: the trailing `base:` field is not read as a label")
else:
    fail("artifact_labels base", ba.artifact_labels("labels: a · base: 0123456789abcdef"))

ENV = dict(os.environ, PATH=BIN + os.pathsep + os.environ["PATH"], BR_LOG=LOG, BR_FIXTURES=FIX)


def run_writeback(*extra, artifact=ART):
    write(LOG, "")
    r = subprocess.run([sys.executable, SCRIPT, "writeback", "--artifact", artifact, *extra],
                       capture_output=True, text=True, cwd=W, env=ENV)
    return r.returncode, r.stdout + r.stderr, read(LOG).splitlines()

rc, out, log = run_writeback()
if rc == 0 and "bead-artifact: DRY  EDGES would add 1: ac-t2->ac-t1; " \
        "1 edge(s) without a Consumes line: ac-t1->ac-t9" in out:
    ok("dry run: names the edge it WOULD add and the edge with no line, on one line")
else:
    fail("dry EDGES line", out)
if not [ln for ln in log if ln.startswith("dep ") or ln.startswith("update ")]:
    ok("dry run: not one dep add and not one update reached `br`")
else:
    fail("dry run wrote", log)
dry_shows = [ln for ln in log if ln.startswith("show --json ")]
if dry_shows == ["show --json ac-t1", "show --json ac-t2"]:
    ok("dry run: show() is cached per bead (called once per bead, not 3 times)")
else:
    fail("dry run show cache", dry_shows)

rc, out, log = run_writeback("--apply")
if rc == 0 and "bead-artifact: EDGES — added 1; 1 edge(s) without a Consumes line: ac-t1->ac-t9" in out:
    ok("--apply: EDGES line reports 1 added and names the unpaired edge")
else:
    fail("apply EDGES line", f"rc={rc}\n{out}")
deps = [ln for ln in log if ln.startswith("dep ")]
if deps == ["dep add ac-t2 ac-t1"]:
    ok("--apply: exactly one `br dep add`, in <blocked> <blocker> order, for the declared edge")
else:
    fail("dep add calls", deps)
if not any(ln.startswith("update ") and ln.endswith("--force") for ln in log):
    ok("--apply: a GROW (artifact body longer than the live body) passes no --force — force is shrink-only")
else:
    fail("grow force", [ln for ln in log if ln.startswith("update ")])
if not [ln for ln in log if "remove" in ln] and "dep add ac-t1" not in "\n".join(log):
    ok("--apply: the unpaired edge was reported and left alone — nothing was removed")
else:
    fail("edge removed", log)
if "WRITEBACK COMPLETE" in out and "RESTAMP SWEEP — no implementable beads" in out:
    ok("--apply: bodies landed, then the sweep ran (and skipped the decision fixtures)")
else:
    fail("writeback tail", out)
if out.index("bead-artifact: EDGES") > out.index("bead-artifact: WROTE") \
        and out.index("bead-artifact: EDGES") < out.index("RESTAMP SWEEP"):
    ok("--apply: edges land AFTER the bodies and BEFORE the restamp sweep")
else:
    fail("edge sync ordering", out)
apply_shows = [ln for ln in log if ln.startswith("show --json ")]
if apply_shows == ["show --json ac-t1", "show --json ac-t2"]:
    ok("--apply: show() is cached per bead across freshness, writeback, and restamp loops")
else:
    fail("apply show cache", apply_shows)

# a `show --json` response that is an ERROR ENVELOPE is a refused read (rc 0, empty stderr,
# valid JSON on stdout) — never "a bead with nothing on it" for polish to proceed on air.
write(os.path.join(FIX, "ac-err.json"),
      json.dumps({"error": {"code": "NOT_FOUND", "message": "no such issue: ac-err"}}))
ERR_ART = os.path.join(W, "artifact-err.md")
write(ERR_ART, block("ac-err", "err", "- none", b="0" * 16))
rc, out, log = run_writeback("--apply", artifact=ERR_ART)
if rc == 1 and "br-read-failed" in out and "ac-err" in out and "REFUSED" in out:
    ok("failed read: an error envelope is a refused read (br-read-failed), not a bead with no labels")
else:
    fail("failed read", f"rc={rc}\n{out}")

# a SHRINK — the live body longer than the artifact body — passes --force (br 0.5.10+
# REFUSES a destructive rewrite without it) and prints the shrink per bead. A grow or an
# equal-length rewrite must NOT carry --force.
LONG = bead("ac-t3", "third", [])
LONG["description"] = "x" * 400
write(os.path.join(FIX, "ac-t3.json"), json.dumps([LONG]))
ART3 = os.path.join(W, "artifact-shrink.md")
write(ART3, block("ac-t3", "third", "- none", b=ba.base_digest(LONG)))
rc, out, log = run_writeback("--apply", artifact=ART3)
upd = [ln for ln in log if ln.startswith("update ")]
if rc == 0 and upd and upd[0].endswith("--force") \
        and "WROTE ac-t3" in out and "shrink=" in out:
    ok("shrink: --force rides the update ONLY when the new body is shorter, and the shrink is printed per bead")
else:
    fail("shrink force", f"rc={rc}\nupd={upd}\n{out}")

# FRESHNESS: a bead whose live body differs from the export snapshot was edited by someone
# else in between. The whole set is REFUSED before a single write — never a stale overwrite.
MOVED = bead("ac-t4", "fourth", [])
MOVED["description"] = "edited by another session after export"
write(os.path.join(FIX, "ac-t4.json"), json.dumps(MOVED))
ART4 = os.path.join(W, "artifact-stale.md")
write(ART4, block("ac-t1", "first", "- none") + block("ac-t4", "fourth", "- none"))
rc, out, log = run_writeback("--apply", artifact=ART4)
if rc == 1 and "REFUSED stale-artifact" in out and "STALE ac-t4" in out and "moved since export" in out \
        and not [ln for ln in log if ln.startswith("update ")]:
    ok("freshness: one moved bead refuses the whole writeback, names it, and nothing is written (not even ac-t1)")
else:
    fail("freshness moved", f"rc={rc}\n{out}\nlog={log}")

# a block with no `base:` is an artifact from before the snapshot existed — refused, re-export
ART5 = os.path.join(W, "artifact-nobase.md")
write(ART5, "<!-- BEAD:ac-t1 -->\n# ac-t1 — first\ntype: decision · priority: 1 · labels: origin:ac-beadify\n\n"
            "## Intent\nfixture body.\n\n## Consumes\n- none\n\n<!-- /BEAD:ac-t1 -->\n")
rc, out, log = run_writeback("--apply", artifact=ART5)
if rc == 1 and "no `base:` snapshot" in out and not [ln for ln in log if ln.startswith("update ")]:
    ok("freshness: an artifact with no `base:` snapshot is refused, nothing written")
else:
    fail("freshness nobase", f"rc={rc}\n{out}")

# CLOSED beads are records. Writeback refuses one that closed since export; export refuses one
# named in --ids and writes no artifact at all.
CLOSED = bead("ac-t6", "sixth", [], status="closed")
write(os.path.join(FIX, "ac-t6.json"), json.dumps(CLOSED))
ART6 = os.path.join(W, "artifact-closed.md")
write(ART6, block("ac-t6", "sixth", "- none"))
rc, out, log = run_writeback("--apply", artifact=ART6)
if rc == 1 and "closed since export" in out and not [ln for ln in log if ln.startswith("update ")]:
    ok("closed: writeback refuses a bead that closed since export, nothing written")
else:
    fail("closed writeback", f"rc={rc}\n{out}")
OUTDIR = os.path.join(W, "export-closed")
r = subprocess.run([sys.executable, SCRIPT, "export", "--out", OUTDIR, "--ids", "ac-t1,ac-t6"],
                   capture_output=True, text=True, cwd=W, env=ENV)
if r.returncode == 1 and "ac-t6" in r.stderr and "closed" in r.stderr \
        and not os.path.exists(os.path.join(OUTDIR, "artifact.md")):
    ok("closed: export refuses a closed id and writes NO artifact (the open sibling is not exported alone)")
else:
    fail("closed export", f"rc={r.returncode}\n{r.stdout}{r.stderr}")
OUTDIR2 = os.path.join(W, "export-open")
r = subprocess.run([sys.executable, SCRIPT, "export", "--out", OUTDIR2, "--ids", "ac-t1"],
                   capture_output=True, text=True, cwd=W, env=ENV)
exported = read(os.path.join(OUTDIR2, "artifact.md")) if r.returncode == 0 else ""
if r.returncode == 0 and f"· base: {base('ac-t1', 'first')}" in exported:
    ok("export: every block carries `base:`, the live title+body digest writeback checks against")
else:
    fail("export base", f"rc={r.returncode}\n{r.stdout}{r.stderr}\n{exported[:300]}")

# An unresolved Consumes placeholder must fail closed at export, before writeback can parse it
# as an issue id and leave the board partially wired.
PLACEHOLDER = bead("ac-t7", "placeholder fixture", [])
PLACEHOLDER["description"] = "## Consumes\n- <epic-id>.8 -> gate: upstream child\n"
write(os.path.join(FIX, "ac-t7.json"), json.dumps(PLACEHOLDER))
OUTDIR3 = os.path.join(W, "export-placeholder")
r = subprocess.run([sys.executable, SCRIPT, "export", "--out", OUTDIR3, "--ids", "ac-t7"],
                   capture_output=True, text=True, cwd=W, env=ENV)
if r.returncode == 1 and "unresolved Consumes placeholder" in r.stderr \
        and not os.path.exists(os.path.join(OUTDIR3, "artifact.md")):
    ok("export: an unresolved Consumes placeholder is refused and no artifact is written")
else:
    fail("export placeholder", f"rc={r.returncode}\n{r.stdout}{r.stderr}")

# Polish is the repair lane: a `bead.py check` REFUSED (a bead whose Consumes names an
# artifact absent from the tree and unpromised by its blocker's own Delivers) must still be
# EXPORTED — those are exactly the beads a repair round has to take (ac-m9y4.8 gated the
# whole set; that refused the repair lane out of its own tool). The refusal is printed to
# stderr and no `<!-- CHECK: ... -->` header line is written: VALIDATE gives the live verdict
# each round, so a stored one is stale noise (ac-t1 above already exercises the OK leg).
BADCONSUMES = bead("ac-t10", "tenth", [])
BADCONSUMES["description"] = "## Consumes\n- ac-t1 -> `nonexistent/path/that/does/not/exist.md`\n"
write(os.path.join(FIX, "ac-t10.json"), json.dumps(BADCONSUMES))
OUTDIR4 = os.path.join(W, "export-certify-refused")
r = subprocess.run([sys.executable, SCRIPT, "export", "--out", OUTDIR4, "--ids", "ac-t10"],
                   capture_output=True, text=True, cwd=W, env=ENV)
ARTIFACT4_PATH = os.path.join(OUTDIR4, "artifact.md")
artifact4 = read(ARTIFACT4_PATH) if os.path.exists(ARTIFACT4_PATH) else ""
if r.returncode == 0 and "CHECK REFUSED ac-t10" in r.stderr \
        and "<!-- BEAD:ac-t10 -->" in artifact4 and "## Consumes" in artifact4:
    ok("export: bead.py check REFUSED still exports the bead, the refusal printed to stderr")
else:
    fail("export certify refused -> stderr",
         f"rc={r.returncode}\n{r.stdout}{r.stderr}\n{artifact4[:500]}")
if "CHECK:" not in artifact4:
    ok("export: a fresh artifact carries no CHECK header line")
else:
    fail("CHECK line written by export", artifact4[:500])

# NOT-GATED (bead.py missing/crashing) is the ONLY check outcome that still aborts export
# whole — writing nothing, even for the first (otherwise clean) id in the set. Exercised
# in-process (BEAD_PY is deliberately not env-overridable) with the board stub wired the
# same way the subprocess tests use it.
_CWD_BEFORE, _ENV_BEFORE = os.getcwd(), dict(os.environ)
os.chdir(W)
os.environ["PATH"] = BIN + os.pathsep + _ENV_BEFORE.get("PATH", "")
os.environ["BR_LOG"] = LOG
os.environ["BR_FIXTURES"] = FIX
write(LOG, "")
_BEAD_PY_BEFORE = ba.BEAD_PY
ba.BEAD_PY = os.path.join(W, "no-such-bead.py")
OUTDIR_NG = os.path.join(W, "export-not-gated")
try:
    ba.cmd_export(argparse.Namespace(out=OUTDIR_NG, ids="ac-t1"))
    fail("export NOT-GATED", "cmd_export returned instead of exiting 2")
except SystemExit as exc:
    if exc.code == 2 and not os.path.exists(os.path.join(OUTDIR_NG, "artifact.md")):
        ok("export: NOT-GATED (bead.py unusable) still aborts the whole export, writing "
           "nothing — the one refusal a repair lane cannot take")
    else:
        fail("export NOT-GATED", f"code={exc.code}")
finally:
    ba.BEAD_PY = _BEAD_PY_BEFORE
    os.chdir(_CWD_BEFORE)
    os.environ.clear()
    os.environ.update(_ENV_BEFORE)

# writeback round-trip: an artifact exported BEFORE the CHECK lines were dropped still carries
# them, so they must be stripped on the way back in — never landing in the description br
# update writes.
ART10 = os.path.join(W, "artifact-refused-roundtrip.md")
_old_meta = next(ln for ln in artifact4.split("\n") if ln.startswith("type: "))
write(ART10, artifact4.replace(_old_meta, _old_meta + "\n<!-- CHECK: REFUSED -->\n"
                               "<!-- CHECK: bead.py check: REFUSED ac-t10 -->", 1))
rc, out, log = run_writeback("--apply", artifact=ART10)
upd10 = [ln for ln in log if ln.startswith("update ac-t10 ")]
if rc == 0 and upd10 and "WROTE ac-t10" in out:
    ok("writeback: a REFUSED-export artifact still writes back cleanly (--apply exits 0)")
else:
    fail("writeback refused roundtrip rc", f"rc={rc}\n{out}\nlog={log}")
desc10 = ba.parse(ART10)[0][2]
if "<!-- CHECK:" not in desc10 and "REFUSED" not in desc10:
    ok("writeback: parse() strips the CHECK lines — none reach the description it writes back")
else:
    fail("CHECK lines reached parsed description", desc10)

# certify(): fail-closed when bead.py is missing or crashes (ac-m9y4.8) — neither is ever
# read as a pass. Direct in-process calls: both legs return before ever touching a board.
_REAL_BEAD_PY = ba.BEAD_PY
ba.BEAD_PY = os.path.join(W, "no-such-bead.py")
code, msg = ba.certify("ac-t1")
ba.BEAD_PY = _REAL_BEAD_PY
if code == 2 and "not found" in (msg or ""):
    ok("certify: bead.py missing -> fail-closed NOT-GATED (2), never a silent pass")
else:
    fail("certify missing", f"code={code} msg={msg}")

CRASHER = os.path.join(W, "crasher.py")
write(CRASHER, "raise RuntimeError('boom')\n")
ba.BEAD_PY = CRASHER
code, msg = ba.certify("ac-t1")
ba.BEAD_PY = _REAL_BEAD_PY
if code == 2 and "crash" in (msg or "").lower():
    ok("certify: bead.py crashing -> fail-closed NOT-GATED (2), never read as a content refusal")
else:
    fail("certify crash", f"code={code} msg={msg}")

# certify()'s outer timeout defaults to 600s, not 60 (2026-09-27): bead.py's own run_probe
# already bounds each PROBE at 60s, so an outer bound of 60 on the WHOLE check turned any
# multi-probe bead whose probes' combined runtime crossed 60s into a false NOT-GATED, even
# though every probe finished inside its own legitimate bound.
if ba.certify.__defaults__ == (600,):
    ok("certify: the outer timeout defaults to 600s, six probes' worth of the per-probe "
       "60s bound, never equal to a single probe's own bound")
else:
    fail("certify default timeout", ba.certify.__defaults__)

# The injectable `timeout=` param is exercised end-to-end (never just asserted-and-trusted):
# a stub that outruns an explicit SHORT bound still crashes NOT-GATED — proving the bound is
# live, not decorative, and so is the 600s default it replaces the old bare 60 with.
SLOWCHECK = os.path.join(W, "slow-bead-check.py")
write(SLOWCHECK, "import time, sys\ntime.sleep(2)\nprint('bead.py check: OK slow-stub')\nsys.exit(0)\n")
ba.BEAD_PY = SLOWCHECK
code, msg = ba.certify("ac-t1", timeout=0.2)
if code == 2 and "crash" in (msg or "").lower():
    ok("certify: a check that outruns its (injectable) timeout is NOT-GATED (2), never a "
       "silent pass — the same path a too-small outer bound used to hit on every "
       "multi-probe bead")
else:
    fail("certify timeout", f"code={code} msg={msg}")

# The positive pole: the SAME slow stub, given room under a longer bound (analogous to the
# 600s default against several 60s-bounded probes), returns cleanly rather than crashing.
code, msg = ba.certify("ac-t1", timeout=10)
ba.BEAD_PY = _REAL_BEAD_PY
if code == 0 and msg is None:
    ok("certify: the same check, given room under a longer bound, completes cleanly rather "
       "than crashing — proof the bound (not the check itself) was what used to kill it")
else:
    fail("certify slow-but-in-bound", f"code={code} msg={msg}")

# The restamp sweep skips a human-gate bead outright — it never carries `refined` (a ruled
# exemption), so running it through stamp-refined.sh would only ever miscount as a refusal now
# that a sweep refusal fails the whole writeback. Typed `task` (not `decision`) so it would
# otherwise be a sweep TARGET; the skip must come from the label, not the decision exemption.
HUMANGATE = bead("ac-t8", "eighth", [])
HUMANGATE["issue_type"] = "task"
HUMANGATE["labels"] = ["origin:ac-beadify", "human-gate"]
write(os.path.join(FIX, "ac-t8.json"), json.dumps(HUMANGATE))
ART8 = os.path.join(W, "artifact-humangate.md")
write(ART8, block("ac-t8", "eighth", "- none", b=ba.base_digest(HUMANGATE)))
rc, out, log = run_writeback("--apply", artifact=ART8)
if rc == 0 and "RESTAMP SKIP ac-t8" in out and "human-gate" in out and "WRITEBACK COMPLETE" in out:
    ok("restamp sweep: a human-gate bead is skipped (never sent to stamp-refined.sh) and the "
       "writeback still exits 0")
else:
    fail("restamp human-gate skip", f"rc={rc}\n{out}")

# a dep add that fails is a WRITEBACK failure: a Consumes line whose edge does not exist is a lie
FAILSTUB = STUB.replace('if [ "$1 $2" = "list --json" ]',
                        'if [ "$1 $2" = "dep add" ]; then echo "br: no such issue" >&2; exit 1; fi\n'
                        'if [ "$1 $2" = "list --json" ]')
write(stub_path, FAILSTUB)
rc, out, log = run_writeback("--apply")
if rc == 1 and "REFUSED" in out and "dep add ac-t1 exited 1" in out:
    ok("a failed `br dep add` counts in the writeback failure count and exits 1")
else:
    fail("dep add failure", f"rc={rc}\n{out}")

# --- restamp sweep: cwd is the CALLER's repo, never bead-artifact.py's own (2026-09-27) ---
# STAMP_REFINED is correctly a TOOL path (this file's own location) — but the subprocess
# must run with cwd = wherever bead-artifact.py itself was invoked from, so stamp-refined.sh's
# own `git rev-parse --show-toplevel` (no cd of its own) resolves the CALLER's repo, never
# this registry's. A throwaway fixture repo — its OWN `git init`, never this file's own tree
# — proves it: the stub records `pwd` and the recorded path must be the fixture, not HERE or W.
CROSS_REPO = tempfile.mkdtemp(prefix="bead-artifact-cross-repo-")
atexit.register(shutil.rmtree, CROSS_REPO, True)
subprocess.run(["git", "init", "-q"], cwd=CROSS_REPO, check=True)
CROSS_REPO_REAL = os.path.realpath(CROSS_REPO)

CWD_LOG = os.path.join(W, "restamp-cwd.log")
STAMP_STUB = os.path.join(W, "record-cwd-stamp.sh")
write(STAMP_STUB, "#!/usr/bin/env bash\npwd >> \"%s\"\necho \"stamp_refined: STAMPED $1 (refine-full)\"\n" % CWD_LOG)
os.chmod(STAMP_STUB, os.stat(STAMP_STUB).st_mode | stat.S_IEXEC | stat.S_IXGRP | stat.S_IXOTH)


def _stub_show_task(bead_id):
    return {"id": bead_id, "issue_type": "task", "labels": ["origin:test"], "status": "open"}, None


_real_show, _real_stamp = ba.show, ba.STAMP_REFINED
ba.show, ba.STAMP_REFINED = _stub_show_task, STAMP_STUB
_orig_cwd = os.getcwd()
try:
    os.chdir(CROSS_REPO)
    cross_refused = ba.restamp_sweep(["ac-cross-repo"])
finally:
    os.chdir(_orig_cwd)
    ba.show, ba.STAMP_REFINED = _real_show, _real_stamp

_recorded = read(CWD_LOG).strip().splitlines() if os.path.exists(CWD_LOG) else []
_recorded_cwd = os.path.realpath(_recorded[-1]) if _recorded else ""
if cross_refused == 0 and _recorded_cwd == CROSS_REPO_REAL \
        and _recorded_cwd != os.path.realpath(HERE) and _recorded_cwd != os.path.realpath(W):
    ok("restamp sweep: the stamp-refined.sh subprocess runs with cwd = the CALLER's repo "
       "(a throwaway fixture), never this script's own directory")
else:
    fail("restamp sweep cwd", f"refused={cross_refused} recorded={_recorded_cwd!r} "
                              f"want={CROSS_REPO_REAL!r}")

# --- restamp_sweep failures: stamp-refined.sh exiting 1 (refused) and 2 (NOT-GATED) ---------
for _rc, _tag, _msg in (
    (1, "refused (exit 1)", "stamp_refined: REFUSED $1 — bead.py check refused; no label written."),
    (2, "NOT-GATED (exit 2)", "stamp_refined: REFUSED $1 — bead.py check could not be run (exit 2: NOT-GATED)"),
):
    _stub = os.path.join(W, f"stamp-fail-{_rc}.sh")
    write(_stub, f"#!/usr/bin/env bash\necho \"{_msg}\" >&2\nexit {_rc}\n")
    os.chmod(_stub, os.stat(_stub).st_mode | stat.S_IEXEC | stat.S_IXGRP | stat.S_IXOTH)
    _buf = io.StringIO()
    ba.show, ba.STAMP_REFINED = _stub_show_task, _stub
    try:
        with contextlib.redirect_stdout(_buf):
            _ref = ba.restamp_sweep([f"ac-fail-{_rc}"])
    finally:
        ba.show, ba.STAMP_REFINED = _real_show, _real_stamp
    _out = _buf.getvalue()
    if _ref == 1 and f"REFUSED    ac-fail-{_rc}" in _out and "1 refused." in _out:
        ok(f"restamp sweep: stamp-refined.sh {_tag} counts as refused (returns 1)")
    else:
        fail(f"restamp sweep {_tag}", f"ref={_ref}\n{_out}")

# --- validate: read-only per-bead `bead.py check` (ac-loq6, ac-stcs) ------------------------
# The check is a stub bead.py: it records its arguments, cwd and the file it was handed, then
# exits by a marker in that file (RED-ME -> 1, CANT-ME -> 2, else 0). `br` is replaced by a
# function that fails the case if validate ever calls it.
V_LOG = os.path.join(W, "validate-calls.log")
V_STUB = os.path.join(W, "validate-bead.py")
write(V_STUB, """import os, sys
body = open(sys.argv[2]).read()
with open(%r, "a") as fh:
    fh.write("ARGS " + " ".join(sys.argv[1:2]) + "\\nCWD " + os.getcwd() + "\\n" + body + "END\\n")
if "RED-ME" in body:
    print("refused: fixture red leg"); sys.exit(1)
if "CANT-ME" in body:
    print("cannot run the fixture check"); sys.exit(2)
sys.exit(0)
""" % V_LOG)


def v_block(i, meta, body, check_lines=""):
    return (f"<!-- BEAD:{i} -->\n# {i} — title {i}\n{meta}\n{check_lines}\n{body}\n\n<!-- /BEAD:{i} -->\n\n")


META = "type: task · priority: 2 · labels: origin:test,refine-full · base: 0123456789abcdef"


def run_validate(*blocks):
    art = os.path.join(W, "validate-artifact.md")
    write(art, "".join(blocks))
    write(V_LOG, "")
    calls = []
    saved = (ba.br, ba.BEAD_PY)
    ba.br = lambda a: calls.append(a) or (0, "[]", "")
    ba.BEAD_PY = V_STUB
    import io, contextlib
    buf = io.StringIO()
    try:
        with contextlib.redirect_stdout(buf):
            rc = ba.cmd_validate(argparse.Namespace(artifact=art))
    finally:
        ba.br, ba.BEAD_PY = saved
    return rc, buf.getvalue(), read(V_LOG), calls


rc, out, log, calls = run_validate(v_block("ac-v1", META, "## Intent\nclean one."),
                                   v_block("ac-v2", META, "## Intent\nclean two."))
if rc == 0 and out.count("VALIDATE OK") == 2 and not calls:
    ok("validate: every bead passes -> exit 0, one OK verdict per bead, no `br` call at all")
else:
    fail("validate all pass", f"rc={rc} calls={calls}\n{out}")
if "ARGS check" in log and "type: task · priority: 2 · labels: origin:test,refine-full" in log \
        and os.path.realpath(os.getcwd()) in [os.path.realpath(x[4:]) for x in log.splitlines() if x.startswith("CWD ")]:
    ok("validate: the block's own meta-header line leads the file the check reads; it runs in the caller's cwd")
else:
    fail("validate meta + cwd", log)

rc, out, log, calls = run_validate(v_block("ac-v1", META, "## Intent\nclean."),
                                   v_block("ac-v2", META, "## Intent\nRED-ME"))
if rc == 1 and "VALIDATE RED ac-v2" in out and "VALIDATE OK ac-v1" in out and "refused: fixture red leg" in out:
    ok("validate: one failing bead -> exit 1, that bead named RED with the gate's own output, the rest OK")
else:
    fail("validate one red", f"rc={rc}\n{out}")

rc, out, log, calls = run_validate(v_block("ac-v1", META, "## Intent\nCANT-ME"))
if rc == 2 and "CANNOT-CHECK ac-v1" in out and "VALIDATE OK" not in out:
    ok("validate: a check that cannot run -> exit 2, never read as a pass")
else:
    fail("validate cannot-check", f"rc={rc}\n{out}")

rc, out, log, calls = run_validate(v_block("ac-v1", "no meta line here", "## Intent\nbody."))
if rc == 2 and "CANNOT-CHECK ac-v1" in out and "ARGS" not in log:
    ok("validate: a block with no readable meta-header is CANNOT-CHECK, the gate is not run on a guessed type")
else:
    fail("validate no meta", f"rc={rc}\n{out}\n{log}")

rc, out, log, calls = run_validate(v_block("ac-v1", META, "## Intent\nCANT-ME"),
                                   v_block("ac-v2", META, "## Intent\nRED-ME"))
if rc == 1:
    ok("validate: a RED beside a CANNOT-CHECK exits 1 (the actionable finding), the cannot-check is still printed")
else:
    fail("validate red outranks cannot", f"rc={rc}\n{out}")

rc, out, log, calls = run_validate(v_block("ac-v1", META, "## Intent\nthe body.",
                                           "<!-- CHECK: REFUSED -->\n<!-- CHECK: [seams-missing] -->"))
if rc == 0 and "CHECK:" not in log and "the body." in log:
    ok("validate: a REFUSED export's `<!-- CHECK: ... -->` lines never reach the description it checks")
else:
    fail("validate check lines", f"rc={rc}\n{log}")

# routed from main(): the CLI verb exists and is read-only (no board here, so `br` would fail).
# The artifact has no meta-header, so the check itself is never run — the case stays hermetic.
def run_cli(verb, artifact, cwd):
    return subprocess.run([sys.executable, SCRIPT, verb, "--artifact", artifact],
                          capture_output=True, text=True, cwd=cwd, timeout=120)


V_CLI = os.path.join(W, "validate-cli-artifact.md")
write(V_CLI, v_block("ac-v1", "no meta line here", "## Intent\nbody."))
r = run_cli("validate", V_CLI, CROSS_REPO)
if r.returncode == 2 and "VALIDATE CANNOT-CHECK ac-v1" in r.stdout and "NOT-GATED — `br` cannot" not in r.stderr:
    ok("validate: routed in main() and runs outside any board (no require_board)")
else:
    fail("validate routing", f"rc={r.returncode}\n{r.stdout}\n{r.stderr}")

# --- per-bead freshness: export skips in_progress; writeback --skip-stale lands fresh beads ---
INPROG = bead("ac-ip1", "claimed worker bead", [], status="in_progress")
OPEN_SIB = bead("ac-ip2", "open sibling bead", [], status="open")
for _b in (INPROG, OPEN_SIB):
    write(os.path.join(FIX, f"{_b['id']}.json"), json.dumps(_b))
OUTDIR_IP = os.path.join(W, "export-inprog")
r = subprocess.run([sys.executable, SCRIPT, "export", "--out", OUTDIR_IP, "--ids", "ac-ip1,ac-ip2"],
                   capture_output=True, text=True, cwd=W, env=ENV)
art_ip = open(os.path.join(OUTDIR_IP, "artifact.md")).read() if os.path.exists(os.path.join(OUTDIR_IP, "artifact.md")) else ""
if r.returncode == 0 and "SKIP IN-PROGRESS ac-ip1" in r.stderr and "BEAD:ac-ip2" in art_ip and "BEAD:ac-ip1" not in art_ip:
    ok("export: skips in_progress bead and exports open sibling cleanly")
else:
    fail("export skip in_progress", f"rc={r.returncode}\n{r.stdout}\n{r.stderr}")

OUTDIR_IP_ONLY = os.path.join(W, "export-inprog-only")
r = subprocess.run([sys.executable, SCRIPT, "export", "--out", OUTDIR_IP_ONLY, "--ids", "ac-ip1"],
                   capture_output=True, text=True, cwd=W, env=ENV)
if r.returncode == 1 and "all 1 requested bead(s) are in_progress" in r.stderr:
    ok("export: all-in_progress set refuses (exit 1) without writing an empty artifact")
else:
    fail("export all in_progress", f"rc={r.returncode}\n{r.stdout}\n{r.stderr}")

# Export two open beads, then move one to in_progress before writeback.
FRESH_A = bead("ac-f1", "fresh one", [], status="open")
FRESH_B = bead("ac-f2", "fresh two", [], status="open")
for _b in (FRESH_A, FRESH_B):
    write(os.path.join(FIX, f"{_b['id']}.json"), json.dumps(_b))
OUTDIR_PF = os.path.join(W, "export-per-bead")
r = subprocess.run([sys.executable, SCRIPT, "export", "--out", OUTDIR_PF, "--ids", "ac-f1,ac-f2"],
                   capture_output=True, text=True, cwd=W, env=ENV)
ART_PF = os.path.join(OUTDIR_PF, "artifact.md")
assert r.returncode == 0 and os.path.exists(ART_PF)

# ac-f1 gets claimed mid-polish; ac-f2 stays untouched.
write(os.path.join(FIX, "ac-f1.json"), json.dumps(bead("ac-f1", "fresh one", [], status="in_progress")))
rc, out, log = run_writeback("--apply", artifact=ART_PF)
if rc == 1 and "in_progress since export" in out and not [ln for ln in log if ln.startswith("update ")]:
    ok("writeback default: refuses when a bead became in_progress since export, nothing written")
else:
    fail("writeback default in_progress", f"rc={rc}\n{out}\nlog={log}")

# With --skip-stale, ac-f1 is skipped and ac-f2 lands cleanly.
rc, out, log_ss = run_writeback("--apply", "--skip-stale", artifact=ART_PF)
if rc == 0 and "SKIP STALE ac-f1" in out \
   and any("update ac-f2 " in ln for ln in log_ss) \
   and not any("update ac-f1 " in ln for ln in log_ss):
    ok("writeback --skip-stale: skips in_progress bead and lands unchanged sibling cleanly")
else:
    fail("writeback --skip-stale", f"rc={rc}\n{out}\nlog={log_ss}")

print("---"); print(f"PASS={PASS} FAIL={FAIL}")
sys.exit(0 if FAIL == 0 else 1)
