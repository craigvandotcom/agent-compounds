"""Plan approval, readiness, coverage, delivery, and planned-layer checks (`ac plan`)."""
from datetime import datetime, timezone
import hashlib
import json
import os
import re
import sys

from ac_cli.core import load_bead_module, repo_root, run_br, run_git

_HELP_TEXT = """ac plan — plan approval, readiness, coverage, delivery, and planned-layer checks.

Usage:
  ac plan approve <plan-path> [approved-by]
  ac plan ready   <plan-path>
  ac plan check   [--approved] <plan-path>
  ac plan coverage <plan-path> <epic-id>
  ac plan deliver [--check] <plan-path>
  ac plan layer   list [--include-drafts]
  ac plan layer   scan [--include-drafts] <plan-file|epic-id>
  ac plan layer   vision
  ac plan layer   check <plan-file>
"""

_SECTION_SPECS = [
    ("Vision", r"^## Vision"),
    ("Deliverables", r"^## Deliverables"),
    ("Decisions", r"^## Decisions"),
    ("OutOfScope", r"^## Out of scope"),
    ("SuccessCriterion", r"^## Success [Cc]"),
    ("Seams", r"^## Seams[ \t]*$"),
    ("HumanGates", None),
    ("PlannedLayer", r"^## Planned [Ll]ayer[ \t]*$"),
]

_COVERAGE_CUTOVER = "2026-09-27T13:40:23Z"


def _sha256_str(s):
    return hashlib.sha256(s.encode("utf-8")).hexdigest()


def _section_body_lines(lines, header_regex):
    pat = re.compile(header_regex)
    out = []
    on = False
    for line in lines:
        if pat.search(line):
            on = True
            continue
        if line.startswith("## "):
            on = False
        if on:
            out.append(line)
    return out


def _section_body_text(lines, header_regex):
    body = _section_body_lines(lines, header_regex)
    return ("\n".join(body) + "\n") if body else ""


def _human_gates_text(lines):
    for line in lines:
        if line.startswith("Human gates:"):
            return line + "\n"
    return ""


def _piece_text(lines, label, header_regex):
    if label == "HumanGates":
        return _human_gates_text(lines)
    return _section_body_text(lines, header_regex)


def _compute_digests(lines):
    sec_parts = []
    concat = []
    for label, regex in _SECTION_SPECS:
        txt = _piece_text(lines, label, regex)
        sec_parts.append(f"{label}={_sha256_str(txt)}")
        concat.append(txt)
    return _sha256_str("".join(concat)), ",".join(sec_parts)


def _read_lines(path):
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        return f.read().splitlines()


def _fm_lines(lines):
    if not lines or lines[0] != "---":
        return []
    out = []
    for line in lines[1:]:
        if line == "---":
            break
        out.append(line)
    return out


def _fm_get(lines, key):
    prefix = f"{key}:"
    for line in _fm_lines(lines):
        if line.startswith(prefix):
            return line[len(prefix):].lstrip(" \t")
    return ""


def _fm_has_key(lines, key):
    prefix = f"{key}:"
    return any(line.startswith(prefix) for line in _fm_lines(lines))


def _fm_write(path, pairs):
    """Write/replace frontmatter keys in place; refuse embedded newlines."""
    for _, v in pairs:
        if "\n" in v or "\r" in v:
            return "refusing multi-line frontmatter value"
    try:
        lines = _read_lines(path)
    except OSError as exc:
        return f"cannot read plan {path}: {exc}"
    if not lines or lines[0] != "---":
        return f"plan has no exact YAML frontmatter opener on line 1: {path}"

    out = [lines[0]]
    seen = set()
    kv_map = dict(pairs)
    in_fm = True
    closed = False
    for line in lines[1:]:
        if in_fm and line == "---":
            for k, v in pairs:
                if k not in seen:
                    out.append(f"{k}: {v}")
            in_fm = False
            closed = True
            out.append(line)
            continue
        if in_fm:
            matched = False
            for k in kv_map:
                if line.startswith(f"{k}:"):
                    out.append(f"{k}: {kv_map[k]}")
                    seen.add(k)
                    matched = True
                    break
            if matched:
                continue
        out.append(line)

    if not closed:
        return f"plan frontmatter has no closing ---: {path}"
    tmp = f"{path}.ac-tmp.{os.getpid()}"
    try:
        with open(tmp, "w", encoding="utf-8") as f:
            f.write("\n".join(out) + "\n")
        os.replace(tmp, path)
    except OSError as exc:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        return f"frontmatter write failed for {path}: {exc}"
    return None


