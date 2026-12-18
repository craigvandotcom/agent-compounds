# Skill Authoring Structure, Testing Protocol & Verification Gate

## SKILL.md Structure

```yaml
---
name: skill-name          # Max 64 chars, lowercase/numbers/hyphens only
description: Use when...  # Max 1024 chars, third-person, concrete triggers
---

# Skill Name

**Purpose:** [One sentence]
**Domain:** [Area of functionality]
**Status:** [MVP / Complete / Planned]

---

## When to Use This Skill

**Intent Triggers:**
- [Specific scenarios]

**When NOT to Use:**
- [Exclusions]

---

## Core Pattern

[Main technique or workflow - the "how"]

---

## Quick Reference

[Scannable table or bullets for fast lookup]

---

## Supporting Documentation

| File | When to Read |
|------|--------------|
| `file.md` | [Trigger condition] |

---

## Common Mistakes

| Mistake | Fix |
|---------|-----|
| [Problem] | [Solution] |
```

---


## Skill Testing Protocol

**CRITICAL: Skills must be tested before deployment.**

### RED-GREEN-REFACTOR for Skills

From obra/superpowers: "If you didn't watch an agent fail without the skill, you don't know if the skill teaches the right thing."

**1. RED: Establish Baseline Failure**
- Run scenario without skill installed
- Document actual agent behavior
- Identify what goes wrong
- Capture specific failure modes

**2. GREEN: Verify Skill Success**
- Add skill to system
- Run same scenario again
- Verify agent now succeeds
- Document what changed

**3. REFACTOR: Close Rationalization Loopholes**
- Watch for agent workarounds ("I thought X was acceptable...")
- Add explicit guidance to prevent shortcuts
- Test edge cases
- Tighten descriptions if skill isn't triggering

### Natural Language Trigger Testing

**Test that skills activate from natural prompts without explicit mentions.**

**Example test cases:**
```
Skill: test-driven-development
✓ "Add login feature to the app"
✓ "Fix the payment processing bug"
✗ "Review this code for me" (reading only, not implementing)

Skill: skill-builder
✓ "Create a skill for processing PDFs"
✓ "Help me organize this workflow into a skill"
✗ "What are all the skills available?" (query, not creation)
```

### Common Rationalization Loopholes

| Agent Says | What It Means | Fix |
|------------|---------------|-----|
| "Too simple to need skill" | Avoiding proper workflow | Add "even simple tasks" to description |
| "I'll test after implementation" | Skipping verification | Make testing mandatory in workflow |
| "This is just a quick fix" | Bypassing standards | Add "all changes require..." constraint |
| "Already manually verified" | Avoiding documented verification | Require specific commands run |

---

## Verification Gate

**Before claiming skill is complete, you must pass this gate:**

**Step 1: Demonstrate Failure**
- [ ] Run scenario without skill
- [ ] Document what agent does wrong
- [ ] Capture specific failure (not hypothetical)

**Step 2: Demonstrate Success**
- [ ] Install skill
- [ ] Run exact same scenario
- [ ] Agent now succeeds
- [ ] Document what skill enabled

**Step 3: Test Edge Cases**
- [ ] Try 2-3 variations of trigger phrases
- [ ] Verify skill activates from natural language
- [ ] Confirm skill does NOT activate on exclusions
- [ ] Close any rationalization loopholes discovered
- [ ] **No bare foreground `sleep`** — `grep -nE 'sleep [0-9]' <skill files>`: every hit
      must sit inside a wait/until loop. A bare foreground sleep is harness-blocked; in
      an unattended run it burns a whole turn. Use a polling loop with an exit predicate,
      or `Monitor`.

**Step 4: Evidence Review**
- [ ] Show before/after comparison
- [ ] Explain what changed
- [ ] Confirm skill teaching the right thing

**You cannot skip this gate. No rationalizations accepted:**
- ✗ "Testing would be redundant"
- ✗ "The skill is too simple to test"
- ✗ "I'll verify it works in production"
- ✗ "Manual testing is sufficient"

**Only acceptable outcome:** Documented evidence of failure → success → edge cases covered.

---

## Writing Style Guide

### Voice and Tone

**For Instructions (imperative):**
- "Validate input before processing"
- "Load reference documentation when needed"
- "Test scenarios without skill first"

**For Descriptions (third-person):**
- "Use when user needs validation"
- "Applies to scenarios requiring X"
- "Triggers on mentions of Y"

**For Explanations (active voice):**
- "This pattern enables X"
- "The verification step catches Y"
- "Progressive disclosure reduces context bloat"

### Trigger Phrase Specificity

**Vague (low activation accuracy):**
```yaml
description: Helps with task management and organization.
```

**Specific (high activation accuracy):**
```yaml
description: Use when user mentions tasks, todos, deadlines, reminders, calendar events, scheduling, or daily planning. Handles task creation, prioritization, and time blocking.
```

**Pattern:** List concrete nouns/verbs users actually say, not abstract purposes.

---
