#!/usr/bin/env python3
# ASSURANCE-ROLE: utility
# CALLER: engine/sync.sh
"""Antigravity PreToolUse adapter for Claude-dialect guards (dcg, bead-capture-guard, skill-edit-guard).

Translates Antigravity's PreToolUse JSON (`{"toolCall": {"name", "args"}, ...}`,
with snake_case tool names: run_command, edit_file, write_file) into Claude's
`{tool_name, tool_input, session_id}` shape, executes the underlying guard, and
normalizes BOTH Claude block dialects (exit 2 + stderr OR stdout JSON deny/block)
into Antigravity's PreToolUse stdout contract: exit 0 + `{"decision": "deny",
"reason": "..."}` (Antigravity fails open on non-zero exit codes).

ASSURANCE
  PROBE:      python3 hooks/agy-pretool-adapter.test.py
  SCHEDULE:   scripts/run-all-proofs.sh · Antigravity PreToolUse hooks
  MODE:       blocking
  ON-FAILURE: closed (emits decision=deny on adapter/target crash)
"""
from __future__ import annotations

import json
import os
import subprocess
import sys

TOOL_MAP = {
    "run_command": "Bash",
    "edit_file": "Edit",
    "write_file": "Write",
}


def translate_payload(raw_stdin: str) -> tuple[dict, str]:
    """Return (claude_payload, project_dir) from Antigravity PreToolUse JSON."""
    try:
        data = json.loads(raw_stdin) if raw_stdin.strip() else {}
    except json.JSONDecodeError:
        return {}, ""
    if not isinstance(data, dict):
        return {}, ""

    # Already Claude-shaped? Pass through cleanly.
    if "tool_name" in data and "tool_input" in data:
        return data, str(data.get("cwd") or "")

    # Antigravity PreToolUse sends {"toolCall": {"id", "name", "args"}, ...};
    # keep legacy top-level toolName/toolInput fallback for older callers.
    tool_call = data.get("toolCall") if isinstance(data.get("toolCall"), dict) else {}
    raw_tool = str(
        tool_call.get("name")
        or data.get("toolName")
        or data.get("tool_name")
        or ""
    )
    tool_name = TOOL_MAP.get(raw_tool, raw_tool)
    raw_input = (
        tool_call.get("args")
        if isinstance(tool_call.get("args"), dict)
        else (data.get("toolInput") or data.get("tool_input") or {})
    )
    if not isinstance(raw_input, dict):
        raw_input = {}

    if tool_name == "Bash":
        tool_input = {
            "command": raw_input.get("CommandLine")
            or raw_input.get("command")
            or ""
        }
    elif tool_name in ("Edit", "Write"):
        tool_input = {
            "file_path": raw_input.get("Path")
            or raw_input.get("file_path")
            or ""
        }
    else:
        tool_input = raw_input

    session_id = str(
        data.get("sessionId")
        or data.get("conversationId")
        or data.get("session_id")
        or ""
    )
    proj = str(data.get("cwd") or "")
    if not proj:
        ws = data.get("workspacePaths")
        if isinstance(ws, list) and ws and isinstance(ws[0], str):
            proj = ws[0]

    return {
        "tool_name": tool_name,
        "tool_input": tool_input,
        "session_id": session_id,
    }, proj


def extract_json_block(stdout_text: str) -> str | None:
    """Return block reason if stdout carries a Claude/dcg JSON deny/block decision."""
    s = stdout_text.strip()
    if not s:
        return None
    try:
        obj = json.loads(s)
    except json.JSONDecodeError:
        return None
    if not isinstance(obj, dict):
        return None
    if obj.get("decision") == "block":
        return str(obj.get("reason") or "blocked by guard")
    hso = obj.get("hookSpecificOutput")
    if isinstance(hso, dict) and hso.get("permissionDecision") == "deny":
        return str(hso.get("permissionDecisionReason") or "denied by guard")
    return None


def emit_deny(reason: str) -> int:
    print(json.dumps({"decision": "deny", "reason": reason.strip() or "blocked by guard"}))
    return 0


def emit_allow() -> int:
    print(json.dumps({"decision": "allow"}))
    return 0


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else list(argv)
    if args and args[0] == "--":
        args = args[1:]
    if not args:
        return emit_deny("agy-pretool-adapter: missing target command")

    raw_stdin = sys.stdin.read()
    claude_payload, proj = translate_payload(raw_stdin)

    env = os.environ.copy()
    if proj:
        env["CLAUDE_PROJECT_DIR"] = proj
    if claude_payload.get("session_id"):
        env.setdefault("CLAUDE_CODE_SESSION_ID", str(claude_payload["session_id"]))

    try:
        res = subprocess.run(
            ["bash", "-c", " ".join(args)] if len(args) == 1 and " " in args[0] else args,
            input=json.dumps(claude_payload),
            env=env,
            capture_output=True,
            text=True,
            timeout=9,
            check=False,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        return emit_deny(f"agy-pretool-adapter: target failed ({exc})")

    if res.returncode == 2:
        return emit_deny(res.stderr or "blocked by guard")

    reason = extract_json_block(res.stdout)
    if reason is not None:
        return emit_deny(reason)

    return emit_allow()


if __name__ == "__main__":
    raise SystemExit(main())
