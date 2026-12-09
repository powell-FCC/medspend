#!/usr/bin/env bash
# Generates supabase/release/security_client_truncate/{precheck,postcheck,rollback}.sql.
#
# Usage: security_client_truncate_release_generate.sh <port> [output directory, default the release folder]
#   <port>: a DISPOSABLE Postgres on 127.0.0.1 (user postgres, password postgres) with every
#   migration up to and including Phase 7G.4 applied, and not the security migration. It applies
#   the security migration to that database. Never point it at a hosted project.
#
# The expected grants are read from that database before and after the migration, in a
# canonical, order-independent form (grantee=sorted privileges), so the release files do not
# depend on the order of entries in an ACL. The production audit of 2026-12-09 found the same
# 29 tables with the same client privileges.
set -euo pipefail
root="$(cd "$(dirname "$0")/../../.." && pwd)"
release="$root/supabase/release/security_client_truncate"
out="${2:-$release}"
migration="$root/supabase/migrations/20261210120000_security_revoke_client_truncate.sql"
export PGPASSWORD=postgres PGHOST=127.0.0.1 PGPORT="$1" PGUSER=postgres PGOPTIONS="-c client_min_messages=warning"
q() { psql -X -q -At -v ON_ERROR_STOP=1 -d postgres -c "$1"; }

# Canonical privileges of the three API roles on a table / in a default ACL.
TABLE_GRANTS="(SELECT coalesce(string_agg(g, ';' ORDER BY g), '') FROM (SELECT r.rolname || '=' || string_agg(a.privilege_type, ',' ORDER BY a.privilege_type) AS g FROM aclexplode(c.relacl) a JOIN pg_roles r ON r.oid = a.grantee WHERE r.rolname IN ('anon', 'authenticated', 'service_role') GROUP BY r.rolname) s)"
DEFAULT_GRANTS="(SELECT coalesce(string_agg(g, ';' ORDER BY g), '') FROM (SELECT r.rolname || '=' || string_agg(a.privilege_type, ',' ORDER BY a.privilege_type) AS g FROM pg_default_acl d CROSS JOIN LATERAL aclexplode(d.defaclacl) a JOIN pg_roles r ON r.oid = a.grantee WHERE d.defaclrole = 'postgres'::regrole AND d.defaclnamespace = 'public'::regnamespace AND d.defaclobjtype = 'r' AND r.rolname IN ('anon', 'authenticated', 'service_role') GROUP BY r.rolname) s)"
AFFECTED="SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') AND (has_table_privilege('anon', c.oid, 'TRUNCATE') OR has_table_privilege('authenticated', c.oid, 'TRUNCATE'))"

[ "$(q "SELECT to_regclass('public.inventory_count_line_decisions') IS NOT NULL")" = t ] || { echo "Phase 7G.4 is not applied on port $1" >&2; exit 1; }
tables="$(q "$AFFECTED ORDER BY 1")"
[ "$(echo "$tables" | wc -l | tr -d ' ')" = 29 ] || { echo "expected 29 tables with client TRUNCATE, found: $tables" >&2; exit 1; }
in_list="$(echo "$tables" | sed "s/.*/'&'/" | paste -sd, -)"
pre_rows="$(q "SELECT string_agg(format('    (%L, %L)', c.relname, $TABLE_GRANTS), E',\n' ORDER BY c.relname) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'public' AND c.relname IN ($in_list)")"
pre_default="$(q "SELECT $DEFAULT_GRANTS")"
public_tables="$(q "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')")"
psql -X -q -v ON_ERROR_STOP=1 -d postgres -f "$migration" >/dev/null
post_rows="$(q "SELECT string_agg(format('    (%L, %L)', c.relname, $TABLE_GRANTS), E',\n' ORDER BY c.relname) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'public' AND c.relname IN ($in_list)")"
post_default="$(q "SELECT $DEFAULT_GRANTS")"
fingerprint="$(sed -n '/^SELECT section, key, value FROM (/,$p' "$release/fingerprint.sql")"
revoke_list="$(echo "$tables" | sed 's/.*/  public.&/' | sed '$!s/$/,/')"