def _unfenced_lines(lines):
    out = []
    fenced = False
    for line in lines:
        if re.match(r"^\s*```", line):
            fenced = not fenced
            continue
        if not fenced:
            out.append(line)
    return out


def _missing_done_when(lines):
    deliv = _section_body_lines(lines, r"^## Deliverables")
    missing = []
    in_bullet = False
    has_done = False
    bullet_label = ""
    table_seen = False
    done_col = -1

    def clean_bullet(s):
        s = re.sub(r"^[-*]\s+", "", s)
        s = re.sub(r"\*\*|__", "", s).strip()
        return (s[:57] + "...") if len(s) > 60 else s

    def line_has_done_when(line):
        s = re.sub(r"\*\*|__", "", line.lower())
        s = re.sub(r"\*done\s+when:\*", "done when:", s)
        s = re.sub(r"\*done\s+when\*:", "done when:", s)
        return bool(re.search(r"done\s+when:\s*\S", s))

    for line in deliv:
        if re.match(r"^[-*]\s", line):
            if in_bullet and not has_done:
                missing.append(bullet_label)
            in_bullet = True
            has_done = False
            bullet_label = clean_bullet(line)
        elif line.startswith("|"):
            if in_bullet and not has_done:
                missing.append(bullet_label)
                in_bullet = False
                has_done = False
            cells = [c.strip() for c in line.split("|")]
            if not table_seen:
                if len(cells) > 1 and re.match(r"^[-: ]+$", cells[1]):
                    continue
                for idx, c in enumerate(cells):
                    if "done when" in c.lower():
                        done_col = idx
                table_seen = True
                if done_col < 0:
                    missing.append("table missing Done when column")
                continue
            if len(cells) > 1 and re.match(r"^-+$", cells[1]):
                continue
            if (
                len(cells) > 1
                and re.match(r"^\s*[A-Za-z][A-Za-z0-9_-]*\s*$", cells[1])
                and done_col >= 0
                and (done_col >= len(cells) or cells[done_col] == "")
            ):
                missing.append(cells[1])
            continue
        if in_bullet and line_has_done_when(line):
            has_done = True

    if in_bullet and not has_done:
        missing.append(bullet_label)
    return missing


def _br_json(args):
    r = run_br(args)
    if r.returncode != 0 or not r.stdout.strip():
        return None
    try:
        return json.loads(r.stdout)
    except ValueError:
        return None


def _unwrap_issues(data):
    if isinstance(data, list):
        return data
    if isinstance(data, dict) and isinstance(data.get("issues"), list):
        return data["issues"]
    return None


def _extract_delivers_paths(bead_mod, text):
    filtered = "\n".join(
        ln for ln in text.splitlines() if not re.match(r"^\s*touchers:", ln)
    )
    return bead_mod.extract_paths(filtered)


def _pl_stem(path):
    parts = path.split("/")
    base = re.sub(r"\.[^.]*$", "", parts[-1])
    if len(parts) > 2 and parts[0] in ("packages", "apps"):
        container = parts[-2]
        if container in ("src", "lib", "test", "tests", "dist"):
            return f"{parts[-3]}/{container}/{base}"
    if len(parts) > 1:
        return f"{parts[-2]}/{base}"
    return base


def _canon_path(path, root):
    ap = os.path.abspath(path)
    r = os.path.abspath(root)
    if ap.startswith(r + os.sep):
        return ap[len(r) + 1:].replace(os.sep, "/")
    return ap


def _plan_title(lines):
    for line in lines:
        if line.startswith("# "):
            return line[2:].lstrip()
    return ""


def _plan_vision(lines):
    for line in _section_body_lines(lines, r"^## Vision"):
        s = line.strip()
        if s:
            return s[:160]
    return ""


