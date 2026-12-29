"""Temporal causal-necessity close gate (`ac close`, shimmed by `close-gate.sh`)."""
from datetime import datetime, timezone
import fnmatch
import json
import os
import re
import shutil
import subprocess
import sys

import bead

from ac_cli.core import (
    SKILLS_DIR,
    br_cmd,
    git_common_dir,
    repo_root,
    run_br,
    run_git,
)

_HELP_TEXT = """close-gate.sh — the ac2 TEMPORAL causal-necessity probe at close.

Usage:
  ac close <bead-id> --reason "<close reason>" [--actor <name>]
           [--vitest-json <report>] [--body-file <path>] [--root <repo>] [--dry-run]

Exit 0  the causal claim holds and the close LANDED
Exit 1  CLOSE-REFUSED — a named leg failed; the bead stays open
Exit 2  NOT-CHECKED — this gate could not verify; never a pass
"""

_TEST_SHAPED_PATTERNS = (
    "*.test.sh",
    "*.test.py",
    "*.test.ts",
    "*.test.js",
    "*.test.tsx",
    "*.spec.ts",
    "*.spec.js",
    "*.spec.tsx",
    "*_test.go",
    "*_test.py",
    "*_test.rb",
    "*Test.java",
    "*Tests.swift",
)
_ASSERT_TEST_WRAP_RE = re.compile(r"^\s*(?:test|\[|\[\[)\s")
_ASSERT_GREP_SUBSHELL_RE = re.compile(r"\$\(\s*(?:grep|egrep|fgrep|rg)\s")
_SILENT_TEST_RE = re.compile(r"test\s+-[a-zA-Z]+\s+[^&|;]+")
_SILENT_BRACKET_RE = re.compile(r"\[[^\]]*\]")
_SILENT_CONN_RE = re.compile(r"&&|\|\||;|\s")
_DECISION_LINE_RE = re.compile(r"^DECISION \(([^<)][^)]*)\): \S")
_AC_TIDY_MOOT_RE = re.compile(r"^DECISION \(ac-tidy\): moot(?:\s|$)")
_PROBE_RE = re.compile(r"Probe: `([^`]*)`")
_TOKEN_FILE_RE = re.compile(r"[A-Za-z0-9_.][A-Za-z0-9_./-]*\.[A-Za-z0-9]+")
_ASSERT_LINE_RE = re.compile(r"^\s*(?:ok|not ok|FAIL|PASS|✓|✗)(?:[\s:]|$)", re.MULTILINE)
_ASSERT_SUMMARY_RE = re.compile(r"(\d+)\s+(?:passed|assertions?)")
_BLOCKER_ID_RE = re.compile(r"^([A-Za-z][A-Za-z0-9._-]*)")


class _GateExit(Exception):
    def __init__(self, code):
        self.code = code


def _refuse(leg, msg):
    print(f"CLOSE-REFUSED: {leg} — refusing: {msg}")
    print(f"NEXT: repair {leg}", file=sys.stderr)
    raise _GateExit(1)


def _not_checked(leg, msg):
    print(f"NOT-CHECKED: {leg} — {msg}", file=sys.stderr)
    print("NEXT: handback", file=sys.stderr)
    raise _GateExit(2)


def _is_test_shaped(token):
    return any(fnmatch.fnmatch(token, pat) for pat in _TEST_SHAPED_PATTERNS)


def _is_output_silent(cmd):
    for needle in ("grep -q", "rg -q", "|grep -q", ">/dev/null", ">/ dev/null", "--quiet"):
        if needle in cmd:
            return True
    if _ASSERT_TEST_WRAP_RE.search(cmd) and _ASSERT_GREP_SUBSHELL_RE.search(cmd):
        return True
    rest = _SILENT_TEST_RE.sub("", cmd)
    rest = _SILENT_BRACKET_RE.sub("", rest)
    rest = _SILENT_CONN_RE.sub("", rest)
    return rest == ""


