"""Autopilot config reader (`ac autopilot`, shimmed by `autopilot.sh`)."""
import json
import os
import re
import subprocess
import sys

from ac_cli.core import repo_root

_LEDGER = ".beads/issues.jsonl"


def _notgated(msg):
    print(f"NOT-GATED: autopilot.sh — {msg}", file=sys.stderr)
    return 2


def _usage():
    print("usage: autopilot.sh active | get <key> | protected <path>...", file=sys.stderr)
    return 64


def _normalize_path(path):
    is_abs = path.startswith("/")
    stack = []
    for seg in path.split("/"):
        if seg in ("", "."):
            continue
        if seg == "..":
            if stack and stack[-1] != "..":
                stack.pop()
            elif not is_abs:
                stack.append("..")
        else:
            stack.append(seg)
    out = "/".join(stack)
    if is_abs:
        return f"/{out}"
    return out or "."


def _load_validated_block(verb, cwd=None):
    """Return (rc, block_dict_or_None, protect_str_or_None, file_path)."""
    switch = os.environ.get("AC2_AUTOPILOT") == "1"
    if verb == "active" and not switch:
        return 1, None, None, ""

    root = repo_root(cwd=cwd) or (cwd or os.getcwd())
    fpath = os.path.join(root, ".claude", "factory.json")

    def unreadable(msg):
        if switch:
            return _notgated(msg), None, None, fpath
        return 1, None, None, fpath

    if not os.path.isfile(fpath) or not os.access(fpath, os.R_OK):
        return unreadable(f"cannot read {fpath}")
    try:
        with open(fpath, "r", encoding="utf-8", errors="replace") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return unreadable(f"{fpath} is not valid JSON")

    if not isinstance(data, dict) or "autopilot" not in data:
        return 1, None, None, fpath
    block = data["autopilot"]
    if not isinstance(block, dict):
        return _notgated(f"autopilot in {fpath} is not an object"), None, None, fpath

    enabled = block.get("enabled", False)
    if not isinstance(enabled, bool):
        return _notgated(f"autopilot.enabled in {fpath} is not a boolean"), None, None, fpath
    if verb == "active" and not enabled:
        return 1, None, None, fpath

    mp = block.get("max_priority")
    if isinstance(mp, bool) or not isinstance(mp, int) or mp < 0:
        return (
            _notgated(f"autopilot.max_priority in {fpath} is missing or not a non-negative integer"),
            None,
            None,
            fpath,
        )

    if "implement" in block and not isinstance(block["implement"], bool):
        return _notgated(f"autopilot.implement in {fpath} is not a boolean"), None, None, fpath

    if "width" in block:
        w = block["width"]
        if isinstance(w, bool) or not isinstance(w, int) or w < 1:
            return _notgated(f"autopilot.width in {fpath} is not a positive integer"), None, None, fpath

    if "cap" in block:
        c = block["cap"]
        if isinstance(c, bool) or not isinstance(c, int) or c < 0:
            return _notgated(f"autopilot.cap in {fpath} is not a non-negative integer"), None, None, fpath

    protect = block.get("protect")
    if not isinstance(protect, str) or not protect:
        return _notgated(f"autopilot.protect in {fpath} is missing or empty"), None, None, fpath

    # Validate POSIX ERE via `grep -E` so ERE semantics stay 100% identical.
    r1 = subprocess.run(["grep", "-E", "--", protect], input="", capture_output=True, text=True)
    if r1.returncode == 2:
        return _notgated(f"autopilot.protect in {fpath} is not a valid ERE"), None, None, fpath
    r2 = subprocess.run(["grep", "-qE", "--", protect], input="\n", capture_output=True, text=True)
    if r2.returncode == 0:
        return (
            _notgated(
                f"autopilot.protect in {fpath} matches the empty string, so it would match every path"
            ),
            None,
            None,
            fpath,
        )

    return 0, block, protect, fpath


def cmd_autopilot(args):
    """CLI handler for `ac autopilot`."""
    if not args:
        return _usage()
    if args[0] in ("-h", "--help"):
        print("Usage: ac autopilot active | get <key> | protected <path>...")
        return 0

    verb, rest = args[0], args[1:]
    if verb == "active" and rest:
        return _usage()
    if verb == "get" and (len(rest) != 1 or not rest[0]):
        return _usage()
    if verb == "protected" and not rest:
        return _usage()
    if verb not in ("active", "get", "protected"):
        return _usage()

    rc, block, protect, fpath = _load_validated_block(verb)
    if rc != 0:
        return rc

    if verb == "active":
        return 0

    if verb == "get":
        key = rest[0]
        if key not in block or block[key] is None:
            return 1
        val = block[key]
        print(val if isinstance(val, str) else json.dumps(val))
        return 0

    # protected <path>...
    hit = 1
    for p in rest:
        norm = _normalize_path(p)
        if norm == _LEDGER:
            continue
        r = subprocess.run(["grep", "-qE", "--", protect], input=norm + "\n", capture_output=True, text=True)
        if r.returncode == 0:
            print(p)
            hit = 0
        elif r.returncode != 1:
            return _notgated(f"grep failed on autopilot.protect in {fpath}")
    return hit
