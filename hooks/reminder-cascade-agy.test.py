#!/usr/bin/env python3
# ASSURANCE-ROLE: test-harness
# CALLER: python3 hooks/reminder-cascade-agy.test.py (developer / CI unit test)
"""Unit tests for hooks/reminder-cascade-agy.py."""

from __future__ import annotations

import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path

MOD_PATH = Path(__file__).resolve().parent / "reminder-cascade-agy.py"
SPEC = importlib.util.spec_from_file_location("reminder_cascade_agy", MOD_PATH)
assert SPEC and SPEC.loader
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)


class ReminderCascadeAgyTests(unittest.TestCase):
    def test_skips_nonzero_invocation(self) -> None:
        raw = json.dumps({"invocationNum": 2, "cwd": str(Path.home())})
        self.assertEqual(mod.run_adapter(raw), {})

    def test_injects_on_invocation_zero(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            home = Path(td)
            (home / ".agents").mkdir()
            (home / ".agents" / "reminder.md").write_text("Footer: test line\n", encoding="utf-8")
            proj = home / "repo"
            proj.mkdir()
            old_home = os.environ.get("HOME")
            os.environ["HOME"] = str(home)
            try:
                raw = json.dumps({"invocationNum": 0, "cwd": str(proj)})
                out = mod.run_adapter(raw)
            finally:
                if old_home is None:
                    os.environ.pop("HOME", None)
                else:
                    os.environ["HOME"] = old_home
        steps = out.get("injectSteps")
        self.assertIsInstance(steps, list)
        assert isinstance(steps, list) and len(steps) == 1
        msg = steps[0]["systemMessage"]["systemMessage"]
        self.assertIn("<reminder>", msg)
        self.assertIn("Footer: test line", msg)

    def test_malformed_stdin_fails_open(self) -> None:
        self.assertEqual(mod.run_adapter("{not json"), {})


if __name__ == "__main__":
    unittest.main()