def _plan_check_silent(plan_path, approved_floor=False):
    """Return (rc, message) for `ac plan check [--approved] <plan>`."""
    if not plan_path or not os.path.isfile(plan_path) or not os.access(plan_path, os.R_OK):
        return 2, f"NOT-GATED: plan missing or unreadable: {plan_path or '<none>'}"
    lines = _read_lines(plan_path)
    status = _fm_get(lines, "status")
    approved_by = _fm_get(lines, "approved_by")
    approved_at = _fm_get(lines, "approved_at")
    approved_sha = _fm_get(lines, "approved_sha256")
    refusals = []
    if not approved_by or not approved_at or not approved_sha:
        refusals.append(f"REFUSED missing-keys: {plan_path} carries no complete approval record")
    allowed = ("approved", "bead-ready", "beadified", "done") if approved_floor else ("bead-ready", "beadified", "done")
    if status not in allowed:
        floor_label = "approved or later" if approved_floor else "bead-ready or later"
        refusals.append(f"REFUSED status {status or '<none>'}: {plan_path} is not {floor_label}")
    if approved_sha:
        overall, _ = _compute_digests(lines)
        if overall != approved_sha:
            refusals.append(f"REFUSED digest-mismatch: {plan_path} — gated sections moved since approval")
    if refusals:
        return 1, "\n".join(refusals)
    return 0, f"OK: {plan_path} — status: {status}, digest verified"


def _layer_context():
    """Return (root, plans_dir, bead_mod, error_msg)."""
    root = repo_root()
    if not root:
        return None, None, None, "NOT-GATED: not inside a git repo — the plans directory cannot be resolved"
    plans_dir = os.environ.get("AC2_PLANS_DIR") or os.path.join(root, "_plans")
    try:
        bead_mod = load_bead_module()
    except (Exception, SystemExit) as exc:
        return None, None, None, f"NOT-GATED: bead.py unavailable or crashed: {exc}"
    return root, plans_dir, bead_mod, None


def _build_bead_layer(issues, bead_mod):
    rows = []
    for issue in issues:
        if not isinstance(issue, dict):
            continue
        if issue.get("status") == "closed" or issue.get("issue_type") == "epic":
            continue
        bid = issue.get("id") or ""
        title = (issue.get("title") or "").replace("\t", " ").replace("\n", " ")
        desc_lines = (issue.get("description") or "").splitlines()
        deliv_text = "\n".join(_section_body_lines(desc_lines, r"^## Delivers"))
        paths = _extract_delivers_paths(bead_mod, deliv_text)
        rows.append((bid, title, paths))
    return rows


def _build_plan_layer(root, plans_dir, bead_mod, include_drafts=False):
    rows = []
    if not os.path.isdir(plans_dir):
        return rows
    for fn in sorted(os.listdir(plans_dir)):
        if not fn.endswith(".md"):
            continue
        fp = os.path.join(plans_dir, fn)
        if not os.path.isfile(fp):
            continue
        lines = _read_lines(fp)
        if _fm_has_key(lines, "beadified"):
            continue
        rc, _ = _plan_check_silent(fp, approved_floor=True)
        if rc != 0:
            if not include_drafts:
                continue
            if _fm_get(lines, "status").strip() != "draft":
                continue
        pid = _canon_path(fp, root)
        title = _plan_title(lines)
        deliv_text = "\n".join(_section_body_lines(lines, r"^## Deliverables"))
        paths = _extract_delivers_paths(bead_mod, deliv_text)
        rows.append((pid, title, paths))
    return rows


