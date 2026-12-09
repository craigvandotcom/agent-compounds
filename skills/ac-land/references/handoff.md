# ac-land Phase 4 — hand-off mechanics

## Session summary

Output for the user and next session:

```
🛬 LANDED
   N beads closed · M ready
   K commits pushed

GATES
   ✓ all passing | ⚠ N issues filed

LEARNED
   X upgrades · <targets, stacked>

OPEN
   <bead-id>  <blocker, ≤ 25 chars>
```

M comes from `br ready --json`. Omit OPEN when nothing is filed or blocked. Layout:
`skill-builder/references/command-patterns.md` § 7 — every line ≤ 40 columns.

**Present next session choice with `AskUserQuestion`** — interactive sessions only. When driven
headless by the ac-implement coordinator's Exit-Land prompt ("never `AskUserQuestion`"), skip
this ask entirely and just emit the summary — the loop, not a human, decides what runs next
(same carve-out as `ac-publish`):

```
AskUserQuestion(
  questions: [{
    question: "Session landed. What's next?",
    header: "Next step",
    multiSelect: false,
    options: [
      { label: "Start next wave", description: "Run /ac-plan or /ac-implement — {M} beads remaining, pick up the next wave" },
      { label: "Refine remaining beads", description: "Run /ac-polish — revise remaining beads before implementing the next wave" },
      { label: "Done for now", description: "Session over — nothing more to do until the next wave is picked up" }
    ]
  }]
)
```

Note: `ac-land` runs **LAST** — after the merge. Merging is the work; landing brings it to rest
(clean + wiser). When driven by the ac-implement swarm, land is the **guaranteed exit step for
every stop path**, so the loop is never "done" until it has landed. By the time landing runs,
THIS wave has already merged to the resolved trunk branch — there is nothing left to merge for it.
The only next steps are starting the next wave or stopping.

## Preserve the raw friction carrier (before teardown discards /tmp)

Preserve any retrospective artifact under `.compounds/reviews/` through the locked landing lane (`chore-land.sh --no-ledger --actor "${AGENT_NAME:-ac-land}" --message "ac-land: preserve retrospective — RUN ${RUN_ID}" --path <file>`). The legacy `/tmp/loop-retro-*.md` carrier is retired — `ac-land` drives directly from live `git log`, `br list --json`, and `<git-common-dir>/ac-flight/`.