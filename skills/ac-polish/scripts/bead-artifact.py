#!/usr/bin/env python3
"""bead-artifact.py — export a bead set to ONE polish artifact, and write it back.

ac-polish bead mode measures a file. This is the sole sanctioned way to build that file
and to land it again.

Both halves FAIL CLOSED. A setup error is NOT-GATED, never a silent no-op; a partial write
is reported and exits non-zero.

A CLOSED bead is a record, never an artifact: export REFUSES a closed id and writes nothing;
writeback REFUSES a bead that closed since export. Each exported block carries `base:`, the
sha256 of the live title+body at export; writeback compares it to the board FIRST and REFUSES
the whole set when any bead moved (another session edited it) — re-export, re-run, never
overwrite. Measured 2026-09-15: a writeback landed a body exported 90 minutes earlier and
reverted a refine another session had made in between.

Lifecycle labels (`refined` / `unrefined`) are NEVER written here directly. `skills/_tools/stamp-refined.sh`
owns that pair. An artifact holds the label snapshot taken at export and must not restore it.
Writeback also syncs the dependency graph to what the bodies declare: every `## Consumes`
line becomes a `blocks` edge if it is missing. ADDITIVE ONLY — an edge with no line is
reported, never removed.

What writeback --apply DOES do is run the RESTAMP SWEEP after landing the bodies: every
implementable bead in the artifact is re-gated through `stamp-refined.sh` (the sole writer),
so a conforming stamp is refreshed under today's contract and a stale one is stripped by the
gate's own downgrade leg. "Restamped on sight, never grandfathered" is a mechanism, not prose.
A human-gate bead never carries `refined` (a ruled exemption) and the sweep skips it outright,
never miscounting it as a refusal. Any OTHER sweep refusal now fails the whole writeback
(non-zero exit) — a refusal inside the sweep is the gate working, not a silent pass.

Export runs `skills/_tools/bead.py check` on every id — the one refusing command for every
measurable bead rule — but polish is the repair lane: a REFUSED verdict no longer blocks the
export. The bead is written anyway and the refusal is printed to stderr in full, never into
the artifact: a stored verdict goes stale the moment round 1 repairs the body, and `validate`
gives the live one each round (ac-m9y4.8 gated the whole set; a repair lane cannot be refused
into the one tool that repairs it). Fail-closed still holds for a check that could not RUN: bead.py missing, unrunnable, or
crashing is NOT-GATED and aborts the whole export, writing nothing.

The dry run walks the same branches as the write and withholds only the `br` call. A dry run
that skips a branch cannot gate it.

Usage:
  bead-artifact.py export    --out <dir> --ids <id>[,<id>...]
  bead-artifact.py writeback --artifact <path> [--apply]
  bead-artifact.py validate  --artifact <path>

`validate` is read-only (no board, no `br`): it splits the artifact with the same `parse()`
writeback uses, reads each block's type and labels off its meta-header with
`bead.parse_meta_header`, and runs `bead.py check` on the block's own meta-header line plus its
description (a scratch file, so the check reads type and labels the way a real export carries
them) with the caller's cwd. It prints one verdict per bead — OK, RED (a content leg refused) or CANNOT-CHECK
(the check could not run, or the block has no readable meta-header) — and a CANNOT-CHECK is
never a pass.

Run from the repo whose `.beads/` you mean — `br` resolves the board from the CWD.

Exit 0 all good · 1 at least one bead failed (`validate`: any RED) · 2 NOT-GATED (nothing was
attempted; `validate`: any CANNOT-CHECK and no RED).
"""
import argparse
import os
import re
import subprocess
import sys
import tempfile

LIFECYCLE_LABELS = {"refined", "unrefined"}

# The sole sanctioned writer of the `refined`/`unrefined` pair (owner-hosted at
# skills/_tools/). Resolved off THIS file's location so the sweep works from any repo
# whose skills are the registry or a symlinked copy of it. Deliberately NOT
# env-overridable: an environment-controlled path reaching subprocess is taint.
STAMP_REFINED = str(__import__("pathlib").Path(__file__).resolve().parents[2] / "_tools" / "stamp-refined.sh")

