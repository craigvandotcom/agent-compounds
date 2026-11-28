# Cadence and jobs

What runs when, which lane it feeds or drains, and where its proof-of-life lives.

- [The wired schedule](#the-wired-schedule)
- [Feeders vs drains](#feeders-vs-drains)
- [Run markers](#run-markers)
- [Wiring a new job](#wiring-a-new-job)
- [Agent ledger](#agent-ledger)

## The wired schedule

Jobs are a method, not a shipped tool — wire your own scheduler (illustrated below as
`<your-deployment>/jobs/{daily,weekly,monthly}.json` run by
`<your-deployment>/scheduler/`). If `day_of_week` is in the job schema, use Python
`weekday()` semantics — **0 is Monday, 6 is Sunday**. `enabled_on` pins a job to named
machines, so a job absent from this machine's list simply never fires here.

| Job | Cadence | Lane | Role |
|---|---|---|---|
| Maintenance | daily 00:30 | all | health sweep; escalates what it cannot fix |
| Knowledge Triage | daily 01:00 | L3 | routes inbound knowledge |
| Context Mining | daily 01:30 | L3 | mines transcripts into lesson candidates |
| Retrieval Evals | daily 03:30 | L3 | scores recall against the qrels set |
| Infra Sync | daily 06:30 | all | `harness-sync.sh --all` — re-projects skills/agents/hooks to every target |
| Wiki — Hallucination Audit | monthly, 1st | wiki | verifies every claim still cites something true |
| Wiki — Garden Pass | monthly, 15th | wiki | dedup, reconcile, prune |

The memory drain is Io's weekly memory review (machine agent), not a registry job, so it
carries no row here.

The skill-friction lane has **no scheduled drain** outside agent-compounds, where its
repo-local manager ranks the ledgers daily and proposes fixes to the human. Elsewhere it is
worked only when someone runs the hygiene-pass. That asymmetry is the lane's main risk: it
is the only lane whose backlog nothing bumps.

## Feeders vs drains

Feeders are automatic and cheap; drains need judgment and are therefore rate-limited by
human attention. Every lane's failure mode is the ratio between them.

**Feeders:** context mining · knowledge triage · `reflect` at session end · every run that
writes a friction entry.

**Drains:** Io's memory review (memory) and the agent-compounds manager (frictions) — each proposes,
the human rules, approved items are fixed in-session · `skill-builder` hygiene-pass · the monthly wiki passes.

**The one-way valve.** Nothing applies to a target except in a session with the human
or a hygiene-pass under its own deterministic guards. A skill that applies its
own proposals outside that has removed the gate that makes the whole system safe.

## Run markers

A scheduled job that leaves no artifact cannot be distinguished from one that never fired.
Each lane's proof-of-life:

| Marker | Tells you |
|---|---|
| `<your-deployment>/health/reports/retrieval-evals-<date>.json` | the nightly recall measurement |
| a proposal's `status:` frontmatter | `pending` → `applied` / `rejected`; the terminal value means it actually landed |
| a friction entry's `status:` | `open` → `promoted` when the skill edit ships |

**A missing marker is a finding, not an absence.** Compare the marker's timestamp against
the cadence: a weekly job whose marker is 3 weeks old did not run quietly, it failed
quietly.

## Wiring a new job

1. **Check the capability is reachable at the job's cwd.** A job running at `cwd=X` can
   only invoke skills and scripts projected to X or above it. A heartbeat that references
   an absent skill fails unattended, at 3am. (`context-engineering` § ALTITUDE.)
2. **Pin `enabled_on`** to the machines that should run it. Unpinned jobs either
   double-run or never run.
3. **Write a marker** — a dated artifact under `<your-deployment>/health/reports/` or an
   equivalent state file. If the job's only output is a Slack message, it is unverifiable.
4. **Decide the failure surface.** A non-zero exit is the scheduler's page signal; make
   sure a real failure exits non-zero and a benign one does not. A job that always exits 0
   is a job nobody will ever notice breaking.
5. **Say what it drains.** A job that only feeds a lane increases the backlog. If nothing
   downstream consumes its output, wiring it makes the system worse, not better.

## Agent ledger

Recurring agent duties are **not** scheduled jobs. Each agent keeps one `LEDGER.md` beside
its `SKILL.md`, and the agent decides what is due when it runs.

```
# <Agent> ledger
Handoff: <what the next run must check, or —>
| Duty | Cadence | Last done | How |
|---|---|---|---|
| tools.lock-refresh | 30d | 2026-11-16 | modules/tools.md §2 |
```

- **Open:** read the handoff line, then do every duty past its cadence (or list it as gated).
- **Close:** stamp `Last done` for duties done; overwrite the handoff line. It never accumulates.
- Plain text, no CLI: the agent reads and edits it. Lessons still go to memory via `reflect`;
  tasks for the human still go to their task tracker. Keep it beside the agent's `SKILL.md`.