def _layer_scan_rows(subject, include_drafts=False):
    """Return (rc, rows_or_err_str) where rows are tuples (path, kind, id, title)."""
    root, plans_dir, bead_mod, err = _layer_context()
    if err:
        return 2, err
    if not subject:
        return 2, "NOT-GATED: scan needs a plan file or epic id"

    list_data = _br_json(["list", "--status", "all", "--limit", "0", "--json"])
    issues = _unwrap_issues(list_data)
    if issues is None:
        return 2, "NOT-GATED: br list failed — the board could not be read"

    try:
        if os.path.isfile(subject):
            subj_id = _canon_path(subject, root)
            lines = _read_lines(subject)
            deliv_text = "\n".join(_section_body_lines(lines, r"^## Deliverables"))
            subj_paths = _extract_delivers_paths(bead_mod, deliv_text)
            exclude = {subj_id}
        else:
            show_data = _br_json(["show", subject, "--json"])
            if show_data is None:
                return 2, f"NOT-GATED: {subject} is not a readable plan file or a known bead id"
            edge_ids, cerr = bead_mod.parent_child_children(show_data)
            if cerr:
                return 2, f"NOT-GATED: could not derive {subject} children ({cerr})"
            dotted_ids = [
                iss.get("id")
                for iss in issues
                if isinstance(iss, dict)
                and isinstance(iss.get("id"), str)
                and iss["id"].startswith(f"{subject}.")
            ]
            children = sorted(set(edge_ids) | set(dotted_ids))
            child_set = set(children)
            subj_path_set = set()
            for iss in issues:
                if isinstance(iss, dict) and iss.get("id") in child_set:
                    desc_lines = (iss.get("description") or "").splitlines()
                    deliv_text = "\n".join(_section_body_lines(desc_lines, r"^## Delivers"))
                    subj_path_set.update(_extract_delivers_paths(bead_mod, deliv_text))
            subj_paths = sorted(subj_path_set)
            exclude = {subject} | child_set

        if not subj_paths:
            return 0, []

        bead_rows = _build_bead_layer(issues, bead_mod)
        plan_rows = _build_plan_layer(root, plans_dir, bead_mod, include_drafts=include_drafts)
    except (Exception, SystemExit) as exc:
        return 2, f"NOT-GATED: bead.py unavailable or crashed: {exc}"

    subj_set = set(subj_paths)
    existing_subj_texts = []
    for sf in subj_paths:
        if os.path.isfile(sf):
            try:
                with open(sf, "r", encoding="utf-8", errors="replace") as f:
                    existing_subj_texts.append(f.read())
            except OSError:
                pass

    matches = []
    for item_id, title, paths in bead_rows + plan_rows:
        if not paths or item_id in exclude:
            continue
        for p in paths:
            if not p:
                continue
            if p in subj_set:
                matches.append((p, "delivers", item_id, title))
            else:
                stem = _pl_stem(p)
                if any(stem in txt for txt in existing_subj_texts):
                    matches.append((p, "referrer", item_id, title))
    return 0, matches


def _layer_check_result(plan_path):
    """Return (rc, message) for `ac plan layer check <plan>`."""
    if not plan_path or not os.path.isfile(plan_path) or not os.access(plan_path, os.R_OK):
        return 2, f"NOT-GATED: plan missing or unreadable: {plan_path or '<none>'}"
    rc, res = _layer_scan_rows(plan_path, include_drafts=False)
    if rc != 0:
        return 2, f"NOT-GATED: scan failed for {plan_path} (exit {rc}): {res}"

    lines = _read_lines(plan_path)
    declared = set()
    for line in _section_body_lines(lines, r"^## Planned layer"):
        if re.match(r"^-\s", line):
            body = re.sub(r"^-\s*", "", line)
            item_id = body.split("·", 1)[0].strip()
            if item_id and re.search(r"(consumes|supersedes|conflicts|independent)", body):
                declared.add(item_id)

    ids = sorted({row[2] for row in res})
    undeclared = []
    for item_id in ids:
        if item_id not in declared:
            paths = ",".join(row[0] for row in res if row[2] == item_id)
            undeclared.append(f"{item_id}({paths})")
    if undeclared:
        return 1, f"REFUSED: undeclared overlap — {' '.join(undeclared)}"
    return 0, f"OK: {plan_path} — every scanned overlap is declared"


