---
description: One-shot diverge-then-converge brainstorm prompt when uncertain about approach
---

> For the full 4-phase multi-agent brainstorming workflow (parallel explorers, 100→10 scoring, Six Hats challenge, saved brief), invoke the `brainstorming` skill instead.

## One-Shot Diverge → Converge Prompt

```text
I am exploring how to approach: [TOPIC / PROBLEM].
Context & constraints: [CONTEXT].

Do not jump straight to the first obvious solution. Work in 4 concise stages:

1. DIVERGE: Generate at least 15 distinct approaches spanning conventional,
   minimalist, architectural, and contrarian angles. No filtering yet.
2. CONVERGE: Score and filter down to the top 5 on Concept Quality, Practical
   Utility, Feasibility, and Complexity/Debt ratio. Show the top 3 in detail.
3. CHALLENGE: Attack your own top 3 — what is the hidden flaw (Black Hat),
   missed upside (Yellow Hat), and unconventional twist (Green Hat)? Can you
   combine or transcend them into a MUCH better option?
4. SYNTHESIZE: Recommend 1 clear winner with rationale, 2 runners-up with
   tradeoffs, and the 2–3 key decisions I need to make before planning.
```
