-- Security regression: client roles never truncate a public table.
-- Runs in the SQL suite after every migration. Fails if any table in `public`, whoever owns it
-- and however it was created, lets `anon` or `authenticated` TRUNCATE (TRUNCATE ignores RLS and
-- fires no row triggers), or if the default privileges of `postgres` in `public` would give
-- them TRUNCATE on a new table. Read-only apart from one rolled-back probe table.
\set ON_ERROR_STOP on

DO $security_client_truncate$
DECLARE
  _left text;
  _probe text;
BEGIN
  SELECT string_agg(c.relname, ', ' ORDER BY c.relname) INTO _left
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    AND (has_table_privilege('anon', c.oid, 'TRUNCATE') OR has_table_privilege('authenticated', c.oid, 'TRUNCATE'));
  IF _left IS NOT NULL THEN
    RAISE EXCEPTION 'Client roles can truncate: % (revoke TRUNCATE FROM anon, authenticated in the migration that creates the table)', _left;
  END IF;

  IF EXISTS (SELECT 1 FROM pg_default_acl d CROSS JOIN LATERAL aclexplode(d.defaclacl) a
             WHERE d.defaclrole = 'postgres'::regrole AND d.defaclnamespace = 'public'::regnamespace
               AND d.defaclobjtype = 'r' AND a.privilege_type = 'TRUNCATE'
               AND a.grantee IN ('anon'::regrole, 'authenticated'::regrole)) THEN
    RAISE EXCEPTION 'Default privileges of postgres in public give a client role TRUNCATE';
  END IF;

  -- The service role and the table owner keep TRUNCATE; clients keep their row privileges.
  IF NOT has_table_privilege('service_role', 'public.inventory_items', 'TRUNCATE')
     OR NOT (has_table_privilege('authenticated', 'public.inventory_items', 'SELECT')
             AND has_table_privilege('authenticated', 'public.inventory_items', 'INSERT')
             AND has_table_privilege('authenticated', 'public.inventory_items', 'UPDATE')
             AND has_table_privilege('authenticated', 'public.inventory_items', 'DELETE')) THEN
    RAISE EXCEPTION 'The client-TRUNCATE revoke removed more than TRUNCATE';
  END IF;
END
$security_client_truncate$;

BEGIN;
CREATE TABLE public.security_truncate_probe (id int);
DO $probe$
BEGIN
  IF has_table_privilege('anon', 'public.security_truncate_probe', 'TRUNCATE')
     OR has_table_privilege('authenticated', 'public.security_truncate_probe', 'TRUNCATE') THEN
    RAISE EXCEPTION 'A new table postgres creates in public gives a client role TRUNCATE';
  END IF;
END
$probe$;
SET LOCAL ROLE authenticated;
DO $refused$
BEGIN
  TRUNCATE public.inventory_adjustments;
  RAISE EXCEPTION 'authenticated truncated public.inventory_adjustments';
EXCEPTION WHEN insufficient_privilege THEN
  NULL;
END
$refused$;
ROLLBACK;

SELECT 'security_client_truncate_behavior: passed' AS result;