def _cmd_layer(args):
    if not args:
        print("NOT-GATED: a mode is required: list | scan | vision | check", file=sys.stderr)
        return 2
    mode = args[0]
    rest = args[1:]
    if mode in ("-h", "--help"):
        print(_HELP_TEXT.strip())
        return 0

    if mode == "vision":
        root = repo_root()
        if not root:
            print("NOT-GATED: not inside a git repo — the plans directory cannot be resolved", file=sys.stderr)
            return 2
        plans_dir = os.environ.get("AC2_PLANS_DIR") or os.path.join(root, "_plans")
        if not os.path.isdir(plans_dir):
            return 0
        for fn in sorted(os.listdir(plans_dir)):
            if not fn.endswith(".md"):
                continue
            fp = os.path.join(plans_dir, fn)
            if not os.path.isfile(fp):
                continue
            lines = _read_lines(fp)
            if _fm_has_key(lines, "beadified"):
                continue
            st = _fm_get(lines, "status").strip()
            if st not in ("draft", "approved", "bead-ready", "refined"):
                continue
            print(f"{st}\t{_canon_path(fp, root)}\t{_plan_title(lines)}\t{_plan_vision(lines)}")
        return 0

    if mode == "list":
        include_drafts = False
        if rest and rest[0] == "--include-drafts":
            include_drafts = True
            rest = rest[1:]
        root, plans_dir, bead_mod, err = _layer_context()
        if err:
            print(err, file=sys.stderr)
            return 2
        list_data = _br_json(["list", "--status", "all", "--limit", "0", "--json"])
        issues = _unwrap_issues(list_data)
        if issues is None:
            print("NOT-GATED: br list failed — the board could not be read", file=sys.stderr)
            return 2
        try:
            bead_rows = _build_bead_layer(issues, bead_mod)
            plan_rows = _build_plan_layer(root, plans_dir, bead_mod, include_drafts=include_drafts)
        except (Exception, SystemExit) as exc:
            print(f"NOT-GATED: bead.py failed deriving the layer: {exc}", file=sys.stderr)
            return 2
        for bid, title, paths in bead_rows:
            if not paths:
                print(f"unindexed\t{bid}")
            else:
                print(f"bead\t{bid}\t{title}\t{','.join(paths)}")
        for pid, title, paths in plan_rows:
            print(f"plan\t{pid}\t{title}\t{','.join(paths)}")
        return 0

    if mode == "scan":
        include_drafts = False
        if rest and rest[0] == "--include-drafts":
            include_drafts = True
            rest = rest[1:]
        subject = rest[0] if rest else ""
        rc, res = _layer_scan_rows(subject, include_drafts=include_drafts)
        if rc != 0:
            print(res, file=sys.stderr)
            return rc
        for p, kind, item_id, title in res:
            print(f"{p}\t{kind}\t{item_id}\t{title}")
        return 0

    if mode == "check":
        plan_path = rest[0] if rest else ""
        rc, msg = _layer_check_result(plan_path)
        if rc == 2:
            print(msg, file=sys.stderr)
        else:
            print(msg)
        return rc

    print(f"NOT-GATED: unknown mode '{mode}' — expected list | scan | vision | check", file=sys.stderr)
    return 2