def _br_show_one(bead_id, cwd):
    r = run_br(["show", bead_id, "--json"], cwd=cwd)
    if r.returncode != 0 or not r.stdout.strip():
        return None
    try:
        data = json.loads(r.stdout)
    except ValueError:
        return None
    if isinstance(data, list):
        return data[0] if data and isinstance(data[0], dict) else None
    return data if isinstance(data, dict) else None


def _br_field(bead_id, field, cwd):
    row = _br_show_one(bead_id, cwd=cwd)
    if row is None:
        _not_checked("READ", f"br_one show refused for {bead_id} — the gate cannot verify this close")
    val = row.get(field)
    return "" if val is None else str(val)


def _br_comments(bead_id, cwd):
    r = run_br(["comments", "list", bead_id, "--json"], cwd=cwd)
    if r.returncode != 0 or not r.stdout.strip():
        return None
    try:
        data = json.loads(r.stdout)
    except ValueError:
        return None
    if isinstance(data, list):
        return data
    if isinstance(data, dict):
        return data.get("comments") if isinstance(data.get("comments"), list) else []
    return None


def _read_humans(root):
    for rel in (".beads/config.local.yaml", ".beads/config.yaml"):
        path = os.path.join(root, rel)
        if not os.path.isfile(path):
            continue
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as f:
                for line in f:
                    if line.startswith("humans:"):
                        val = line[len("humans:"):].strip()
                        if val:
                            return val
                        break
        except OSError:
            continue
    return ""


def _human_is_authorized(actor, humans_csv):
    actor = actor.strip()
    if not humans_csv:
        return False
    return any(entry.strip() == actor for entry in humans_csv.split(","))


def _find_authorized_ruling(bead_id, labels, root):
    comments = _br_comments(bead_id, cwd=root)
    if comments is None:
        return False, "", ""
    humans_csv = _read_humans(root)
    ruling = ""
    ruling_cid = ""
    for c in comments:
        if not isinstance(c, dict):
            continue
        cid = str(c.get("id") or "")
        text = c.get("text") or ""
        first_line = text.splitlines()[0] if text else ""
        if not first_line:
            continue
        m = _DECISION_LINE_RE.match(first_line)
        if not m:
            continue
        actor = m.group(1)
        if not actor:
            continue
        if actor == "ac-tidy":
            if "pipeline-proposal" in labels and _AC_TIDY_MOOT_RE.match(first_line):
                ruling = first_line
                ruling_cid = cid
        elif _human_is_authorized(actor, humans_csv):
            ruling = first_line
            ruling_cid = cid
    return True, ruling, ruling_cid


