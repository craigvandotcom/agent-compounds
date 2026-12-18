---
name: supabase
description: Supabase development. Use when writing or reviewing SQL and migrations, designing or modifying database schema, working with RLS policies, optimizing queries or indexes, using the Supabase CLI (supabase db, supabase migration), generating TypeScript types from schema, debugging database or auth issues, or touching lib/db.ts, lib/supabase/, or supabase/migrations/. NOT for UI component work (use ac-polish/references/ui-checklist.md for correctness, ui-elevate for polish), general React patterns or device storage (use capacitor), or auth UI flows (use CORE + auth spec).
---

> **Generic skill — method only, zero app facts.** This skill is symlinked from
> agent-compounds and shared across consuming apps. It contains technique and
> patterns, not project specifics. **App specifics (project refs, schema names,
> domain rules, feature flows, env values) → read this app's
> `.claude/skills/CORE/SKILL.md`** (and the `AGENTS.md` summary it indexes).
> Do not add app-specific facts to this file — they belong in CORE.

# Supabase

**Purpose:** CLI-driven Supabase development, migrations, SDK patterns, Postgres best practices
**Domain:** Database, auth, storage, edge functions, schema design, query optimization

---

## When to Use This Skill

**Intent Triggers:**

- Writing or reviewing SQL / migrations
- Designing or modifying database schema
- Working with RLS policies
- Optimizing query performance or indexes
- Using the Supabase CLI (`supabase db`, `supabase migration`, etc.)
- Generating TypeScript types from schema
- Debugging database or auth issues
- Touching `lib/db.ts`, `lib/supabase/`, or `supabase/migrations/`

**When NOT to Use:**