def _cmd_approve(args):
    plan = args[0] if args else ""
    if not plan or not os.path.isfile(plan) or not os.access(plan, os.R_OK):
        print(f"NOT-GATED: plan missing or unreadable: {plan or '<none>'}")
        return 2

    lines = _read_lines(plan)
    collected = []

    def die_notgated(msg):
        for c in collected:
            print(c)
        print(f"NOT-GATED: {msg}")
        return 2

    # Decision cards
    dec_lines = _section_body_lines(lines, r"^## Decisions")
    blocks = []
    cur = []
    for line in dec_lines:
        if re.match(r"^[-*]\s", line):
            if cur:
                blocks.append(cur)
            cur = [line]
        else:
            cur.append(line)
    if cur:
        blocks.append(cur)

    open_needs_human = 0
    settled_no_vision = 0
    needs_human_cards = []
    uncited_cards = []
    for blk in blocks:
        text = "\n".join(blk)
        if not text.strip():
            continue
        title = re.sub(r"^\s*[-*]\s+", "", blk[0])
        title = re.sub(r"\*\*|__", "", title).rstrip()
        if re.search(r"(^|[^a-zA-Z-])needs-human([^a-zA-Z-]|$)", text):
            open_needs_human += 1
            needs_human_cards.append(title)
        else:
            plain = re.sub(r"\*\*|__", "", text)
            if re.search(r"(^|[^a-zA-Z-])settled:", plain, re.IGNORECASE):
                if not re.search(
                    r"""(^|[^a-zA-Z-])vision:\s*["'“‘`][^\s"'”’`]""",
                    plain,
                    re.IGNORECASE,
                ):
                    settled_no_vision += 1
                    uncited_cards.append(title)

    if open_needs_human > 0:
        collected.append(
            f"REFUSED needs-human {open_needs_human}: Decision card(s) still need a human ruling "
            f"({', '.join(needs_human_cards)})"
        )

    unfenced = _unfenced_lines(lines)
    if not any(ln.startswith("## Decisions") for ln in unfenced):
        collected.append(f"REFUSED no-decisions: {plan} carries no ## Decisions section")

    has_seams = any(re.match(r"^## Seams[ \t]*$", ln) for ln in unfenced)
    if not has_seams:
        collected.append(f"REFUSED no-seams: {plan} carries no ## Seams section")

    missing_done = _missing_done_when(lines)
    if missing_done:
        collected.append(
            f"REFUSED no-done-when {len(missing_done)}: every deliverable needs a non-empty Done when "
            f"observable ({', '.join(missing_done)})"
        )

    seams_text = _section_body_text(lines, r"^## Seams[ \t]*$")
    deliv_text = _section_body_text(lines, r"^## Deliverables")
    try:
        bead_mod = load_bead_module()
        deliv_paths = bead_mod.extract_paths(deliv_text)
    except (Exception, SystemExit):
        return die_notgated(f"bead.py failed deriving Deliverables paths for {plan}")

    incomplete = []
    for p in deliv_paths:
        if not p:
            continue
        p = p[2:] if p.startswith("./") else p
        if p not in seams_text:
            incomplete.append(p)
    if incomplete and has_seams:
        collected.append(f"REFUSED seams-incomplete {' '.join(incomplete)}")

    if settled_no_vision > 0:
        collected.append(
            f"REFUSED uncited-decision {settled_no_vision}: settled Decision card(s) carry no "
            f"vision: quote ({', '.join(uncited_cards)})"
        )

    if len(args) >= 2:
        who = args[1]
    else:
        who = run_git(["config", "user.name"]).stdout.strip()
    if not who:
        collected.append(
            "REFUSED no-approver: no approver identity (pass one, or set git config user.name)"
        )

    pl_rc, pl_out = _layer_check_result(plan)
    if pl_rc == 1:
        collected.append(f"REFUSED planned-layer-undeclared: {pl_out}")
    elif pl_rc != 0:
        return die_notgated(f"planned-layer.sh check failed for {plan}: {pl_out}")

    if collected:
        for c in collected:
            print(c)
        return 1

    ts = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    overall, sections = _compute_digests(lines)
    werr = _fm_write(
        plan,
        [
            ("status", "approved"),
            ("approved_by", who),
            ("approved_at", ts),
            ("approved_sha256", overall),
            ("approved_section_digest", sections),
        ],
    )
    if werr:
        return die_notgated(werr)
    print(f"APPROVED: {plan} — status: approved, approved_by: {who}, approved_sha256: {overall[:12]}")
    return 0


