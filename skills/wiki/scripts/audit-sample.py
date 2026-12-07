#!/usr/bin/env python3
"""audit-sample.py — deterministic random claim sampler & run logger for wiki hallucination audits.

WHY: `workflows/hallucination-audit.md` asks an agent to pick 5 random `[[wikilink]]`-cited claims
before tracing them and to record each run. Leaving sampling and logging to prose risks bias and
silent stops. This script draws a seeded uniform sample and appends a machine-readable JSONL stamp.

Usage:
  audit-sample.py sample --wiki-dir <dir> [--n 5] [--seed <str>]
  audit-sample.py record --log <path.jsonl> --seed <str> --sampled N --traceable N --overstated N --untraceable N [--beads id1,id2]

ASSURANCE
  PROBE:      python3 skills/wiki/scripts/audit-sample.test.py
  SCHEDULE:   wiki/workflows/hallucination-audit.md · run-all-proofs.sh
  MODE:       blocking
  ON-FAILURE: closed
"""
import argparse
import datetime
import json
import os
import random
import re
import sys

WIKILINK_RE = re.compile(r"\[\[([^\[\]|#]+)(?:[#|][^\[\]]*)?\]\]")
STATUS_RE = re.compile(r"^status:\s*(draft|canonical)\s*$", re.MULTILINE)


def frontmatter_status(text):
    if not text.startswith("---\n"):
        return None
    end = text.find("\n---", 4)
    if end == -1:
        return None
    m = STATUS_RE.search(text[4:end])
    return m.group(1) if m else None


def collect_claims(wiki_dir):
    claims = []
    for root, dirs, files in os.walk(wiki_dir):
        dirs[:] = sorted(d for d in dirs if not d.startswith("."))
        for name in sorted(files):
            if not name.endswith(".md"):
                continue
            path = os.path.join(root, name)
            rel = os.path.relpath(path, wiki_dir)
            with open(path, "r", encoding="utf-8") as fh:
                text = fh.read()
            if frontmatter_status(text) not in ("draft", "canonical"):
                continue
            in_fm = text.startswith("---\n")
            fm_done = not in_fm
            for lineno, line in enumerate(text.splitlines(), 1):
                if not fm_done:
                    if lineno > 1 and line.strip() == "---":
                        fm_done = True
                    continue
                slugs = WIKILINK_RE.findall(line)
                if slugs:
                    claims.append({
                        "page": rel,
                        "line": lineno,
                        "claim": line.strip(),
                        "slugs": slugs,
                    })
    return claims


def cmd_sample(args):
    if not os.path.isdir(args.wiki_dir):
        print(f"NOT-GATED: wiki directory not found: {args.wiki_dir}", file=sys.stderr)
        return 2
    claims = collect_claims(args.wiki_dir)
    seed = args.seed or datetime.date.today().isoformat()
    rng = random.Random(seed)
    k = min(args.n, len(claims))
    picked = rng.sample(claims, k) if k > 0 else []
    print(json.dumps({
        "seed": seed,
        "pool_size": len(claims),
        "sampled": len(picked),
        "claims": picked,
    }, indent=2, ensure_ascii=False))
    return 0


def cmd_record(args):
    log_dir = os.path.dirname(os.path.abspath(args.log))
    os.makedirs(log_dir, exist_ok=True)
    beads = [b.strip() for b in (args.beads or "").split(",") if b.strip()]
    entry = {
        "date": args.date or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "seed": args.seed,
        "sampled": args.sampled,
        "traceable": args.traceable,
        "overstated": args.overstated,
        "untraceable": args.untraceable,
        "beads": beads,
    }
    with open(args.log, "a", encoding="utf-8") as fh:
        fh.write(json.dumps(entry, separators=(",", ":")) + "\n")
    print(f"audit-sample: recorded run ({args.sampled} sampled, {args.untraceable} untraceable) -> {args.log}")
    return 0


def main():
    ap = argparse.ArgumentParser(prog="audit-sample.py")
    sub = ap.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("sample", help="draw a deterministic random sample of wikilink-cited claims")
    s.add_argument("--wiki-dir", required=True)
    s.add_argument("--n", type=int, default=5)
    s.add_argument("--seed", default="")

    r = sub.add_parser("record", help="append a machine-readable audit run entry to JSONL log")
    r.add_argument("--log", required=True)
    r.add_argument("--seed", required=True)
    r.add_argument("--sampled", type=int, required=True)
    r.add_argument("--traceable", type=int, required=True)
    r.add_argument("--overstated", type=int, required=True)
    r.add_argument("--untraceable", type=int, required=True)
    r.add_argument("--beads", default="")
    r.add_argument("--date", default="")

    args = ap.parse_args()
    sys.exit({"sample": cmd_sample, "record": cmd_record}[args.cmd](args))


if __name__ == "__main__":
    main()
