#!/usr/bin/env python3
"""friction-rollup.test.py — fixture harness for friction-rollup.py.

Both polarities on every claim: a stale fixture AND a fresh one, a promotable entry AND
an over-bar `loud` one that must NOT promote, a stamping run AND a default run that must
leave every byte alone. A one-sided case is satisfied by a check that always fires.

Run directly:  python3 skills/skill-builder/scripts/friction-rollup.test.py
Discovered automatically by scripts/run-all-proofs.sh (glob over *.test.py).
"""

import glob
import json
import os
import subprocess
import sys
import tempfile

DIR = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(DIR, "friction-rollup.py")
TODAY = "2026-08-27"

FAILURES = []


def ok(msg):
    print("  PASS: %s" % msg)


def bad(msg):
    print("  FAIL: %s" % msg)
    FAILURES.append(msg)


def check(cond, msg, detail=""):
    ok(msg) if cond else bad("%s%s" % (msg, (" — " + detail) if detail else ""))


def ledger(skill, last_pass, entries, created="2026-01-01", frontmatter=True):
    head = ("---\nskill: %s\ncreated: %s\nlast_pass: %s\nentries: %d\n---\n\n"
            % (skill, created, last_pass, len(entries))) if frontmatter else ""
    return head + "# %s — friction log\n\n" % skill + "\n".join(entries)


def entry(eid, impact="M", frequency="frequent", perceptibility="silent", recurrence=2,
          related="[]", status="open", first_seen="2026-08-20", last_seen=None,
          narrative="it broke."):
    if last_seen is None:
        last_seen = first_seen
    return ("## %s\n- skills: [x]\n- impact: %s\n- frequency: %s\n- perceptibility: %s\n"
            "- recurrence: %s\n- related: %s\n- first_seen: %s\n- last_seen: %s\n"
            "- stage: manual\n- status: %s\n- proposed_fix: fix %s.\n- narrative: %s\n"
            % (eid, impact, frequency, perceptibility, recurrence, related, first_seen,
               last_seen, status, eid, narrative))


def build_root(tmp):
    """A miniature registry: one ledger per case, so every claim has its own subject."""
    def write(skill, text):
        d = os.path.join(tmp, "skills", skill)
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "FRICTIONS.md"), "w", encoding="utf-8") as fh:
            fh.write(text)

    # fresh: scanned 3 days ago, one over-bar promotable entry (2 x 3 x 2 = 12 >= 12)
    write("fresh-skill", ledger("fresh-skill", "2026-08-24",
                                [entry("over-bar", recurrence=2)]))
    # stale: scanned 60 days ago — well past the 21-day obligation
    write("stale-skill", ledger("stale-skill", "2026-06-28",
                                [entry("stale-one", impact="S", frequency="rare",
                                       recurrence=1)]))
    # never visited: a dead sensor that reads live
    write("never-skill", ledger("never-skill", "never", [entry("never-one")]))
    # malformed: no frontmatter at all
    write("broken-skill", ledger("broken-skill", "", [entry("broken-one")],
                                 frontmatter=False))
    # gates: an over-bar LOUD entry (must not promote) + a related pair (one cluster)
    write("gate-skill", ledger("gate-skill", "2026-08-26", [
        entry("loud-big", impact="L", frequency="every-run", recurrence=5,
              perceptibility="loud"),
        entry("promoted-big", recurrence=9, status="promoted"),
        entry("cluster-a", related="[cluster-b]"),
        entry("cluster-b", related="[cluster-a]", impact="S", frequency="rare",
              recurrence=1),
        entry("see-elsewhere", narrative="see over-bar in fresh-skill"),
        entry("unscorable", impact="XL", frequency="sometimes", recurrence="lots"),
    ]))
    # staleness decay: a recurrence-4 friction last seen 90 days ago must rank BELOW a
    # recurrence-1 friction seen today (the friction docket leads with what is burning now).
    # An entry with NO last_seen keeps a 0.5 floor — present but undated is neither
    # rewarded (1.0) nor erased (0.0).
    write("decay-skill", ledger("decay-skill", "2026-08-24", [
        entry("stale-rec4", recurrence=4, first_seen="2026-05-29", last_seen="2026-05-29"),
        entry("fresh-rec1", recurrence=1, first_seen=TODAY, last_seen=TODAY),
        entry("undated-two", recurrence=2, first_seen="2026-08-20",
              narrative="no last_seen recorded on capture.").replace(
                  "- last_seen: 2026-08-20\n", ""),
    ]))
    return tmp


