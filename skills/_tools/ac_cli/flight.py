"""Claim-time premise pass and RED receipt writer (`ac flight`, shimmed by `flight-check.sh`)."""
from datetime import datetime, timezone
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

from ac_cli.core import TOOLS_DIR, br_cmd, git_common_dir, repo_root, run_br, run_git

_HELP_TEXT = """flight-check.sh — the ac2 CLAIM-TIME premise pass and RED receipt writer.

Usage:
  ac flight <bead-id> [--body-file <path>] [--root <repo root>] [--print-receipt] [--check-only]

Exit 0  cleared for flight — premises hold, RED observed, receipt written
Exit 1  PREMISE-FAILED (one named class) — route, do not debug
Exit 2  NOT-GATED — this gate could not verify; treat as a stop, never as a pass
Exit 3  OWN-WIP — tracked ## Delivers files are modified in the working tree; land or clear first
"""

_REQ_ENV_RE = re.compile(r"Requires-env:\s*([A-Za-z_][A-Za-z0-9_]*)")
_REQ_CMD_RE = re.compile(r"Requires-command:\s*([A-Za-z0-9_.-]+)")
_REQ_FILE_RE = re.compile(r"Requires-file:\s*(\S+)")
_PROBE_RE = re.compile(r"Probe: `([^`]*)`")
_PERISH_RE = re.compile(r"Perishable:\s*(.*::.*)")
_STATIC_BRACKET_RE = re.compile(r"\[[^\]]*\]")
_STATIC_CMD_RE = re.compile(
    r"(^|&&|\|\||;)\s*!?\s*(?:test|grep|egrep|fgrep|rg|ls|find|stat)\s+[^&|;]*"
)
_STATIC_CONN_RE = re.compile(r"&&|\|\||;|\s")


def _not_gated(msg):
    print(f"NOT-GATED: {msg}", file=sys.stderr)
    print("NEXT: handback", file=sys.stderr)
    return 2


def _norm_ts(ts):
    return re.sub(r"\.[0-9]+", "", ts).rstrip("Z")