def _cmd_ready(args):
    plan = args[0] if args else ""
    if not plan or not os.path.isfile(plan) or not os.access(plan, os.R_OK):
        print(f"NOT-GATED: plan missing or unreadable: {plan or '<none>'}")
        return 2

    lines = _read_lines(plan)
    collected = []

    fm = _fm_lines(lines)
    if not _fm_get(lines, "polish_rounds") or not any(ln.startswith("polish_fixpoint_") for ln in fm):
        collected.append(
            f"REFUSED not-polished: {plan} carries no polish stamp keys (polish_rounds / polish_fixpoint_*)"
        )

    status = _fm_get(lines, "status")
    approved_by = _fm_get(lines, "approved_by")
    approved_at = _fm_get(lines, "approved_at")
    approved_sha = _fm_get(lines, "approved_sha256")
    approved_sections = _fm_get(lines, "approved_section_digest")
    if (
        status != "approved"
        or not approved_by
        or not approved_at
        or not approved_sha
        or not approved_sections
    ):
        collected.append(f"REFUSED not-approved: {plan} is not status: approved with a complete approval record")

    if approved_sections:
        _, current = _compute_digests(lines)
        old_map = dict(item.split("=", 1) for item in approved_sections.split(",") if "=" in item)
        new_map = dict(item.split("=", 1) for item in current.split(",") if "=" in item)
        empty_digest = _sha256_str("")
        changed = []
        for label, _ in _SECTION_SPECS:
            old_v = old_map.get(label, "")
            new_v = new_map.get(label, "")
            if not old_v:
                if new_v != empty_digest:
                    changed.append(label)
            elif old_v != new_v:
                changed.append(label)
        if changed:
            collected.append(f"REFUSED regate {' '.join(changed)}")

    if collected:
        for c in collected:
            print(c)
        return 1

    ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    werr = _fm_write(plan, [("status", "bead-ready"), ("bead_ready_at", ts), ("regate", "none")])
    if werr:
        print(f"NOT-GATED: {werr}")
        return 2
    print(f"READY: {plan} — status: bead-ready, bead_ready_at: {ts}, regate: none")
    return 0


def _cmd_check(args):
    approved_floor = False
    plan = ""
    for arg in args:
        if arg == "--approved":
            approved_floor = True
        elif not plan:
            plan = arg
        else:
            print(f"NOT-GATED: unexpected argument in check: {arg}")
            return 2
    rc, msg = _plan_check_silent(plan, approved_floor=approved_floor)
    print(msg)
    return rc


def _coverage_result(plan_path, epic_id):
    """Return (rc, output_lines) for `ac plan coverage <plan> <epic>`."""
    if not epic_id or not plan_path or not os.path.isfile(plan_path) or not os.access(plan_path, os.R_OK):
        return 2, ["NOT-GATED: usage: plan-coverage.sh <plan.md> <epic-id>"]

    show_data = _br_json(["show", epic_id, "--json"])
    if show_data is None:
        return 2, [f"NOT-GATED: br show refused for {epic_id}"]
    list_data = _br_json(["list", "--all", "--limit", "0", "--json"])
    issues = _unwrap_issues(list_data)
    if issues is None:
        return 2, ["NOT-GATED: br list refused"]

    try:
        bead_mod = load_bead_module()
        ids, err = bead_mod.parent_child_children(show_data)
        if err:
            return 2, [f"NOT-GATED: {epic_id} — {err}"]
        id_set = set(ids)
        if not id_set:
            return 2, [f"NOT-GATED: {epic_id} has no parent-child children"]
        norm = lambda s: " ".join(s.split())  # noqa: E731
        text = norm(" ".join(i.get("description") or "" for i in issues if isinstance(i, dict) and i.get("id") in id_set))
        with open(plan_path, "r", encoding="utf-8", errors="replace") as f:
            plan_text = f.read()
        done_lines = [
            norm(m)
            for m in re.findall(r"Done when:(.*?)(?=\n\s*\n|\n\s*[-*] |\n#|\Z)", plan_text, re.S)
        ]
        if not done_lines:
            return 1, ["REFUSED no-done-when: the plan carries no Done when: line"]
        gaps = [ln for ln in done_lines if ln not in text]
        if gaps:
            return 1, [f"COVERAGE GAP: {g}" for g in gaps]
        return 0, [f"COVERED {len(done_lines)}"]
    except (Exception, SystemExit) as exc:
        return 2, [f"NOT-GATED: bead.py unavailable or crashed: {exc}"]


def _cmd_coverage(args):
    plan = args[0] if len(args) >= 1 else ""
    epic = args[1] if len(args) >= 2 else ""
    rc, out_lines = _coverage_result(plan, epic)
    for ln in out_lines:
        print(ln)
    return rc


