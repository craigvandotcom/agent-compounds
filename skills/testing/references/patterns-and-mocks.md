# Testing Core Patterns, Mocks, SSE & Common Mistakes

## Core Patterns

### 1. Test Naming (Three-Part Convention)

```typescript
describe('[Unit Under Test]', () => {
  describe('[Scenario/Method]', () => {
    it('should [expected behavior] when [condition]', () => {
      // AAA pattern
    });
  });
});
```

### 2. AAA Pattern (Arrange-Act-Assert)

```typescript
it('should validate JPEG magic numbers', () => {
  // Arrange
  const jpegData = btoa('\xFF\xD8\xFF\xE0');
  const file = `data:image/jpeg;base64,${jpegData}`;

  // Act
  const result = validateMagicNumbers(file, 'image/jpeg');

  // Assert
  expect(result).toBe(true);
});
```

### 3. Component Testing with RTL

```typescript
import { render, screen, waitFor } from '@/__tests__/setup/test-utils';
import userEvent from '@testing-library/user-event';

// Example — substitute your app's component and labels.
it('should submit form without blocking', async () => {
  const user = userEvent.setup();
  render(<ItemEntryForm onAddItem={mockOnAddItem} />);

  // Autocomplete inputs render as role="combobox", not role="textbox"
  const input = screen.getByRole('combobox');
  await user.type(input, 'Widget');
  await user.keyboard('{Enter}');

  const saveButton = screen.getByRole('button', { name: /add item/i });
  await user.click(saveButton);

  await waitFor(() => {
    expect(mockOnAddItem).toHaveBeenCalled();
  });
});
```

### 4. Mocking Strategy

**Mock EXTERNAL, test INTERNAL:**

| Mock                 | Don't Mock             |
| -------------------- | ---------------------- |
| External APIs        | Business logic         |
| Third-party services | Database (use test DB) |
| Upstash/Redis        | Internal modules       |
| Next.js navigation   | State management       |

**One factory per mock target per file.** Build a single flexible `makeMockSupabase(opts)` factory with sensible defaults rather than multiple specialized factories. Use an options object so individual tests can override specific behaviors. Avoid creating a second factory for edge cases — extend the first.

**Standard mock patterns:**

```typescript
// Example — substitute your app's service module.
vi.mock('@/lib/services/item-submission', () => ({
  processItemSubmission: vi.fn(),
}));

// Mock Next.js router
vi.mock('next/navigation', () => ({
  useRouter: () => ({ push: vi.fn() }),
}));

// Supabase chainable mock — split read/write helpers with vi.hoisted()
const { mockFrom, mockSelect, mockUpdate } = vi.hoisted(() => ({
  mockFrom: vi.fn(),
  mockSelect: vi.fn(),
  mockUpdate: vi.fn(),
}));

function setupReadChain(opts: { data?: unknown[]; count?: number }) {
  const chain = {
    select: mockSelect.mockReturnValue({
      order: vi.fn().mockReturnValue({
        order: vi.fn().mockReturnValue({
          range: vi.fn().mockResolvedValue({
            data: opts.data ?? [], error: null, count: opts.count ?? 0,
          }),
        }),
      }),
    }),
  };
  mockFrom.mockReturnValue(chain);
}

function setupWriteChain(opts: { data?: unknown }) {
  mockFrom.mockReturnValue({
    update: mockUpdate.mockReturnValue({
      eq: vi.fn().mockReturnValue({
        select: vi.fn().mockReturnValue({
          single: vi.fn().mockResolvedValue({ data: opts.data, error: null }),
        }),
      }),
    }),
  });
}

// Sequential mock for routes with multiple from() calls (e.g., pre-flight + write)
function setupPreflightAndWrite(opts: {
  preflight: { data: unknown };
  write: { data: unknown };
}) {
  let callIndex = 0;
  mockFrom.mockImplementation(() => {
    callIndex++;
    if (callIndex === 1) {
      return {
        select: vi.fn().mockReturnValue({
          eq: vi.fn().mockReturnValue({
            single: vi.fn().mockResolvedValue({
              data: opts.preflight.data, error: null,
            }),
          }),
        }),
      };
    }
    return {
      update: mockUpdate.mockReturnValue({
        eq: vi.fn().mockResolvedValue({ data: opts.write.data, error: null }),
      }),
    };
  });
}
// Reset callIndex via vi.clearAllMocks() in beforeEach

// API route tests: dynamic import per-test prevents mock state leakage
it('should return 200 with list', async () => {
  setupReadChain({ data: [...], count: 5 });
  const { GET } = await import('@/app/api/admin/items/route');
  const res = await GET(createMockRequest('/api/admin/items'));
  // ...assertions
});

// Note: apiFetch (from @/lib/utils/api-client) calls global fetch internally.
// vi.stubGlobal('fetch', mockFetch) works transparently — use apiFetch in
// production code (required by lint rule), stub fetch in tests. No special mock needed.
```