# check <label> <rows> <default> <expected client-truncate count>: the read-only DO block body.
# The schema shape the grants were reviewed on: the precheck only, so the postcheck and
# rollback stay valid after later migrations add public tables.
scope_checks() {
  [ "$1" = precheck ] || return 0
  cat <<SQL
  IF (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')) <> $public_tables THEN
    RAISE EXCEPTION '$1: expected $public_tables public tables; differs from the reviewed state';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') AND c.relowner <> 'postgres'::regrole) THEN
    RAISE EXCEPTION '$1: a public table is not owned by postgres; differs from the reviewed state';
  END IF;
SQL
}

check() {
  cat <<SQL
DO \$$1\$
DECLARE
  _mismatch text;
  _truncate text;
BEGIN
  IF to_regclass('public.inventory_count_line_evaluations') IS NULL
     OR to_regclass('public.inventory_count_line_decisions') IS NULL THEN
    RAISE EXCEPTION '$1: Phase 7G.4 is not applied; release Phase 7G.4 first';
  END IF;
$(scope_checks "$1")
  SELECT string_agg(relname, ', ' ORDER BY relname) INTO _truncate FROM ($AFFECTED) t;
$5
  -- The API roles' privileges on the 29 tables (grantee=privileges, order-independent).
  SELECT string_agg(e.relname || ': expected ' || e.grants || ', found ' || coalesce(f.grants, 'no table'), '; ' ORDER BY e.relname)
    INTO _mismatch
  FROM (VALUES
$2
  ) AS e(relname, grants)
  LEFT JOIN LATERAL (
    SELECT $TABLE_GRANTS AS grants
    FROM pg_class c WHERE c.oid = to_regclass('public.' || quote_ident(e.relname))
  ) f ON true
  WHERE f.grants IS DISTINCT FROM e.grants;
  IF _mismatch IS NOT NULL THEN
    RAISE EXCEPTION '$1: grants differ from the reviewed state: %', _mismatch;
  END IF;

  IF $4 THEN
    RAISE EXCEPTION '$1: client TRUNCATE differs from the reviewed state: %', coalesce(_truncate, 'none');
  END IF;

  IF EXISTS (SELECT 1 FROM pg_default_acl d CROSS JOIN LATERAL aclexplode(d.defaclacl) a
             WHERE d.defaclrole = 'postgres'::regrole AND d.defaclnamespace = 0 AND d.defaclobjtype = 'r'
               AND a.privilege_type = 'TRUNCATE' AND a.grantee IN ('anon'::regrole, 'authenticated'::regrole)) THEN
    RAISE EXCEPTION '$1: a database-wide default privilege of postgres gives a client role TRUNCATE';
  END IF;

  IF $DEFAULT_GRANTS IS DISTINCT FROM '$3' THEN
    RAISE EXCEPTION '$1: default privileges of postgres in public differ from the reviewed state: %', $DEFAULT_GRANTS;
  END IF;
END
\$$1\$;
SQL
}

expected_29="$(echo "$tables" | paste -sd, - | sed 's/,/, /g')"
pre_cond="_truncate IS DISTINCT FROM '$expected_29'"
post_cond="_truncate IS NOT NULL"
already="  IF _truncate IS NULL THEN
    RAISE EXCEPTION 'precheck: no client role can truncate; the security release is already applied (run postcheck.sql)';
  END IF;"

{
cat <<'SQL'
-- Client-TRUNCATE security release: production PRECHECK. Run AFTER the Phase 7G.4 postcheck
-- and BEFORE 20261210120000_security_revoke_client_truncate.sql.
--
-- Safe for the Supabase SQL Editor: no psql meta-commands, no transaction control, no writes
-- (one read-only DO block of assertions, then one SELECT). Paste the whole file and run it once.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -At -F ' | ' -f supabase/release/security_client_truncate/precheck.sql
--
-- Success: the fingerprint grid. Download it as security_truncate_pre.csv.
-- STOP: any error. "already applied" means the migration ran; run postcheck.sql.
-- Generated by supabase/tests/support/security_client_truncate_release_generate.sh; do not edit by hand.

SQL
check precheck "$pre_rows" "$pre_default" "$pre_cond" "$already"
echo
echo "$fingerprint"
} > "$out/precheck.sql"

{
cat <<'SQL'
-- Client-TRUNCATE security release: production POSTCHECK. Run AFTER
-- 20261210120000_security_revoke_client_truncate.sql. Can be run again at any later time.
--
-- Safe for the Supabase SQL Editor: no psql meta-commands, no transaction control, no writes.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -At -F ' | ' -f supabase/release/security_client_truncate/postcheck.sql
--
-- Success: the fingerprint grid. Download it as security_truncate_post.csv and compare it with
-- security_truncate_pre.csv (README.md, "Expected differences").
-- STOP: any error.
-- Generated by supabase/tests/support/security_client_truncate_release_generate.sh; do not edit by hand.

SQL
check postcheck "$post_rows" "$post_default" "$post_cond" ""
echo
echo "$fingerprint"
} > "$out/postcheck.sql"

{
cat <<'SQL'
-- Client-TRUNCATE security release: ROLLBACK. Restores client TRUNCATE exactly as it was before
-- 20261210120000_security_revoke_client_truncate.sql, which re-opens the exposure the release
-- closed. Use only if the release itself breaks something (README.md, "Rollback"). Privileges
-- only: no data is read or written. Idempotent. Then run precheck.sql: it must pass.
-- Generated by supabase/tests/support/security_client_truncate_release_generate.sh; do not edit by hand.
BEGIN;

SQL
echo "GRANT TRUNCATE ON TABLE"
printf '%s\n' "$revoke_list"
echo "TO anon, authenticated;"
echo
echo "ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT TRUNCATE ON TABLES TO anon, authenticated;"
echo
check rollback "$pre_rows" "$pre_default" "$pre_cond" ""
echo
echo "COMMIT;"
} > "$out/rollback.sql"

echo "generated precheck.sql, postcheck.sql, rollback.sql ($(echo "$tables" | wc -l | tr -d ' ') tables)"
