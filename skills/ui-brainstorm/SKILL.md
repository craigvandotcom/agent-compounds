---
name: ui-brainstorm
description: 'Use ONLY when the user explicitly wants MULTIPLE divergent design options or several AI models'' opinions on a UI — design ideation, exploring alternatives, or cross-model consensus ranking. Triggers on "ui brainstorm", "design options", "multiple ideas", "explore alternatives", "what would different models suggest", "consensus on this design". NOT for single-track polish of existing UI (ui-elevate), accessibility/compliance audits (ac-polish/references/ui-checklist.md), or visual/CSS bugs (ui-debug).'
---

> **Generic skill — method only, zero app facts.** This skill is symlinked from
> agent-compounds and shared across consuming apps. It contains technique and
> patterns, not project specifics. **App specifics (project refs, schema names,
> domain rules, feature flows, env values) → read this app's
> `.claude/skills/CORE/SKILL.md`** (and the `AGENTS.md` summary it indexes).
> Do not add app-specific facts to this file — they belong in CORE.

# UI Brainstorm Skill

**Purpose:** Multi-model AI consensus for UI/UX design ideation and critique using cutting-edge vision models
**Tools:** Claude (native), the `openrouter` CLI for the newest Google and xAI flagships: full IDs from `openrouter --list-models <lab> --newest`
**Domain:** Interface design, UX optimization, visual critique
**Status:** Active

---

## When to Use This Skill

**Intent Triggers:**

- User wants UI/UX improvement ideas
- User needs design critique with multiple perspectives
- User mentions "design brainstorm" or "multiple ideas"
- User has a screenshot needing evaluation
- User wants consensus on best approach

**Example Phrases:**

- "Help me brainstorm UI improvements for this page"
- "Get multiple design ideas for this interface"
- "What would different AI models suggest for this design?"
- "Run a design critique on this screenshot"

**When NOT to Use:**

- Single design iteration (use direct implementation)
- Already committed to specific design (no brainstorm needed)
- Just checking implementation specs (no ideation)

---

## Core Pattern: Multi-Model Consensus Workflow

**Simple, effective brainstorming with cutting-edge vision models:**

1. **Input** - Screenshot(s) + context
2. **Parallel Brainstorm** - 3 vision models generate improvement ideas
   - Claude Opus 4.8 (native vision)
   - Gemini 3.1 Pro (vision via openrouter)
   - Grok 4.20 (via openrouter)
3. **Cross-Pollinate** - Each model ranks all ideas anonymously
4. **Aggregate** - Borda count consensus + variance analysis
5. **Iterate** - Refine winners or pivot

**Key Principle:** All models see the actual screenshot directly (no text bridges). Preserve dissent - high variance flags valuable controversy.

---

## Simplified Workflow

### 1. Input Phase

**User provides:**

- Screenshot(s) of UI to improve
- Context (what's broken, what needs improvement)

### 2. Parallel Brainstorm (Vision-Native)

**All 3 models receive the actual screenshot:**

- **Claude Opus 4.8:** Native vision in conversation
- **Gemini 3.1 Pro:** `google/gemini-3.1-pro-preview` via openrouter
- **Grok 4.20:** `x-ai/grok-4.20-beta` via openrouter

Each generates 5 improvement ideas scored against design rubric.

**Output:** 15 total ideas (3 models × 5 ideas)

**See:** `workflows/phase1-generation.md`

### 3. Cross-Pollinate Rankings

**Each model ranks all 15 ideas anonymously:**

- Ideas stripped of model attribution
- Each model ranks 1-15 with rationale
- Forces objective evaluation (including own ideas)

**Output:** 3 ranking matrices

**See:** `workflows/phase2-ranking.md`

### 4. Aggregate Consensus

**Calculate Borda count scores:**

- 1st place = 15 points, 2nd = 14, ..., 15th = 1
- Sum across models (max 45 points)
- Calculate variance to flag controversial ideas

**Output:** Ranked list with consensus + dissent

**See:** `workflows/phase3-aggregation.md`

### 5. Iterate/Refine

**User decides next step:**

- Implement winning idea
- Request refinement variations
- Deep-dive controversial high-variance idea
- Run another round

**See:** `workflows/phase4-synthesis.md` and `workflows/phase5-iteration.md`

---

## Quick Reference

### Command Invocation

```
/ui-brainstorm [screenshot-path] [context]
```

### Design Rubric (5 Criteria)

| Criterion       | Weight | Question                                |
| --------------- | ------ | --------------------------------------- |
| Visual Appeal   | 20%    | Does it look professional and engaging? |
| Usability       | 30%    | Is it intuitive and accessible?         |
| Brand Alignment | 15%    | Does it match brand identity?           |
| Innovation      | 20%    | Does it differentiate from competitors? |
| Feasibility     | 15%    | Can it be implemented reasonably?       |

### Borda Count Scoring

- 1st place = 15 points
- 2nd place = 14 points
- ...
- 15th place = 1 point

**Sum across 3 models → Max possible score: 45 points**

### Variance Threshold

- **Low variance (<5):** Strong consensus
- **Medium variance (5-10):** Mixed opinions
- **High variance (>10):** Controversial idea (flag for review)

---

## Deep Reference (`references/output-and-models.md`)

- Vision model roster, structured output templates (Idea, Rankings, Consensus, Controversial), persistence strategy, common mistakes, and integration notes live in `references/output-and-models.md`.

## Supporting Documentation

| File                              | When to Read                    |
| --------------------------------- | ------------------------------- |
| `workflows/phase1-generation.md`  | Running idea generation phase   |
| `workflows/phase2-ranking.md`     | Cross-pollination ranking setup |
| `workflows/phase3-aggregation.md` | Calculating Borda count scores  |
| `workflows/phase4-synthesis.md`   | Creating final report           |
| `workflows/phase5-iteration.md`   | Post-decision refinement        |
| `reference/design-rubric.md`      | Detailed rubric criteria        |
| `reference/borda-count-method.md` | Ranking methodology             |
| `reference/model-prompts.md`      | Exact prompts for each phase    |
| `reference/art-direction-menu.md` | Divergent art-direction looks (vocabulary + admissibility rulings) to seed Phase 1 generation |

---