# The one bead reader (ac-m9y4.8): the dependency-edge axis (`blocking_deps` below) and the
# certify-before-write gate (`certify` below) both route through skills/_tools/bead.py rather
# than a second copy of either rule. Same resolution construction as STAMP_REFINED above.
_TOOLS_DIR = os.path.dirname(STAMP_REFINED)
sys.path.insert(0, _TOOLS_DIR)
import bead  # noqa: E402

BEAD_PY = os.path.join(_TOOLS_DIR, "bead.py")

DELIM = re.compile(r"<!-- BEAD:([^ ]+) -->\n(.*?)\n<!-- /BEAD:\1 -->", re.S)

# Export no longer writes these header lines; an artifact exported before that still carries
# them, so `parse()` keeps stripping them on the way back in — they never reach a description.
CHECK_LINE = re.compile(r"^<!--\s*CHECK:.*-->\s*$")

# `## Consumes` is one `- <blocker-id> -> <artifact>` per line or the single word `none`
# (bead-schema.md), and every line pairs with a dependency edge. The unicode arrow is
# accepted too because live beads carry both spellings.
CONSUMES_SECTION = re.compile(r"^##[ \t]+Consumes[ \t]*$(.*?)(?=^##[ \t]|\Z)", re.M | re.S)
CONSUMES_LINE = re.compile(r"^-[ \t]+(\S+)[ \t]+(?:->|→)[ \t]", re.M)
CONSUMES_PLACEHOLDER = re.compile(r"<[^>\n]+>")


def unresolved_consumes_placeholders(description):
    """Unresolved `<...>` tokens in blocker ids declared by `## Consumes`.

    Only the id before the arrow matters: that is the token writeback passes to
    `br dep add`. A literal placeholder there would otherwise reach a partial writeback,
    so export refuses the whole set before it writes an artifact.
    """
    section = CONSUMES_SECTION.search(description or "")
    if not section:
        return []
    out = []
    for blocker in CONSUMES_LINE.findall(section.group(1)):
        if CONSUMES_PLACEHOLDER.search(blocker) and blocker not in out:
            out.append(blocker)
    return out


def die(code, msg):
    print(f"bead-artifact: {msg}", file=sys.stderr)
    sys.exit(code)


def br(args):
    return bead._run_br(args)


def require_board():
    """Refuse before touching anything if `br` cannot see a board from here."""
    rc, _, err = br(["list", "--json", "--limit", "1"])
    if rc != 0:
        die(2, f"NOT-GATED — `br` cannot resolve a board from {os.getcwd()!r} (rc={rc}). "
               f"Run from the repo that owns the `.beads/` you mean. Nothing was attempted."
               f"\n  br said: {err.strip()[:300]}")


def base_digest(live):
    """sha256 of the live title+body — the export snapshot writeback checks freshness against.
    Comments and labels are excluded on purpose: a receipt comment must not read as a move."""
    import hashlib
    blob = (live.get("title") or "") + "\n" + (live.get("description") or "")
    return hashlib.sha256(blob.encode("utf-8")).hexdigest()[:16]


def show(bead_id):
    return bead.read_bead(bead_id)


