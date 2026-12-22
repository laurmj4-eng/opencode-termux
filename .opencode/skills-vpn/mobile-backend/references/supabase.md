# Supabase backend guide (condensed)

Condensed from [supabase/agent-skills](https://github.com/supabase/agent-skills) (MIT):
`supabase` v0.1.2 and `supabase-postgres-best-practices` v1.1.1 (January 2026).

## 1. Core principles

1. **Verify against current docs/changelog before implementing.** Supabase changes often:
   function signatures, `config.toml`, API conventions. Fetch
   `https://supabase.com/changelog.md`, scan for `breaking-change`, follow relevant links.
2. **Verify your work.** After any fix, run a test query; an unverified fix is incomplete.
3. **Recover from errors, don't loop.** After 2–3 failed attempts, change method or inspect
   docs/logs.
4. **Data API exposure is separate from RLS.** New SQL-created tables may not be accessible
   via the Data API depending on Data API settings; grant explicit `GRANT` where needed. RLS
   controls *which rows*, not whether the table is reachable.
5. **RLS on every table in exposed schemas**, including `public`.

## 2. Security checklist (traps that silently create vulnerabilities)

**Auth and sessions**
- Never use `user_metadata` (`raw_user_meta_data`) in authorization/RLS decisions — user-
  editable and present in `auth.jwt()`.
- Deleting a user does not invalidate existing access tokens: sign out/revoke sessions first,
  keep JWT expiry short for sensitive apps; for strict guarantees validate `session_id`.
- `app_metadata` / JWT claims are not fresh until the token refreshes.

**Keys and client exposure**
- Never expose `service_role` / secret keys in public clients. Use publishable keys; legacy
  `anon` keys only for compatibility. Any `NEXT_PUBLIC_*`-style env var is public.
- Use scoped personal access tokens for the Management API, CLI, and MCP server (a classic
  token carries full account access).

**RLS, views, privileged database code**
- Views bypass RLS by default: use `CREATE VIEW ... WITH (security_invoker = true)` on
  Postgres 15+; otherwise revoke access from `anon`/`authenticated`.
- `UPDATE` needs a **SELECT** policy too; without it updates silently return 0 rows.
- `auth.role()` is deprecated — use the policy `TO` clause: `TO authenticated`, `TO anon`.
- `TO authenticated` alone is authentication without authorization (BOLA/IDOR). Always add an
  ownership predicate, e.g. `using ( (select auth.uid()) = user_id )`.
- `UPDATE` policies need both `USING` and `WITH CHECK` (prevent reassigning `user_id`).
- `SECURITY DEFINER` functions bypass RLS; never expose them casually, and note every new
  function in `public` is executable by `PUBLIC` by default.
- Storage upsert needs INSERT + SELECT + UPDATE policies.
- Pin package versions and commit lockfiles (`supabase-js`, `@supabase/ssr`, `supabase-py`).
- Product security index: `https://supabase.com/docs/guides/security/product-security.md`.

## 3. CLI and tooling

- Discover commands via `--help`; CLI structure changes between versions:
  `supabase --help`, `supabase db --help`, etc.
- Gotchas: `supabase db query` needs CLI v2.79.0+ (fallback: MCP `execute_sql` or `psql`);
  `supabase db advisors` needs CLI v2.81.3+ (fallback: MCP `get_advisors`).
- `supabase login` browser flow creates a classic token with full account access; in CI set
  `SUPABASE_ACCESS_TOKEN` to a scoped PAT.
- Imperative migrations: create with `supabase migration new <name>` first — never invent a
  migration filename/format.
- MCP server: `https://mcp.supabase.com/mcp` (401 without token = server up); OAuth 2.1 in
  interactive use, `Authorization: Bearer <scoped PAT>` in CI. Check `.mcp.json` config and
  token scope when tools fail.

## 4. Documentation and schema changes

- Docs retrieval order: MCP `search_docs` → append `.md` to any docs URL → web search.
- Two schema workflows — follow the project's existing one:
  - **Declarative schemas** (desired-state files, diffed/applied).
  - **Imperative migrations** (hand-authored files created via CLI).
- After schema/rules changes, test the actual query with anon and authenticated roles.

## 5. Postgres best practices (priority order)

| Priority | Category | Prefix | Focus |
|---|---|---|---|
| 1 | Query Performance | `query-` | missing indexes, partial indexes, EXPLAIN, avoid N+1 |
| 2 | Connection Management | `conn-` | pooling (Supabase pooler), connection limits |
| 3 | Security & RLS | `security-` | policies, auth checks, exposure |
| 4 | Schema Design | `schema-` | types, keys, normalization vs JSONB |
| 5 | Concurrency & Locking | `lock-` | transactions, deadlocks, row locks |
| 6 | Data Access Patterns | `data-` | pagination, batch writes, upserts |
| 7 | Monitoring & Diagnostics | `monitor-` | `pg_stat_statements`, slow queries |
| 8 | Advanced Features | `advanced-` | extensions, full-text, partitioning |

Rule files live upstream under `skills/supabase-postgres-best-practices/references/`
(`query-missing-indexes.md`, `query-partial-indexes.md`, `_sections.md`, ...) with
incorrect/correct SQL pairs and EXPLAIN notes. Fetch the exact file from GitHub when
optimizing a query instead of guessing.