def _load_bead_module(bead_py_path):
    """Load bead.py (honoring BEAD_PY_TOOL overrides for fail-closed tests)."""
    if not os.path.isfile(bead_py_path):
        raise FileNotFoundError(
            f"bead.py not found at '{bead_py_path}' — Consumes/probe-shape cannot be checked; "
            "refusing rather than trusting it"
        )
    spec = importlib.util.spec_from_file_location("_ac_flight_bead", bead_py_path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load bead.py from '{bead_py_path}'")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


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


def _is_static_probe(cmd):
    rest = _STATIC_BRACKET_RE.sub("", cmd)
    rest = _STATIC_CMD_RE.sub("", rest)
    rest = _STATIC_CONN_RE.sub("", rest)
    return rest == ""


def _read_last_receipt(receipt_file):
    if not os.path.isfile(receipt_file):
        return "", ""
    try:
        with open(receipt_file, "r", encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError:
        return "", ""
    buf = []
    for line in text.splitlines():
        if line.startswith("FLIGHT-RECEIPT v1"):
            buf = [line]
        else:
            buf.append(line)
    last_at = ""
    last_fresh = ""
    for line in buf:
        if not last_at and line.startswith("at:"):
            last_at = line[3:].strip()
        elif not last_fresh and line.startswith("freshness-key:"):
            last_fresh = line[len("freshness-key:"):].strip()
    return last_at, last_fresh


def _count_consume_lines(body_text):
    count = 0
    on = False
    for line in body_text.splitlines():
        if line.startswith("## Consumes"):
            on = True
            continue
        if line.startswith("## "):
            on = False
            continue
        if on and ("->" in line or "→" in line):
            count += 1
    return count


def _route_premise_failure(bead_id, failures, freshness_key, cwd):
    short_head = run_git(["rev-parse", "--short", "HEAD"], cwd=cwd).stdout.strip() or "unknown"
    if len(failures) > 1:
        report = "\n".join(f"- {cls}: {detail}" for cls, detail in failures)
        note = (
            f"Premise failure ({len(failures)} failures accumulated):\n"
            f"{report}\n"
            f"Detected by flight-check.sh at claim, against the tree at {short_head}.\n"
            f"Freshness key: {freshness_key or 'unavailable'}.\n"
            "The bead is not flyable as written: re-refine it against the tree that exists.\n"
        )
    else:
        cls, detail = failures[0]
        note = (
            f"Premise failure: {cls} — {detail}\n"
            f"Detected by flight-check.sh at claim, against the tree at {short_head}.\n"
            f"Freshness key: {freshness_key or 'unavailable'}.\n"
            "The bead is not flyable as written: re-refine it against the tree that exists.\n"
        )

    try:
        fd, msg_file = tempfile.mkstemp(prefix="ac-flight-premise.")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(note)
    except OSError:
        return _not_gated("cannot write the premise comment")

    br = br_cmd()
    dry_run = os.environ.get("AC2_DRY_RUN") == "1"
    if dry_run:
        print(f"ROUTE (dry-run): {br} comments add {bead_id} -f {msg_file}")
        print(f"ROUTE (dry-run): {br} update {bead_id} --title <PREMISE-FAILED-prefixed title>")
        print(f"ROUTE (dry-run): {br} update {bead_id} --status open --assignee ''")
        try:
            os.unlink(msg_file)
        except OSError:
            pass
        return 0

    if not shutil.which(br):
        print(
            f"NOT-GATED: {br} is not on PATH — the premise failure could not be ROUTED "
            "(comment/title/unclaim).",
            file=sys.stderr,
        )
        print(
            f"NOT-GATED: do it by hand, then pick the next bead. Message body: {msg_file}",
            file=sys.stderr,
        )
        print("NEXT: handback", file=sys.stderr)
        return 2

    row = _br_show_one(bead_id, cwd=cwd)
    title = (row.get("title") or "") if isinstance(row, dict) else ""
    new_title = title if title.startswith("PREMISE-FAILED:") else f"PREMISE-FAILED: {title}"

    if run_br(["comments", "add", bead_id, "-f", msg_file], cwd=cwd).returncode != 0:
        print(f"warn: could not add the premise comment to {bead_id}", file=sys.stderr)
    if title:
        if run_br(["update", bead_id, "--title", new_title], cwd=cwd).returncode != 0:
            print(f"warn: could not prefix the title of {bead_id}", file=sys.stderr)
    if run_br(["update", bead_id, "--status", "open", "--assignee", ""], cwd=cwd).returncode != 0:
        print(f"warn: could not unclaim {bead_id}", file=sys.stderr)
    try:
        os.unlink(msg_file)
    except OSError:
        pass
    return 0


def cmd_flight(args):
    """CLI handler for `ac flight`."""
    bead_id = ""
    body_file = os.environ.get("AC2_BEAD_BODY_FILE", "")
    root = ""
    print_receipt = False
    check_only = False

    i = 0
    while i < len(args):
        a = args[i]
        if a == "--body-file":
            body_file = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--root":
            root = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--print-receipt":
            print_receipt = True
            i += 1
        elif a == "--check-only":
            check_only = True
            i += 1
        elif a in ("-h", "--help"):
            print(_HELP_TEXT.strip())
            return 0
        elif a.startswith("-"):
            return _not_gated(f"unknown option '{a}'")
        else:
            if not bead_id:
                bead_id = a
            else:
                return _not_gated(f"unexpected argument '{a}'")
            i += 1

    if not bead_id:
        return _not_gated("usage: flight-check.sh <bead-id> [--body-file <path>]")

    if not root:
        root = repo_root() or os.getcwd()
    if not os.path.isdir(root):
        return _not_gated(f"repo root '{root}' is not a directory")

    # Resolve body_file before chdir so relative paths still work.
    if body_file and not os.path.isabs(body_file):
        body_file = os.path.abspath(body_file)

    prev_cwd = os.getcwd()
    try:
        os.chdir(root)
    except OSError:
        return _not_gated(f"cannot enter repo root '{root}'")

    try:
        return _run_flight(bead_id, body_file, root, print_receipt, check_only)
    finally:
        try:
            os.chdir(prev_cwd)
        except OSError:
            pass


def _run_flight(bead_id, body_file, root, print_receipt, check_only):
    br = br_cmd()
    if body_file:
        if not os.path.isfile(body_file) or not os.access(body_file, os.R_OK):
            return _not_gated(f"body file '{body_file}' is unreadable")
        with open(body_file, "r", encoding="utf-8", errors="replace") as f:
            body_text = f.read()
    elif shutil.which(br):
        row = _br_show_one(bead_id, cwd=root)
        if row is None:
            return _not_gated("br_one show refused — the bead's premises are unreadable")
        body_text = row.get("description") or ""
    else:
        return _not_gated("no --body-file and br/jq unavailable — the bead's premises are unreadable")

    if not body_text.strip():
        return _not_gated(f"bead '{bead_id}' has an empty body — there are no premises to check")

    short_head = run_git(["rev-parse", "--short", "HEAD"], cwd=root).stdout.strip() or "no-git"
    print(f"flight-check: {bead_id} @ {short_head}")

    failures = []

    def premise_failed(cls, detail):
        failures.append((cls, detail))
        print(f"PREMISE-FAILED: {cls} — {detail}")

    # --- Refusal 1: CONSUMES + Delivers symlinks + probe shape via bead.py ---
    bead_py_tool = os.environ.get("BEAD_PY_TOOL") or os.path.join(TOOLS_DIR, "bead.py")
    consume_lines = _count_consume_lines(body_text)
    consumes_failed = False
    try:
        bead_mod = _load_bead_module(bead_py_tool)
    except FileNotFoundError as exc:
        return _not_gated(str(exc))
    except (Exception, SystemExit) as exc:
        return _not_gated(f"bead.py could not verify {bead_id} (exit 2) — NOT-GATED bead.py crashed: {exc}")

    try:
        cons = bead_mod.consumes(bead_mod.section(body_text, "Consumes"))
        c_refused, c_not_gated = bead_mod.consumes_violations(cons, root)
        if c_not_gated:
            return _not_gated(
                f"bead.py could not verify {bead_id} (exit 2) — NOT-GATED {'; '.join(c_not_gated)}"
            )
        refused = [("CONSUMES", m) for m in c_refused]
        refused += [
            ("CONSUMES", m)
            for m in bead_mod.delivers_symlink_violations(bead_mod.delivers(body_text), root)
        ]
        for p in bead_mod.probes(body_text):
            reason = bead_mod.probe_shape_violation(p)
            if reason:
                refused.append(("RED", f"banned probe shape: `{p}` — {reason}"))
    except (Exception, SystemExit) as exc:
        return _not_gated(f"bead.py could not verify {bead_id} (exit 2) — NOT-GATED bead.py crashed: {exc}")

    if refused:
        consumes_failed = True
        for cls, msg in refused:
            premise_failed(cls, msg)
    if not consumes_failed:
        print(f"flight-check: CONSUMES ok ({consume_lines} resolved)")

    # --- Refusal 2: ENVIRONMENT ---
    env_checked = 0
    env_failed = False
    for v in sorted(set(_REQ_ENV_RE.findall(body_text))):
        env_checked += 1
        if not os.environ.get(v):
            env_failed = True
            premise_failed(
                "ENVIRONMENT",
                f"required environment variable '{v}' is unset or empty in this environment",
            )
    for c in sorted(set(_REQ_CMD_RE.findall(body_text))):
        env_checked += 1
        if not shutil.which(c):
            env_failed = True
            premise_failed("ENVIRONMENT", f"required command '{c}' does not resolve on this PATH")
    for p in sorted(set(_REQ_FILE_RE.findall(body_text))):
        env_checked += 1
        if not os.path.exists(p):
            env_failed = True
            premise_failed("ENVIRONMENT", f"required infra path '{p}' does not exist on this tree")

    probes = [m.strip() for m in _PROBE_RE.findall(body_text) if m.strip()]
    if not failures and not probes:
        print(
            f"NOT-GATED: bead '{bead_id}' names ZERO extractable probes — a bead with no probe cannot",
            file=sys.stderr,
        )
        print(
            "NOT-GATED: have a RED, and this gate would report a green it never earned.",
            file=sys.stderr,
        )
        print("NEXT: handback", file=sys.stderr)
        return 2

    for pr in probes:
        lead = pr.split()[0] if pr.split() else ""
        if not lead or lead == "#" or "=" in lead:
            continue
        env_checked += 1
        if not shutil.which(lead):
            env_failed = True
            premise_failed(
                "ENVIRONMENT",
                f"probe '{pr}' leads with '{lead}', which does not resolve on this PATH — "
                "its RED would be a false RED",
            )
    if not env_failed:
        print(f"flight-check: ENVIRONMENT ok ({env_checked} precondition(s))")

    # --- Refusal 3: PERISHABLE ---
    perish_checked = 0
    perish_failed = False
    for pl in _PERISH_RE.findall(body_text):
        claim, _, cmd = pl.partition("::")
        claim = claim.strip()
        cmd = cmd.strip()
        if not cmd:
            continue
        perish_checked += 1
        r = subprocess.run(
            ["sh", "-c", cmd],
            cwd=root,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        if r.returncode != 0:
            perish_failed = True
            premise_failed(
                "PERISHABLE",
                f"the claim '{claim}' no longer holds — re-asserting it with `{cmd}` failed",
            )
    if not perish_failed:
        print(f"flight-check: PERISHABLE ok ({perish_checked} claim(s) re-asserted)")

    # --- Refusal 5: STALE-STAMP + OWN-WIP ---
    cdir = git_common_dir(cwd=root) or "."
    flight_dir = os.environ.get("AC2_FLIGHT_DIR") or os.path.join(cdir, "ac-flight")
    receipt_file = os.path.join(flight_dir, f"{bead_id}.flight-receipt")
    stamp_gate = os.environ.get("STAMP_GATE") or os.path.join(TOOLS_DIR, "stamp-refined.sh")
    stamp_skipped = False

    cur_head_r = run_git(["rev-parse", "HEAD"], cwd=root)
    current_tree = cur_head_r.stdout.strip() if cur_head_r.returncode == 0 else "no-git"
    tracked_state = "clean"
    if current_tree != "no-git":
        if run_git(["diff", "--quiet", "--ignore-submodules", "HEAD", "--"], cwd=root).returncode != 0:
            tracked_state = "dirty"
    freshness_key = f"tree={current_tree};tracked={tracked_state}"

    own_wip = []
    if current_tree != "no-git" and not failures:
        try:
            delivers_items = bead_mod.delivers(body_text)
        except Exception as exc:
            return _not_gated(
                f"bead.py could not read {bead_id}'s Delivers — own uncommitted work cannot be "
                f"ruled in or out ({exc})"
            )
        git_env = dict(os.environ, GIT_LITERAL_PATHSPECS="1")
        for item in delivers_items:
            for dp in item.get("paths") or []:
                dp = dp[2:] if dp.startswith("./") else dp
                if not dp:
                    continue
                st = subprocess.run(
                    ["git", "status", "--porcelain", "--untracked-files=no", "--", dp],
                    cwd=root,
                    env=git_env,
                    capture_output=True,
                    text=True,
                )
                if st.stdout.strip():
                    own_wip.append(dp)

    if not failures and not check_only:
        if not os.path.isfile(stamp_gate):
            return _not_gated(
                f"stamp gate not found at '{stamp_gate}' — the refined stamp cannot be re-gated; "
                "refusing rather than trusting it"
            )
        if not shutil.which(br):
            return _not_gated(
                "br/jq unavailable — the refined stamp cannot be re-gated; "
                "refusing rather than trusting it"
            )
        bead_row = _br_show_one(bead_id, cwd=root)
        if bead_row is None:
            return _not_gated(
                "br_call show refused — the refined stamp cannot be re-gated; "
                "refusing rather than trusting it"
            )
        labels = bead_row.get("labels") or []
        if "refined" in labels:
            comments = bead_row.get("comments") or []
            claim_times = [
                c.get("created_at")
                for c in comments
                if isinstance(c, dict)
                and isinstance(c.get("text"), str)
                and c["text"].startswith("CLAIM:")
                and isinstance(c.get("created_at"), str)
            ]
            claim_ts = max(claim_times) if claim_times else ""
            last_at, last_fresh = _read_last_receipt(receipt_file)
            if own_wip:
                stamp_skipped = True
                print(
                    f"flight-check[{bead_id}] STAMP deferred — the bead's own uncommitted work "
                    f"is in the tree ({' '.join(own_wip)}); the refined stamp is not re-gated against it"
                )
            elif (
                claim_ts
                and last_at
                and last_fresh == freshness_key
                and _norm_ts(last_at) >= _norm_ts(claim_ts)
            ):
                stamp_skipped = True
                print(
                    f"flight-check[{bead_id}] STAMP skipped — re-run within this claim "
                    f"(receipt {last_at} ≥ claim {claim_ts}; freshness {freshness_key}); "
                    "gated at claim, never implies fresh"
                )
            else:
                if last_fresh and last_fresh != freshness_key:
                    print(
                        f"flight-check[{bead_id}] STAMP re-derived — freshness key changed "
                        f"({last_fresh} → {freshness_key}); the stamp is never replayed from the old receipt"
                    )
                stamp_env = dict(os.environ, AC2_PROBE_ALLOW_PARTIAL_GREEN="1")
                st_r = subprocess.run(
                    ["bash", stamp_gate, bead_id],
                    cwd=root,
                    env=stamp_env,
                    stdin=subprocess.DEVNULL,
                    capture_output=True,
                    text=True,
                )
                stamp_out = (st_r.stdout or "") + (st_r.stderr or "")
                if st_r.returncode == 2:
                    if stamp_out:
                        sys.stderr.write(stamp_out if stamp_out.endswith("\n") else stamp_out + "\n")
                    return _not_gated(
                        "the stamp gate could not run (rc 2) — the refined stamp is unverified; never a pass"
                    )
                if st_r.returncode != 0:
                    if stamp_out:
                        sys.stderr.write(stamp_out if stamp_out.endswith("\n") else stamp_out + "\n")
                    stamp_why = ""
                    for line in stamp_out.splitlines():
                        if "stamp_refined: REFUSED" in line:
                            stamp_why = re.sub(r"^stamp_refined: REFUSED[^—]*— ", "", line)
                            break
                    premise_failed(
                        "STALE-STAMP",
                        f"the `refined` stamp is stale under the current gate — "
                        f"{stamp_why or 'refused'}. The gate's downgrade leg has stripped it; "
                        f"the bead returns to the refine lane (freshness key: {freshness_key}).",
                    )

    if not failures and not stamp_skipped:
        print("flight-check: STAMP ok (refined re-gated or absent)")

    # --- Refusal 4: RED, and the receipt ---
    red_probe = ""
    red_exit = 0
    green_count = 0
    red_static = None
    red_exec = None
    try:
        probe_timeout = float(os.environ.get("AC2_PROBE_TIMEOUT", "120"))
    except ValueError:
        probe_timeout = 120.0

    if not failures:
        for pr in probes:
            try:
                r = subprocess.run(
                    ["sh", "-c", pr],
                    cwd=root,
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=probe_timeout,
                )
                rc = r.returncode
            except subprocess.TimeoutExpired:
                premise_failed(
                    "ENVIRONMENT",
                    f"probe '{pr}' did not exit within {int(probe_timeout)}s — "
                    "a probe runs once and exits, never watches",
                )
                break
            if rc != 0:
                if _is_static_probe(pr):
                    if red_static is None:
                        red_static = (pr, rc)
                else:
                    if red_exec is None:
                        red_exec = (pr, rc)
            else:
                green_count += 1

        chosen = red_exec or red_static
        if chosen:
            red_probe, red_exit = chosen

        if not failures and not red_probe:
            if own_wip:
                print(
                    f"OWN-WIP: {bead_id} — the bead's own uncommitted work is present in the tree "
                    f"({' '.join(own_wip)}); it must be landed (swarm-commit.sh) or cleared first "
                    "— nothing stamped, no RED banked"
                )
                print("NEXT: handback", file=sys.stderr)
                return 3
            premise_failed(
                "RED",
                f"all {len(probes)} named probe(s) are ALREADY GREEN — there is no RED for a diff "
                "to flip, so no causal claim is available",
            )

    if failures:
        if check_only:
            print("flight-check: not flyable (check-only — nothing routed)")
            return 1
        rr = _route_premise_failure(bead_id, failures, freshness_key, cwd=root)
        if rr == 2:
            return 2
        print("NEXT: pick", file=sys.stderr)
        return 1

    if check_only:
        print("flight-check: flyable (check-only — no receipt written)")
        return 0

    try:
        os.makedirs(flight_dir, exist_ok=True)
    except OSError:
        return _not_gated(f"cannot create receipt dir '{flight_dir}'")

    now_utc = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    receipt = "\n".join(
        [
            "FLIGHT-RECEIPT v1",
            f"bead: {bead_id}",
            f"at: {now_utc}",
            f"tree: {current_tree}",
            f"premise: PASS consumes={consume_lines} environment={env_checked} perishable={perish_checked}",
            f"freshness-key: {freshness_key}",
            f"red-probe: {red_probe}",
            f"red-exit: {red_exit}",
            f"red-green-siblings: {green_count} of {len(probes)} probe(s) already green",
        ]
    )
    try:
        with open(receipt_file, "a", encoding="utf-8") as f:
            f.write(receipt + "\n\n")
    except OSError:
        return _not_gated(f"cannot append the flight receipt to '{receipt_file}'")

    print(receipt)
    print(f"flight-check: RED observed — receipt appended to {receipt_file}")

    if os.environ.get("AC2_DRY_RUN") == "1":
        print(f"POST (dry-run): {br} comments add {bead_id} -f <receipt-file>")
    else:
        rf = ""
        try:
            fd, rf = tempfile.mkstemp(prefix="ac-flight-receipt.")
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(receipt + "\n")
            if run_br(["comments", "add", bead_id, "-f", rf], cwd=root).returncode != 0:
                print(
                    f"warn: could not post the receipt to {bead_id} — close-gate will fresh-verify instead",
                    file=sys.stderr,
                )
        except OSError:
            print(
                f"warn: could not create scratch file to post the receipt to {bead_id} — "
                "close-gate will fresh-verify instead",
                file=sys.stderr,
            )
        finally:
            if rf:
                try:
                    os.unlink(rf)
                except OSError:
                    pass

    if print_receipt:
        with open(receipt_file, "r", encoding="utf-8", errors="replace") as f:
            sys.stdout.write(f.read())
    return 0