def _read_last_receipt(receipt_file):
    if not os.path.isfile(receipt_file) or os.path.getsize(receipt_file) == 0:
        return {}
    try:
        with open(receipt_file, "r", encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError:
        return {}
    buf = []
    for line in text.splitlines():
        if line.startswith("FLIGHT-RECEIPT v1"):
            buf = [line]
        else:
            buf.append(line)
    fields = {}
    for line in buf:
        if ":" in line:
            k, _, v = line.partition(":")
            k = k.strip()
            if k and k not in fields:
                fields[k] = v.strip()
    return fields


def _cascade_holds(body_text, root):
    """Return (consumes_closed, consumes_dispo, cascade_detail)."""
    lines = []
    inb = False
    for line in body_text.splitlines():
        if line.startswith("## "):
            inb = bool(re.match(r"^## Consumes(?:\s|$)", line))
            continue
        if inb:
            cleaned = re.sub(r"^\s*-\s*", "", line).replace("→", "->")
            if cleaned.strip():
                lines.append(cleaned)

    if not lines:
        return True, False, ""

    detail = ""
    for line in lines:
        if "->" not in line:
            continue
        m = _BLOCKER_ID_RE.match(line)
        if not m:
            continue
        blocker = m.group(1).rstrip("-._")
        if not blocker:
            continue
        bnode = _br_show_one(blocker, cwd=root)
        if bnode is None:
            list_r = run_br(["list", "--json", "--limit", "0"], cwd=root)
            if list_r.returncode != 0 or not list_r.stdout.strip():
                print(
                    f"NOT-GATED: 'br list' refused — blocker '{blocker}' resolution unverifiable, "
                    "the cascade cannot be judged",
                    file=sys.stderr,
                )
                raise _GateExit(2)
            try:
                list_data = json.loads(list_r.stdout)
            except ValueError:
                print(
                    f"NOT-GATED: 'br list' refused — blocker '{blocker}' resolution unverifiable, "
                    "the cascade cannot be judged",
                    file=sys.stderr,
                )
                raise _GateExit(2)
            issues = (
                list_data.get("issues", [])
                if isinstance(list_data, dict)
                else (list_data if isinstance(list_data, list) else [])
            )
            matches = [
                iss.get("id")
                for iss in issues
                if isinstance(iss, dict)
                and isinstance(iss.get("id"), str)
                and iss["id"].startswith(blocker)
            ]
            if len(matches) == 1:
                blocker = matches[0]
                bnode = _br_show_one(blocker, cwd=root)
                if bnode is None:
                    print(
                        f"NOT-GATED: 'br show' refused for resolved blocker '{blocker}' — "
                        "the cascade cannot be judged",
                        file=sys.stderr,
                    )
                    raise _GateExit(2)

        if bnode is None:
            return False, False, ""
        if bnode.get("status") != "closed":
            return False, False, ""
        bclose = str(bnode.get("close_reason") or bnode.get("closeReason") or "")
        if bclose.startswith(("obsolete:", "duplicate:", "superseded:", "wontfix:", "wont-fix:")):
            detail += f" {blocker}({bclose[:60]})"
        else:
            return True, False, ""

    if not detail:
        return True, False, ""
    return True, True, detail


def _resolve_evidence_core(root):
    candidates = [
        os.path.join(root, "skills", "ac-pipeline", "scripts", "close-evidence-check.sh"),
        os.path.join(root, ".agents", "skills", "ac-pipeline", "scripts", "close-evidence-check.sh"),
    ]
    override_dir = os.environ.get("AC2_CLOSE_SCRIPT_DIR")
    if override_dir:
        candidates.append(
            os.path.realpath(
                os.path.join(override_dir, "..", "..", "ac-pipeline", "scripts", "close-evidence-check.sh")
            )
        )
    else:
        candidates.append(
            os.path.join(SKILLS_DIR, "ac-pipeline", "scripts", "close-evidence-check.sh")
        )
    for c in candidates:
        if os.path.isfile(c):
            return c
    return candidates[-1]


def _run_close(bead_id, reason, actor, body_file, root, dry, vitest_json):
    br = br_cmd()
    evidence_core = _resolve_evidence_core(root)

    # Read bead row once for type + labels (+ description if needed).
    bead_row = _br_show_one(bead_id, cwd=root)
    if bead_row is None:
        _not_checked("READ", f"br_one show refused for {bead_id} — the gate cannot verify this close")
    bead_type = str(bead_row.get("issue_type") or "")
    labels = [str(lb) for lb in (bead_row.get("labels") or []) if isinstance(lb, str)]

    # --- Type-routed ruling path ---
    reason_l = reason.lstrip()
    ruled_intent = False
    ruling = ""
    ruling_cid = ""
    if bead_type != "decision" and "human-gate" not in labels:
        if reason_l.startswith(("superseded:", "duplicate:", "wontfix:", "wont-fix:")):
            ok, ruling, ruling_cid = _find_authorized_ruling(bead_id, labels, root)
            if not ok:
                _not_checked("DECISION", f"comments list refused for {bead_id} — a ruling cannot be verified")
            if ruling:
                ruled_intent = True

    if bead_type == "decision" or "human-gate" in labels or ruled_intent:
        ok, ruling, ruling_cid = _find_authorized_ruling(bead_id, labels, root)
        if not ok:
            _not_checked("DECISION", f"comments list refused for {bead_id} — a ruling cannot be verified")
        if not ruling:
            print(
                f"CLOSE-REFUSED DECISION: no 'DECISION (<actor>): ...' comment on {bead_id} is "
                "both a real ruling (first line, column 0, no placeholder actor) and signed by an "
                "authorized human — or ac-tidy on a pipeline-proposal bead — a ruling must be "
                "recorded before this bead can close",
                file=sys.stderr,
            )
            print("NEXT: repair DECISION", file=sys.stderr)
            return 1
        if dry:
            print(f"close-gate[{bead_id}] DRY-RUN — ruling path: would close on the recorded ruling: {ruling}")
            return 0
        if not shutil.which(br):
            _not_checked("OWNERSHIP", "br unavailable — the ruling close cannot be verified")
        rule_sha = run_git(["rev-parse", "--short", "HEAD"], cwd=root).stdout.strip() or "unknown"
        rule_ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        rule_text = (
            f"GATE: decided — {bead_id} — {reason}; ruling verified: {ruling} "
            f"(ruling-comment: #{ruling_cid or 'none'}; at {rule_sha} by "
            f"{actor or '<unattributed>'} at {rule_ts})"
        )
        close_args = ["close", bead_id]
        if ruled_intent:
            close_args.append("--force")
        close_args += ["--reason", reason, "--transition-comment", rule_text]
        close_r = run_br(close_args, cwd=root)
        close_err = (close_r.stdout + close_r.stderr).strip()
        post_status = _br_field(bead_id, "status", cwd=root)
        if post_status != "closed":
            suffix = f" ({close_err})" if close_err else ""
            _refuse("LANDING", f"the close did not land — {bead_id} reads '{post_status}' after the write{suffix}")
        print(f"close-gate[{bead_id}] GATE: decided RECORDED on the bead")
        print(
            f"close-gate[{bead_id}] CLOSED — ruling: a recorded DECISION comment authorized "
            "this close; no probe legs were run."
        )
        return 0

    disposition = reason_l.startswith(("obsolete:", "duplicate:", "superseded:"))

    # --- LEG 1: RED-RECEIPT ---
    cdir = git_common_dir(cwd=root) or "."
    flight_dir = os.environ.get("AC2_FLIGHT_DIR") or os.path.join(cdir, "ac-flight")
    receipt_file = os.path.join(flight_dir, f"{bead_id}.flight-receipt")
    rfields = _read_last_receipt(receipt_file)
    red_probe = rfields.get("red-probe", "")
    red_bead = rfields.get("bead", "")
    red_at = rfields.get("at", "")

    comments = _br_comments(bead_id, cwd=root) or []
    row_lines = set()
    for c in comments:
        if isinstance(c, dict) and isinstance(c.get("text"), str):
            for ln in c["text"].splitlines():
                row_lines.add(ln)

    fresh_verify = False
    if not rfields or not red_probe or red_bead != bead_id:
        fresh_verify = True
        print(
            f"close-gate[{bead_id}] RED-RECEIPT fresh-verify — no usable claim-time receipt "
            "(missing, empty, or for another bead); every AC probe is verified green at HEAD "
            "below and the per-probe results are recorded on the bead at landing"
        )
    elif f"at: {red_at}" not in row_lines:
        fresh_verify = True
        print(
            f"close-gate[{bead_id}] RED-RECEIPT fresh-verify — the receipt at {red_at} is not "
            "posted on the bead, so no landing record can cite it; every AC probe is verified "
            "green at HEAD below"
        )
    else:
        print(f"close-gate[{bead_id}] RED-RECEIPT ok — RED was: {red_probe}")

    # --- LEG 2: PROBE-DRIFT ---
    if body_file:
        if not os.path.isfile(body_file) or not os.access(body_file, os.R_OK):
            _not_checked("PROBE-DRIFT", f"body file '{body_file}' is unreadable")
        with open(body_file, "r", encoding="utf-8", errors="replace") as f:
            body_text = f.read()
    elif shutil.which(br):
        body_text = str(bead_row.get("description") or "")
    else:
        _not_checked("PROBE-DRIFT", "no --body-file and br/jq unavailable — the bead's ACs are unreadable")

    if not body_text.strip():
        _not_checked("PROBE-DRIFT", f"bead '{bead_id}' has an empty body — it declares no ACs to close against")

    probes = [m.strip() for m in _PROBE_RE.findall(body_text) if m.strip()]
    probe_expected = len(probes)
    if probe_expected == 0:
        _not_checked("PROBE-DRIFT", f"bead '{bead_id}' names zero extractable probes — there is nothing to run")

    if fresh_verify:
        print(
            f"close-gate[{bead_id}] PROBE-DRIFT fresh-verify — no claim-time RED probe; "
            "every live AC probe is re-run below instead"
        )
    elif red_probe in probes:
        print(f"close-gate[{bead_id}] PROBE-DRIFT ok — the RED probe is still a live AC")
    else:
        fresh_verify = True
        print(
            f"close-gate[{bead_id}] PROBE-DRIFT drift — the fingerprinted RED probe is no longer "
            "among the live ACs; the receipt cannot anchor a temporal pair, so the fresh-verify leg runs"
        )

    # --- LEG 3: UNCOMMITTED ---
    in_wt = run_git(["rev-parse", "--is-inside-work-tree"], cwd=root).stdout.strip() == "true"
    if in_wt:
        try:
            delivers_paths = sorted(
                {p for d in bead.delivers(body_text) for p in (d.get("paths") or []) if p}
            )
        except Exception as exc:
            _not_checked("SETUP", f"bead.py failed extracting Delivers paths: {exc}")
        git_env = dict(os.environ, GIT_LITERAL_PATHSPECS="1")
        uncommitted = []
        for dp in delivers_paths:
            dp = dp[2:] if dp.startswith("./") else dp
            if not dp or not os.path.exists(dp):
                continue
            st = subprocess.run(
                ["git", "status", "--porcelain", "--", dp],
                cwd=root,
                env=git_env,
                capture_output=True,
                text=True,
            )
            if st.stdout.strip():
                uncommitted.append(dp)
        if uncommitted:
            joined = " " + " ".join(uncommitted)
            print(
                f"CLOSE-REFUSED: UNCOMMITTED — Delivers path(s) carry uncommitted changes:{joined} "
                "— the probes run in the working tree, so a green here can be a green no commit "
                "carries; commit them and re-run"
            )
            print("NEXT: repair UNCOMMITTED", file=sys.stderr)
            return 1
        print(f"close-gate[{bead_id}] UNCOMMITTED ok — every existing Delivers path is committed-clean or ignored")
    else:
        print(
            f"close-gate[{bead_id}] UNCOMMITTED skipped — not inside a git work tree "
            "(this gate reports the skip; it never implies clean)"
        )

    # --- OWNERSHIP PRE-CHECK ---
    if not dry:
        if not shutil.which(br):
            _not_checked("OWNERSHIP", "br unavailable — ownership cannot be verified")
        pre_status = _br_field(bead_id, "status", cwd=root)
        pre_assignee = _br_field(bead_id, "assignee", cwd=root)
        if pre_status != "in_progress":
            _refuse("OWNERSHIP", f"the bead is '{pre_status}', not in_progress — claim it before closing")
        if actor and pre_assignee != actor:
            _refuse(
                "OWNERSHIP",
                f"the bead is assigned to '{pre_assignee}', not '{actor}' — someone else owns this close",
            )

    # --- LEG 4: GREEN & LEG 5: COVERAGE ---
    assert_probes = []
    for pr in probes:
        if _is_output_silent(pr):
            continue
        for tok in _TOKEN_FILE_RE.findall(pr):
            if _is_test_shaped(tok) and os.path.isfile(tok):
                assert_probes.append(pr)
                break

    probe_run = 0
    probe_green = 0
    probe_results = []
    failed_probes = []
    red_probe_failed = False
    assert_outputs = []

    for pr in probes:
        lead = pr.split()[0] if pr.split() else ""
        if lead and lead != "#" and "=" not in lead and not shutil.which(lead):
            _not_checked(
                "COVERAGE",
                f"probe '{pr}' leads with '{lead}', which does not resolve — that probe could not "
                "run, so files-run < files-expected",
            )
        r = subprocess.run(
            ["sh", "-c", pr],
            cwd=root,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        )
        rc = r.returncode
        out_text = r.stdout or ""
        if pr in assert_probes:
            assert_outputs.append(out_text)
        if rc in (124, 127):
            _not_checked(
                "GREEN",
                f"probe '{pr}' exited {rc} (124 = timed out, 127 = a command in it was not found) "
                "— it did not run to a verdict, so it is neither green nor red",
            )
        probe_run += 1
        probe_results.append(f"{pr} => exit {rc}")
        if rc == 0:
            probe_green += 1
        else:
            if pr == red_probe:
                red_probe_failed = True
            tail_lines = out_text.splitlines()[-15:]
            if tail_lines:
                indented = "\n".join(f"    {ln}" for ln in tail_lines)
                failed_probes.append(f"probe '{pr}' exited {rc}:\n{indented}")
            else:
                failed_probes.append(f"probe '{pr}' exited {rc} (no output)")

    disposition_leg = ""
    cascade_detail = ""
    if disposition:
        consumes_closed, consumes_dispo, cascade_detail = _cascade_holds(body_text, root)
        if probe_green == probe_expected and consumes_closed:
            disposition_leg = "green"
        elif probe_green != probe_expected and consumes_dispo:
            disposition_leg = "cascade"
            print(
                f"close-gate[{bead_id}] disposition cascade — rescued by closed blocker(s):"
                f"{cascade_detail} (a disposition close never claims a causal flip)"
            )
        else:
            for fp in failed_probes:
                print(f"  FAIL: {fp}", file=sys.stderr)
            _refuse(
                "GREEN",
                f"disposition close: {probe_expected - probe_green} of {probe_expected} probe(s) "
                "red at HEAD and the Consumes premise does not support the close (a blocker is "
                "open, unresolved, or carries no disposition close) — the close claims the state "
                "this bead aimed at is settled, and neither leg of that claim holds",
            )

    if probe_run != probe_expected:
        _not_checked(
            "COVERAGE",
            f"files-run ({probe_run}) != files-expected ({probe_expected}) — a partial run is not a pass",
        )

    if not disposition and probe_green != probe_expected:
        for fp in failed_probes:
            print(f"  FAIL: {fp}", file=sys.stderr)
        n_fail = probe_expected - probe_green
        if fresh_verify:
            _refuse(
                "GREEN",
                f"fresh-verify: {n_fail} of {probe_expected} probe(s) not green at HEAD — "
                "a fresh-verified close demands EVERY AC probe green",
            )
        elif red_probe_failed:
            _refuse(
                "GREEN",
                f"{n_fail} of {probe_expected} probe(s) failed (including RED probe '{red_probe}') "
                "— it never reported GREEN, so the diff caused nothing",
            )
        else:
            _refuse("GREEN", f"{n_fail} of {probe_expected} probe(s) are not green")

    if disposition_leg == "cascade":
        print(
            f"close-gate[{bead_id}] GREEN ok — {probe_green}/{probe_expected} probe(s) green, "
            "the rest settled by the cascade leg"
        )
    else:
        print(
            f"close-gate[{bead_id}] GREEN ok — {probe_green}/{probe_expected} probe(s) green, "
            "files-run == files-expected"
        )

    # Assertion results
    assertions = 0
    assert_source = ""
    if vitest_json:
        if not os.path.isfile(vitest_json) or not os.access(vitest_json, os.R_OK):
            _not_checked("COVERAGE", f"--vitest-json '{vitest_json}' is unreadable")
        try:
            with open(vitest_json, "r", encoding="utf-8", errors="replace") as f:
                vj = json.load(f)
            assertions = sum(
                len(tr.get("assertionResults") or [])
                for tr in (vj.get("testResults") or [])
                if isinstance(tr, dict)
            )
        except (OSError, ValueError):
            assertions = 0
        assert_source = f"assertionResults in {vitest_json}"
    elif assert_probes:
        for out_chunk in assert_outputs:
            chunk_n = len(_ASSERT_LINE_RE.findall(out_chunk))
            if chunk_n == 0:
                m = _ASSERT_SUMMARY_RE.search(out_chunk)
                if m:
                    chunk_n = int(m.group(1))
            assertions += chunk_n
        assert_source = "assertion lines from the harness probe"
    else:
        red_exit = rfields.get("red-exit", "")
        if disposition_leg == "cascade":
            assertions = 1
            assert_source = (
                f"the cascade check (blocker(s){cascade_detail} closed with disposition closes on "
                "the board — a disposition close never claims a causal flip)"
            )
        elif fresh_verify:
            assertions = 1
            assert_source = (
                f"the fresh-verification itself (all {probe_green} probe(s) green at HEAD, "
                "per-probe results recorded on the bead at landing)"
            )
        elif not red_exit or red_exit == "0":
            _not_checked(
                "COVERAGE",
                "this bead runs no harness and its receipt records no non-zero red-exit, so there "
                "is no recorded before-state to compare the GREEN against — the assertion set is empty",
            )
        else:
            assertions = 1
            assert_source = f"the temporal exit-code pair (RED {red_exit} -> GREEN 0) recorded in the receipt"

    if assertions == 0:
        _not_checked(
            "COVERAGE",
            "the assertion-bearing probe produced ZERO assertion results (no assertionResults, no "
            "ok/FAIL lines) — a run that asserted nothing reads identical to one that passed",
        )
    print(f"close-gate[{bead_id}] COVERAGE ok — {assertions} assertion result(s) from {assert_source}")

    # --- LEG 7: EVIDENCE ---
    if os.path.isfile(evidence_core) and os.access(evidence_core, os.X_OK):
        ev_env = dict(os.environ, AC2_BR_CMD=br)
        ev_r = subprocess.run(
            ["bash", evidence_core, bead_id, reason],
            cwd=root,
            env=ev_env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        )
        for ln in (ev_r.stdout or "").splitlines():
            print(f"  {ln}")
        if ev_r.returncode == 0:
            print(f"close-gate[{bead_id}] EVIDENCE ok")
        elif ev_r.returncode == 1:
            _refuse(
                "EVIDENCE",
                "close-evidence-check refused: the reason carries no evidence of the shape this type declares",
            )
        else:
            _not_checked("EVIDENCE", f"close-evidence-check could not verify (exit {ev_r.returncode})")
    else:
        rel = evidence_core[len(root) + 1:] if evidence_core.startswith(root + "/") else evidence_core
        _not_checked(
            "EVIDENCE",
            f"close-evidence-check.sh missing at {rel} — the evidence core is the one thing this gate does not reimplement",
        )

    # --- LEG 8: OWNERSHIP, THE WRITE, AND LANDING ---
    if dry:
        print(f"close-gate[{bead_id}] DRY-RUN — every leg held; would re-assert in_progress ownership, then:")
        print(f'close-gate[{bead_id}]   {br} close {bead_id} --reason "{reason}" --transition-comment "<landing record>"')
        print(f"close-gate[{bead_id}]   then read back status == closed")
        return 0

    if not shutil.which(br):
        _not_checked("OWNERSHIP", "br unavailable — ownership cannot be re-asserted and the close cannot be verified")

    pre_status = _br_field(bead_id, "status", cwd=root)
    pre_assignee = _br_field(bead_id, "assignee", cwd=root)
    if pre_status != "in_progress":
        _refuse(
            "OWNERSHIP",
            f"the bead is '{pre_status}', not in_progress, at the moment of the write — the claim did not hold for the duration",
        )
    if actor and pre_assignee != actor:
        _refuse(
            "OWNERSHIP",
            f"the bead is assigned to '{pre_assignee}', not '{actor}' — someone else owns this close",
        )

    lnd_sha = run_git(["rev-parse", "--short", "HEAD"], cwd=root).stdout.strip() or "unknown"
    lnd_ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    verb = reason.split(":", 1)[0]
    if disposition_leg == "cascade":
        lnd_label = "TRIAGE-CLOSE"
        lnd_text = (
            f"TRIAGE-CLOSE: {bead_id} — {verb} close accepted on the cascade leg — consumed "
            f"blocker(s){cascade_detail} verified closed-with-disposition on the board at "
            f"(tree: {lnd_sha}) by {actor or '<unattributed>'} at {lnd_ts}; AC probes NOT all "
            "green, and a disposition close never claims a causal flip."
        )
    elif fresh_verify:
        per_probe = "".join(f" [{r}]" for r in probe_results)
        lnd_label = "fresh-verify"
        lnd_text = (
            f"FRESH-VERIFY: {bead_id} — {verb} close with no usable claim-time receipt; all "
            f"{probe_green} AC probe(s) verified green at (tree: {lnd_sha}) by "
            f"{actor or '<unattributed>'} at {lnd_ts} — per-probe:{per_probe}"
        )
    else:
        lnd_label = "GATE: receipt"
        lnd_text = (
            f"GATE: receipt — {bead_id} — RED probe: {red_probe}; receipt-at: {red_at or 'none'}; "
            f"reason: {reason}; verified at {lnd_sha} by {actor or '<unattributed>'} at {lnd_ts}"
        )

    close_r = run_br(
        ["close", bead_id, "--reason", reason, "--transition-comment", lnd_text],
        cwd=root,
    )
    close_err = (close_r.stdout + close_r.stderr).strip()
    post_status = _br_field(bead_id, "status", cwd=root)
    if post_status != "closed":
        suffix = f" ({close_err})" if close_err else ""
        _refuse("LANDING", f"the close did not land — {bead_id} reads '{post_status}' after the write{suffix}")

    print(f"close-gate[{bead_id}] {lnd_label} RECORDED on the bead")
    if disposition:
        print(
            f"close-gate[{bead_id}] CLOSED — disposition ({disposition_leg}): the state this "
            "bead aimed at is settled at HEAD; no causal flip is claimed."
        )
    else:
        print(
            f"close-gate[{bead_id}] CLOSED — RED before the diff, test unchanged, GREEN after: "
            "the diff caused the flip."
        )
    return 0


def cmd_close(args):
    """CLI handler for `ac close`."""
    bead_id = ""
    reason = ""
    actor = ""
    body_file = ""
    root = ""
    dry = False
    vitest_json = ""

    i = 0
    while i < len(args):
        a = args[i]
        if a == "--reason":
            reason = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--actor":
            actor = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--body-file":
            body_file = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--root":
            root = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--vitest-json":
            vitest_json = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--dry-run":
            dry = True
            i += 1
        elif a in ("-h", "--help"):
            print(_HELP_TEXT.strip())
            return 0
        elif a.startswith("-"):
            print(f"NOT-CHECKED: unknown option '{a}'", file=sys.stderr)
            print("NEXT: handback", file=sys.stderr)
            return 2
        else:
            if not bead_id:
                bead_id = a
            else:
                print(f"NOT-CHECKED: unexpected argument '{a}'", file=sys.stderr)
                print("NEXT: handback", file=sys.stderr)
                return 2
            i += 1

    if not bead_id:
        print("NOT-CHECKED: usage: close-gate.sh <bead-id> --reason '<close reason>'", file=sys.stderr)
        print("NEXT: handback", file=sys.stderr)
        return 2
    if not reason:
        print(
            "NOT-CHECKED: no --reason given — the evidence core has nothing to cross-reference",
            file=sys.stderr,
        )
        print("NEXT: handback", file=sys.stderr)
        return 2

    if not root:
        root = repo_root() or os.getcwd()

    if body_file and not os.path.isabs(body_file):
        body_file = os.path.abspath(body_file)
    if vitest_json and not os.path.isabs(vitest_json):
        vitest_json = os.path.abspath(vitest_json)

    prev_cwd = os.getcwd()
    try:
        os.chdir(root)
    except OSError:
        print(f"NOT-CHECKED: cannot enter repo root '{root}'", file=sys.stderr)
        print("NEXT: handback", file=sys.stderr)
        return 2

    try:
        return _run_close(bead_id, reason, actor, body_file, root, dry, vitest_json)
    except _GateExit as exc:
        return exc.code
    finally:
        try:
            os.chdir(prev_cwd)
        except OSError:
            pass
