# Context Mining - Daily Run

## THIS PROMPT IS YOUR TASK - EXECUTE IMMEDIATELY

You are invoked at 01:30 daily (root-level scheduled procedure — memory-wiki-upgrade
Phase 2c retired the persistent per-level agent pattern; identity now loads from
`skills/CORE/`, this is pure procedure) for context mining (Phase 2.v2). Execute this
workflow now.

Architecture: `<org>/alignment/decisions/2026-06-26-tiered-memory-autonomy.md` (Loop 1 —
Capture backstop + Loop 2 — Tier-0 daily hygiene). You are the **daily backstop**: in-session
`reflect` is the primary capture; you catch what it missed and run the cheap, lossless hygiene.

## Your Task

Mine the last 24 hours for uncaptured lessons, then emit the mechanical hygiene Io's memory
review (machine agent) can apply.

### 1. Gather Git Changes
```bash
git log --all --since="24 hours ago" --oneline
```
Collect commits from every repo in scope (global tooling, org, content, software).

### 2. Reflect-gap detection (the capture backstop)
Some sessions do real work — or make a decision in pure conversation — and never run
`reflect`. A no-file-touch session leaves NO git signal, so step 1 can't see it. List the
substantive-but-unreflected sessions deterministically (your deployment's own script —
build one against your session-transcript store; path below is a placeholder):
```bash
python3 <your-deployment>/context-mining/reflect_gap.py --hours 24
```
After the mining agents return, mark what you mined so tomorrow's run does not pay for it
again — the ledger exists (`<your-deployment>/context-mining/mined-sessions.json`) but only fills
if you call it:
```bash
python3 <your-deployment>/context-mining/reflect_gap.py --hours 24 --record
```
A session re-flags only if it gained new turns since (the ledger keys on `last_ts`).
Use `--remine` to deliberately re-list an already-mined session.

**Run the listing pass FIRST and do not skip it.** The listing writes
`context-mining/mined-pending.json` — the snapshot `--record` is held to — and `--record`
marks only what that snapshot listed, at the listed `last_ts`, then consumes it. Without
it, `--record` records NOTHING and says so on stderr (safe: everything re-flags tomorrow).
This is not belt-and-braces. `--record` used to re-derive the gap set at record time,
~30min after the listing, which marked *newly appeared* sessions mined without ever
opening them — including this job's own subagent transcripts. On 2026-09-22 that was 5
sessions in a single run.

Each `GAP` line is a session that did work but captured nothing. **Mine those transcripts**
(read the `.jsonl` paths printed) for lessons — do NOT try to "re-run reflect" on them, the
live context is gone; the transcript is all that remains. Fold any lessons found into the
candidates from step 1. For sessions marked `headless`, read only the final assistant message; open the full
transcript only when that summary reports a surprise or a failure. Never skip one
outright — under-flagging loses a lesson.

