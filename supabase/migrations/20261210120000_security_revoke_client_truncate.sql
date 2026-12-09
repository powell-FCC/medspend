-- Security hardening: client roles never truncate public tables.
--
-- Supabase's default privileges for tables that `postgres` creates in `public` grant every
-- privilege, TRUNCATE included, to `anon` and `authenticated`. 29 of the original public tables
-- kept those grants (the migrations that created the other tables already revoke them).
-- TRUNCATE is not governed by row-level security and fires no row triggers, so a session
-- running as a client role could empty these tables whatever their policies say.
--
-- The production audit of 2026-12-09 found no client path that issues TRUNCATE (PostgREST has no
-- TRUNCATE operation, pg_graphql is not installed, and no client-callable SECURITY INVOKER
-- function in `public` contains TRUNCATE or runs dynamic SQL). This removes the latent privilege.
--
-- Changes exactly two things:
--   1. TRUNCATE on the 29 tables, for `anon` and `authenticated`;
--   2. TRUNCATE in the default privileges `postgres` gives `anon` and `authenticated` for tables
--      it creates in `public` from now on.
-- Every other table privilege (SELECT, INSERT, UPDATE, DELETE, REFERENCES, TRIGGER, MAINTAIN),
-- every column and function privilege in `public`, the schema privileges, every policy and RLS
-- flag, `service_role`, `postgres` and every other default privilege are unchanged, and the
-- transaction proves it before it commits (a hash taken before and after). Writes no row.
-- Safe to run again.
--
-- Scope: the default-privilege change covers tables `postgres` creates. Tables created in
-- `public` by `supabase_admin` (platform tooling, never this project's migrations) still get
-- client TRUNCATE from that role's own default privileges, which `postgres` cannot change.
-- supabase/tests/security_client_truncate_behavior.sql fails if any public table, whoever owns
-- it, lets a client role truncate.
--
-- Order: apply after Phase 7G.4 (its release precheck pins these grants as they were before).
-- Release: supabase/release/security_client_truncate/README.md.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.inventory_count_line_evaluations') IS NULL
     OR to_regclass('public.inventory_count_line_decisions') IS NULL THEN
    RAISE EXCEPTION 'Phase 7G.4 is not applied; release Phase 7G.4 first';
  END IF;
END
$preflight$;

-- Everything this migration must not change: every table, column and function privilege in
-- public except client TRUNCATE, the schema privileges, every policy, every RLS flag, every
-- default privilege except client TRUNCATE.
-- Kept for the transaction in a transaction-local setting (no temporary table).
DO $capture$
BEGIN
  PERFORM set_config('security_truncate.unchanged', md5(string_agg(x, E'\n' ORDER BY x)), true)
  FROM (
    SELECT 'acl ' || c.relname || ' ' || a.grantee::regrole::text || ' ' || a.privilege_type
             || ' ' || a.grantor::regrole::text || ' ' || a.is_grantable AS x
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    CROSS JOIN LATERAL aclexplode(coalesce(c.relacl, acldefault('r', c.relowner))) a
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
      AND NOT (a.privilege_type = 'TRUNCATE' AND a.grantee IN ('anon'::regrole, 'authenticated'::regrole))
    UNION ALL
    SELECT 'column ' || c.relname || '.' || att.attname || ' ' || a.grantee::regrole::text || ' ' || a.privilege_type
             || ' ' || a.grantor::regrole::text || ' ' || a.is_grantable
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_attribute att ON att.attrelid = c.oid AND att.attacl IS NOT NULL
    CROSS JOIN LATERAL aclexplode(att.attacl) a
    WHERE n.nspname = 'public'
    UNION ALL
    SELECT 'function ' || p.oid::regprocedure::text || ' ' || a.grantee::regrole::text || ' ' || a.privilege_type
             || ' ' || a.grantor::regrole::text || ' ' || a.is_grantable
    FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    WHERE p.pronamespace = 'public'::regnamespace
    UNION ALL
    SELECT 'schema ' || a.grantee::regrole::text || ' ' || a.privilege_type || ' ' || a.is_grantable
    FROM pg_namespace n CROSS JOIN LATERAL aclexplode(n.nspacl) a WHERE n.nspname = 'public'
    UNION ALL
    SELECT 'rls ' || c.relname || ' ' || c.relrowsecurity || ' ' || c.relforcerowsecurity
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    UNION ALL
    SELECT 'policy ' || p.tablename || ' ' || p.policyname || ' ' || p.permissive || ' ' || p.cmd
             || ' ' || p.roles::text || ' ' || coalesce(p.qual, '') || ' ' || coalesce(p.with_check, '')
    FROM pg_policies p WHERE p.schemaname = 'public'
    UNION ALL
    SELECT 'default ' || d.defaclrole::regrole::text || ' ' || coalesce(d.defaclnamespace::regnamespace::text, '*')
             || ' ' || d.defaclobjtype::text || ' ' || a.grantee::regrole::text || ' ' || a.privilege_type
             || ' ' || a.is_grantable
    FROM pg_default_acl d CROSS JOIN LATERAL aclexplode(d.defaclacl) a
    WHERE NOT (a.privilege_type = 'TRUNCATE' AND a.grantee IN ('anon'::regrole, 'authenticated'::regrole))
  ) s;
END
$capture$;

REVOKE TRUNCATE ON TABLE
  public.inventory_adjustments,
  public.inventory_categories,
  public.inventory_items,
  public.inventory_price_history,
  public.invoice_extraction_candidates,
  public.invoice_extraction_runs,
  public.invoice_items,
  public.invoice_line_items,
  public.invoice_processing_jobs,
  public.invoices,
  public.locations,
  public.organization_budgets,
  public.organization_invites,
  public.organization_memberships,
  public.organizations,
  public.product_aliases,
  public.product_categories,
  public.products,
  public.profiles,
  public.supply_request_commitment_items,
  public.supply_request_commitments,
  public.supply_request_items,
  public.supply_request_updates,
  public.supply_requests,
  public.teams,
  public.vendor_identity_signatures,
  public.vendor_invoices,
  public.vendor_products,
  public.vendors
FROM anon, authenticated;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE TRUNCATE ON TABLES FROM anon, authenticated;

DO $postcheck$
DECLARE
  _left text;
  _now text;
BEGIN
  SELECT string_agg(c.relname, ', ' ORDER BY c.relname) INTO _left
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    AND (has_table_privilege('anon', c.oid, 'TRUNCATE') OR has_table_privilege('authenticated', c.oid, 'TRUNCATE'));
  IF _left IS NOT NULL THEN
    RAISE EXCEPTION 'Client roles can still truncate: %', _left;
  END IF;

  IF EXISTS (SELECT 1 FROM pg_default_acl d CROSS JOIN LATERAL aclexplode(d.defaclacl) a
             WHERE d.defaclrole = 'postgres'::regrole AND d.defaclnamespace = 'public'::regnamespace
               AND d.defaclobjtype = 'r' AND a.privilege_type = 'TRUNCATE'
               AND a.grantee IN ('anon'::regrole, 'authenticated'::regrole)) THEN
    RAISE EXCEPTION 'Default privileges still give a client role TRUNCATE';
  END IF;

  SELECT md5(string_agg(x, E'\n' ORDER BY x)) INTO _now
  FROM (
    SELECT 'acl ' || c.relname || ' ' || a.grantee::regrole::text || ' ' || a.privilege_type
             || ' ' || a.grantor::regrole::text || ' ' || a.is_grantable AS x
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    CROSS JOIN LATERAL aclexplode(coalesce(c.relacl, acldefault('r', c.relowner))) a
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
      AND NOT (a.privilege_type = 'TRUNCATE' AND a.grantee IN ('anon'::regrole, 'authenticated'::regrole))
    UNION ALL
    SELECT 'column ' || c.relname || '.' || att.attname || ' ' || a.grantee::regrole::text || ' ' || a.privilege_type
             || ' ' || a.grantor::regrole::text || ' ' || a.is_grantable
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_attribute att ON att.attrelid = c.oid AND att.attacl IS NOT NULL
    CROSS JOIN LATERAL aclexplode(att.attacl) a
    WHERE n.nspname = 'public'
    UNION ALL
    SELECT 'function ' || p.oid::regprocedure::text || ' ' || a.grantee::regrole::text || ' ' || a.privilege_type
             || ' ' || a.grantor::regrole::text || ' ' || a.is_grantable
    FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    WHERE p.pronamespace = 'public'::regnamespace
    UNION ALL
    SELECT 'schema ' || a.grantee::regrole::text || ' ' || a.privilege_type || ' ' || a.is_grantable
    FROM pg_namespace n CROSS JOIN LATERAL aclexplode(n.nspacl) a WHERE n.nspname = 'public'
    UNION ALL
    SELECT 'rls ' || c.relname || ' ' || c.relrowsecurity || ' ' || c.relforcerowsecurity
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    UNION ALL
    SELECT 'policy ' || p.tablename || ' ' || p.policyname || ' ' || p.permissive || ' ' || p.cmd
             || ' ' || p.roles::text || ' ' || coalesce(p.qual, '') || ' ' || coalesce(p.with_check, '')
    FROM pg_policies p WHERE p.schemaname = 'public'
    UNION ALL
    SELECT 'default ' || d.defaclrole::regrole::text || ' ' || coalesce(d.defaclnamespace::regnamespace::text, '*')
             || ' ' || d.defaclobjtype::text || ' ' || a.grantee::regrole::text || ' ' || a.privilege_type
             || ' ' || a.is_grantable
    FROM pg_default_acl d CROSS JOIN LATERAL aclexplode(d.defaclacl) a
    WHERE NOT (a.privilege_type = 'TRUNCATE' AND a.grantee IN ('anon'::regrole, 'authenticated'::regrole))
  ) s;
  IF _now IS DISTINCT FROM current_setting('security_truncate.unchanged') THEN
    RAISE EXCEPTION 'A privilege, policy or RLS flag other than client TRUNCATE changed';
  END IF;
END
$postcheck$;

COMMIT;
