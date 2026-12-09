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

### 0. Preflight (trunk-direct — no worktree)

- **Run trunk-direct in the live checkout** (`ac-pipeline/SKILL.md` § Coordination & identity — one branch, one checkout, never create a worktree). Derive the repo root and trunk from the invocation cwd:
  ```bash
  APP_ROOT="$(git -C "$(pwd)" rev-parse --show-toplevel)"
  TRUNK_TOOL="$APP_ROOT/.claude/skills/_tools/trunk.sh"
  [ -x "$TRUNK_TOOL" ] || TRUNK_TOOL="$APP_ROOT/skills/_tools/trunk.sh"
  DEFAULT_BRANCH="$(cd "$APP_ROOT" && bash "$TRUNK_TOOL")" || exit 2
  [ "$(git -C "$APP_ROOT" branch --show-current)" = "$DEFAULT_BRANCH" ] || {
    echo "TRIAGE DEGRADED: branch-guard — not on $DEFAULT_BRANCH, zero writes" >&2
    exit 0
  }
  git -C "$APP_ROOT" fetch origin "$DEFAULT_BRANCH"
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

### 4. Land (locked ledger sync, commit & push in one call)

Land only what triage owns (`.compounds/state/`, `_backlog/pool/`, plus tracked `.beads/issues.jsonl` automatically) through `chore-land.sh` — it enforces the branch guard, runs `ledger-sync.sh`, commits through `swarm-commit.sh` (`ac-commit.lock`), pushes via `push.sh` (`ac-push.lock`), and verifies `origin/$DEFAULT_BRANCH == HEAD`:

```bash
CHORE_LAND="$APP_ROOT/.claude/skills/_tools/chore-land.sh"
[ -x "$CHORE_LAND" ] || CHORE_LAND="$APP_ROOT/skills/_tools/chore-land.sh"
bash "$CHORE_LAND" --actor "${AC_CHORE_IDENTITY:-ac-triage}" \
  --message "chore(triage): daily findings + report" --branch "$DEFAULT_BRANCH" \
  --path <exact files touched>
```

On non-zero exit → Slack `TRIAGE DEGRADED:` with the refusal output. Never leave work silently stranded.

### 5. Degrade loudly

Any failed step → `slack-send` a `TRIAGE DEGRADED: <reason>` line to the app's channel.
Exit without partial watermark advances.
