---
name: testing
description: 'Use when writing, fixing, or reviewing TypeScript/Next.js unit, component, integration, or E2E tests (Vitest, Playwright, RTL, MSW). Triggers: "write a test", "failing test", "flaky test", "add test coverage", "Vitest", "Playwright", "MSW", "mock". NOT for pipeline-gated QA (ac-qa) or code-quality sweeps (ac-hygiene).'
---

> **Generic skill — method only, zero app facts.** This skill is symlinked from
> agent-compounds and shared across consuming apps. It contains technique and
> patterns, not project specifics. **App specifics (project refs, schema names,
> domain rules, feature flows, env values) → read this app's
> `.claude/skills/CORE/SKILL.md`** (and the `AGENTS.md` summary it indexes).
> Do not add app-specific facts to this file — they belong in CORE.

# TypeScript Testing Skill

**Purpose:** Guide writing high-quality tests for TypeScript/Next.js code
**Stack:** Vitest, React Testing Library, Playwright, MSW, TypeScript

---

## When to Use This Skill

**Intent Triggers:**

- Writing new tests for components, hooks, or API routes
- Fixing failing tests or improving test coverage
- Adding integration or E2E tests
- Setting up mocks for external dependencies

**When NOT to Use:**

- General TypeScript questions (not testing-related)
- Production code without testing component

---

## Testing Architecture

### The Testing Diamond

```
        /\
       /E2E\        3-10 tests (production risks only)
      /------\
     /Component\    Majority of tests (real DB, mock externals)
    /------------\
   /   Unit       \  Complex algorithms only
  /----------------\
```

### Test Types & Locations

| Type        | Location                   | Tool         | Purpose                                |
| ----------- | -------------------------- | ------------ | -------------------------------------- |
| Unit        | `__tests__/unit/`          | Vitest       | Pure functions, utilities, algorithms  |
| Script unit | `__tests__/unit/<domain>/` | Vitest       | Exported functions from `scripts/*.ts` |
| Component   | `__tests__/components/`    | Vitest + RTL | React components with mocked deps      |
| Integration | `__tests__/integration/`   | Vitest       | API routes, middleware, DB operations  |
| API         | `__tests__/api/`           | Vitest       | Route handlers, request/response       |
| E2E         | `__tests__/e2e/`           | Playwright   | User journeys, critical paths          |

**Script tests:** Scripts that export testable functions (e.g., `runBatch`) go in `__tests__/unit/<domain>/`. Guard `main()` with `if (require.main === module)`.

**Feature-scoped component tests** are co-located: `features/<domain>/components/__tests__/`. Shared component tests: `components/<category>/__tests__/`. The top-level `__tests__/` directory is for unit tests (`unit/`), integration tests (`integration/`), API route tests (`api/`), and E2E tests (`e2e/`).

**Test location quick rule:** Uses `render()` + RTL DOM assertions → co-located `__tests__/` next to the component (feature or shared). Uses `renderHook()` only OR no React rendering → `__tests__/unit/`. When in doubt, follow the location of the nearest similar test.

---

## Deep Reference (`references/patterns-and-mocks.md`)

- Core Vitest/RTL/MSW mock patterns, SSE/streaming test patterns, and common mistakes live in `references/patterns-and-mocks.md`.

## Quick Reference

### File Structure

```
__tests__/
  setup/
    vitest.setup.ts    # Global mocks, polyfills
    test-utils.tsx     # Custom render, providers
  unit/                # Pure function tests
  components/          # React component tests
  integration/         # Multi-module tests
  api/                 # Route handler tests
  e2e/                 # Playwright tests
```

### Test Scripts

```bash
pnpm test              # Affected files only (vitest-affected plugin)
pnpm test:one <file>   # Single file (plugin disabled, fastest)
pnpm test:all          # Full suite (plugin disabled)
pnpm test:watch        # Watch mode
pnpm test:coverage     # With coverage report
pnpm test:ci           # CI mode (coverage, limited workers)
pnpm test:e2e          # Playwright E2E tests
```

> **Check `package.json` first.** If the app has a `scripts/test.sh` wrapper, use the `pnpm test*` aliases — they set `--max-old-space-size` to prevent Vite's transform engine from consuming unbounded heap and triggering the kernel OOM killer. If no such wrapper exists, `npx vitest run` is fine.

### RTL Queries (Priority Order)

```typescript
// 1. Accessible queries (preferred)
screen.getByRole('button', { name: /submit/i });
screen.getByLabelText(/email/i);
screen.getByPlaceholderText(/search/i);
screen.getByText(/welcome/i);

// 2. Semantic queries
screen.getByAltText(/logo/i);

// 3. Test IDs (last resort)
screen.getByTestId('custom-element');
```

---

## Supporting Documentation

| File                           | When to Read                              |
| ------------------------------ | ----------------------------------------- |
| `workflows/unit-test.md`       | Writing unit tests for utilities          |
| `workflows/component-test.md`  | Testing React components                  |
| `workflows/api-test.md`        | Testing API route handlers                |
| `workflows/e2e-test.md`        | Writing Playwright E2E tests              |
| `reference/best-practices.md`  | Testing principles from goldbergyoni      |
| `reference/mocking-guide.md`   | Advanced mocking patterns                 |
| `reference/nextjs-patterns.md` | Next.js 15+ (Server Components, Suspense) |

---
