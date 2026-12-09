# Security release: client roles never truncate public tables

Migration: `supabase/migrations/20261210120000_security_revoke_client_truncate.sql`.
Production order: [`RUNBOOK_7G4_AND_TRUNCATE.md`](RUNBOOK_7G4_AND_TRUNCATE.md), **after the Phase 7G.4 postcheck**.

## The finding

A read-only production audit on 2026-12-09 ([`audit/production_audit_2026-12-09.md`](audit/production_audit_2026-12-09.md)) found:

- `anon` and `authenticated` hold `TRUNCATE` on 29 of the 65 public tables (67 once Phase 7G.4 is applied).
- **Source.** Each grant is a direct table grant from `postgres`. It comes from Supabase's default privileges for tables `postgres` creates in `public`, which grant `arwdDxtm` to `anon`, `authenticated` and `service_role`.
  - The migrations that created the other tables revoked these grants. The 29 original tables were never tightened.
  - Nothing is inherited, and `PUBLIC` holds no table privileges.
- **Why it matters.** `TRUNCATE` is not governed by row-level security and fires no row triggers.
- **No API path issues it.** PostgREST has no TRUNCATE operation. `pg_graphql`, dblink, postgres_fdw, pg_net and http are not installed. No client-callable `SECURITY INVOKER` function in `public` contains `TRUNCATE` or runs dynamic SQL.

Verdict: **A — security check passed** (no practical exposure). This release removes the latent privilege as a coordinated follow-up to Phase 7G.4.

## What the migration changes

Exactly two things, both for `anon` and `authenticated` only:

1. `REVOKE TRUNCATE` on the 29 tables (listed in the migration, `rollback.sql` and the checks, which a test keeps identical).
2. `ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE TRUNCATE ON TABLES`, so tables `postgres` creates later never get client TRUNCATE.

Unchanged, and proven by the migration before it commits (a hash of everything except client TRUNCATE, taken before and after):

- every other table privilege (`SELECT`, `INSERT`, `UPDATE`, `DELETE`, `REFERENCES`, `TRIGGER`, `MAINTAIN`) on every public table;
- every column privilege and every function privilege in `public`, and the schema's own privileges;
- every RLS flag and policy;
- `service_role`, `postgres` and every other default privilege.

Sequence and view privileges are not hashed: `public` has no sequences or views, and the migration's statements cannot reach them.

It writes no row. It is one transaction: any error rolls it back whole. A second run succeeds and changes nothing. It refuses to run unless Phase 7G.4 is applied (`Phase 7G.4 is not applied; release Phase 7G.4 first`).

### Ownership and default-privilege scope (checked)

| Fact | Consequence |
|---|---|
| All 67 public tables are owned by `postgres`; no views, sequences or partitions in `public` | The 29 explicit revokes cover every current exposure |
| `postgres` default ACL in `public` grants client `TRUNCATE` | Changed by this migration |
| `supabase_admin` default ACL in `public` also grants client `TRUNCATE` | **Not changed.** `postgres` cannot alter it (`permission denied to change default privileges`). It applies only to tables `supabase_admin` creates in `public`; no migration of this project does |
| `postgres` default ACLs in `storage`, `supabase_admin` in `graphql`/`graphql_public` | Out of scope; no client-TRUNCATE table exists outside `public` (fingerprint row `client truncate tables outside public`) |
| Database-wide (all-schema) default ACL of `postgres` | None exists; the precheck, postcheck and rollback refuse if one gives a client role `TRUNCATE` |
| Who can create tables in `public` | Only the database owner (`postgres`) and superusers such as `supabase_admin`. So the one default-privilege change covers every non-superuser creator |

`supabase/tests/security_client_truncate_behavior.sql` (SQL suite) fails if any public table lets a client role truncate, whoever owns it. Every future migration that creates a table must keep revoking client grants, as the existing ones do.

### Dependencies (checked)

- The application never truncates: `src/` has no `TRUNCATE`.
- RPCs run as `SECURITY DEFINER` (owner `postgres`) and do not truncate.
- Tests that truncate run as a superuser on disposable databases.
- `service_role` keeps `TRUNCATE`. The disposable-database checks below exercise PostgREST, inventory, invoice, catalog and purchasing flows after the revoke.

## Files

| File | Purpose |
|---|---|
| `precheck.sql` | Read-only, valid only until the next schema migration. Requires Phase 7G.4; 67 public tables, all owned by `postgres`; exactly the 29 tables truncatable by a client role; the API roles' exact privileges on each (order-independent); the `postgres` default ACL. Then the fingerprint. Refuses with `already applied` after the migration |
| `postcheck.sql` | Read-only. No public table truncatable by a client role; the 29 tables with exactly their previous privileges minus `TRUNCATE`; the new default ACL. Then the fingerprint. Can be run again later, including after migrations that add tables. It stops if one of those tables gives clients `TRUNCATE`, or if a later migration changes the API roles' privileges on the 29 tables |
| `fingerprint.sql` | Read-only SELECT. Every public table's owner, RLS and full ACL; every default ACL; the schema ACL; policies per table; row count and hash of every public table; summary counts |
| `rollback.sql` | Re-grants client `TRUNCATE` exactly as before (re-opens the exposure). Checks the restored state before it commits |
| `audit/` | The 2026-12-09 read-only production audit queries and record |

