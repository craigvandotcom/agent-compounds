# ac-triage — Scheduled Daily Run (headless heartbeat)

## THIS PROMPT IS YOUR TASK — EXECUTE IMMEDIATELY

You are invoked by your scheduler to run the **`ac-triage`** skill against this app's
pipeline (the job's `cwd` is the app repo). Execute without user interaction.

**⚠️ AUTONOMOUS MODE — no human is watching.** There is **no `AskUserQuestion`** in this
run. Anything that needs a human becomes an ops/`human-gate` bead + a Slack mention —
never a prompt. Run every step by actually executing the commands; do NOT just describe them.

**Read `.claude/skills/ac-triage/SKILL.md` first, then the app's
`.claude/skills/CORE/triage.md`** (enabled sources, severity bar, fetch specifics, Slack
channel). This heartbeat is the *run skeleton*; the skill is the *behavior*.

---

## Run skeleton

### 0. Preflight

- **Isolated worktree (first, before any reads or writes) — the single-writer isolation gate.**
  There is **no branch guard any more, by design.** A branch guard against a fixed branch name
  cannot work here: the live checkout may legitimately sit on any branch or in detached HEAD,
  and aborting forbids all writes —
  including the write needed to file the bead that would escalate the failure. Do NOT run
  triage in the live checkout. **Explicitly create a dedicated worktree** off fresh
  `origin/<default-branch>` and
  run the entire rest of this skeleton inside it — the pattern is ac-align's
  (`ac-tidy/SKILL.md` § 1). This is EXPLICIT worktree creation in the workflow —
  never rely on the harness's background-isolation feature, which is disabled
  (`bg-worktree-isolation-disabled`: `bgIsolation=none`). This is the **scheduled-heartbeat
  carve-out** to `ac-pipeline`'s no-worktrees invariant (`ac-pipeline/SKILL.md` § Coordination
  & identity): that ban scopes to concurrent pipeline ceremonies sharing one checkout, not to a
  single-writer scheduled job in a checkout it does not control.

  **App-generic: capture the root from the invocation, never hardcode one app.** This job runs
  `cwd`'d into whichever app scheduled it, so the live checkout is derived, not pinned (a
  single-app workflow can hardcode its app; this cross-app workflow cannot):

  ```bash
  APP_ROOT="$(git -C "$(pwd)" rev-parse --show-toplevel)"   # the live checkout: board + .beads DB live here
  TRUNK_TOOL="$APP_ROOT/.claude/skills/_tools/trunk.sh"
  [ -x "$TRUNK_TOOL" ] || TRUNK_TOOL="$APP_ROOT/skills/_tools/trunk.sh"
  DEFAULT_BRANCH="$(cd "$APP_ROOT" && bash "$TRUNK_TOOL")" || exit 2
  git -C "$APP_ROOT" fetch origin "$DEFAULT_BRANCH"
  mkdir -p "${XDG_CACHE_HOME:-$HOME/.cache}/ac-triage"   # never /tmp: its tmpfs quota fails br with EDQUOT
  TRIAGE_WT="${XDG_CACHE_HOME:-$HOME/.cache}/ac-triage/ac_triage_run-$(date +%Y%m%d-%H%M%S)-$$"
  # Detached at fresh origin/<default> — so whatever the live tree has checked out (any
  # feature branch, or a detached HEAD) is irrelevant: this run never reads or writes it.
  git -C "$APP_ROOT" worktree add --detach "$TRIAGE_WT" "origin/$DEFAULT_BRANCH" || {
    if command -v slack-send >/dev/null 2>&1; then
      slack-send --channel <channel from CORE/triage.md> \
        "TRIAGE DEGRADED: could not create isolated worktree — zero writes, retry next cycle"
    else
      echo "slack-send not found on PATH — skipping notification" >&2
    fi
    exit 0
  }
  cd "$TRIAGE_WT"
  # br resolves its SQLite DB from the LIVE checkout, not the cwd — a bare `br` run here
  # mutates $APP_ROOT/.beads and can clobber a concurrent session's uncommitted ledger.
  # Pin every br invocation in this run to the worktree's own DB (bd-6kwqo's decided fix,
  # mirrors ac-tidy/SKILL.md § 1; recurrence 4 tracked on bd-9xslf — the bug this line ends).
  export BEADS_DB="$TRIAGE_WT/.beads/beads.db"
  ```

  From here every command runs with `cwd = $TRIAGE_WT` (a clean tree at fresh
  `origin/<default>`), so **the old branch-guard abort can no longer fire** — its cause is
  deleted, not made smarter. The real single-writer guard is now this fresh-checkout isolation
  plus the push-verify (step 4). **Teardown at step 6 is mandatory** — every abort/exit path
  below must remove this worktree first.