### 5. Live HTTP / SDK Integration Tests

Any test file that makes real HTTP calls via a Node.js SDK (OpenAI, OpenRouter, Supabase service-role client, etc.) **MUST** start with `// @vitest-environment node` as the first line.

Without it, Vitest defaults to `happy-dom` (browser-like). SDKs that detect a browser environment will either reject initialization OR silently return a fallback response — the test passes but never calls the real service. The failure mode is a **silent green run**, not a thrown error.

```typescript
// @vitest-environment node  ← REQUIRED for any live SDK/HTTP test

import { describe, it, expect } from 'vitest';
import { checkItem } from '@/lib/services/item-check';

describe.skipIf(!process.env.OPENROUTER_API_KEY)('live model check', () => {
  // ...
});
```

Find existing examples: `/usr/bin/find __tests__ -name '*.test.ts' | head` — layouts differ per app.

If a live integration test passes deterministically but the underlying SDK should be making network calls, suspect this annotation is missing.

When multiple admin routes share the same auth → validate → fetch → guard → mutate → respond structure, factor a helper rather than repeating the sequence inline.

---


## SSE / Streaming Tests

When testing SSE streaming routes or hooks that consume SSE streams:

- **MockNextRequest headers:** Use `Headers` (Fetch API, case-insensitive), NOT `Map`. `Map.get('Accept')` silently returns `null` when stored as `'accept'`. Reference: `__tests__/setup/vitest.setup.ts`.
- **Route tests:** Use `readSseEvents()` helper to consume `response.body` ReadableStream and parse `event:` + `data:` blocks. Reference: `__tests__/unit/resolve-endpoint.test.ts`.
- **Hook tests:** Use controlled `ReadableStream` with captured `enqueue`/`close` refs to verify intermediate state (e.g., partial streaming state populated before the final event clears it).
- **SWR mock:** Use `vi.mock('swr', async (importOriginal) => ({ ...(await importOriginal()), mutate: mockMutate }))` to replace only `mutate` without breaking SWR cache internals.
- **Wire-contract guard:** A handler test that injects mock events with a hardcoded event name does NOT validate the wire contract. In one incident, a client-side SSE handler listened for a different event name than the server emitted — completely dead code in production, yet tests were green because they fed mock events directly into the client mock stream, bypassing the wire entirely. Fix: (a) share the event name as an exported constant imported by BOTH the server route and the client handler, so a rename would break both tests simultaneously, OR (b) make the server-side test file cover event-name emission (e.g. `expect(events[0].event).toBe('item_defer')`) and land it in the same bead as the client handler, never a follow-up.

## Common Mistakes