def certify(bead_id, timeout=600):
    """Run `bead.py check <id>` before a write lands (ac-m9y4.8) — the one refusing command
    for every measurable bead rule. Fail-closed: bead.py missing, unrunnable, or crashing is
    NOT-GATED (2), never read as a pass; a content refusal is 1. Returns (code, message) —
    `message` is None on a clean 0.

    `timeout` (default 600s, not 60): bead.py's own `run_probe` already bounds each
    INDIVIDUAL probe at 60s (its own default), and a bead can carry more than one — an outer
    bound equal to the per-probe bound turned the FIRST multi-probe bead's export NOT-GATED
    the moment its probes' combined runtime crossed 60s, even though every probe finished
    inside its own legitimate bound. 600s is the same outer ceiling stamp-refined.sh's own
    `bead.py check` gate wraps with — one number, one reasoning, both call sites. A test
    shortens it to exercise the crash/timeout path without an actual multi-minute wait."""
    if not os.path.isfile(BEAD_PY):
        return 2, f"bead.py not found at {BEAD_PY!r} — nothing was certified"
    try:
        r = subprocess.run(
            [sys.executable, BEAD_PY, "check", bead_id],
            capture_output=True, text=True, timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 2, f"bead.py check crashed: {exc}"
    out = (r.stdout or "") + (r.stderr or "")
    # An uncaught exception in bead.py exits 1 by Python's own default — the SAME code a
    # legitimate content REFUSED carries. The traceback signature is the only thing that
    # tells the two apart, so a crash is never silently read as a content refusal.
    if r.returncode not in (0, 1, 2) or "Traceback (most recent call last)" in out:
        return 2, f"bead.py check crashed (exit {r.returncode}): {out.strip()[:300]}"
    if r.returncode != 0:
        return r.returncode, out.strip()
    return 0, None


def cmd_export(args):
    require_board()
    ids = [i.strip() for i in args.ids.split(",") if i.strip()]
    if not ids:
        die(2, "NOT-GATED — --ids named no beads")
    os.makedirs(args.out, exist_ok=True)
    path = os.path.join(args.out, "artifact.md")

    blocks, failed, skipped_inprog = [], [], []
    for bead_id in ids:
        d, err = show(bead_id)
        if d is None:
            failed.append((bead_id, err))
            continue
        if d.get("status") == "closed":
            failed.append((bead_id, "closed — a closed description is a record of what shipped, "
                                    "never a polish artifact; export the epic's OPEN children"))
            continue
        if d.get("status") == "in_progress":
            skipped_inprog.append(bead_id)
            print(f"bead-artifact: SKIP IN-PROGRESS {bead_id} — actively claimed by a worker; "
                  "omitted from polish artifact", file=sys.stderr)
            continue
        ov = bead.origin_violation(d.get("labels") or [])
        if ov:
            failed.append((bead_id, f"unpolishable ({ov}) — add origin:<skill> before export"))
            continue
        placeholders = unresolved_consumes_placeholders(d.get("description") or "")
        if placeholders:
            failed.append((bead_id, "unresolved Consumes placeholder "
                                    f"{', '.join(repr(p) for p in placeholders)} — resolve it "
                                    "to a real bead id before export"))
            continue
        code, msg = certify(bead_id)
        if code == 2:
            die(2, f"NOT-GATED — bead.py could not certify {bead_id}: {msg}")
        # A REFUSED (code 1) verdict is NOT a reason to withhold the bead — polish is the
        # repair lane, and the beads `bead.py check` refuses are exactly the ones a repair
        # round must be able to take. Say it on stderr and write the bead anyway; only
        # NOT-GATED (above) still aborts the whole export.
        labels = ",".join(d.get("labels") or []) or "none"
        header = [
            f"<!-- BEAD:{bead_id} -->",
            f"# {bead_id} — {d.get('title', '')}",
            f"type: {d.get('issue_type')} · priority: {d.get('priority')} · labels: {labels}"
            f" · base: {base_digest(d)}",
        ]
        if code == 1:
            print(f"bead-artifact: CHECK REFUSED {bead_id} — {msg}", file=sys.stderr)
        blocks += header + [
            "",
            (d.get("description") or "").rstrip(),
            "",
            f"<!-- /BEAD:{bead_id} -->",
            "",
        ]

    # A bead missing from the artifact is a bead no round ever reads: it converges clean
    # and stamps unread. Write nothing rather than write a partial set.
    if failed:
        for bead_id, err in failed:
            print(f"bead-artifact: FAIL {bead_id} — {err}", file=sys.stderr)
        die(1, f"REFUSED — {len(failed)} of {len(ids)} beads did not resolve; "
               f"{path} was NOT written.")

    if not blocks:
        die(1, f"REFUSED — all {len(ids)} requested bead(s) are in_progress; "
               f"{path} was NOT written.")

    with open(path, "w") as fh:
        fh.write("\n".join(blocks) + "\n")
    exported_n = len(ids) - len(skipped_inprog)
    tail = f" ({len(skipped_inprog)} skipped in_progress)" if skipped_inprog else ""
    print(f"bead-artifact: EXPORTED {exported_n} beads -> {path}{tail}")
    return 0


def parse(path):
    with open(path) as fh:
        txt = fh.read()
    out = []
    for m in DELIM.finditer(txt):
        bead_id, body = m.group(1), m.group(2)
        lines = body.split("\n")
        if not lines[0].startswith("# "):
            die(2, f"NOT-GATED — block {bead_id} has no '# <id> — <title>' line; "
                   "the artifact is malformed and nothing was written.")
        head = lines[0][2:]
        title = head.split(" — ", 1)[1] if " — " in head else head
        rest = lines[2:]
        # An older export left `<!-- CHECK: ... -->` lines directly after the meta line
        # (header area, before the blank line + description) — writeback ignores them; they
        # must never land in the description it writes back.
        i = 0
        while i < len(rest) and CHECK_LINE.match(rest[i]):
            i += 1
        desc = "\n".join(rest[i:]).strip() + "\n"
        out.append((bead_id, title, desc))
    if not out:
        die(2, f"NOT-GATED — no BEAD blocks found in {path}")
    return out


def artifact_labels(meta_line):
    m = re.search(r"labels:\s*(.+?)\s*(?:·\s*base:.*)?$", meta_line)
    if not m or m.group(1).strip() == "none":
        return set()
    return {x.strip() for x in m.group(1).split(",") if x.strip()}


def parse_consumes(description):
    """The blocker ids a description's `## Consumes` section declares, in order, deduped.

    Pure: no `br`, no I/O. Delegates parsing to `bead.consumes(bead.section(...))`.
    """
    out = []
    for entry in bead.consumes(bead.section(description or "", "Consumes")):
        blocker = entry.get("blocker")
        if blocker and blocker not in out:
            out.append(blocker)
    return out


def missing_edges(consumes, existing):
    """Declared blockers that have no blocking edge yet. Pure, and ONE-DIRECTIONAL.

    An edge with no Consumes line is NOT a missing edge and never comes back through here:
    writeback is additive on edges and reports the other direction instead. A polish reader
    reads one artifact; it cannot see why an edge it did not write exists, so deleting one
    on its say-so would destroy board state no round measured.
    """
    have = set(existing)
    return [b for b in consumes if b not in have]


def sync_edges(plan, dry, failed):
    """Wire every `## Consumes` line to its dependency edge — `br dep add <bead> <blocker>`.

    Bodies land without edges otherwise: a reader that adds a Consumes line writes a blocker
    the board never learns about (measured 2026-09-06 on ac-wp8i.3, three declared blockers,
    zero edges). ADDITIVE ONLY — the reverse direction is REPORTED, never removed.
    """
    added, would, orphans = 0, [], []
    for bead_id, consumes, existing in plan:
        for blocker in missing_edges(consumes, existing):
            if dry:
                would.append(f"{bead_id}->{blocker}")
                continue
            rc, _, err = br(["dep", "add", bead_id, blocker])
            if rc != 0:
                failed.append((bead_id, f"dep add {blocker} exited {rc}: {err.strip()[:200]}"))
                continue
            added += 1
        orphans += [f"{bead_id}->{b}" for b in existing if b not in consumes]
    tail = (f"{len(orphans)} edge(s) without a Consumes line: " + ", ".join(orphans)
            if orphans else "0 edge(s) without a Consumes line")
    if dry:
        print(f"bead-artifact: DRY  EDGES would add {len(would)}: "
              f"{', '.join(would) or '-'}; {tail}")
    else:
        print(f"bead-artifact: EDGES — added {added}; {tail}")


def blocking_deps(live):
    """The ids this bead is BLOCKED BY. `parent-child` is not a blocker and never a Consumes
    line, so counting it would report every child's own epic as an unpaired edge. Delegates
    the axis select to bead.py (ac-m9y4.8) — the one home for it."""
    return bead.blocking_ids(live)


def restamp_sweep(bead_ids, live_by_id=None):
    """Re-gate every implementable bead through stamp-refined.sh (the sole writer).

    Decisions are skipped: element 4 exempts them and a receipt records polish,
    not implement-readiness. A human-gate bead is skipped too — it never carries
    `refined` (a ruled exemption), so running it through the gate would only ever
    miscount as a refusal. Epics are NOT skipped: an epic's `refined` means what it
    means on a child (D4) — a probe-less epic is DOWNGRADED by the gate's own downgrade
    leg and returns to the refine lane. Outcomes: STAMPED (conforming), DOWNGRADED
    (stale stamp stripped by the gate's own downgrade leg), or a routed-around refusal
    (rc 2). A downgrade is the gate working, not an error — but a REFUSAL is the gate
    failing, and the caller must not read it as a clean writeback: this returns the
    refused count for `cmd_writeback` to exit non-zero on.
    """
    targets = []
    for bead_id in bead_ids:
        if live_by_id is not None and bead_id in live_by_id:
            live, err = live_by_id[bead_id], None
        else:
            live, err = show(bead_id)
        if live is None:
            print(f"bead-artifact: RESTAMP SKIP {bead_id} — could not re-read: {err}")
            continue
        if live.get("issue_type") == "decision":
            continue
        if "human-gate" in (live.get("labels") or []):
            print(f"bead-artifact: RESTAMP SKIP {bead_id} — human-gate never carries "
                  f"refined (a ruled exemption)")
            continue
        targets.append(bead_id)
    if not targets:
        print("bead-artifact: RESTAMP SWEEP — no implementable beads to re-gate.")
        return 0
    print(f"bead-artifact: RESTAMP SWEEP — re-gating {len(targets)} implementable "
          f"bead(s) through stamp-refined.sh:")
    stamped = downgraded = refused = 0
    for bead_id in targets:
        # cwd is EXPLICIT, never left to ambient inheritance: STAMP_REFINED above is a
        # TOOL path (this file's own location, correct there — it works from any repo
        # whose skills are the registry or a symlinked copy of it), but the subprocess's
        # cwd is what stamp-refined.sh's own `bead.py check` gate resolves ITS repo root
        # from (`git rev-parse --show-toplevel`, no cd of its own). `os.getcwd()` is
        # this process's own cwd — wherever the CALLER (ac-polish, invoked from inside
        # the consuming app) actually is — never STAMP_REFINED's directory.
        r = subprocess.run(
            ["bash", STAMP_REFINED, bead_id], capture_output=True, text=True, cwd=os.getcwd(),
        )
        out = (r.stdout or "") + (r.stderr or "")
        if "STAMPED" in out:
            stamped += 1
            print(f"  STAMPED    {bead_id}")
        elif "DOWNGRADED" in out:
            downgraded += 1
            print(f"  DOWNGRADED {bead_id} — stale stamp stripped; returns to the refine lane")
        else:
            refused += 1
            first = next((ln for ln in out.splitlines() if ln.strip()), "(no output)")
            print(f"  REFUSED    {bead_id} — {first.strip()[:160]}")
    print(f"bead-artifact: RESTAMP RESULT — {stamped} stamped, {downgraded} downgraded, "
          f"{refused} refused.")
    return refused


def cmd_writeback(args):
    require_board()
    beads = parse(args.artifact)
    with open(args.artifact) as fh:
        raw = fh.read()
    dry = not args.apply
    failed = []
    edge_plan = []

    # FRESHNESS GATE — before a single write. Every block's `base:` is the live title+body
    # digest at export; a bead whose board body differs was edited by someone else since,
    # a bead that closed since is a record, and an in_progress bead is actively claimed by a
    # worker. By default, one moved/closed/in_progress bead REFUSES the whole set with nothing
    # written. With --skip-stale, stale beads are skipped so concurrent work never wastes
    # cleanly-polished sibling beads.
    stale = []
    fresh_beads = []
    live_by_id = {}
    for bead_id, title, desc in beads:
        m = re.search(rf"<!-- BEAD:{re.escape(bead_id)} -->\n[^\n]*\n([^\n]*)", raw)
        meta = m.group(1) if m else ""
        b = re.search(r"·\s*base:\s*([0-9a-f]{16})", meta)
        live, err = show(bead_id)
        if live is None:
            stale.append((bead_id, f"could not re-read: {err}"))
        elif live.get("status") == "closed":
            stale.append((bead_id, "closed since export — a closed description is a record, never rewritten"))
        elif live.get("status") == "in_progress":
            stale.append((bead_id, "in_progress since export — actively claimed by a worker, never overwritten"))
        elif not b:
            stale.append((bead_id, "no `base:` snapshot in the artifact — re-export with the current script"))
        elif b.group(1) != base_digest(live):
            stale.append((bead_id, f"moved since export (board {base_digest(live)} vs export {b.group(1)}) "
                                   "— another writer edited it; re-export and re-run, never overwrite"))
        else:
            live_by_id[bead_id] = live
            fresh_beads.append((bead_id, title, desc))
    if stale:
        tag = "SKIP STALE" if args.skip_stale else "STALE"
        for bead_id, why in stale:
            print(f"bead-artifact: {tag} {bead_id} — {why}", file=sys.stderr)
        if not args.skip_stale or not fresh_beads:
            die(1, f"REFUSED stale-artifact — {len(stale)} of {len(beads)} beads moved, closed, "
                   "or in_progress since export. NOTHING was written.")
    beads = fresh_beads

    for bead_id, title, desc in beads:
        live = live_by_id[bead_id]
        have = set(live.get("labels") or [])
        edge_plan.append((bead_id, parse_consumes(desc), blocking_deps(live)))

        m = re.search(rf"<!-- BEAD:{re.escape(bead_id)} -->\n[^\n]*\n([^\n]*)", raw)
        want = artifact_labels(m.group(1)) if m else set()
        add = sorted((want - have) - LIFECYCLE_LABELS)
        title_changed = title != live.get("title")

        if dry:
            print(f"bead-artifact: DRY  {bead_id:46} desc={len(desc)}B "
                  f"title={'CHANGED' if title_changed else 'same'} +labels={add or '-'}")
            continue

        # The description goes through --description-file, NEVER inline -d: a body
        # carrying backticks or angle brackets must not be re-scanned by a shell, and
        # br 0.5.10+ REFUSES an update that clears a non-empty body or keeps it under
        # half its length unless --force is passed (rc 4) — a shallower cut passes
        # silently while polish routinely SHORTENS bodies. So --force rides ONLY a
        # shrink (new shorter than current), and every shrink is printed per bead.
        fd, desc_path = tempfile.mkstemp(prefix="ac-bead-", suffix=".md", text=True)
        try:
            with os.fdopen(fd, "w") as fh:
                fh.write(desc)
            current = live.get("description") or ""
            shrink = len(desc) < len(current)
            cmd = ["update", bead_id, "--description-file", desc_path]
            if shrink:
                cmd.append("--force")
            rc, _, err = br(cmd)
        finally:
            os.unlink(desc_path)
        if rc != 0:
            failed.append((bead_id, f"description write exited {rc}: {err.strip()[:200]}"))
            continue
        if title_changed:
            rc, _, err = br(["update", bead_id, "--title", title])
            if rc != 0:
                failed.append((bead_id, f"title write exited {rc}: {err.strip()[:200]}"))
                continue
        for label in add:
            rc, _, err = br(["label", "add", bead_id, label])
            if rc != 0:
                failed.append((bead_id, f"label add {label!r} exited {rc}"))
        if add:
            live_by_id[bead_id] = dict(live, labels=sorted(have | set(add)))
        tail = f" shrink={len(current)}B->{len(desc)}B" if shrink else ""
        print(f"bead-artifact: WROTE {bead_id:46} +labels={add or '-'}{tail}")

    # Bodies are landed; the edges the bodies DECLARE are landed next, before the restamp
    # sweep re-gates anything. A dep-add failure is a writeback failure — same count, same
    # exit — because a Consumes line whose edge does not exist is a lie the board tells.
    sync_edges(edge_plan, dry, failed)

    if failed:
        for bead_id, err in failed:
            print(f"bead-artifact: FAIL {bead_id} — {err}", file=sys.stderr)
        die(1, f"REFUSED — {len(failed)} of {len(beads)} beads failed. "
               "The board is PARTIALLY written; re-run after fixing the cause.")

    if dry:
        sweepable = 0
        for bead_id, _, _ in beads:
            live = live_by_id[bead_id]
            if live.get("issue_type") != "decision" \
                    and "human-gate" not in (live.get("labels") or []):
                sweepable += 1
        print(f"bead-artifact: DRY  RESTAMP SWEEP would re-gate {sweepable} implementable "
              f"bead(s) through stamp-refined.sh after --apply.")
        verb = "DRY RUN over"
        tail = " — pass --apply to write."
        count = len(beads)
    else:
        refused = restamp_sweep([bead_id for bead_id, _, _ in beads], live_by_id=live_by_id)
        if refused:
            die(1, f"REFUSED — the restamp sweep refused {refused} bead(s). The bodies and "
                   "edges landed above; re-gating did not. See RESTAMP RESULT above, fix the "
                   "cause, and re-run stamp-refined.sh on the named id(s).")
        verb = "WRITEBACK COMPLETE —"
        tail = ", 0 failures."
        count = len(beads)
    print(f"\nbead-artifact: {verb} {count} beads{tail}")
    return 0


def cmd_validate(args):
    """Read-only per-bead VALIDATE: `bead.py check` on every block of the artifact.

    Never touches the board — no `require_board()`, no `br`. Returns 0 (every bead OK), 1 (any
    RED) or 2 (a CANNOT-CHECK and no RED): a check that could not run is never read as a pass,
    and a RED outranks it because a RED is a finding the caller can act on this round."""
    beads = parse(args.artifact)
    with open(args.artifact) as fh:
        raw = fh.read()
    red = cannot = 0
    for bead_id, _title, desc in beads:
        m = re.search(rf"<!-- BEAD:{re.escape(bead_id)} -->\n[^\n]*\n([^\n]*)", raw)
        itype, labels = bead.parse_meta_header(m.group(1) if m else "")
        if itype is None:
            cannot += 1
            print(f"bead-artifact: VALIDATE CANNOT-CHECK {bead_id} — no `type: ... labels: ...` "
                  "meta-header on the block, so its type and labels cannot be read")
            continue
        fd, path = tempfile.mkstemp(prefix="ac-bead-validate-", suffix=".md", text=True)
        try:
            with os.fdopen(fd, "w") as fh:
                # The block's own meta-header line, then the description: the file form
                # `bead.py check` reads type and labels from (`parse_meta_header`).
                fh.write(m.group(1) + "\n" + desc)
            # In-process fast path when BEAD_PY is the imported bead.py (eliminates N Python
            # subprocess startups per polish round); falls back to subprocess when tests stub BEAD_PY.
            if BEAD_PY == os.path.join(_TOOLS_DIR, "bead.py"):
                import contextlib
                import io
                buf = io.StringIO()
                with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
                    rc = bead.cmd_check(path)
                out = buf.getvalue().strip()
            else:
                r = subprocess.run([sys.executable, BEAD_PY, "check", path],
                                   capture_output=True, text=True, cwd=os.getcwd())
                rc = r.returncode
                out = ((r.stdout or "") + (r.stderr or "")).strip()
        finally:
            os.unlink(path)
        if rc == 0:
            print(f"bead-artifact: VALIDATE OK {bead_id}")
            continue
        verdict = "RED" if rc == 1 else "CANNOT-CHECK"
        if rc == 1:
            red += 1
        else:
            cannot += 1
        print(f"bead-artifact: VALIDATE {verdict} {bead_id} (exit {rc})")
        for line in out.splitlines():
            print(f"  {line}")
    print(f"bead-artifact: VALIDATE RESULT — {len(beads) - red - cannot} ok, {red} red, "
          f"{cannot} cannot-check.")
    return 1 if red else 2 if cannot else 0


def main():
    ap = argparse.ArgumentParser(prog="bead-artifact.py")
    sub = ap.add_subparsers(dest="cmd", required=True)

    e = sub.add_parser("export", help="export a bead set to one artifact")
    e.add_argument("--out", required=True, help="directory to write artifact.md into")
    e.add_argument("--ids", required=True, help="comma-separated bead ids")

    w = sub.add_parser("writeback", help="write an artifact back to the board")
    w.add_argument("--artifact", required=True)
    w.add_argument("--apply", action="store_true", help="actually write (default: dry run)")
    w.add_argument("--skip-stale", action="store_true",
                   help="skip moved/closed/in_progress beads and land the remaining fresh beads")

    v = sub.add_parser("validate", help="read-only per-bead bead.py check of an artifact")
    v.add_argument("--artifact", required=True)

    args = ap.parse_args()
    sys.exit({"export": cmd_export, "writeback": cmd_writeback, "validate": cmd_validate}[args.cmd](args))


if __name__ == "__main__":
    main()
