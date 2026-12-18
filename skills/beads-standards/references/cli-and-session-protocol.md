# Beads CLI (`bv` / `br`) & Session Protocol

## Backfill (2026-07-15 audit) — one-time alignment checklist

A one-time catch-up pass across existing repos, run **after** this skill exists so it
aligns to the standard above, not the other way round. Full checklist (synonym
merges, the 9 DECISION-titled beads missing `human-gate`, the `bd-d6w79` double-label
contradiction, `defer_until` gaps): `reference/2026-07-15-backfill-checklist.md`.


## Operating the tools — `bv` triages, `br` mutates

> Migrated here from root `AGENTS.md` (2026-07-25, context-tokenomics): look-up
> material for beads work, never load-on-spawn prose. Status/priority canon is above.

`br` ([beads_rust](https://github.com/Dicklesworthstone/beads_rust)) is the issue
tracker; `bv` ([beads_viewer](https://github.com/Dicklesworthstone/beads_viewer)) is a
graph-aware triage engine over `.beads/issues.jsonl`. Use `bv`'s robot flags for
deterministic, dependency-aware output (PageRank, betweenness, critical path, cycles)
rather than parsing JSONL or guessing at graph traversal.

**Scope boundary:** `bv` decides *what to work on*, `br` creates, modifies and closes.
**Use ONLY `--robot-*` flags — a bare `bv` launches an interactive TUI that blocks the session.**

### Start with triage

`bv --robot-triage` is the single entry point; it returns `quick_ref` (counts + top 3
picks), `recommendations` (ranked, with scores/reasons/unblock info), `quick_wins`,
`blockers_to_clear`, `project_health`, and copy-pasteable `commands`.

```bash
bv --robot-triage                  # the mega-command: start here
bv --robot-next                    # just the top pick + claim command
bv --robot-triage --format toon    # TOON: token-optimized output, lower context cost
```

Before claiming, verify current state with `br show <id> --json` or `br ready --json`.
`recommendations` can include graph-important work that is blocked or already assigned —
**only `quick_ref.top_picks` and a non-empty `claim_command` mean claimable.**

### Other `bv` commands

| Command | Returns |
|---|---|
| `--robot-plan` | Parallel execution tracks with unblocks lists |
| `--robot-priority` | Priority misalignment detection with confidence |
| `--robot-insights` | PageRank, betweenness, HITS, eigenvector, critical path, cycles, k-core |
| `--robot-alerts` | Stale issues, blocking cascades, priority mismatches |
| `--robot-suggest` | Hygiene: duplicates, missing deps, label suggestions, cycle breaks |
| `--robot-diff --diff-since <ref>` | Changes since ref: new/closed/modified |
| `--robot-graph [--graph-format=json\|dot\|mermaid]` | Dependency graph export |

Scoping: `--label <x>` (subgraph), `--as-of HEAD~30` (point-in-time),
`--recipe actionable` (ready, unblocked), `--recipe high-impact` (top PageRank).

### `br` cheatsheet

```bash
br ready                  # ready to work (no blockers)
br list --status=open     # all open
br show <id>              # full detail with dependencies
br create --title="..." --type=task --priority=2 --labels=origin:<skill>,unrefined   # origin: is MANDATORY — see canon above
br update <id> --status=in_progress
br close <id> --reason="shipped: ..."   # close_reason is MANDATORY — see canon above; in the ac2 pipeline, close through skills/ac-implement/scripts/close-gate.sh instead — it writes the landing record check 35 expects
br close <id1> <id2>      # close several
br dep add <issue> <depends-on>          # wire a blocking dependency
br update <id> --status closed           # REFUSED rc 4 — terminal states close via `br close -r` only (0.5.12)
# .beads/policy.yaml would gate closes/transitions; a malformed one makes every command exit 7 (absent here)
br sync --flush-only      # export DB -> JSONL
```

**Types:** `task` · `bug` · `feature` · `epic` · `chore` · `docs` · `question`.
**Priority:** integers `0`-`4` — see § *Status & priority canon* above, not repeated here.
**Dependencies** gate `br ready`: an issue with an open blocker never appears in it.

### `br` gotchas (learned once, applies everywhere)


- **JSON shapes differ by command.** `br list --json` returns a **paginated object**
  (`.issues[]`) with **no default limit** (`br schema commands` on `br` 0.5.12: `limit: 0`,
  truncation disclosed via `has_more` — sweep with `--limit 0`). But
  `br ready --json` and `br show <id> --json` return **bare arrays** — index `.[0]` (e.g.
  `br show <id> --json | jq '.[0].labels'`), NOT `.id` directly: `jq '.id'` on a `br show`
  array fails with `Cannot index array with string`. Don't reach for `.issues` on these.
  Parsers must handle both shapes.
- **A closed-bead existence probe needs `--all`, or it false-negatives** (a conductor once
  dispatched a beadify child on an 18/20-closed epic). Use the one closed-read line
  (`ac-pipeline/references/board-scan.md` Scan A: `br_call list --all --status closed --json`),
  matched against title AND labels AND description — description-only misses beads titled
  from the plan's own heading.
- **A `-d`/`--description` body is shell text, not a literal.** A double-quoted body
  containing backticks runs command substitution; an angle-bracket `<placeholder>` parses
  as a redirect. Both fail with a shell-syntax error that names nothing about the bead.
  Pass any multi-line body via a FILE: `br comments add <ID> -f <file>` (ID comes first),
  and capture a `br create` body with `-d "$(cat <file>)"` — the file is not re-scanned,
  so backticks and angle brackets stay literal.
- **`br label add` applies every positional label, rc 0** (measured on `br` 0.5.12; the
  same call errored rc 3 on 0.2.x). Mixing bare labels with `-l` flags is a validation
  error, rc 4 — verify with `br show` afterwards. Probe: `scripts/br-contract.test.sh`.
- **`br lint` scans the DESCRIPTION field only — never `--notes`.** A lint-required
  section added via `--notes` leaves the finding open and reads as a flaky linter. Fold
  every lint-required section into the `-d`/`-f` body.
- **`bv` has no `--robot-list`.** To list or search beads use `br list --all --limit 0
  --json`, not `bv` — `bv` is the triage surface, `br` is the ledger surface.
- **Bulk `br` write-loops run FOREGROUND, never backgrounded.** A bulk sequential write
  sweep (dep fan-outs, batch label stamps — more than ~10–20 sequential `br` write calls)
  runs as a plain foreground Bash call, not `run_in_background: true`: a ~129-call
  `br dep add` fan-out once stalled indefinitely in the background (zero progress, no
  errors) and completed immediately re-run foreground — suspected beads_rust SQLite
  write-lock contention, not yet root-caused. If a backgrounded bulk loop shows no
  progress, kill it and retry foreground BEFORE assuming `br` or the data is broken.
  One data point — documented caution, not a hard rule; single calls and small loops
  are unaffected.
- **Never chain `br close` to a commit in one call.** `git commit && br close <id>` records
  the **wrong SHA** when the commit fails (untracked file, bad pathspec) — the close fires
  against whatever HEAD is. Commit, verify the SHA, *then* close as a separate step.
- **`br dep add` refuses a write that CLOSES a cycle, rc 5** (measured on `br` 0.5.12);
  only a lone reversed edge that closes no cycle lands silently — re-run `br dep cycles`
  after any post-hoc `dep add` batch and require it clean.
- **An epic with 0 OPEN children is usually DONE, not empty.** The open-board view hides
  closed children and epics don't auto-close on last child close — check closed children
  before triaging an epic as abandoned/empty. D3 caveat: children-closed is necessary but
  not sufficient — the close still needs green probes and a worker pick (the epic is the last bead).
- **`br` in a NON-TTY context (scripts/agents) mis-executes compound one-liners** — a call chained
  with `&&`, or inside a `for` loop, pipe or substitution, can fail with a "not a terminal" error.
  Give every `br` call its own standalone Bash invocation (worker.md's `--json`/`-f` pattern).

### Working cadence

1. **Triage** — `bv --robot-triage` for the highest-impact actionable work
2. **Claim** — `br update <id> --status=in_progress`
3. **Work** — implement
4. **Complete** — `br close <id> -r "..."`
5. **Sync** — `python3 skills/_tools/ac ledger sync` at session end, always

### Session protocol

```bash
git status                               # what changed
git add <files>                          # stage EXPLICIT paths, never -A (H7d — ac-pipeline/references/commit-discipline.md)
python3 skills/_tools/ac ledger sync   # locked flush + semantic upstream merge (never --force)
git commit -m "..."
bash skills/ac-pipeline/scripts/push.sh
```

**ONE COMMITTER PER SCOPE.** `issues.jsonl` is a DERIVED artifact — the `.db` is the source of
truth and the JSONL is regenerable from it. So it must have exactly **one committer per scope**,
and scopes must nest: **within a run**, the conductor owns the final ledger commit (children hold
their mutations); **across scheduled jobs**, exactly one designated job commits it — or none, and
it is regenerated on demand. Never sweep it into a feature commit (the explicit-paths rule above
already covers that).

Two independent writers do not merely risk a lost update — they routinely produce the SAME derived
content, and a duplicate is what makes a commit **empty** on rebase. An automated `pull --rebase`
then stops to ask `--skip` or `--continue` with no operator present, stranding the checkout
detached mid-rebase; every session committing afterwards lands orphaned (measured once: 8 hours,
~26 sessions, no data lost but main wedged). Because the DB is authoritative, the recovery is
always cheap — discard the JSONL and re-export — but the wedge is not.
