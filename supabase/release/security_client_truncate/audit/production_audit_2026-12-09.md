# Production TRUNCATE privilege audit — 2026-12-09

Project `spbtykgpjjfjpmnedzjd` (MedSpend), Supabase SQL Editor (signed in as the project owner), PostgreSQL 17.11.
Read-only catalog SELECTs only (`truncate_audit.sql` sha256 210fbe1d…c060, `truncate_audit2.sql` sha256 c3ebfb23…2731,
plus one SELECT of one function's source). No TRUNCATE, DML, GRANT or REVOKE was run.

- Public tables: 65. `anon` and `authenticated` each have effective TRUNCATE on 29.
- Source: direct table ACL entries `anon=…D…/postgres` and `authenticated=…D…/postgres` (grantor `postgres`), the product of
  `ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public` granting `arwdDxtm` to anon/authenticated/service_role.
  `PUBLIC` holds no table privileges; `anon`/`authenticated` are members of no role (nothing inherited); both are
  NOLOGIN, not superuser, no BYPASSRLS. `authenticator` (inherit=false), `postgres` and `supabase_realtime_admin` may SET ROLE to them.
- The other 36 tables (all created by later migrations) already revoke client TRUNCATE.
- No client-callable SECURITY INVOKER function in `public` contains TRUNCATE or EXECUTE. Supabase-managed invoker
  functions in `extensions`, `realtime` and `storage` use EXECUTE; the only "truncate" match (storage.list_objects_with_delimiter)
  is a comment. pg_graphql, dblink, postgres_fdw, pg_net and http are not installed.
- Data API: 2 of 2 schemas exposed, 25 of 65 tables exposed, 31 of 249 functions exposed (dashboard).

Affected tables: inventory_adjustments, inventory_categories, inventory_items, inventory_price_history,
invoice_extraction_candidates, invoice_extraction_runs, invoice_items, invoice_line_items, invoice_processing_jobs,
invoices, locations, organization_budgets, organization_invites, organization_memberships, organizations,
product_aliases, product_categories, products, profiles, supply_request_commitment_items, supply_request_commitments,
supply_request_items, supply_request_updates, supply_requests, teams, vendor_identity_signatures, vendor_invoices,
vendor_products, vendors.
