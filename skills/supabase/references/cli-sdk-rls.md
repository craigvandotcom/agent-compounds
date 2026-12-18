# Supabase CLI, Local Keys, SDK, RLS & Index

## CLI Quick Reference

The Supabase CLI is installed on the developer machine (verify version with
`supabase --version`). Per-app environment specifics (project ref, region, link
target, local-vs-prod strategy) live in that app's `CORE/supabase.md`.

### Prerequisites — Link to Remote

Most CLI commands require linking to a project. If you see `Cannot find project
ref. Have you run supabase link?`, run the app's link command (per its CORE).
Linking state is stored in `supabase/.temp/`.

Authentication is stored at `~/.supabase/access-token` (via `supabase login`). If
you see `Access token not provided`, the user must run `supabase login`
interactively.

> **Local vs. production strategy is per-app.** Some apps run a local Docker
> stack; some target production directly with PITR as the safety net. Read the
> app's `CORE/supabase.md` before deciding whether a command is safe to run.

### Agent Safety Rules

Treat the connected database as authoritative. When an app targets production
directly there is no local safety net, so the rules below are strict by default.

**Run freely (read-only, no confirmation needed):**

- `supabase inspect db *` — performance stats, index usage, bloat, locks
- `supabase migration list` — compare local vs remote migration status
- `supabase gen types typescript --linked` — regenerate TypeScript types
- `supabase db dump --schema-only` — export current schema

**Run freely (local-only writes):**

- `supabase migration new <name>` — creates a local `.sql` file, no remote impact

**BLOCKED FOR AGENTS (production writes — dcg blocks these; hand the human `! <cmd>`):**

- `supabase db push` — applies pending migrations to the linked project (irreversible)
- `supabase db pull` — overwrites local migration files with remote schema
- `supabase migration squash` — rewrites local migration history
- `supabase migration repair` — modifies remote migration history table
- `supabase functions deploy` — deploys edge functions

**NEVER run without explicit user request:**

- Any raw SQL against a production database
- Dropping tables, columns, or RLS policies
- Modifying auth configuration

**Migration workflow for agents:**

1. Write the migration SQL and show it to the user
2. Create the file with `supabase migration new` and write the SQL into it
3. Present the complete migration for review
4. Hand the human the exact `! supabase db push` command — agents cannot run it themselves
5. After the human confirms the push landed, regenerate types

### Migrations

**Filename rule — timestamp prefix for new files.** New migration files use a
14-digit timestamp prefix (`YYYYMMDDHHMMSS_<name>.sql`). `supabase migration new
<name>` generates this format by default. Timestamps are globally unique, sort
chronologically, and never collide between apps sharing a migrations directory.

> Some apps have legacy integer-prefixed migrations (`NNN_*.sql`) that are
> grandfathered. The CLI **silently skips** files whose prefix is neither a pure
> integer nor a valid timestamp — no error, no warning. Always verify with
> `ls supabase/migrations/ | sort` before authoring a new file. Any app-specific
> legacy-prefix gotchas live in that app's `CORE/supabase.md`.

| Command                         | Purpose                                               |
| ------------------------------- | ----------------------------------------------------- |
| `supabase migration new <name>` | Create empty migration file in `supabase/migrations/` |
| `supabase migration list`       | List migrations (local files vs remote applied)       |
| `supabase migration squash`     | Squash migrations to single file                      |
| `supabase migration repair`     | Fix migration history table                           |
| `supabase db push`              | Push pending migrations to remote                     |
| `supabase db pull`              | Pull remote schema into local migrations              |
| `supabase db dump`              | Dump remote data or schema                            |

### Code Generation

| Command                                  | Purpose                                   |
| ---------------------------------------- | ----------------------------------------- |
| `supabase gen types typescript --linked` | Generate types from linked remote project |

Output goes to stdout — redirect to the app's generated-types file:

```bash
supabase gen types typescript --linked > lib/supabase/types.ts
```