def run(root, *args):
    out = subprocess.run([sys.executable, SCRIPT, "--root", root, "--today", TODAY] + list(args),
                         capture_output=True, text=True, timeout=120)
    return out


def snapshot(root):
    seen = {}
    for dirpath, _, files in os.walk(root):
        for f in files:
            p = os.path.join(dirpath, f)
            with open(p, encoding="utf-8") as fh:
                seen[os.path.relpath(p, root)] = fh.read()
    return seen


def main():
    tmp = tempfile.mkdtemp()
    root = build_root(tmp)

    # --- Case 1: the script runs on fixtures and emits parseable JSON, exit 0 ----------
    res = run(root)
    try:
        doc = json.loads(res.stdout)
        check(res.returncode == 0, "Case 1: rollup exits 0 on a fixture registry",
              "rc=%d stderr=%s" % (res.returncode, res.stderr))
    except json.JSONDecodeError as exc:
        bad("Case 1: stdout is not JSON — %s / stderr=%s" % (exc, res.stderr))
        print("\n%d case(s) FAILED." % len(FAILURES))
        return 1

    # --- Case 2: STALE ledger flagged; FRESH one is not (both polarities) -------------
    by_skill = {s["skill"]: s for s in doc["trends"]["skills"]}
    check(by_skill["stale-skill"]["stale"] and "60 days" in (by_skill["stale-skill"]["stale_reason"] or ""),
          "Case 2a: a ledger last scanned 60 days ago is FLAGGED stale",
          str(by_skill["stale-skill"]))
    check(not by_skill["fresh-skill"]["stale"],
          "Case 2b: a ledger scanned 3 days ago is NOT flagged",
          str(by_skill["fresh-skill"]))

    # --- Case 3: `last_pass: never` is never-visited, not overdue-by-degree ------------
    check(by_skill["never-skill"]["stale"]
          and by_skill["never-skill"]["stale_reason"] == "never-visited",
          "Case 3: 'last_pass: never' is reported as never-visited",
          str(by_skill["never-skill"]))

    # --- Case 4: malformed frontmatter is REPORTED, never a crash ---------------------
    check(any("broken-skill" in m["path"] for m in doc["malformed"]) and res.returncode == 0,
          "Case 4: a ledger with no frontmatter is reported malformed, exit still 0",
          str(doc["malformed"]))

    # --- Case 5: the weight formula and the bar ---------------------------------------
    entries = {e["id"]: e for e in doc["dream"]["entries"]}
    check(entries["over-bar"]["weight"] == 12 and entries["over-bar"]["promotable"],
          "Case 5a: M x frequent x 2 = 12 clears the bar and is promotable",
          str(entries["over-bar"]))
    check(entries["stale-one"]["weight"] == 1 and not entries["stale-one"]["promotable"],
          "Case 5b: S x rare x 1 = 1 does not clear the bar",
          str(entries["stale-one"]))

    # --- Case 6: the perceptibility gate outranks the bar ------------------------------
    check(entries["loud-big"]["weight"] == 60 and not entries["loud-big"]["promotable"],
          "Case 6a: an over-bar `loud` entry scores 60 but is NOT promotable",
          str(entries["loud-big"]))
    check(entries["promoted-big"]["weight"] == 54 and not entries["promoted-big"]["promotable"],
          "Case 6b: an already-`promoted` entry is not re-promoted",
          str(entries["promoted-big"]))

    # --- Case 7: `related` grouping yields ONE cluster, not N near-duplicates ----------
    clusters = {tuple(c["members"]): c for c in doc["dream"]["clusters"]}
    check(("cluster-a", "cluster-b") in clusters,
          "Case 7a: two ids joined by `related` land in ONE cluster",
          str(list(clusters)))
    pair = clusters.get(("cluster-a", "cluster-b"))
    check(pair and pair["promotable"] and pair["max_weight"] == 12,
          "Case 7b: the cluster is over the bar because a MEMBER is (max, not sum)",
          str(pair))

    # --- Case 8: pointer entries and unscorable entries -------------------------------
    check("see-elsewhere" not in entries,
          "Case 8a: a `see <id> in <skill>` pointer entry is not counted",
          str(sorted(entries)))
    check(entries["unscorable"]["weight"] is None
          and entries["unscorable"]["unscorable"]
          and not entries["unscorable"]["promotable"],
          "Case 8b: an entry with junk ordinals is unscorable, not silently zero",
          str(entries["unscorable"]))

    # --- Case 9: entries the last scan never saw --------------------------------------
    check(by_skill["stale-skill"]["entries_since_last_pass"] == ["stale-one"],
          "Case 9a: an entry first seen after the last scan is listed as new",
          str(by_skill["stale-skill"]))
    check(by_skill["never-skill"]["entries_since_last_pass"] == ["never-one"],
          "Case 9b: on a never-visited ledger every entry counts as unseen",
          str(by_skill["never-skill"]))

    # --- Case 10: ONE parse, two views — the views cannot disagree ---------------------
    top = {t["id"]: t["weight"] for t in doc["trends"]["top_by_weight"]}
    check(all(entries[i]["weight"] == w for i, w in top.items()) and top,
          "Case 10: trends' top-by-weight matches the dream view's weights exactly",
          str(top))

    # --- Case 11: READ-ONLY by default — the default run writes NOTHING ---------------
    before = snapshot(root)
    run(root, "--view", "trends")
    check(snapshot(root) == before,
          "Case 11: a default run leaves every ledger byte-identical")

    # --- Case 12: --stamp is the write path, and it stamps EVERY parsed ledger --------
    res = run(root, "--stamp")
    doc2 = json.loads(res.stdout)
    stamped = set(doc2.get("stamped", []))
    check(len(stamped) == 5, "Case 12a: --stamp writes last_pass to all 5 well-formed ledgers",
          str(sorted(stamped)))
    after = snapshot(root)
    check(("last_pass: %s" % TODAY) in after["skills/never-skill/FRICTIONS.md"],
          "Case 12b: a never-visited ledger now carries today's scan date")
    check(after["skills/broken-skill/FRICTIONS.md"] == before["skills/broken-skill/FRICTIONS.md"],
          "Case 12c: a frontmatter-less ledger is left untouched, not repaired blindly")

    # --- Case 13: the stamp clears staleness — the sensor is now falsifiable ----------
    doc3 = json.loads(run(root, "--view", "trends").stdout)
    check(all(not s["stale"] for s in doc3["trends"]["skills"] if s["skill"] != "broken-skill"),
          "Case 13: after a stamped scan no well-formed ledger reads stale",
          str([(s["skill"], s["stale_reason"]) for s in doc3["trends"]["skills"]]))

    # --- Case 14: the live registry parses — the fixtures are not the only subject -----
    live_root = os.path.abspath(os.path.join(DIR, "..", "..", ".."))
    res = subprocess.run([sys.executable, SCRIPT, "--root", live_root, "--view", "trends"],
                         capture_output=True, text=True, timeout=120)
    # DERIVED, never pinned: the threshold used to be `>= 15`, and the Phase-4 cutover archived
    # seven ledgers, so a working parser reading 14 real files failed a stale number. The claim
    # is "every ledger on disk parses" — so count the disk and demand equality.
    on_disk = len(glob.glob(os.path.join(live_root, "skills", "*", "FRICTIONS.md")))
    # Ledgers are adopter-local: a clone without them is an absent subject — a named skip,
    # never a vacuous pass.
    if on_disk == 0:
        print("  SKIP: Case 14: no FRICTIONS.md on disk — adopter-local ledgers absent")
    else:
        try:
            live = json.loads(res.stdout)
            check(res.returncode == 0 and live["ledgers"] == on_disk,
                  "Case 14: the live registry's ledgers parse (%s found, %s on disk)" % (live.get("ledgers"), on_disk),
                  res.stderr)
        except json.JSONDecodeError:
            bad("Case 14: live registry run did not emit JSON — %s" % res.stderr[:400])

    # --- Case 17: --strict fails on an unscorable entry, never on a count mismatch ------
    sroot = os.path.join(tmp, "strict")
    os.makedirs(os.path.join(sroot, "skills", "bad"))
    with open(os.path.join(sroot, "skills", "bad", "FRICTIONS.md"), "w") as fh:
        fh.write(ledger("bad", "never", [entry("free-text", frequency="every build")]))
    check(run(sroot, "--strict").returncode == 3,
          "Case 17a: --strict exits 3 on a free-text frequency")
    with open(os.path.join(sroot, "skills", "bad", "FRICTIONS.md"), "w") as fh:
        fh.write(ledger("bad", "never", [entry("fine")]).replace("entries: 1", "entries: 9"))
    check(run(sroot, "--strict").returncode == 0,
          "Case 17b: --strict passes a scorable ledger whose entries: count is off")

    # --- Case 15: the dream path and the dashboard path cannot disagree ---------------
    # The seam this bead exists to close: two consumers, one computation. Run the two
    # consumer invocations SEPARATELY and demand identical weights, bar and clusters.
    d_only = json.loads(run(root, "--view", "dream").stdout)
    t_only = json.loads(run(root, "--view", "trends").stdout)
    dmap = {e["id"]: e["weight"] for e in d_only["dream"]["entries"]}
    tmap = {t["id"]: t["weight"] for t in t_only["trends"]["top_by_weight"]}
    check(bool(tmap) and all(dmap[i] == w for i, w in tmap.items())
          and d_only["dream"]["threshold"] == doc["dream"]["threshold"]
          and [c["members"] for c in d_only["dream"]["clusters"]]
              == [c["members"] for c in doc["dream"]["clusters"]],
          "Case 15: dream path and dashboard path agree on weights, bar and clusters")

    # --- Case 16: the weight decays on last_seen — the docket leads with what burns now --
    dec = {e["id"]: e for e in doc["dream"]["entries"]}
    check(dec["fresh-rec1"]["weight"] == 6 and dec["stale-rec4"]["weight"] == 0,
          "Case 16a: recurrence-1 seen today scores 6; recurrence-4 seen 90d ago decays to 0",
          str({k: dec[k]["weight"] for k in ("fresh-rec1", "stale-rec4")}))
    ranked = [e["id"] for e in doc["dream"]["entries"]]
    check(ranked.index("fresh-rec1") < ranked.index("stale-rec4"),
          "Case 16b: the fresh recurrence-1 ranks ABOVE the stale recurrence-4",
          "fresh rank %d, stale rank %d" % (ranked.index("fresh-rec1"),
                                             ranked.index("stale-rec4")))
    check(dec["undated-two"]["weight"] == 6,
          "Case 16c: no last_seen is a 0.5 floor (12 x 0.5 = 6), not rewarded, not erased",
          str(dec["undated-two"]["weight"]))

    print()
    if FAILURES:
        print("%d fixture test(s) FAILED." % len(FAILURES))
        return 1
    print("All friction-rollup fixture tests passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
