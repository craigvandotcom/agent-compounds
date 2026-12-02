# Domain Agent Standard (Archetype 3)

Canonical structure for long-lived domain agents (`io`, `pi`, `chi`, and app managers).
This replaces the retired `_agent-*/` home pattern (`soul.md` / `heartbeat.md` / `status.md`) with a standard skill folder that loads on demand across every harness.

## Standard directory layout

```text
.claude/skills/<agent>/
  SKILL.md          # ~80–130 line spine (orchestrator rules, CLI aliases, module table, modes)
  LEDGER.md         # Handoff line + cadence duties table (Duty | Cadence | Last done | How)
  FRICTIONS.md      # Sensor log of recurring pain (consumed by friction-rollup.py)
  modules/*.md      # One file per owned sub-domain (loaded on demand)
  scripts/*.py      # Deterministic probes and single-writer CLIs (zero tokens when green)
  references/*.md   # Static maps, rubrics, formats, templates (one level deep)
```

## Spine (`SKILL.md`) sections

Keep `SKILL.md` lean (~80–130 lines) so every wake pays minimal tokens:

1. **Frontmatter:** `name` + trigger-first `description` (`Use for ...` / `Use when ...`, explicit `NOT for ...` exclusions, <=1024 chars).
2. **Header:** `# <Name> — <Role>`, `**Purpose:**`, `**Domain:**`, `**Status:**`.
3. **`## The model`:** 3–5 bullets stating inputs, outputs, and the feedback loop.
4. **`## Rules (every run, every module)`:** Numbered standing constraints using three explicit autonomy buckets:
   - **No approval:** read-only probes, reversible auto-heals, drafts, ledger/report writes.
   - **Batch approval (if applicable):** reversible bulk changes after the human sees the list.
   - **Needs you:** external sends/publishes, money/billing, destructive deletes, `sudo`/production writes, strategy edits.
   - Always include: **Scheduled runs never use `AskUserQuestion`** (questions go under **Needs you**) and **one writer per channel** (use the agent's script, never hand-rolled API calls).
5. **CLI aliases block:** Short bash aliases (`S=...`, `python3 -I`, `with-secrets ...`) so every module invokes the same deterministic entry points.
6. **`## Modules`:** Table mapping `Module | Owns | Probe / Writer | Read`. Every file in `modules/*.md` must appear here, and every row must exist on disk.
7. **`## Ask mode`:** On-demand requests load only the relevant module.
8. **`## Check-in mode` (or `## Wake & check-in modes`):**
   - **0 · Close the loop:** Read `LEDGER.md` (handoff line + due duties) and prior report; re-probe open items.
   - **1 · Gather / Snapshot:** Run deterministic probes (or parallel read-only module workers).
   - **2 · Act / Heal:** Execute no-approval fixes and re-probe to verify.
   - **3 · Report:** Only non-empty sections — **Needs you** (numbered, plain words, recommended option first) · **Fixed** · **One line**. When nothing is needed and nothing was fixed, reply with the one line only.
   - **4 · Close:** Stamp completed duties and rewrite the `LEDGER.md` handoff line, run `mark-run` (if present), and log any skill friction in `FRICTIONS.md`.

## State & reports separation

- **Inside the skill (git-tracked):** `SKILL.md`, `LEDGER.md`, `FRICTIONS.md`, `modules/`, `references/`, `scripts/`.
- **Outside the skill (runtime):** Ephemeral state, caches, SQLite DBs, and cursors belong in `~/.local/state/<agent>/`. Dated run reports belong in the domain's reports directory (e.g. `health/reports/` or `<domain>/reports/`), not mixed into skill source.

## App Manager lightweight profile

Single-app managers (such as an app's `CORE/workflows/check-in.md`) do not need `modules/` until they span 3+ independent sub-domains. They still adopt the core contract:

- **Autonomy rules** (No approval vs. Needs you, never `AskUserQuestion` on scheduled runs).
- **`LEDGER.md`** (handoff line + cadence duties table, replacing ad-hoc `last-report.md` files).
- **`FRICTIONS.md`** (feeding `friction-rollup.py`).
- **Standard report shape** (**Needs you** / **Fixed** / **One line**).
