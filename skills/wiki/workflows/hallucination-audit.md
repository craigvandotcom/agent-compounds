# Monthly hallucination audit

**Use when:** the monthly scheduled cadence (`<your-deployment>/jobs/monthly.json`,
"Wiki - Monthly Hallucination Audit") — not a manual/on-demand workflow, though it can be
run ad hoc ("audit the wiki for hallucinations", "run the hallucination audit").

**Why this exists:** the wiki's THE CITATION RULE (`../SKILL.md`) is enforced at *write*
time — an agent drafting or updating a page is supposed to cite every claim. This
workflow is the *read-time*, independent check that those citations still trace to real
content — the countermeasure named for the specific failure mode in
`references/research-basis.md`'s anti-patterns table: **hallucination laundering**
(the same process reads and writes the KB, so a hallucination can compound into "truth"
across successive edits). "While trust is established" (per
`<global>/plans/memory-wiki-upgrade.md` Phase 4 item 3) — this cadence exists
because the wiki is young; it is not assumed to be a permanent need, but it does not
retire itself either — a future decision to relax it is the operator's, made on evidence from
several clean audits, not a default.

**Relationship to other passes:** distinct from `garden.md`'s citation-audit pass (which
samples pages generally for citation *hygiene* — dead links, missing citations) and from
Io's memory review, `references/memory-lint-checks.md` check 11 (wiki↔facts contradiction — a *systematic*
sweep of every citation on every page, due whenever the next weekly review reaches it).
This workflow is narrower and stricter: a small, truly random sample, traced by hand,
monthly — the adversarial spot-check that complements the review's exhaustive-but-shallower pass.

## Steps

1. **Sample (deterministic).** Run `python3 <this skill>/scripts/audit-sample.py sample --wiki-dir <org>/wiki --n 5 --seed "$(date +%Y-%m-%d)"` to scan every `status: draft` or `status: canonical` page, extract every line carrying a `[[wikilink]]` citation, and draw **5 at random** with a reproducible seed. Record the sample list (`seed`, `page`, `line`, `claim`, `slugs`) in the audit's output before tracing anything — committing to the sample first prevents post-hoc cherry-picking of easy-to-verify claims.
2. **Trace each claim to its cited source.** For each of the 5: open the cited
   `[[slug]]` (resolves to a memory-home note, an `alignment/decisions/` note, or another
   `wiki/` note per the cross-home resolution `memory-lint.py` already proves for link
   *validity* — this step checks *content*, not just link existence). Read the source
   and judge: does it actually support the wiki page's claim, faithfully (not
   overstated, not understated, not a claim the source never made)?
3. **Classify each traced claim:**
   - **Traceable, faithful** — no action.
   - **Traceable, but the wiki page overstates/misstates it** — same disposition as
     Io's memory-review check 11 (wiki↔facts contradiction): a proposal to fix the wiki page's
     claim, never a silent self-edit.
   - **Untraceable** (the cited source doesn't actually say what the page claims, or the
     citation resolves to a page unrelated to the claim) — this is the hallucination-
     laundering signal. **Becomes a proposal bead**, per
     `[[rule-proposals-become-beads]]` — never an auto-edit, and never silently dropped
     from the report. File via `br create` in the repo the wiki page lives in (today,
     root — `<org>/wiki/` is inside the root repo), type `decision`, labels
     `human-gate,wiki-audit` (NOT `dream-proposal` — that queue's bead lane was retired
     2026-08-27; wiki-integrity items are knowledge defects for the human docket, not
     pipeline self-beads), description naming the page/line/claim and why it's
     untraceable.
4. **Tighten the rules, don't just fix the instance.** If ≥1 of the 5 comes back
   untraceable, that is a signal about the *process*, not just that one page — ask
   whether the wiki skill's citation discipline (SKILL.md's THE CITATION RULE, the
   create-vs-update judgment, the `status: draft` review gate) needs a sharper edge, not
   just a one-off fix. Propose the skill edit the same way (a `skill-improvement`
   proposal → bead), don't hand-edit `SKILL.md` directly from this workflow.
5. **Record the run (machine-readable liveness stamp).** Whether the sample came back clean or not, append one JSONL entry via `python3 <this skill>/scripts/audit-sample.py record --log .compounds/state/wiki-audit-runs.jsonl --seed <seed> --sampled <N> --traceable <T> --overstated <O> --untraceable <U> --beads "<comma-ids>"` so silent stops and trend-over-time are mechanically visible.

## Output

A report: the 5 sampled claims, each traced and classified, any proposal beads filed
(untraceable claims or overstated/misstated claims), and — if the sample surfaced a
process gap — a flagged follow-up on the wiki skill's own citation discipline (never a
direct self-edit of `SKILL.md` from inside this audit).