- UI component work (use `design-system`)
- General React patterns (use `capacitor`)
- Auth UI flows (use the app's CORE + its auth spec)

---

## Deep Reference (`references/cli-sdk-rls.md`)

- CLI Quick Reference, local Supabase integration-test keys, SDK & RLS patterns, and the full 31-file Postgres Best Practices index live in `references/cli-sdk-rls.md`.
- Always check **Agent Safety Rules** inside `references/cli-sdk-rls.md` before running remote DB commands.

## Migration Workflow

### Creating a New Migration

```bash
# 1. Create the migration file
supabase migration new add_food_tags

# 2. Edit the generated file in supabase/migrations/

# 3. (apps with a local stack) Local-validate first — see the gate below

# 4. Hand the human the exact command — agents cannot push (dcg blocks prod DB writes)
! supabase db push

# 5. Generate updated types
supabase gen types typescript --linked > lib/supabase/types.ts   # or --local for the local stack
```

### Local-validate gate (risk-tiered) — for apps that run a local stack

The asymmetry: a migration's first execution against real data should never also
be its first execution *ever*. Where a local Docker stack exists, validate there
before `db push`. **Tier the discipline by blast radius — don't gate everything:**

| Migration class | Gate |
| --- | --- |
| RLS / privilege / `GRANT` · destructive (`DROP`, type changes) · data backfill · **any function/procedure signature change** (adding/removing/reordering parameters, including DEFAULTed ones) | **REQUIRED** — local-validate must pass before `db push`. The migration's own self-classification (e.g. "purely additive") never waives this row. |
| Additive + reversible (nullable column, new index, new table no one reads yet) | **Optional** — direct-to-prod-with-PITR is acceptable; forcing ceremony here is process for its own sake |

A signature change discharges its REQUIRED row only with a rollback receipt (apply inside
`BEGIN; … ROLLBACK;` against a real database, paste the result) — a "verified" comment naming no
command is recall, not a receipt. `CREATE OR REPLACE FUNCTION` trap + the exact command:
per-app in `CORE/supabase.md`.

**Apply-timing (WHEN to push — `rule-migrations-expand-contract`):** EXPAND (additive) is pushed
**before/at the merge** of the code that depends on it (web deploys at merge against live prod
schema); CONTRACT (destructive) is **held** and applied only after old native builds age out, via
`references/migration-gate.md` and each project's ship preflight. `db push` stays blocked-for-agents either way — the rule times when the human is handed the command.

The gate (an app encodes this as one script — e.g. `pnpm db:verify`):

```bash
supabase db reset      # ← replay ALL migrations from zero on a fresh local DB.
                       #   THIS is the reproducibility signal: green = the migration
                       #   applies in-sequence on a clean DB, not just on your drifted local.
<app local integration tests>   # RLS/escalation correctness — only surfaces against real Postgres
# then, separately: regenerate types (a tracked-file mutation — keep it OUT of the pass/fail gate)
```

Two principles keep this from rotting into false confidence:

- **Ephemeral, not warm.** Trust the *replay* (`db reset`), never the *contents*. A
  long-lived local DB that accretes state you start believing drifts from prod and
  gives you green-locally-red-in-prod. Reset before validating; treat local data as
  disposable.
- **Name the coverage hole.** Local can't cover everything — e.g. where local
  storage is disabled, bucket/`storage.objects` RLS is *not* locally testable and
  stays a Dashboard/runbook step. Local-green ≠ feature-safe; say what the gate does
  not cover. A disposable cloud dev project is the fallback for destructive tests
  local can't model.

Whether the gate is **required** for this app (and the exact script + local-stack
facts) is documented per-app in `CORE/supabase.md`.

> **Shared-project / cross-app migration hosting is per-ecosystem.** When several
> apps share one Supabase project, one app is typically designated the canonical
> migration host and siblings symlink to it; `supabase config push` is forbidden
> because it clobbers other apps' schema exposure. The host designation, symlink
> layout, and `<timestamp>_<app-abbrev>_<name>.sql` naming convention are
> documented per-app in `CORE/supabase.md` and in the ecosystem's
> `software/AGENTS.md`. This generic skill does not name a host.

**Timestamp collisions:** If two engineers run `supabase migration new` in the
same second, the second invocation fails loudly with a filename collision.
Engineer just retries — no allocator infrastructure needed.

### Rules for Migrations

- **Never edit applied migrations** — create new ones to fix issues
- **Include RLS policies** in the same migration as the table they protect
- **Use `IF NOT EXISTS`** for idempotent DDL where appropriate
- **Name migrations descriptively:** `add_food_tags`, `fix_symptom_rls`, `create_correlations_table`
- **Keep migrations small and focused** — one logical change per file
- **Use transactions** (migrations run in a transaction by default)
- **Before `db push`:** if a local stack exists, run the local-validate gate above (required for RLS/destructive/backfill); if there is no local DB, review the SQL carefully by hand — it is the only check
- **Before dropping/altering constraints:** Verify the exact constraint name against the source migration file — names frequently differ from assumptions. Run `grep -r "CONSTRAINT" supabase/migrations/ | grep <table_name>` to confirm.
- **Smoke-testing a UNIQUE constraint against a populated DB:** Don't enumerate insert columns by hand — you'll miss NOT NULL fields and trip `23502` (`not_null_violation`) before reaching the constraint. Copy an existing row via `%ROWTYPE` so every NOT NULL column is populated automatically:

  ```sql
  DO $$
  DECLARE r my_table%ROWTYPE;
  BEGIN
    SELECT * INTO r FROM my_table LIMIT 1;
    r.id := gen_random_uuid();  -- only override the PK
    BEGIN
      INSERT INTO my_table VALUES (r.*);
      RAISE EXCEPTION 'SMOKE FAIL: duplicate insert succeeded';
    EXCEPTION WHEN unique_violation THEN
      NULL;  -- expected: 23505
    END;
  END $$;
  ```

  This proves the unique constraint actually fires (rather than failing on something else first). Enumerating columns by hand routinely misses NOT NULL fields and hits `23502` before the constraint is reached; `%ROWTYPE` is robust to schema additions.

### Rolling Back

```bash
# NEVER revert remote - create a new forward migration instead
supabase migration new revert_food_tags
# Write the reverse SQL in the new migration
```

---

## Postgres Best Practices

From [supabase/agent-skills](https://github.com/supabase/agent-skills). Read reference files on-demand based on task.

### Categories by Priority

| #   | Category                     | Impact      | Files                          | When to Read                                         |
| --- | ---------------------------- | ----------- | ------------------------------ | ---------------------------------------------------- |
| 1   | **Query Performance**        | CRITICAL    | `references/query-*.md` (5)    | Writing queries, adding indexes, fixing slow queries |
| 2   | **Connection Management**    | CRITICAL    | `references/conn-*.md` (4)     | Connection pooling, timeouts, serverless scaling     |
| 3   | **Security & RLS**           | CRITICAL    | `references/security-*.md` (3) | RLS policies, privilege management, auth patterns    |
| 4   | **Schema Design**            | HIGH        | `references/schema-*.md` (6)   | Table design, data types, constraints, partitioning  |
| 5   | **Concurrency & Locking**    | MEDIUM-HIGH | `references/lock-*.md` (4)     | Transactions, deadlocks, lock contention             |
| 6   | **Data Access Patterns**     | MEDIUM      | `references/data-*.md` (4)     | N+1 elimination, batch ops, pagination, upsert       |
| 7   | **Monitoring & Diagnostics** | LOW-MEDIUM  | `references/monitor-*.md` (3)  | EXPLAIN ANALYZE, pg_stat_statements, vacuum          |
| 8   | **Advanced Features**        | LOW         | `references/advanced-*.md` (2) | Full-text search, JSONB indexing                     |