(The app's CORE documents the exact output path and any npm-script wrapper.)

### Inspection & Debugging

| Command                                    | Purpose                                  |
| ------------------------------------------ | ---------------------------------------- |
| `supabase inspect db bloat`                | Estimate dead tuple space                |
| `supabase inspect db outliers`             | Slowest queries by total execution time  |
| `supabase inspect db calls`                | Most-called queries                      |
| `supabase inspect db index-stats`          | Index usage, scan counts, unused indexes |
| `supabase inspect db table-stats`          | Table sizes, row counts                  |
| `supabase inspect db locks`                | Current exclusive locks                  |
| `supabase inspect db long-running-queries` | Queries running >5 min                   |
| `supabase inspect db blocking`             | Queries blocking other queries           |
| `supabase inspect db vacuum-stats`         | Vacuum stats per table                   |

All inspect commands run against the linked remote project by default (requires `supabase link`).

### Project Management

| Command                            | Purpose                        |
| ---------------------------------- | ------------------------------ |
| `supabase link`                    | Link CLI to a project          |
| `supabase functions deploy <name>` | Deploy edge function           |
| `supabase functions serve`         | Serve edge functions locally   |

---


## Local Supabase keys in integration tests

Apps that run integration tests against a **local** Supabase stack use the local
CLI's well-known dev keys (visible via `supabase status -o env`). These are NOT
production secrets and are identical across every developer's machine.

**BUT:** gitleaks (pre-commit hook) cannot distinguish well-known local keys from
real secrets. Any `sb_secret_*` or `sb_publishable_*` literal in committed code
will block the commit.

**Convention — read local-stack keys from env, NEVER hardcode literals:**

```ts
const LOCAL_SUPABASE_URL =
  process.env.LOCAL_SUPABASE_URL ?? ''; // no default port — each app uses a distinct local Supabase port range (org rule); hardcoding cross-wires apps
const LOCAL_SERVICE_ROLE_KEY = process.env.LOCAL_SUPABASE_SERVICE_KEY ?? '';
```

When a test needs to override production-pointing `NEXT_PUBLIC_SUPABASE_*` env
vars (because the test setup loads an `.env.local` that points at production),
reassign from the `LOCAL_*` vars BEFORE any client construction:

```ts
// Force local stack BEFORE any createClient() call
process.env.NEXT_PUBLIC_SUPABASE_URL =
  process.env.LOCAL_SUPABASE_URL ?? ''; // no default port — each app uses a distinct local Supabase port range (org rule); hardcoding cross-wires apps
process.env.SUPABASE_SECRET_KEY = process.env.LOCAL_SUPABASE_SERVICE_KEY ?? '';
process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY =
  process.env.LOCAL_SUPABASE_PUBLISHABLE_KEY ?? '';
```

`.env.local` must already contain `LOCAL_SUPABASE_SERVICE_KEY` (and optionally the
others) — copy from `supabase status -o env` output once after `supabase start`.

**Never hardcode `sb_secret_*` / `sb_publishable_*` literals in committed code** —
gitleaks will block the commit.

---

## SDK Patterns

**Singleton browser client:**

```typescript
// Cache the browser client at module scope.
// Web: createBrowserClient from @supabase/ssr
// Native (Capacitor): createClient with a Preferences storage adapter
```

**Route all DB operations through a single data-access module:**

```typescript
// Never create ad-hoc Supabase calls in components.
// A central db module should handle:
// - Column selection via shared column constants
// - User ID from supabase.auth.getUser() (never from request params)
// - Structured error objects preserving Supabase error details
// - Input sanitization for text fields
```

**Upsert + `.select()` (CRITICAL):**

`.upsert()` without `.select()` returns `PostgrestResponse<never>` — `data` is
always `null`. You MUST chain `.select()` to get the inserted/updated row back:

```typescript
const { data, error } = await supabase
  .from('table')
  .upsert(row, { onConflict: 'slug' })
  .select('id'); // REQUIRED to get inserted/updated row back

// If data is null/empty, the upsert was a no-op (blocked by WHERE clause)
if (!data || data.length === 0) return null;
```

Test mock pattern for upsert + select chain:

```typescript
const upsertMock = vi.fn().mockReturnValue({
  select: vi.fn().mockResolvedValue({
    data: [{ id: 'test-id' }],
    error: null,
  }),
});
mockFrom.mockReturnValue({ upsert: upsertMock });
```

**Type usage:**

```typescript
import type { Tables, TablesInsert, TablesUpdate } from '@/lib/supabase/types';
type Row = Tables<'my_table'>;
type NewRow = TablesInsert<'my_table'>;
```

---

## RLS Pattern

Standard pattern for user-owned tables — enforce isolation via `auth.uid() = user_id`:

```sql
-- Standard pattern for every user-owned table
alter table my_table enable row level security;

create policy "Users can view own data" on my_table
  for select to authenticated using (user_id = auth.uid());

create policy "Users can insert own data" on my_table
  for insert to authenticated with check (user_id = auth.uid());

create policy "Users can update own data" on my_table
  for update to authenticated using (user_id = auth.uid());

create policy "Users can delete own data" on my_table
  for delete to authenticated using (user_id = auth.uid());

-- Service role bypass for triggers/functions
create policy "Service role full access" on my_table
  for all to service_role using (true);
```

---


### Reference Index

**Query Performance (CRITICAL):**

- `query-missing-indexes.md` - Add indexes on WHERE/JOIN columns (100-1000x speedup)
- `query-composite-indexes.md` - Multi-column indexes for compound filters
- `query-covering-indexes.md` - INCLUDE columns to avoid table lookups
- `query-index-types.md` - B-tree vs GIN vs GiST vs BRIN selection
- `query-partial-indexes.md` - Conditional indexes for subset queries

**Connection Management (CRITICAL):**

- `conn-pooling.md` - PgBouncer, transaction vs session mode
- `conn-limits.md` - Max connections, pool sizing formula
- `conn-idle-timeout.md` - Reclaim idle connections
- `conn-prepared-statements.md` - When to use/avoid with pooling

**Security & RLS (CRITICAL):**

- `security-rls-basics.md` - Enable RLS, policy patterns, auth.uid()
- `security-rls-performance.md` - Index RLS filter columns, avoid function calls in policies
- `security-privileges.md` - Least privilege, role management

**Schema Design (HIGH):**

- `schema-data-types.md` - bigint over int, text over varchar, timestamptz
- `schema-primary-keys.md` - Identity columns, UUID strategies
- `schema-constraints.md` - CHECK, NOT NULL, unique constraints
- `schema-foreign-key-indexes.md` - Always index FK columns
- `schema-lowercase-identifiers.md` - Avoid quoted identifiers
- `schema-partitioning.md` - When and how to partition tables

**Concurrency & Locking (MEDIUM-HIGH):**

- `lock-short-transactions.md` - Keep transactions brief
- `lock-deadlock-prevention.md` - Consistent lock ordering
- `lock-advisory.md` - Application-level locks
- `lock-skip-locked.md` - Queue processing pattern

**Data Access Patterns (MEDIUM):**

- `data-n-plus-one.md` - Batch with ANY() or JOIN instead of loops
- `data-batch-inserts.md` - Multi-row INSERT, COPY for bulk
- `data-pagination.md` - Cursor-based over OFFSET pagination
- `data-upsert.md` - ON CONFLICT for upsert patterns

**Monitoring & Diagnostics (LOW-MEDIUM):**

- `monitor-explain-analyze.md` - Read query plans, identify bottlenecks
- `monitor-pg-stat-statements.md` - Track query performance over time
- `monitor-vacuum-analyze.md` - Autovacuum tuning, table bloat

**Advanced Features (LOW):**

- `advanced-full-text-search.md` - tsvector, GIN indexes, ts_rank
- `advanced-jsonb-indexing.md` - GIN on JSONB, containment operators