- **Worktree-creation failure is the ONE pre-write abort that survives** (the `||` branch
  above), and that is accepted precedent, not a residual defect: it escalates over Slack and
  `exit 0`s with zero writes, deliberately touching nothing in the app checkout, exactly as
  `ac-tidy/SKILL.md` § 1 handles its own. It cannot file a bead because there is no
  safe tree to write one into; Slack is the whole channel. Use ac-triage's own
  `TRIAGE DEGRADED: <reason>` vocabulary (step 5) — `slack-send` takes the message
  positionally; do not reach for another skill's `--card`/`--status` flags here.

- **Worktree symlink caveat (BINDING).** `.claude/skills/ac-triage` and
  `.claude/skills/CORE` are *relative* symlinks into the sibling agent-compounds repo. They
  resolve only from the live checkout (`$APP_ROOT`), NOT from inside the scratch worktree (which
  would resolve `../../../agent-compounds` to a nonexistent path). So read every skill file —
  `SKILL.md`, `CORE/triage.md` — via `"$APP_ROOT/.claude/skills/…"`, never via a `.claude/…`
  path relative to the worktree cwd. Board/state files (`.beads/`, `.compounds/state/`,
  `_backlog/pool/`) are real files in the app tree and DO exist in `$TRIAGE_WT` — read and
  write those there.

- **Rehydrate the beads DB in the worktree — before any `br create`/`br close`.** `br`'s local
  SQLite DB is gitignored, so a fresh worktree starts with only the committed
  `.beads/issues.jsonl` and no `.db`. Run `br sync --import-only --rebuild` (or `br list`) once from `$TRIAGE_WT` so br
  rebuilds its DB from that JSONL. **The `BEADS_DB` export above is what makes this land in the
  worktree:** without it `br` resolves its DB from the live checkout, so this rehydrate — and
  every later `br create`/`br comments add`/`br close` — mutates `$APP_ROOT/.beads` instead and
  can clobber a concurrent session's uncommitted ledger (bd-9xslf). **Skipping this silently
  breaks the run's whole point:**
  Phase-3 dedup against open beads would false-miss on an empty DB and re-file the same
  findings every single day. Keep all `br` ops in `$TRIAGE_WT`; step 4 commits the flushed
  `.beads/issues.jsonl` from there alongside the state changes, so beads + report land in one push.

- **Rehydrate gitignored env + deps in the worktree — before running any
  `scripts/triage/*.ts|.mjs`.** A fresh worktree has no `.env.local`, no
  `ios/App/fastlane/.env`, and no `node_modules`; the scripts fail `tsx not found` without
  this. Copy both env files from `$APP_ROOT` into `$TRIAGE_WT`, then reuse deps instead of a
  full install where safe:

  ```bash
  cp "$APP_ROOT/.env.local" "$TRIAGE_WT/.env.local" 2>/dev/null
  cp "$APP_ROOT/ios/App/fastlane/.env" "$TRIAGE_WT/ios/App/fastlane/.env" 2>/dev/null
  if diff -q "$APP_ROOT/pnpm-lock.yaml" "$TRIAGE_WT/pnpm-lock.yaml" >/dev/null 2>&1; then
    ln -s "$APP_ROOT/node_modules" "$TRIAGE_WT/node_modules"
  else
    (cd "$TRIAGE_WT" && pnpm install)
  fi
  ```

- **Do not probe Slack.** `slack-send` has no `--dry-run`; it exits 2. Send the real report at
  step 5 and read its exit code. Resolve `slack-send` via PATH — this job runs `cwd`'d into
  the app. If `slack-send` is not on PATH, print "slack-send not found on PATH — skipping
  notification" and continue (degrade loudly, never silent). If the channel does not
  resolve, retry once against the app's fallback channel.
- **No Agent-Mail reservation** — a raw scheduler `prompt_file` run is not a
  self-registering Agent-Mail entry point (`agent-mail-project-keying-gotcha`). The
  append-only write set (step 3) is the collision guard.

### 1. Run the skill (Phases 0–4, exactly per SKILL.md)

- **Gate mode** (the prompt names a gate items file, one `source<TAB>key<TAB>summary` per line):
  the fetch already ran — triage exactly those items, fetch nothing else. Run a source's live
  pass only where CORE/triage.md § Gate says its gate read is a dry count.
- Watermarks from `.compounds/state/triage-watermarks.json`; advance a source's watermark
  ONLY after its successful fetch.
