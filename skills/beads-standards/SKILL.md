---
name: beads-standards
description: 'Use when creating, refining, or reviewing a bead in any `.beads/` project — labels, refined vs unrefined, human-gate/DECISION cards, dependencies, close_reason, or priority/status. Triggers: "beads standard", "bead template", "human-gate", "DECISION bead", "create a bead", "close reason", "wire dependencies". Standard only (not an executor: refine via ac-polish, capture via ac-backlog, compile via ac-beadify).'
---

# Beads Standards

**Purpose:** one canon so a bead written in one consuming app reads the same as one in
the root repo or agent-compounds.
**Status:** Complete (ratified 2026-07-15 — bead `ac-lv5`)

## Scope & adoption

One standard, every `.beads/` project — apps, root repo, agent-compounds itself, and
any future personal-task db. Adoption is **per-project and currently uneven**
(coverage varies by board: the flagship app's board is mostly refined, newer boards barely) — that's expected,
not a violation to chase down retroactively. This skill defines what a **new** bead
must do; § Backfill below is the one-time catch-up list for what's already behind.

Pipeline-side extensions for the agent-compounds `ac2` production line (batch-epic +
in-session refine, bead routing, claim semantics, binding-vs-advisory)
live in `skills/beads-standards/reference/bead-conventions.md` — this skill is the wider floor every
project stands on; that file is the detail layer `ac2` skills also need.

## Bead taxonomy — agent bead vs human bead

Every bead is one of two kinds; the kind decides who may close it.

| Kind | Default | Marker | Closes |
|---|---|---|---|
| **Agent bead** | Yes — every bead starts here | none | Any agent, on verified completion |
| **Human bead** | No — must be explicit | `human-gate` label | the operator only; agents enrich, never close |

**`human-gate` is the SOLE human marker.** Assignee is clean but ~9% populated;
`DECISION:`-prefixed titles leak past label-based scans. Five deprecated synonyms
**merge into `human-gate`** — replace on sight, never create a new one:

`human-only` · `human-blocked` · `human-required` · `<operator>-required` · `<operator>-context` → **`human-gate`** (the last two carried the operator's `factory.json` `human.name` literally — quote them from the live label list, never from this doc)

Why it matters beyond hygiene: the cockpit's leverage/on-you lanes and its 15-second
decision rule are computed directly off this one label (`is_pending` + `human-gate`
predicates, `/fleet.json` — `infrastructure/services/cockpit/SKILL.md`). A missed
synonym is a bead the cockpit cannot see.

## Human-gate template (two card kinds — one gate label)

A human bead is a **card**, not a flag — everything the operator needs to act is on it.
`human-gate` stays the **SOLE** gate label: no `-gate` variant is ever introduced. The
two kinds below differ only by **title prefix** and body template, so the cockpit's
`is_pending` + `human-gate` predicates are untouched — the split is at the template
level, not the label level.

**`human-gate` is INVALID without an explicit `Gate-reason:` marker in the body.** The
label is legal only when the body names what ONLY the human can supply:

```
Gate-reason: fork — <the irreducible choice; no option is objectively better>
Gate-reason: authorization — <what is spent or exposed>
Gate-reason: intent — <what was meant; unrecoverable from the repo at any depth>
Gate-reason: action — <the outward-facing act only the human may perform>
```

A `human-gate` with no marker is invalid — do not file it. Mechanical work is never gated.

**The check runs BOTH ways.** A bead whose acceptance criteria cannot be satisfied without
the human MUST carry the label and a marker. An unmarked one is worse than a false gate: no
docket shows it, so every wave claims it and bounces it. "I could not decide" is not a
gate reason — finish the analysis or name which of the four applies.

**`DECISION:` — a decision card** (a fork that passes the escalation test). The card shape,
the three mandatory fork fields (`evidence:` · `consequence:` · `recommendation:`), and the
five-condition test (Real · Unsettled · Not evidence-settleable · Human-owned consequence ·
Costlier wrong than asked) have ONE home: `reference/human-gate-template.md` § The escalation
test, with `## Before filing` as the run order. Every site points there and defines nothing
itself. (`HUMAN:` remains an accepted alias prefix for a decision-shaped gate that isn't a
fork — an approval, credential handoff, or go/no-go — same fields, same wiring rule.)

**`ACTION:` — an action card** (a do-in-the-world task only the operator can perform — a console
toggle, a store submission, a credential handoff). Not a fork, so **no options block**; the
copy-paste field block + worked example (`bd-9x4k2.7`) live in
`reference/human-gate-template.md` § ACTION cards.

**MANDATORY dependency wiring — not optional, not "if convenient":** every bead this
decision gates gets a `blocks` edge back to the decision, at creation time
(`br dep add <downstream> <decision-id>`; the Exhaust-Rule rationale + cockpit ground
truth #3 — 30/31 open gates with zero downstream reach before this rule — live in
`reference/human-gate-template.md` § Mandatory dependency wiring).

## Agent bead template

Title is **verb-first** ("Fix the settings race", not "Settings race condition").
Description carries `## Acceptance Criteria` (falsifiable — a criterion both branches
of a choice satisfy gates nothing). Type-specific required sections and the full body
template (`## Steps to Reproduce` for bugs, `## Test Scope`, evidence, etc.) are the
`beads-standards/reference/bead-conventions.md` § Body template contract — that's the `br lint` gate,
inherited machine-wide, not repeated here.

**Refined / unrefined — the readiness gate:**

| Label | Meaning |
|---|---|
| `refined` | Implementation-ready **and probe-bearing**: every AC names an executable probe — a `Probe:` line a gate can run. Stamped **exclusively** by `skills/_tools/stamp-refined.sh` at refine convergence, which refuses probe-less descriptions — no conductor or capture step ever applies it directly. |
| `unrefined` | Needs a refinement pass before agent pickup. Default at creation. |
| *(neither)* | **Ungraded — never assume ready.** Missing-both is not "not ready" either; it's unknown. Fail-safe: treat as unrefined until graded. |

**`kind:` is retired** — do not label a new bead with it; a factory defect belongs in a
`friction:` block, never the board, and a real factory action already carries its own
trigger or dependency edge without a third filing axis.

**Every `br create` in the fleet satisfies one capture contract — `reference/bead-schema.md` § Required axes.** It names the required axes (`origin:<skill>` for the creating workflow; a readiness label on every non-epic bead) and the two enforcers that hold them: `hooks/bead-capture-guard.py` at creation, `lint.sh` Check 19 on the templates the registry ships. Skills carry their own template, never their own copy of the rules — point at the contract with a `§` anchor. Origin values: `reference/bead-schema.md` § The origin label.

Readiness for pickup = **presence** of `refined`, never inferred from the absence of
`unrefined`. This is what gates loop/agent pickup everywhere this labelling is adopted.

**Holds are labels or edges, never body prose.** A "do not implement" that lives only in the
body is invisible to every eligibility filter — the bead still reads claimable and burns a
claim before its first read. Carry a hold as `human-gate` (human fork), an open `blocks`
edge (waiting on work), or `deferred` (waiting on time); the body may explain the hold, never
carry it alone. (Measured: bd-1538r, 2026-08-29 — self-held in prose, claimed anyway.)

**`cross-repo` — work whose bytes live in a different git repo than the board that
holds the ticket.** Mandatory body line: `Repo: <name>` (the owning checkout —
`agent-compounds`, `infrastructure`, etc.). Enforcement: `ac-implement/SKILL.md`
selection filter still *selects* these beads (the board that holds the id is the
only one that can see them); the env-prerequisite table + `ac-pipeline/references/commit-discipline.md`
§ Cross-repo skill/infra beads require the session to **commit in that repo**,
never into the board repo. Do not overload `human-gate` as a routing stopgap.

## Sequencing & parentage (derived, not authored)

**Bead-level `blocks` edges are the only authored sequencing truth.** Epic order is
DERIVED from the cross-epic bead edges beneath it — epics are sequenced so as to honour
the bead edges that cross between them, never the reverse — epic order follows the bead
edges, it never leads them. **No workflow EVER authors an epic->epic dependency edge.**
No authored `blocks` edge may have an epic endpoint — containment (`parent-child`) already
sequences an epic against its children, and every epic-endpoint `blocks` edge is an I2
violation. The epic-edge detector in `ac-pipeline/references/board-scan.md` implements this.

The only legitimate cross-epic edge is a genuinely bead-shaped **consume** — bead B needs
an artifact bead A delivers. The falsifiability test before adding any cross-epic edge:
*does B actually need A's `## Delivers` artifact?* If not — if the ordering is strategic
("do the auth epic before the billing epic") with no bead-level cause — it is **not** an
edge. Strategic ordering lives in priority (`0`-`4`) plus `ac-align`, never in the
dependency graph. A fabricated edge serializes work that could run in parallel and risks
wedging a whole chain.

**Routing is a convention, not a hard gate; `--parent` is CONTAINMENT only, never
provenance.** The routing table (per creation source), the Arm-0 human-gate exception
(the ONE enforced parentage), and the full `--parent`/dot-child semantics + recovery
(`br close --force`, bd-nbn3h) are pipeline canon — `beads-standards/reference/bead-conventions.md`
§ Bead routing + § `--parent` is CONTAINMENT only. Floor rule worth knowing everywhere:
provenance uses `-t discovered-from`, never `--parent`.

## Status & priority canon

| Status | Semantics |
|---|---|
| `open` | Not yet started |
| `in_progress` | Actively claimed. Stale >7 days gets challenged — re-verify the claim before trusting it (`br stale --status in_progress --days 7`; tighter than `br stale`'s generic 30-day default) |
| `blocked` | parked after repeated failure, needs a human |
| `closed` | Done. **Requires `close_reason`** (`br close -r "..."`) |
| `deferred` | Scheduled for later. **Requires `defer_until`** (`br defer --until <date>`) — a deferred bead with no date is a lost bead |
| `tombstone` | Deleted (`br delete`) — excluded from every "live" scan |

**`close_reason` is structured, not free text:** lead with an outcome verb, then
detail — `shipped: ...`, `fixed: ...`, `wontfix: ...`, `duplicate: ...`,
`obsolete: ...`. This is what lets a future pass cluster closed beads into
codify-as-rule candidates (cockpit phase 4) — an unstructured reason can't be
clustered.

**Typed close evidence:** after the verb, the detail names evidence appropriate to the
bead's TYPE (bug → regression test; investigation → findings + spawned fix beads;
task/feature → delivered artifacts). Per-type detail + enforcement model: pipeline canon,
`beads-standards/reference/bead-conventions.md` § Per-type close artifacts — not restated here.

**Priority is `0`-`4`, integers only** (`P0`-`P4` accepted as input, stored as int).
0 = critical, 4 = backlog. Never a word ("high"/"low") in the field itself. Each level admits
on a TEST — `reference/bead-conventions.md` § Priority admission; type admits the same way, § Type
admission (pick-order drains `bug` first, so type schedules). Without a test everything lands `2`.

## Verification verdicts (structured comments)

Close-status alone is a weak eval label — a bead can close green while its symptom
survives; only the verdict chain shows it (a bead once closed green while the
symptom it targeted lived on). So each verification ceremony (QA, review, CI,
prod-triage) records its outcome as a **structured comment** on the bead — not prose:
greppable, survives `br` version changes, and clusterable by the same tooling that reads
`close_reason`. It is a structured-COMMENT convention — **not** a sidecar file, **not**
new `br` schema fields (labels are too coarse for a per-ceremony verdict).

**Grammar** (mirrors `close_reason`'s outcome-verb shape, so one clustering pass reads both):

- The outcome verb leads the `VERDICT:` label, colon, then detail — exactly like
  `shipped:`/`fixed:`. Closed verb set: `passed` · `failed` · `blocked` (couldn't verify —
  env/infra) · `waived` (verification deliberately skipped, reason in the detail).
- Stable greppable prefix: `grep 'VERDICT:' .beads/issues.jsonl`.

**VERIFIERS write verdicts; IMPLEMENTERS never do (Goodhart guard).** The agent that
produced the work does not grade it — the verdict is written by the QA / review / CI /
prod ceremony that checks it. An implementer stamping its own verdict as `passed` is
grading its own homework; that is a convention violation, not a verdict. This separation
is what makes the verdict trustworthy as an eval label.

**Catch-stage vocabulary — a CLOSED set.** A finding bead carries exactly one catch-stage
label naming the lens that caught the escape:

`qa-finding` · `review-finding` · `hygiene-finding` · `ci-finding` · `prod-finding`

Escape-depth metrics count on this set, so it is closed — no new `*-finding` token is minted
without a migration note (see LABEL-FREEZE). Sentry-sourced findings **normalize into
`prod-finding`** (an alias, not a sixth token). As of ratification: `ci-finding` and
`prod-finding` are new; `qa-finding`/`hygiene-finding` are defined but were unused;
`review-finding` is in active use.

## LABEL-FREEZE (eval-load-bearing labels are versioned)

A subset of labels is **load-bearing for skills-eval metrics** — silently renaming or
repurposing one breaks every downstream measurement that keys on it. These labels are
**frozen**: stable and versioned, renamed ONLY with a migration note (a dated line in the
migration log below **and** a one-time `br label rename` sweep recorded in the backfill
checklist). The frozen set:

- `refined` — the readiness gate
- `human-gate` — the sole human marker
- the VERDICT grammar tokens — `passed`/`failed`/`blocked`/`waived` + `discovered-from`
- the catch-stage closed set — `qa-finding`/`review-finding`/`hygiene-finding`/`ci-finding`/`prod-finding`
- the refine-path pair — `refine-full`/`refine-light` (stamped by `ac-polish` at finalize; `refine-light` records a disclosed reduced-process deviation, making the light-path frequency/safety measurable)
- `origin:<skill>` — the creator/provenance axis, enforced forward-only by `hooks/bead-capture-guard.py`

Adding a NEW load-bearing label is allowed (it breaks no existing series); **renaming or retiring** a frozen one requires the migration note. Worked example — **`degraded-solo`** (added 2026-07-29, bd-nreuv): a capability-starved run (no `Task` tool, or spawns exhausted) stamps it **alongside** the path label, never instead of it, so the pair series above stays intact and `refine-full ∧ degraded-solo` is one grep; grammar + the `refine-light-solo` criteria live in `ac-pipeline/references/degraded-mode.md`. Migration log:

- 2026-08-29 — `origin:ac2-*` label series renamed to `origin:ac-*` equivalents
  (origin:ac2-implement→origin:ac-implement, origin:ac2-review→origin:ac-review,
  origin:ac2-beadify→origin:ac-beadify, origin:ac2-polish→origin:ac-polish,
  origin:ac2-plan→origin:ac-plan, origin:ac2-publish→origin:ac-publish) as part of the
  ac2→ac skill rename. The ledger sweep runs in the app repo at the same cutover.
  Historical bead comments keep the old tokens — comments are history, not labels.
- 2026-08-29 — `refined` definition tightened (not renamed, no sweep needed): it now means
  probe-bearing, and `skills/_tools/stamp-refined.sh` refuses probe-less descriptions.
  Zero-probe stamps from before the floor are labeling defects — restamp on sight, never
  grandfather. (Measured: 18/22 ready-pool beads probe-less, ac-implement run 2026-08-29.)

**The per-close worker-identity stamp is retired** (maintainer ruling, 2026-09-27) — its one
reader is retired with it; the stamp step is out of the worker procedure.

## Label hygiene rules

- **kebab-case, lowercase only.** `human-gate`, not `Human-Gate` or `human_gate`.
- **No slashes** — `br` rejects them outright. `wave-NNN`, never `wave/NNN` (the git
  branch `wave/NNN` is a different namespace and is fine).
- **50-character cap.** `br` rejects a label longer than 50 characters with an
  explicit validation error (`Validation failed: label: exceeds 50 characters`).
  It never silently truncates. Keep labels short enough to survive the cap.
- **Prefer an existing label over inventing one.** Check first: `br label list-all`
  (falls back to `grep -o '"labels":\[[^]]*\]' .beads/issues.jsonl` if that command
  isn't available in an older `br`).
- **Casing/spelling variants are the same label — normalize, don't multiply**
  (`core`/`CORE`, `followup`/`follow-up`, `bugfix`/`bug-fix`, `phase2`/`phase-2`,
  `appstore`/`app-store`, `preflight`/`pre-flight`, `browser-qa`/`browser-QA`,
  `repo:agent-compounds`/`repo-agent-compounds`). Pick the kebab-case form, rename
  with `br label rename <old> <new>`.
- **`qa-blocker` is REPO-WIDE, not per-bead.** It is a gate label: Hard-stops
  batch close-out for every batch in this repo until removed. Use it only
  when the whole ship path must halt pending QA. To mark a single bead blocked, use the
  `blocked` status (§ Status & priority canon), never this label.

## Deep Reference (`references/cli-and-session-protocol.md`)

- Full `bv` / `br` command reference, label/dependency gotchas, session close/push protocol (`ac close` / `ac push`), and historical 2026-07-15 backfill notes live in `references/cli-and-session-protocol.md`.

## Where beads live

Every repo with work has its own `.beads/` (`issues.jsonl` tracked, `.db` gitignored
local cache). Deps only gate within one db — a bead belongs in the repo whose code it
changes; there is no cross-repo dependency graph (0 cross-project `blocks` edges exist
today, confirmed by the cockpit audit — the operator is the only shared node across
projects). Cross-project visibility is a dashboard/docket concern (cockpit, or
`ac-human` where deployed), never a reason to invent a shared db.

**Public-repo rule:** agent-compounds's `issues.jsonl` is world-readable. Beads there
carry no strategy, money, personal, or credential content — a sensitive decision's
memo goes in a private home (`_plans/`, root repo) and the bead itself carries only a
neutral title + pointer.

---