`precheck.sql`, `postcheck.sql` and `rollback.sql` are generated by `supabase/tests/support/security_client_truncate_release_generate.sh`. Do not edit them by hand.

## Expected differences (precheck → postcheck)

- `summary | client truncate tables`: 29 → 0.
- 29 `acl` rows: the `anon=` and `authenticated=` entries lose `D`. Example: `anon=arwdDxtm/postgres` becomes `anon=arwdxtm/postgres`. Every other character is identical.
- `default acl | postgres public r`: `anon=arwdDxtm/postgres,authenticated=arwdDxtm/postgres` become `anon=arwdxtm/postgres,authenticated=arwdxtm/postgres`.
- Everything else is identical: the other 38 `acl` rows, all other `default acl` rows, `schema acl`, `policies`, and every `rows` line. A `rows` line may change only through real use between the two runs, and `security_client_truncate_release_check.sh` proves the migration itself changes none.

## Phase 7G.4 interaction

The Phase 7G.4 precheck and postcheck pin the table grants, `TRUNCATE` included. So:

- **Order.** Phase 7G.4 precheck → migration → postcheck first, then this release. Applying this release first would make the 7G.4 precheck stop with `differs from the reviewed state`. This release's precheck and migration both refuse to run before 7G.4.
- **After this release** the 7G.4 `postcheck.sql` stops on its `grants` rows. That is expected. To re-check 7G.4 later, run `supabase/release/phase7g4/fingerprint.sql` (read-only, no assertions) and compare it with `phase7g4_post.csv`. Only 9 `grants` rows differ (`anon` and `authenticated` lose `TRUNCATE` on the affected tables it pins), and every `integrity` row must read 0.

## Rollback

Privileges only and data-neutral, but it **re-opens the exposure**. Use it only if the revoke itself breaks something. It stays possible as long as the 29 tables exist with the API-role privileges the postcheck pins. If a later migration changes those privileges, its check stops and it rolls back: regenerate it then.

1. Run `rollback.sql`. One transaction; it checks that the 29 tables and the default ACL are exactly as in the precheck before it commits. It is idempotent.
2. Run `precheck.sql`. It must pass, and its rows must equal `security_truncate_pre.csv` (`rows` lines may differ by real use). This applies only before any later schema migration: the precheck pins 67 tables.

`rollback.sql` refuses if Phase 7G.4 is not applied. If Phase 7G.4's own database rollback is ever needed (possible only while its `review | evaluations` row is 0), run this `rollback.sql` **first**. The 7G.4 rollback is verified by the 7G.4 precheck, which expects client `TRUNCATE`.

## Migration history

Production is migrated by hand in the SQL Editor, which does not write `supabase_migrations.schema_migrations`. The repository has no CI or script that runs `supabase db push`. The only CI is the Cloudflare Workers build, which builds the front end and never touches the database.

If an operator ever runs `supabase db push`, this migration is safe to apply again (idempotent). Phase 7G.4's would refuse with `already exist unexpectedly`. Run `supabase migration list` and `supabase migration repair --status applied <version>` first, as the 7A.1 README describes.

## Validation (disposable databases)

- **`supabase/tests/security_client_truncate_release_check.sh`** runs the coordinated production sequence through the SQL Editor's rewrite path:
  - order guards before 7G.4;
  - the 7G.4 precheck, migration and postcheck;
  - the exposure reproduced (real `TRUNCATE` as `anon` and `authenticated`, rolled back);
  - an induced failure rolling back completely;
  - the migration run twice;
  - postcheck; pre/post differing only in the documented lines, with every data row identical;
  - 116 refused `TRUNCATE` attempts (29 tables × 2 roles, with and without `CASCADE`);
  - `service_role` unchanged;
  - a new table without client `TRUNCATE`;
  - the 7G.4 postcheck stopping as documented;
  - an owner move, a held staff count approved by another administrator, and direct writes still refused by the trigger and RLS;
  - `rollback.sql` twice, restoring the precheck exactly;
  - the generator reproducing all three generated files byte for byte.
- **`supabase/tests/security_client_truncate_behavior.sql`**: the SQL-suite regression.
- **`tests/security-client-truncate-release-files.test.ts`**: static checks.
- The full SQL suite, the PostgREST integration runners and `npm test` ran with the revoke applied. Results are in the pull request.

## Follow-ups (not in this release)

- `anon` and `authenticated` keep `MAINTAIN`, `TRIGGER` and `REFERENCES` on the same 29 tables, also from the default privileges. `MAINTAIN` allows `LOCK TABLE … ACCESS EXCLUSIVE`, `VACUUM FULL`, `CLUSTER` and `REINDEX`. Like `TRUNCATE`, no API path reaches them. Revoke them in a later release of the same shape.
- `postgres`'s default privileges in `storage` still give clients `TRUNCATE` on tables `postgres` would create there. None exists.
