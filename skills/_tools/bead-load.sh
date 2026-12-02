#!/usr/bin/env bash
# bead-load.sh — the ONE Python loader for bead.py. SOURCED, never executed.
#
# Every shell tool that reads a bead runs a small Python program of its own. `bead_python`
# prints the loader those programs share; a caller writes
# `{ bead_python; cat <<'PY' … PY; } > "$prog"` (or `python3 -c "$(bead_python)"'…'`), keeps
# only its own body, and calls `load_bead()` from it.
#
# The loader reads the module from `BEAD_PY_PATH`, the caller's own resolved bead.py. The
# test-only override `BEAD_MODULE_PATH` (the seam bead-capture-guard.py's own loader uses)
# replaces it: a nonexistent path drives the crash-path fixture without touching the real
# file in a shared checkout. It is read here and nowhere else. A load failure raises; the
# caller's `__main__` maps it to exit 2 under its own refusal token (NOT-GATED or
# NOT-CHECKED), so that mapping stays with the caller.
#
# SOURCING GOTCHA: sets NO shell option and NO trap at top level. this file is sourced into
# other scripts (diff-closure.sh, swarm-commit.sh), which set their own; a leaked option changes its control flow invisibly
# (br-call.sh's own contract).
#
# Usage: bead_python    # prints the loader source on stdout

bead_python() {
  cat <<'PY'
import importlib.util, os


def load_bead():
    path = os.environ.get("BEAD_MODULE_PATH") or os.environ["BEAD_PY_PATH"]
    spec = importlib.util.spec_from_file_location("bead", path)
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot load bead.py at {path!r}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


PY
}
