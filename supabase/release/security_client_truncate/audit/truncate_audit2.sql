-- Read-only: functions a client role can call that run with the CALLER's privileges and could issue TRUNCATE.
SELECT n.nspname || '.' || p.oid::regprocedure::text AS function,
  'lang=' || l.lanname || ' secdef=' || p.prosecdef
    || ' anon=' || has_function_privilege('anon', p.oid, 'EXECUTE') || ' auth=' || has_function_privilege('authenticated', p.oid, 'EXECUTE')
    || ' has_execute=' || (p.prosrc ~* '\mexecute\M') || ' has_truncate=' || (p.prosrc ~* '\mtruncate\M') AS detail
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace JOIN pg_language l ON l.oid = p.prolang
WHERE n.nspname NOT IN ('pg_catalog', 'information_schema') AND n.nspname NOT LIKE 'pg_toast%'
  AND NOT p.prosecdef
  AND (has_function_privilege('anon', p.oid, 'EXECUTE') OR has_function_privilege('authenticated', p.oid, 'EXECUTE'))
  AND (p.prosrc ~* '\mexecute\M' OR p.prosrc ~* '\mtruncate\M')
UNION ALL
SELECT 'summary', 'invoker functions callable by anon/authenticated outside pg_catalog: '
  || count(*) FILTER (WHERE NOT p.prosecdef) || '; in public: ' || count(*) FILTER (WHERE NOT p.prosecdef AND n.nspname = 'public')
  || '; pg_graphql installed: ' || EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_graphql')
  || '; dblink/postgres_fdw/pg_net: ' || coalesce((SELECT string_agg(extname, ',') FROM pg_extension WHERE extname IN ('dblink', 'postgres_fdw', 'pg_net', 'http')), 'none')
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname NOT IN ('pg_catalog', 'information_schema')
  AND (has_function_privilege('anon', p.oid, 'EXECUTE') OR has_function_privilege('authenticated', p.oid, 'EXECUTE'))
ORDER BY 1;
