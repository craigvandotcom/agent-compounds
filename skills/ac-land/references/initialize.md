# ac-land Phase 0 — initialize mechanics

<!-- mirror: ac-pipeline/references/run-id.md § Prefixes · run-ledger.md § pattern -- edit there first -->

## Live session context (no `_scratch/bead-work-*` or `progress.md` hard-stop)

ac-land runs LAST, after ship, on the resolved trunk branch. Drive Phase 0 directly from live git,
board, and flight-receipt state — never stop waiting for an orphaned `_scratch/bead-work-*/progress.md`
or `/tmp/loop-retro-*` carrier:

```bash
GIT_COMMON="$(git rev-parse --git-common-dir)"
FLIGHT_DIR="${GIT_COMMON}/""ac-flight"

# What beads moved / remain on the board
br list --json

# Recent commits (the session's work)
git log --oneline -20

# Flight receipts and any hand-back notes written during the run
ls -la "$FLIGHT_DIR" 2>/dev/null || echo "no ac-flight receipts"

# Current tree state
git status
git diff --stat
```

If a scratch directory is needed for Phase 2's `retrospective.md`, create or reuse a run-scoped
directory (`ARTIFACTS_DIR` handed by the caller, or `mktemp -d "${TMPDIR:-/tmp}/ac-land.XXXXXX"`)
and substitute the literal resolved path into every sub-agent prompt — never pass a shell variable
name, because sub-agents do not share the parent shell.

## Run ledger

Declare the run ledger per `ac-pipeline/references/run-ledger.md` (pattern + resume doctrine
there), with **each of Phase 1's three sub-steps as its own task** so a resume never skips teardown:

```
TaskCreate (one per section, in run order):
  1. Initialize                            in_progress
  2. File remaining work (1a)              pending
  3. Quality gates (1b)                    pending
  4. Git ops — commit + push (1c)          pending
  5. Learn (retrospective)                 pending
  6. Compound (system upgrades)            pending
  7. Hand off                              pending
  8. Teardown                              pending
```

The section headers map to these tasks 1:1; mark task 1 `completed` now. A compacted conductor
reads the ledger to know whether teardown (task 8) still owes work. If TaskCreate is unavailable
(subagent / fan-out path), track the same 8 sections inline in your working notes; this is a
sanctioned equivalent, not a deviation.