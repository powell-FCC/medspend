-- Read-only TRUNCATE privilege audit. Catalog reads only; writes nothing.
WITH roles AS (
  SELECT r.oid, r.rolname FROM pg_roles r WHERE r.rolname IN ('anon', 'authenticated')
),
tabs AS (
  SELECT c.oid, c.relname, c.relkind, c.relrowsecurity, c.relforcerowsecurity, pg_get_userbyid(c.relowner) AS owner, c.relacl
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p', 'v', 'm', 'f')
),
acl AS (
  SELECT t.relname, a.grantee, a.grantor, a.privilege_type
  FROM tabs t, aclexplode(coalesce(t.relacl, acldefault('r', (SELECT relowner FROM pg_class WHERE oid = t.oid)))) a
  WHERE a.privilege_type = 'TRUNCATE'
)
SELECT * FROM (
  SELECT 1 AS ord, 'env' AS section, 'database' AS name,
    current_database() || ' | ' || current_user || ' | ' || split_part(version(), ' on ', 1)
      || ' | transaction_read_only=' || current_setting('transaction_read_only') AS detail
  UNION ALL
  SELECT 2, 'role', r.rolname,
    'super=' || r.rolsuper || ' bypassrls=' || r.rolbypassrls || ' inherit=' || r.rolinherit || ' login=' || r.rolcanlogin
      || ' config=' || coalesce(array_to_string(r.rolconfig, ';'), '-')
  FROM pg_roles r WHERE r.rolname IN ('anon', 'authenticated', 'authenticator', 'service_role', 'postgres', 'supabase_admin')
  UNION ALL
  SELECT 3, 'membership', m.rolname || ' member of ' || g.rolname,
    'admin=' || am.admin_option || coalesce(' inherit=' || (to_jsonb(am)->>'inherit_option'), '') || coalesce(' set=' || (to_jsonb(am)->>'set_option'), '')
  FROM pg_auth_members am JOIN pg_roles m ON m.oid = am.member JOIN pg_roles g ON g.oid = am.roleid
  WHERE m.rolname IN ('anon', 'authenticated', 'authenticator') OR g.rolname IN ('anon', 'authenticated')
  UNION ALL
  SELECT 4, 'schema', n.nspname,
    'acl=' || coalesce(n.nspacl::text, 'default') || ' anon_usage=' || has_schema_privilege('anon', n.oid, 'USAGE')
      || ' auth_usage=' || has_schema_privilege('authenticated', n.oid, 'USAGE')
  FROM pg_namespace n WHERE n.nspname IN ('public', 'graphql_public', 'storage', 'auth', 'extensions')
  UNION ALL
  SELECT 5, 'default_acl', pg_get_userbyid(d.defaclrole) || ' in ' || coalesce(n.nspname, '(all schemas)') || ' objtype=' || d.defaclobjtype::text,
    d.defaclacl::text
  FROM pg_default_acl d LEFT JOIN pg_namespace n ON n.oid = d.defaclnamespace
  UNION ALL
  SELECT 6, 'summary', 'public relations',
    'total=' || count(*) || ' tables=' || count(*) FILTER (WHERE relkind IN ('r', 'p'))
      || ' anon_truncate=' || count(*) FILTER (WHERE has_table_privilege('anon', oid, 'TRUNCATE'))
      || ' auth_truncate=' || count(*) FILTER (WHERE has_table_privilege('authenticated', oid, 'TRUNCATE'))
      || ' anon_any_write=' || count(*) FILTER (WHERE has_table_privilege('anon', oid, 'INSERT,UPDATE,DELETE'))
      || ' auth_any_write=' || count(*) FILTER (WHERE has_table_privilege('authenticated', oid, 'INSERT,UPDATE,DELETE'))
  FROM tabs
  UNION ALL
  SELECT 7, 'table', t.relname,
    'kind=' || t.relkind::text || ' owner=' || t.owner || ' rls=' || t.relrowsecurity
      || ' anon[T=' || has_table_privilege('anon', t.oid, 'TRUNCATE') || ' S=' || has_table_privilege('anon', t.oid, 'SELECT')
      || ' I=' || has_table_privilege('anon', t.oid, 'INSERT') || ' U=' || has_table_privilege('anon', t.oid, 'UPDATE')
      || ' D=' || has_table_privilege('anon', t.oid, 'DELETE') || ']'
      || ' auth[T=' || has_table_privilege('authenticated', t.oid, 'TRUNCATE') || ' S=' || has_table_privilege('authenticated', t.oid, 'SELECT')
      || ' I=' || has_table_privilege('authenticated', t.oid, 'INSERT') || ' U=' || has_table_privilege('authenticated', t.oid, 'UPDATE')
      || ' D=' || has_table_privilege('authenticated', t.oid, 'DELETE') || ']'
      || ' truncate_grants=' || coalesce((SELECT string_agg(CASE a.grantee WHEN 0 THEN 'PUBLIC' ELSE pg_get_userbyid(a.grantee) END
           || '<-' || pg_get_userbyid(a.grantor), ',' ORDER BY a.grantee) FROM acl a WHERE a.relname = t.relname), '-')
      || ' acl=' || coalesce(t.relacl::text, 'default')
  FROM tabs t
  UNION ALL
  SELECT 8, 'client_function', p.oid::regprocedure::text,
    'secdef=' || p.prosecdef || ' anon_exec=' || has_function_privilege('anon', p.oid, 'EXECUTE')
      || ' auth_exec=' || has_function_privilege('authenticated', p.oid, 'EXECUTE')
      || ' truncate=' || (p.prosrc ~* '\mtruncate\M') || ' dynamic=' || (p.prosrc ~* '\mexecute\M\s+(format|''|\w+\s*\|\||_)')
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND (p.prosrc ~* '\mtruncate\M' OR p.prosrc ~* '\mexecute\M\s+(format|''|\w+\s*\|\||_)')
    AND (has_function_privilege('anon', p.oid, 'EXECUTE') OR has_function_privilege('authenticated', p.oid, 'EXECUTE'))
  UNION ALL
  SELECT 9, 'extension', e.extname, e.extversion || ' schema=' || e.extnamespace::regnamespace FROM pg_extension e
) audit
ORDER BY ord, name;