| Mistake                                                               | Fix                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| --------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Testing implementation details                                        | Test observable behavior (outputs, DOM)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| Mocking internal modules                                              | Only mock external dependencies                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| No cleanup between tests                                              | Use `beforeEach(() => vi.clearAllMocks())`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| Flaky async tests                                                     | Use `waitFor()` with proper assertions                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| Snapshot overuse                                                      | Guard with explicit assertions before snapshot                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| Asserting Tailwind class names                                        | Use `data-zone`, `data-status` test attributes                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| Skipping edge cases                                                   | Test error paths, empty states                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| Ignoring accessibility                                                | Test ARIA, keyboard nav, focus management                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| Using `git stash` mid-session                                         | Never stash during active editing — `pop` can conflict with parallel changes and revert your work. Filter lint noise with grep instead.                                                                                                                                                                                                                                                                                                                                                                                            |
| Production delays slowing tests                                       | Use `const DELAY_MS = process.env.NODE_ENV === 'test' ? 0 : 1_000` to zero out retry/backoff delays in test mode                                                                                                                                                                                                                                                                                                                                                                                                                   |
| Switching timer mode mid-test                                         | Create `userEvent.setup()` AFTER `vi.useRealTimers()`. During fake-timer phase, use `fireEvent.change()` for value changes. A userEvent instance bound to fake timers throws "timers APIs are not mocked" if reused after mode switch.                                                                                                                                                                                                                                                                                             |
| Trusting LLM-generated numerical reference values                     | For pure math modules (beta CDF, statistics, etc.), verify expected values against closed-form formulas, scipy, or Wolfram Alpha. LLM-generated values are frequently wrong for numerical functions.                                                                                                                                                                                                                                                                                                                               |
| Using `require()` inside functions expecting `vi.mock()` to intercept | Vitest with Vite only intercepts module-level ESM `import` statements and top-level `require()`. `require()` inside function bodies is NOT intercepted. Move to top-level ESM `import` for mockability. Safe for plugins with web fallbacks (e.g., `@capacitor/preferences`).                                                                                                                                                                                                                                                      |
| Mocking `execFileSync` / `node:child_process` in a standalone CI `.mjs` script via `vi.mock()` | `vi.mock()` only rewrites the SAME process's module graph — a script that shells out to a **child process** is out of reach and the REAL subprocess runs during the test (in one incident a stray `git` commit/push leaked out of a test pass this way and had to be unwound). Don't mock the child process: **export the function and inject the shell-out as a default param** (`execFileSyncFn = execFileSync`), then pass a stub in the test. BEFORE writing a new mock, **grep the target file for an existing injected-parameter precedent** — the convention may already be established in-file (e.g. `scripts/ci/divergence-check.mjs`'s `resolveTestedSha` already injects `gitRevParse`). |
| Missing mock updates after behavior change                            | When changing a function's contract (e.g., direct-write → read-merge-write, new parameters, different return type), grep `__tests__/` and `features/` for all test files that mock or import that function. Update ALL of them in the same change. Run `pnpm test:all` to catch downstream breakage — `pnpm test` (affected-only) will miss integration tests that don't directly import the changed file.                                                                                                                         |
| Mocking recursive functions with a global resolved value              | Use `mockImplementation((arg) => arg === target ? targetReturn : safeDefault)`. A global `mockResolvedValue` on a function that is called recursively on its own outputs makes every recursive call return the trigger condition, causing infinite loops and worker hangs. Scope the mock by argument so non-target inputs return a terminal value. Example: a recursive resolver returns `has_children:true` only for the parent name; nested recursive calls get `has_children:false`.                                          |
| Trusting a memorized lint warning baseline after adding new files     | Re-count warnings explicitly each pass: `pnpm lint 2>&1 \| grep "problems"`. The warning count is session-state — adding new test files commonly introduces unused-var warnings that won't surface in `0 errors` checks. Report the actual current count and diff against the pre-bead baseline you observed at start, not a number remembered from earlier in the session (especially after compaction). Concrete cost: in one incident an engineer reported "183 unchanged" when the actual count was 185 (+2 in a new file); ~4 min to investigate and clean. |
