# ac-land Phase 1 — land mechanics

<!-- mirror: ac-pipeline/references/commit-discipline.md § pathspec canon -- edit there first -->

## 1a. File Remaining Work

- Check for any started-but-unclosed beads: `br list --json` — look for claimed/in-progress items
- For each: if done, close it through `skills/ac-implement/scripts/close-gate.sh` AFTER 1c's commit, never a bare `br close`; else comment where you left off
- Create new beads for any loose ends discovered during the session:
  Bead creation per `beads-standards/reference/bead-conventions.md` — types, unrefined-at-creation, anchor-dedupe, body template.

  ```bash
  # Dedup first: br list --json | grep -i "<keyword>"  — skip if an open match already exists.
  # -t = kind of work (task/bug/investigation; -t bug only for a shipped product defect).
  # unrefined routes the raw bead through ac-polish (bead mode) instead of treating it as already-refined.
  br create "Follow-up: <description>" -t <type> --priority P1 --labels origin:ac-land,followup,unrefined --description "Discovered during bead-work session. Context: ..."
  ```

Mark ledger task 2 `completed`; `TaskUpdate` task 3 `in_progress`.

## 1b. Quality Gates

> **Quality gates at land (tiered-testing model — parallel-execution doctrine §5).**
> The project's own gates (AGENTS.md Project Commands) are cheap — always run. Do NOT run a blocking local `test:all` or
> fire a full-suite CI run here. Two exceptions: (1) a GREEN full `test:all` / Quality-Gate pass
> for the current HEAD already exists (legacy PR path, or a publish just ran) — **note-and-skip**,
> don't validate the same HEAD twice; (2) standalone landing with **no CI path at all** — run a
> local `test:all` once here.

> **`in_progress` ≠ stuck — COMPUTE elapsed before flagging, never eyeball.** At land time, the
> just-merged commit's own CI Quality Gate for HEAD is frequently STILL RUNNING (the merge step
> fires it and landing follows immediately after) — an `in_progress` run is the EXPECTED state,
> not an anomaly. **Never report a run as "stuck"/"hung"/"wedged" from its status alone or with a
> duration you did not measure.** A run is stuck ONLY if its _computed_ elapsed time far exceeds
> the suite's norm: derive it from `gh run view <id> --json createdAt,jobs` (or the job's
> `startedAt`) vs `date -u` now, and flag only when elapsed > ~2× typical (this suite is ~15-20
> min → threshold ~40 min+). Under the threshold → report "CI in-progress, on track (Nm elapsed)"
> and move on; do NOT alarm, do NOT block landing. Asserting an unmeasured duration is a
> **fabricated finding**. If you flag a run, paste the two timestamps + the arithmetic.

Run the project's own gates — the format, lint, type-check and build-check names its `AGENTS.md`
Project Commands table lists, the same table `ac-implement`'s worker §5 reads. An absent command
is never a skip. They are fast; terminal-only output is fine.

> **STANDALONE ONLY — else SKIP.** Only run the block below if this is a standalone landing with
> no full-suite CI path (no `quality-gate.yml` workflow in this repo, or a manual land with no
> Phase 1c to follow). In the normal loop/tiered close, SKIP entirely: Phase 1c no longer fires any
> full-suite CI run (that proof now happens at publish start, in `ac-publish`'s prove step), and a blocking local
> full run here is the exact run §5 moves off the critical path.
>
> ```bash
> # tee to a log so failure detail survives tail-truncation.
> <the Project Commands full-suite command> 2>&1 | tee "$ARTIFACTS_DIR/test-all.log" | tail -30
> ```

If any fail:

- **Fixable in <5 min:** Fix them now, commit the fix
- **Larger issues:** Create a P0 bead, document the failure, continue landing

Mark ledger task 3 `completed`; `TaskUpdate` task 4 `in_progress`.

## 1c. Git Operations

```bash
CHORE_LAND=".claude/skills/_tools/chore-land.sh"
[ -x "$CHORE_LAND" ] || CHORE_LAND="skills/_tools/chore-land.sh"
bash "$CHORE_LAND" --actor "${AGENT_NAME:-ac-land}" --no-ledger \
  --message "chore: bead-work session cleanup" --path <file> ...
git status   # Must show "up to date with origin"
```

`chore-land.sh` skips committing if nothing changed, commits under `ac-commit.lock`, and pushes through `push.sh` (`ac-push.lock`).

**If push.sh refuses:** it names the failure (a whole-tree check, a merge
conflict, or a rejected push) and NEXT: fix-forward. Resolve what it names and re-run;
never a bare `git push`. Do not proceed until pushed.

**No full-suite CI fire here.** ac-land's job here is done once `main` is pushed and up to date:
no CI dispatch, nothing to wait on.

Mark ledger task 4 `completed`; `TaskUpdate` task 5 `in_progress`.