def _cmd_deliver(args):
    check_only = False
    rest = list(args)
    if rest and rest[0] == "--check":
        check_only = True
        rest = rest[1:]
    plan = rest[0] if rest else ""

    if not plan or not os.path.isfile(plan) or not os.access(plan, os.R_OK):
        print(f"NOT-GATED: plan missing or unreadable: {plan or '<none>'}")
        return 2

    lines = _read_lines(plan)
    if any(ln.startswith("delivered:") for ln in lines):
        print(f"NOOP already-delivered: {plan} already carries a delivered: stamp")
        return 0

    epic = ""
    for ln in lines:
        if ln.startswith("beadified:"):
            parts = ln[len("beadified:"):].strip().split()
            epic = parts[0] if parts else ""
            break
    if not epic:
        print(f"REFUSED not-beadified: {plan} carries no beadified: key (never compiled, never deliverable)")
        return 1

    try:
        bead_mod = load_bead_module()
    except (Exception, SystemExit) as exc:
        print(f"NOT-GATED: bead.py unavailable or crashed: {exc}")
        return 2

    list_data = _br_json(["list", "--status", "open", "--limit", "0", "--json"])
    issues = _unwrap_issues(list_data)
    if issues is None:
        print("NOT-GATED: br list refused — the epic's children cannot be read")
        return 2

    open_count = 0
    for iss in issues:
        if not isinstance(iss, dict) or iss.get("status") != "open":
            continue
        cid = iss.get("id") or ""
        if not cid or cid == epic:
            continue
        title = iss.get("title") or ""
        if title.startswith("closeout:"):
            continue
        if cid.startswith(f"{epic}."):
            open_count += 1
        else:
            deps = _br_json(["show", cid, "--json"])
            if deps is None:
                print(f"NOT-GATED: br show refused for {cid} — an unreadable candidate is never counted absent")
                return 2
            try:
                is_child, cerr = bead_mod.is_child_of(deps, epic)
            except (Exception, SystemExit) as exc:
                print(f"NOT-GATED: bead.py failed resolving the parent-child edge for {cid}: {exc}")
                return 2
            if cerr:
                print(f"NOT-GATED: bead.py failed resolving the parent-child edge for {cid}: {cerr}")
                return 2
            if is_child:
                open_count += 1

    if open_count > 0:
        print(f"REFUSED children-open {open_count}: {open_count} non-closeout child(ren) of {epic} still open")
        return 1

    if any("Done when:" in ln for ln in lines):
        epic_row = _br_json(["show", epic, "--json"])
        if epic_row is None:
            print(f"NOT-GATED: br show refused for {epic} — coverage cannot be judged")
            return 2
        if isinstance(epic_row, list):
            epic_row = epic_row[0] if epic_row else {}
        epic_at = (epic_row.get("created_at") or "") if isinstance(epic_row, dict) else ""
        if not epic_at:
            print(f"NOT-GATED: {epic} carries no created_at — coverage cannot be judged")
            return 2
        if epic_at >= _COVERAGE_CUTOVER:
            cov_rc, cov_lines = _coverage_result(plan, epic)
            if cov_rc == 1:
                print(f"REFUSED coverage-gap: a plan Done when line reached no child of {epic}")
                for ln in cov_lines:
                    print(ln)
                return 1
            if cov_rc != 0:
                print(f"NOT-GATED: plan-coverage.sh — {' '.join(cov_lines)}")
                return 2

    if check_only:
        print(f"WOULD-DELIVER: {plan} — every non-closeout child of {epic} closed")
        return 0

    ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    werr = _fm_write(plan, [("delivered", ts)])
    if werr:
        print(f"NOT-GATED: {plan} carries no frontmatter block to stamp")
        return 2
    print(f"DELIVERED: {plan} — delivered: {ts}")
    return 0


def cmd_plan(args):
    """CLI handler for `ac plan`."""
    if not args or args[0] in ("-h", "--help"):
        print(_HELP_TEXT.strip())
        return 0
    sub, rest = args[0], args[1:]
    if sub == "approve":
        return _cmd_approve(rest)
    if sub == "ready":
        return _cmd_ready(rest)
    if sub == "check":
        return _cmd_check(rest)
    if sub == "coverage":
        return _cmd_coverage(rest)
    if sub == "deliver":
        return _cmd_deliver(rest)
    if sub == "layer":
        return _cmd_layer(rest)
    print(f"NOT-GATED: unknown mode '{sub}' — expected approve | ready | check | coverage | deliver | layer")
    return 2
