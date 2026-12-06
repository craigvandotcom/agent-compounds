# polish · plan mode

The loop is in `ac-polish/SKILL.md` and is the same in every mode. This file supplies only
what plan mode binds, and it is a MANDATORY load for a plan run.

## Bindings

| knob | plan mode |
| --- | --- |
| **TARGET** | the plan's path |
| **ARTIFACT** | the plan file itself — the loop edits it in place |
| **CHECKLIST** | `references/plan-checklist.md` |
| **VALIDATE** | none — a plan has no executable form. Every round records. |
| **READERS** | ONE `coordinator` per round — the reader judges correctness, contradiction and unimplementability and applies its own edits, so it needs judgment tier AND the Edit tool; `references/reader-prompt.md` verbatim |
| **STAMP** | `polish-fixpoint.sh --mode plan` rewrites the plan's YAML frontmatter |
| **GATE** | after STAMPED, branch on status: `draft` (the normal `ac-plan` polish-then-approve flow) → return STAMPED to the caller, no gate script runs; `approved` (re-polishing an already-approved plan) → `plan-approve.sh ready <plan>`; the hand-off never invokes the next stage itself (see below) |

## The stamp is written by the script, never by hand

`polish_rounds`, `polish_fixpoint_sha256` and `polish_stamped_at` have exactly one writer.
Hand-editing any of the three forges a fixpoint that was never measured. Re-stamping replaces
the keys rather than appending, so a re-run cannot leave two contradictory records.

## The plan must be FROZEN for the whole run

The artifact is the deliverable and a human can open it mid-run. An edit from outside the loop
ENDS the run — restart on a frozen plan rather than extending over a moving one.

## Hand-off — branch on status, then stop

After STAMPED, read the plan's frontmatter `status`:

- **`draft`** (the normal `ac-plan` flow — polish runs before final approval) — return
  STAMPED to the caller and stop; no `Next:` line, and no gate script runs. `ac-plan`
  continues at step 10 (final approval).
- **`approved`** (or later, when re-polishing an already-approved plan) — run
  `plan-approve.sh ready <plan>`:
  - **READY** — the approved sections did not move. End with `Next: /ac-beadify <path>` and
    stop.
  - **REFUSED regate `<sections>`** — a gated section moved since approval. End with
    `Next: /ac-plan <path>` (which resumes at step 10 to re-approve and re-run `ready`)
    and stop; unattended, the plan stays at `status: approved` and `ac-human`'s docket
    shows it waiting.
  - **REFUSED not-approved** — the plan never passed approval. End with
    `Next: /ac-plan <path>` and stop.

Never invoke `ac-beadify` or `plan-approve.sh approve` from this hand-off — `ac-plan`
owns approval, the gate decides readiness, and the approved branch reaches its `Next:` line
only through `ready`.