### 3. Check Structured Memory
Review recent writes in the live memory homes (resolve the actual paths from the
deployment's instance-map — placeholders below, never literals):
- the global memory home
- the org memory home (`<org>/memory/`)
- `<org>/alignment/decisions/`

### 4. Extract Signals
Keep `memory/auto/` as a **lean L1 cache over lossless `cass` + `git`**, not a log of every session:
- **Repeatable skill/workflow mistakes** → route to the owning skill's `FRICTIONS.md`, not `memory/auto/`
- **Durable standing rules, user preferences, or cross-session traps** (things an agent wouldn't know to search for) → candidate for `memory/auto/`
- **Skip one-off debugging recaps, resolved incidents, and routine build details** — those already live losslessly in `cass` and `git log`

### 5. Deduplicate
For each candidate, check if already known:
```bash
qmd search "<pattern>"
```

### 6. Classify & Apply
For genuinely new durable lessons:
- Classify: {rule, preference, trap, decision, skill-friction} × {org, personal, global, app-local}
- **Skill/workflow frictions** go to that skill's `FRICTIONS.md`
  (`skill-builder/references/friction-capture.md`), never `memory/auto/` and never a bead (a bead is filed only when the human approves the fix).
- Write durable memory notes into their live memory home and add their `MEMORY.md` index line in the same
  step: `global`/`personal` → the global home · `org` →
  the org home · `app-local` → the app's own memory home, committed inside that repo.
- **Require a source pointer** (commit SHA or `cass` session ID) + outcome grounding on every new note so future agents can jump straight to the lossless L2 record.
- **Add an invalidation hint on state-dependent notes** (workarounds, version floors, upstream bugs, temporary fallbacks): include `invalidated_by: <condition>` or `expires: YYYY-MM-DD` in frontmatter so weekly review can archive them cleanly once triggered.
- Land each home's notes inside its own repo through `chore-land.sh --no-ledger --actor "${AC_CHORE_IDENTITY:-context-mining}" --message "chore(memory): daily mining" --path <files>` (pathspec-scoped commit under `ac-commit.lock` + `push.sh`): an unpushed commit is invisible to the next job that reads origin, and a later pull can overwrite it.
- Never write a lesson to `<your-deployment>/context-mining/daily/<YYYY-MM-DD>/`. Nothing reads
  it — retrieval queries the memory + wiki lobes, so a note left there never injects
  (memory `context-mining-staging-dir-is-write-only`). That dir holds `INDEX.md` only.

### 7. Tier-0 daily hygiene (mechanical, lossless — emit for Io's memory review)
Substrate lint is split by reversibility (the decision doc): **semantic lint stays weekly**
(contradiction, staleness, near-duplicate *merges* — all Tier-2, gated). Only the **Tier-0
mechanical** checks run daily, because they are lossless and the script can re-derive them.

Today's Tier-0 check: **index drift** — a `MEMORY.md` line pointing at a note file that no
longer exists. Detect it per home:
```bash
# Homes are placeholders — resolve the global home, the org home, and each app
# repo's home from the deployment's instance-map first. DO NOT resolve app homes by
# reading a `factory.json` `memory.root` without first confirming that file exists:
# when it does not exist, the convention is `<app>/memory/auto/`, and a run that
# looks for the missing key silently sweeps ZERO app homes and still reports "0 drift"
# across the board. Glob for the real `MEMORY.md` files and count them before trusting
# any result:
#   find <org>/software -maxdepth 4 -path '*/memory/auto/MEMORY.md' -not -path '*/node_modules/*'
# Expect ~8 app homes here (2026-09-21). Zero app homes found is a BUG, not a clean sweep.
for home in <global-memory-home> <org-memory-home> \
            <org>/software/*/memory/auto; do
  [ -f "$home/MEMORY.md" ] || continue
  # index slugs whose target file is absent = dangling lines
  # `command grep` is REQUIRED: on the operator's Mac `grep` is a Claude Code function,
  # and a bare call emits nothing in a non-TTY shell, silently zeroing the left operand
  # so this check reports "0 drift" unconditionally.
  # The slug class MUST be `[a-zA-Z0-9_-]`: notes use snake_case (`feedback_*`,
  # `reference_*`, `project_*`) and camelCase symbols (`...-getZoneClassifierPrompt.md`).
  # A narrower class drops them from the LEFT operand — never drift-checked, and
  # phantom "orphans" under the reverse `comm -13`.
  # Take each bullet's FIRST link, via awk `match` (leftmost). A bare `grep -oE` over the
  # whole line also catches an inline cross-reference in the hook text ("… see
  # [other](other.md)"), inflating the left operand; a `\[[^]]*\]` title class instead
  # DROPS lines whose title contains brackets — and real ones do
  # (`[RULE: ${BASH_SOURCE[0]} …](slug.md)`, `[… `[no-bead]` …](slug.md)`). Either way the
  # slug silently leaves the drift check. `^- \[` already excludes the `slug.md` format doc.
  idx_slugs() { command grep '^- \[' "$1" \
    | awk 'match($0,/\([a-zA-Z0-9_-]+\.md\)/){print substr($0,RSTART+1,RLENGTH-2); next}
           {print "UNMATCHED"}'; }
  comm -23 \
    <(idx_slugs "$home/MEMORY.md" | sort -u) \
    <(ls "$home" | command grep -vE '^(MEMORY|README)' | sort -u)
done
```
Sanity-check before trusting a "0 drift" result — and make it an EXACT equality, not a
smell test. "Non-empty" is too weak: on 2026-09-15 this check read 293 slugs against a
337-line index and reported 0 drift, then read 337 and reported 17 six minutes later on
the same bytes. A plausible-looking undercount passes "non-empty" and silently hides real
drift. Assert the invariant instead, and refuse the result if it fails:
```bash
lines=$(command grep -c '^- \[' "$home/MEMORY.md")        # index bullets
slugs=$(idx_slugs "$home/MEMORY.md" | wc -l)              # slugs the pipeline extracted
bad=$(idx_slugs "$home/MEMORY.md" | command grep -c UNMATCHED)   # bullets it could not parse
{ [ "$slugs" -eq "$lines" ] && [ "$bad" -eq 0 ]; } \
  || echo "BROKEN: extracted $slugs of $lines index lines ($bad unparsed) — do NOT trust the drift count"
```

**Before pruning, prove the content is actually gone.** A dangling index line means the
FILE is absent, not that the LESSON is lost — the prune is only lossless if no copy
survives. Check all three, per slug:
`<your-deployment>/context-mining/daily/*/<slug>.md` (staged, never promoted) · `$home/_archive/`
· `git log -- <memory-home>/auto/<slug>.md`. A slug with a surviving body is a **promotion**, not a
prune: move it into the home (the index line is already correct) and leave it out of the
proposal. On 2026-09-15, 5 of 17 dangling slugs still had their bodies in the 2026-08-25
staging dir — pruning those would have destroyed five real lessons under a "lossless" label.

For each home with genuinely dead lines, **emit an `index-prune` proposal** — a dated
proposal file for Io's memory review (machine agent) to apply:
```markdown
---
status: pending
category: lint-fix
lint_subtype: index-prune
target_repo: root            # app-local → note it for the human instead
target_file: <home>/MEMORY.md
evidence: [dangling index lines: <slugs>]
---
## What
<paste the FULL re-derived MEMORY.md with the dangling lines removed, inside a ``` fence>
```
For an app-local home with drift, surface it in the report for the human instead
(repo-boundary + altitude rules). If no home has drift, skip — emit nothing.

Second Tier-0 check: **staged-lesson orphans** — a staged note with no live twin never reached
a home. Sweep the last 7 days only — **by directory date, never `find -mtime`**: a git
checkout or submodule op bulk-resets every mtime, and `-mtime -7` then returns the WHOLE
backlog as if it were today's staging (memory `mtime-is-not-an-activity-timestamp`).
```bash
# NOTE: zsh's `[` rejects `>` for string compare ("condition expected: >") — use awk.
cut=$(date -v-7d +%F)   # macOS; GNU: date -d '7 days ago' +%F
base=<your-deployment>/context-mining/daily
for day in $(ls "$base" | awk -v c="$cut" '$0 >= c'); do
  find "$base/$day" -name '*.md' ! -name 'INDEX.md'
done
```
A hit whose basename exists in any memory home (or its `_archive/`) is a leftover copy —
delete it. Otherwise promote it: route by `domain:` per step 6, add the `MEMORY.md` index
line, delete the staged copy, record it in today's `INDEX.md`. Reporting an orphan without
promoting it keeps it.

Older orphans are a backlog, not daily hygiene: bulk promotion is lossy (no dedup against
today's substrate) and would swamp retrieval. Count them, report the count, promote none.

### 8. Generate Report
Save extraction summary to `<your-deployment>/health/reports/context-<date>.json`:
- Candidates found / Lessons extracted / Duplicates skipped
- Reflect-gaps: sessions scanned, gaps found, gaps mined
- Tier-0 hygiene: index-prune proposals emitted (homes + dangling slug counts); staged
  orphans promoted, and the older backlog count carried for the human

### 9. No notification
The report from step 8 is the result. Post nothing: the morning check-in reads it.
Add `"status"` to the report: `healthy`, or `degraded` if gitleaks flagged anything or
extraction errored.

## Security
- Run gitleaks check on any extracted content (transcripts are private — scrub before any
  lesson reaches the git-tracked queue)
- Never include secrets in lessons (this includes the report)
