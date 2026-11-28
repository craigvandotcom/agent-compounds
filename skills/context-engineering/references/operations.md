# operations — how the compounding system runs

The operational architecture of the org's memory: three lanes that each turn raw
experience into something a future session can retrieve, and the machinery that keeps
them draining.

## The boundary (read this before adding anything here)

`context-engineering/SKILL.md` is the **constitution** — where a durable item goes
(`{type} × {domain}`), what loads when (L0–L4), which layer an instruction belongs in.
This reference is the **operations manual** — who runs, on what cadence, what drains
what, and how to tell whether it is working. Doctrine questions go there; "is it
running" questions come here.

Never restate the taxonomy, the L0–L4 table, or the placement ladder in this reference.
Cite them. One source, per `context-engineering` § Common Mistakes.

| Skill | Owns | This reference defers to it for |
|---|---|---|
| `context-engineering` | the constitution | taxonomy · homes · L0–L4 · placement · altitude · promotion doctrine |
| `reflect` | session-end capture | how a single session's lessons are extracted and routed |
| Io's `memory.review` (machine agent) | synthesis · lint · judge · fix | the review's phases, what's fixed in-session vs. sent to `ac-backlog` |
| `wiki` | synthesis pages | page types · frontmatter · citation rule · gardening |
| `skill-builder` | the skill corpus | friction capture · maintenance ledger · hygiene-pass |

## The three lanes

Every lane has the same four beats — **capture → refine → drain → enforce**. A lane is
healthy when all four run; it fails silently when the drain stops while capture keeps
going.

| Lane | Atom | Capture | Refine | Drain | Enforce |
|---|---|---|---|---|---|
| **L3 memory** | a fact/rule/decision in `<memory-root>` | `reflect` at session end; nightly context-mining | Io's memory review (rollup ranking) | Io's memory review (weekly; human rules, fixes in-session) | `memory-lint.py` |
| **Skill frictions** | a `FRICTIONS.md` entry in a skill | the skill's own run, via `reflect` | weighting by impact × frequency × recurrence | `skill-builder` hygiene-pass; promotion to skill text | `lint.sh` |
| **Wiki synthesis** | a cited page in `wiki/` | promotion from clustered facts | monthly garden pass | hallucination audit | `memory-lint.py` (wiki kind) |

**The lanes are not parallel copies — they differ by what the atom is FOR.** An L3 fact
answers a question a future session will ask. A friction entry records that a *procedure*
misbehaved, so it is evidence for changing the procedure, not knowledge to retrieve. A
wiki page integrates many facts into one narrative a human reads. Routing an atom into
the wrong lane is the commonest structural error: see `references/lane-contracts.md` §
Choosing a lane.

## When to Use

- Diagnosing the substrate: recall got worse, the nightly is red, the docket is stale.
- Deciding which lane an atom belongs in, or what earns a wiki page.
- Wiring or changing a job that feeds or drains a lane.
- Onboarding to how the compounding system fits together.

**When NOT to use:**
- Where does this fact go? → `context-engineering`
- Capture this session's lessons → `reflect`
- Review the memory docket → Io's memory review (machine agent)
- Review the friction docket → the agent-compounds manager (repo-local)
- Write or garden a page → `wiki`
- Fix a skill's own text → `skill-builder`

## Supporting files (load on demand)

| File | When to read |
|---|---|
| `references/lane-contracts.md` | routing an atom · what earns a wiki page · what each lane guarantees |
| `references/cadence-and-jobs.md` | which job runs when · what it drains · run markers |
| `references/health-surface.md` | the substrate looks wrong · a gate is red · before trusting a green signal |

## Health surface

Five commands answer "is it working". Run them before believing any narrative about the
substrate — including this reference's.

```bash
# your deployment's own scripts — placeholders below; if one doesn't exist, treat
# that check as unverified, not passed
python3 <your-deployment>/scripts/health/memory-lint.py        # substrate integrity
python3 <your-deployment>/scripts/health/wiki-metrics.py       # governance metrics, docket age
python3 <your-deployment>/retrieval-evals/run-evals.py # can the hook still FIND things
python3 <io-skill>/scripts/memory-rollup.py --json              # the docket Io's memory review reads live
```

Interpretation, thresholds, and the traps each one hides: `references/health-surface.md`.

## Failure modes

- **A green canary does not mean the right thing arrived.** Injection health proves the
  pipe carries something; it says nothing about relevance. Only the retrieval eval
  measures whether the *correct* memory surfaces. Recall can rot for weeks behind a green
  dot.
- **Capture outruns drain.** Writing more memory is the easy half. When the drain stalls,
  the queue silently becomes a backlog of decisions nobody is making — and every new
  proposal makes the next review more expensive.
- **Never enforce against a corpus you have not cleaned.** Promoting a lint warning to a
  violation, or ratifying a baseline, freezes the current state in as correct. Clean
  first, then tighten — in that order, in separate commits.
- **A proposal decays while it waits.** Line numbers drift, counts grow, and the premise
  can go false. Re-derive a queued proposal's claims from disk before applying it; the
  judge's verdict was true on the day it was written.
- **Retrieval is the ceiling on everything else.** No capture, synthesis, or gardening
  improves a session that never sees the result. When recall and hygiene compete for
  attention, recall wins.
