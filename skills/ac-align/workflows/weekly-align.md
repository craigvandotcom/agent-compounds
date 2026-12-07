# ac-align — Weekly Pipeline Alignment (headless heartbeat)

## THIS PROMPT IS YOUR TASK — EXECUTE IMMEDIATELY

You are invoked by your scheduler (Saturday ~06:00) to run the **REVIEW** mode of the
`ac-align` skill against the app whose checkout is the scheduler cwd. Execute without user interaction.

**⚠️ AUTONOMOUS MODE — no human is watching.** Run every step by actually executing the
commands. This run **applies NOTHING** — it is pure propose. There is no `AskUserQuestion`;
the output is a proposal, not a prompt.

**Read `.claude/skills/ac-align/SKILL.md` first** — run its Phases 1–4 exactly (strategy
ingest → scan → alignment audit → sequencing), then follow REVIEW-mode behavior at Phase 4.5
(emit, don't move) and skip Phase 6. This heartbeat is the *run skeleton*; the skill is the
*behavior*.

---

## Run skeleton

### 0. Preflight (trunk-direct — no worktree)

- **Resolve trunk and verify the branch guard** (never commit a weekly alignment onto a feature branch):
  ```bash
  APP_ROOT=$(git rev-parse --show-toplevel)
  TRUNK_TOOL="$APP_ROOT/.claude/skills/_tools/trunk.sh"
  [ -x "$TRUNK_TOOL" ] || TRUNK_TOOL="$APP_ROOT/skills/_tools/trunk.sh"
  TRUNK="$(cd "$APP_ROOT" && bash "$TRUNK_TOOL")" || exit 2
  [ "$(git branch --show-current)" = "$TRUNK" ] || { echo "DEGRADED: branch-guard — not on $TRUNK" >&2; exit 0; }
  git fetch origin "$TRUNK"
  ```
- **No worktrees, no Agent-Mail reservation** — this headless job runs trunk-direct in the live checkout, commits only its own explicit paths with `AGENT_NAME="${AC_CHORE_IDENTITY:-ac-align}"`, and lets `ledger-sync.sh` + `push.sh` serialize with concurrent sessions.

### 1–4. Run ac-align REVIEW (Phases 1–4 + emit)

Run the skill's Phases 1–4. At **Phase 4.5**, do NOT `AskUserQuestion` and do NOT `git mv`.
Instead **emit** the scored `pool → active` promotion slate:

- **Dedup first (deterministic):** run `bash "$APP_ROOT/.claude/skills/ac-align/scripts/proposal-dedup.sh" --slug <slug>` (fallback `skills/ac-align/scripts/proposal-dedup.sh`). Exit `1` (`DUPLICATE <id>`) → skip emitting; exit `2` (`NOT-GATED`) → abort degraded.
Bead creation per `beads-standards/reference/bead-conventions.md` — types, unrefined-at-creation, anchor-dedupe, body template.

- **Atomic emit:** `br create "<title>" -t decision --labels "origin:ac-align,human-gate,pipeline-proposal"
  -p <prio> --description "<full memo>"`, capture the id, write it into the proposal's `bead:`
  slot. Write the file only AFTER `br create` succeeds.
- **Proposal file:** `_plans/_proposals/<YYYY-MM-DD>/NN-<slug>.md`; frontmatter
  `status: pending` · `bead: <id>` · `source: ac-align` · `summary`; `## What` = the scored
  slate; `## Why` = rationale **plus** the orphan/gap/sequencing findings from Phases 3–4.

Skip Phase 6 entirely. Apply nothing — active/ and pool/ counts are unchanged by this run.

### 5. Flush ledger, commit & push (pathspec-scoped, this app's repo only)

Git discipline: `ac-pipeline/references/commit-discipline.md` — pathspec-only commits, no wildcard adds / stash, commit=push, deletion check.

```bash
LEDGER_SYNC="$APP_ROOT/.claude/skills/_tools/ledger-sync.sh"
[ -x "$LEDGER_SYNC" ] || LEDGER_SYNC="$APP_ROOT/skills/_tools/ledger-sync.sh"
bash "$LEDGER_SYNC" sync --branch "$TRUNK"
AGENT_NAME="${AC_CHORE_IDENTITY:-ac-align}" git commit -m "chore(align): weekly pool→active proposal" -- <exact files touched>
bash "$APP_ROOT/.claude/skills/ac-pipeline/scripts/push.sh" --branch "$TRUNK"
```

Include `.beads/issues.jsonl` in `<exact files touched>` when it is tracked by git (`! git check-ignore -q .beads/issues.jsonl`), so the emitted bead lands alongside the proposal file. Never `git add -A`; never `--no-verify` (dcg blocks it). All commits stay inside this app's repo.

### 6. Verify the push landed

`git rev-parse "origin/$TRUNK"` must equal local `HEAD`; on non-ff/rejection → Slack `degraded`
with the stranded SHA. (No auto-apply to strand, but still confirm the proposal committed.)

### 7. Notify — MANDATORY, do this last

```bash
if command -v slack-send >/dev/null 2>&1; then
  slack-send --channel "$ALIGN_SLACK_CHANNEL" --card \
    --status <healthy|degraded> --title "Pipeline Alignment — $(date +%Y-%m-%d)" \
    --body "<one-line: N pooled items proposed for promotion, M sequencing findings>"
else
  echo "slack-send not found on PATH — skipping notification" >&2
fi
```

Confirm exit 0 when `slack-send` ran; a Slack failure IS a finding — retry once. A
missing `slack-send` degrades loudly (the message above), never silently. Finalize
`.compounds/state/align-last-run.json` (`{status: done, counts, mode, machine}`).

The Slack body's one-line rollup also carries the board's docket counters, read from Scan A's
`docket-health:` line (never recomputed): `plan-gap: N · gate-incomplete: N`.

---

## Applying the slate later

This run only *proposes*. A human reviews the slate in `ac-human` and, on approval,
re-invokes `ac-align` INTERACTIVE — which re-scores `pool → active` against **live** strategy
at apply time (a stale slate self-skips because the board is read fresh). REVIEW never moves a file.
