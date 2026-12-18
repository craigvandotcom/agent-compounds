#!/usr/bin/env python3
"""Antigravity PreInvocation adapter for hooks/reminder-cascade.sh.

Reads Antigravity's camelCase PreInvocation JSON on stdin. Only injects on
invocationNum == 0 (the start of each user turn) so tool-call follow-ups stay
quiet. Returns strict PreInvocationHookResult protojson; fails open with `{}`.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

CASCADE = Path(__file__).resolve().parent / "reminder-cascade.sh"


def run_adapter(raw_stdin: str, cascade_path: Path = CASCADE) -> dict:
    try:
        payload = json.loads(raw_stdin) if raw_stdin.strip() else {}
    except json.JSONDecodeError:
        return {}
    if not isinstance(payload, dict):
        return {}
    if payload.get("invocationNum", 0) != 0:
        return {}

    proj = payload.get("cwd") or ""
    if not proj:
        ws = payload.get("workspacePaths")
        if isinstance(ws, list) and ws and isinstance(ws[0], str):
            proj = ws[0]

    env = os.environ.copy()
    if proj:
        env["CLAUDE_PROJECT_DIR"] = proj
    try:
        res = subprocess.run(
            ["bash", str(cascade_path)],
            env=env,
            capture_output=True,
            text=True,
            timeout=4,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return {}

    text = res.stdout.strip()
    if not text:
        return {}
    return {"injectSteps": [{"systemMessage": {"systemMessage": text}}]}


def main() -> int:
    out = run_adapter(sys.stdin.read())
    sys.stdout.write(json.dumps(out))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