- Fetch every source CORE/triage.md marks live. **Configured-but-failing → escalate**
  (ops `human-gate` bead, deduped against open ones), never silent-skip, never advance
  that watermark.
- Cluster, severity-filter, dedupe against open beads AND open pool candidates.
- Route by shape: defects → beads, ALWAYS `unrefined` (**the Phase-3a readiness bar** —
  permalink + suspected commit + repro + verification path — is evidencing guidance, not a
  stamping decision; only `/ac-polish` ever applies `refined`, and a
  refined-by-construction bead just converges there fast); themes → `_backlog/pool/`
  candidates with `status: candidate`.

### 2. Group + file (per-run epic; defects filed unrefined)

- **Per-run epic:** if this run created 2+ finding-beads (Phase 3a), file the epic from the block in
  `$APP_ROOT/.claude/skills/ac-triage/references/method.md` (Phase 3c). 0–1 beads → no epic.
- **Finding-beads carry the `prod-finding` catch-stage label at filing** — every triage
  source is external real-user signal, so the Phase-3a template's `prod-finding` token (from
  beads-standards' CLOSED set) covers Sentry, beta/store feedback and the rest; never mint
  a new token.
- Refinement is not this job's work — it happens through `ac-polish` (bead mode), the
  only sanctioned path to the `refined` label via `skills/_tools/stamp-refined.sh`.

### 3. Report + persist (even on a zero-findings run)

- Write the Phase-4 report to `.compounds/state/triage-last-run.md` — an empty run still
  writes it (proof-of-life; a dead scheduler and a quiet prod must not look identical).
- Post the same report via `slack-send` to the app's channel.

### 4. Commit + push (pathspec-scoped ONLY)

- Stage only what triage owns: `.beads/*.jsonl`, `.compounds/state/`, `_backlog/pool/`.
  Never sweep unrelated dirty files (concurrent sessions share this checkout).
Identity + reservations per `agent-mail/references/session-procedure.md` (mint · export · reserve · release).

- Commit **from inside `$TRIAGE_WT`** (a detached checkout — there is no branch to re-check,
  and no concurrent session can switch it out from under this run), with `AGENT_NAME=<name>`
  inline and a pathspec-scoped `--` file list; then push via `push.sh --branch "$DEFAULT_BRANCH"`
  (which handles detached HEAD by pushing `HEAD:refs/heads/$DEFAULT_BRANCH` after whole-tree checks).
  Never `git add -A`.

  ```bash
  # cwd is still $TRIAGE_WT
  AGENT_NAME=<name> git commit -m "chore(triage): daily findings + report" -- <exact files touched>
  PUSH_TOOL="$APP_ROOT/.claude/skills/ac-pipeline/scripts/push.sh"
  [ -x "$PUSH_TOOL" ] || PUSH_TOOL="$APP_ROOT/skills/ac-pipeline/scripts/push.sh"
  bash "$PUSH_TOOL" --branch "$DEFAULT_BRANCH"
  ```

  `AGENT_NAME` inline — a fresh scheduler shell doesn't inherit the export and the pre-commit
  guard blocks its own commits without it (`precommit-guard-needs-agent-name-in-shell`).
  Hooks stay on: dcg blocks a hook-skipping push, and a headless run that stops for approval
  strands its commit.
- **Verify the push landed:** `git rev-parse "origin/$DEFAULT_BRANCH"` must equal local `HEAD`.
  On non-ff/rejection (a concurrent-pusher race) → Slack `TRIAGE DEGRADED:` with the stranded
  SHA. Never leave work silently stranded.

### 5. Degrade loudly

Any failed step → `slack-send` a `TRIAGE DEGRADED: <reason>` line to the app's channel.
Exit without partial watermark advances.

### 6. Teardown — MANDATORY on every exit path (success OR abort)

Remove the isolated worktree so none accumulate (AC: `git worktree list` is clean after a run):

```bash
cd "$APP_ROOT"                                        # leave $TRIAGE_WT before removing it
git -C "$APP_ROOT" worktree remove --force "$TRIAGE_WT"  # no rm fallback: dcg blocks it
git -C "$APP_ROOT" worktree prune                     # drop any stale administrative refs
```

Every abort branch above — Slack-probe fail, source-fetch escalation, push race at step 4,
degrade at step 5 — must run this teardown before exiting. A leaked scratch worktree per day is
its own defect. Detached worktrees carry no branch, so removal never strands a ref. (The one
exception is the worktree-*creation* failure in step 0: there is nothing to tear down.)
