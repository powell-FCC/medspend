-- Client-TRUNCATE security release fingerprint: one read-only SELECT, safe to paste into the
-- Supabase SQL Editor or run with psql. precheck.sql, postcheck.sql and rollback.sql end with
-- this exact statement (tests/security-client-truncate-release-files.test.ts keeps the copies
-- identical). Every row is (section, key, value) so outputs can be diffed line by line.
--
-- Expected difference precheck -> postcheck (README.md): 29 `acl` rows lose TRUNCATE ("D") for
-- anon and authenticated, the `default acl | postgres public r` row likewise, and
-- `summary | client truncate tables` goes 29 -> 0. Every other row is identical; `rows` lines
-- change only through real use between the two runs.

SELECT section, key, value FROM (
  SELECT 1 AS ord, 'summary' AS section, 'public tables' AS key, count(*)::text AS value
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')

  UNION ALL
  SELECT 1, 'summary', 'client truncate tables', count(*)::text
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    AND (has_table_privilege('anon', c.oid, 'TRUNCATE') OR has_table_privilege('authenticated', c.oid, 'TRUNCATE'))

  UNION ALL
  SELECT 1, 'summary', 'tables not owned by postgres', count(*)::text
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') AND c.relowner <> 'postgres'::regrole

  UNION ALL
  SELECT 1, 'summary', 'client truncate tables outside public', count(*)::text
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname NOT IN ('public', 'pg_catalog', 'information_schema') AND c.relkind IN ('r', 'p')
    AND (has_table_privilege('anon', c.oid, 'TRUNCATE') OR has_table_privilege('authenticated', c.oid, 'TRUNCATE'))

  UNION ALL
  SELECT 1, 'summary', 'policies', count(*)::text FROM pg_policies WHERE schemaname = 'public'

  UNION ALL
  SELECT 1, 'summary', 'phase 7G.4', CASE WHEN to_regclass('public.inventory_count_line_decisions') IS NULL THEN 'absent' ELSE 'present' END

  -- Every public table: owner, RLS flags and the full privilege list (every grantee, so
  -- service_role and postgres are pinned too).
  UNION ALL
  SELECT 2, 'acl', c.relname,
    pg_get_userbyid(c.relowner) || ' rls=' || c.relrowsecurity || '/' || c.relforcerowsecurity
      || ' ' || coalesce(c.relacl::text, 'default')
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')

  -- Every default privilege, for every role and schema.
  UNION ALL
  SELECT 3, 'default acl',
    d.defaclrole::regrole::text || ' ' || coalesce(d.defaclnamespace::regnamespace::text, '*') || ' ' || d.defaclobjtype::text,
    d.defaclacl::text
  FROM pg_default_acl d

  UNION ALL
  SELECT 4, 'schema acl', n.nspname, coalesce(n.nspacl::text, 'default')
  FROM pg_namespace n WHERE n.nspname = 'public'

  -- Policies per table: how many and a hash of their full definitions.
  UNION ALL
  SELECT 5, 'policies', p.tablename,
    count(*)::text || ' ' || md5(string_agg(p.policyname || ' ' || p.permissive || ' ' || p.cmd || ' ' || p.roles::text
      || ' ' || coalesce(p.qual, '') || ' ' || coalesce(p.with_check, ''), E'\n' ORDER BY p.policyname))
  FROM pg_policies p WHERE p.schemaname = 'public'
  GROUP BY p.tablename

  -- Business data: row count and a hash of every row, per public table.
  UNION ALL
  SELECT 6, 'rows', c.relname,
    (xpath('/row/v/text()', query_to_xml(format(
      'SELECT count(*) || '' '' || md5(coalesce(string_agg(t::text, E''\n'' ORDER BY t::text), '''')) AS v FROM public.%I t',
      c.relname), false, true, '')))[1]::text
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
) fingerprint
ORDER BY ord, section, key;
