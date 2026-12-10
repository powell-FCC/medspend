#!/usr/bin/env bash
# Generates supabase/release/admin_order_prep/{precheck,postcheck,rollback}.sql.
#
# Usage: admin_order_prep_release_generate.sh <port> [output directory, default the release folder]
#   <port>: a DISPOSABLE Postgres on 127.0.0.1 (user postgres, password postgres) with every
#   migration before 20261211120000_admin_order_prep_listing_guard.sql applied, and not that one.
#   It applies the guard migration to that database. Never point it at a hosted project.
#
# The pinned values (function and trigger definition hashes) are read from that database before
# and after the migration. Function and trigger definitions do not depend on the data, so they
# match production when production runs the same migrations (the precheck refuses otherwise).
set -euo pipefail
root="$(cd "$(dirname "$0")/../../.." && pwd)"
release="$root/supabase/release/admin_order_prep"
out="${2:-$release}"
migration="$root/supabase/migrations/20261211120000_admin_order_prep_listing_guard.sql"
export PGPASSWORD=postgres PGHOST=127.0.0.1 PGPORT="$1" PGUSER=postgres PGOPTIONS="-c client_min_messages=warning"
q() { psql -X -q -At -v ON_ERROR_STOP=1 -d postgres -c "$1"; }

IDENTITY="public.get_supply_request_inventory_identities(uuid, uuid[])"
TRIGGERS="SELECT string_agg(t.tgrelid::regclass::text || '.' || t.tgname || '=' || md5(pg_get_triggerdef(t.oid)) || '/' || t.tgenabled::text, ';' ORDER BY t.tgrelid::regclass::text, t.tgname) FROM pg_trigger t WHERE NOT t.tgisinternal AND t.tgrelid IN ('public.vendor_products'::regclass, 'public.catalog_vendor_products'::regclass, 'public.supply_request_items'::regclass)"
fn_md5() { q "SELECT md5(pg_get_functiondef(to_regprocedure('$1')))"; }

[ "$(q "SELECT to_regprocedure('public.tg_guard_requested_vendor_listing()') IS NULL")" = t ] \
  || { echo "the guard is already applied on port $1" >&2; exit 1; }
[ "$(q "SELECT to_regclass('public.inventory_count_line_decisions') IS NOT NULL AND NOT has_table_privilege('authenticated', 'public.vendor_products', 'TRUNCATE')")" = t ] \
  || { echo "Phase 7G.4 and the client-TRUNCATE release must be applied on port $1" >&2; exit 1; }
pre_identity="$(fn_md5 "$IDENTITY")"
pre_triggers="$(q "$TRIGGERS")"
old_definition="$(q "SELECT pg_get_functiondef(to_regprocedure('$IDENTITY'))")"
psql -X -q -v ON_ERROR_STOP=1 -d postgres -f "$migration" >/dev/null
post_identity="$(fn_md5 "$IDENTITY")"
post_triggers="$(q "$TRIGGERS")"
guard_vendor="$(fn_md5 'public.tg_guard_requested_vendor_listing()')"
guard_catalog="$(fn_md5 'public.tg_guard_requested_catalog_listing()')"
lock_line="$(fn_md5 'public.tg_lock_requested_listing()')"
fingerprint="$(sed -n '/^SELECT section, key, value FROM (/,$p' "$release/fingerprint.sql")"

# The read-only DO block that pins one state. $1 label, $2 expected identity hash,
# $3 expected trigger list, $4 'absent' or 'present' for the three guard functions.
state_checks() {
  cat <<SQL
  IF md5(pg_get_functiondef(to_regprocedure('$IDENTITY'))) IS DISTINCT FROM '$2' THEN
    RAISE EXCEPTION '$1: get_supply_request_inventory_identities differs from the reviewed state';
  END IF;
  IF ($TRIGGERS) IS DISTINCT FROM '$3' THEN
    RAISE EXCEPTION '$1: the triggers on vendor_products, catalog_vendor_products or supply_request_items differ from the reviewed state';
  END IF;
SQL
  if [ "$4" = present ]; then
    cat <<SQL
  IF md5(pg_get_functiondef(to_regprocedure('public.tg_guard_requested_vendor_listing()'))) IS DISTINCT FROM '$guard_vendor'
     OR md5(pg_get_functiondef(to_regprocedure('public.tg_guard_requested_catalog_listing()'))) IS DISTINCT FROM '$guard_catalog'
     OR md5(pg_get_functiondef(to_regprocedure('public.tg_lock_requested_listing()'))) IS DISTINCT FROM '$lock_line' THEN
    RAISE EXCEPTION '$1: a guard function differs from the reviewed state';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    WHERE p.oid IN (to_regprocedure('public.tg_guard_requested_vendor_listing()'),
                    to_regprocedure('public.tg_guard_requested_catalog_listing()'),
                    to_regprocedure('public.tg_lock_requested_listing()'))
      AND a.grantee IN (0, 'anon'::regrole, 'authenticated'::regrole)) THEN
    RAISE EXCEPTION '$1: a client role can execute a guard function';
  END IF;
SQL
  else
    cat <<SQL
  IF to_regprocedure('public.tg_guard_requested_vendor_listing()') IS NOT NULL
     OR to_regprocedure('public.tg_guard_requested_catalog_listing()') IS NOT NULL
     OR to_regprocedure('public.tg_lock_requested_listing()') IS NOT NULL THEN
    RAISE EXCEPTION '$1: a guard function exists';
  END IF;
SQL
  fi
  cat <<SQL
  IF NOT has_function_privilege('authenticated', '$IDENTITY', 'EXECUTE')
     OR NOT has_function_privilege('service_role', '$IDENTITY', 'EXECUTE')
     OR has_function_privilege('anon', '$IDENTITY', 'EXECUTE') THEN
    RAISE EXCEPTION '$1: get_supply_request_inventory_identities grants differ from the reviewed state';
  END IF;
SQL
}

order_checks() {
  cat <<SQL
  IF to_regclass('public.inventory_count_line_decisions') IS NULL THEN
    RAISE EXCEPTION '$1: Phase 7G.4 is not applied; release Phase 7G.4 first';
  END IF;
  IF has_table_privilege('anon', 'public.vendor_products', 'TRUNCATE')
     OR has_table_privilege('authenticated', 'public.vendor_products', 'TRUNCATE') THEN
    RAISE EXCEPTION '$1: the client-TRUNCATE security release is not applied; release it first';
  END IF;
SQL
}

{
  cat <<SQL
-- Admin Order Prep listing guard: production PRECHECK. Run BEFORE
-- 20261211120000_admin_order_prep_listing_guard.sql.
--
-- Safe for the Supabase SQL Editor: no psql meta-commands, no transaction control and no writes
-- (one read-only DO block of assertions, then the fingerprint SELECT). Paste the whole file and
-- run it once. psql users:
--   psql "\$DATABASE_URL" -v ON_ERROR_STOP=1 -At -F ' | ' -f supabase/release/admin_order_prep/precheck.sql > admin_order_prep_pre.txt
--
-- Success: the result grid shows the fingerprint rows. Download them as CSV (admin_order_prep_pre.csv).
-- STOP: any error. 'already applied' means the migration ran; run postcheck.sql instead.
--
-- Pins: Phase 7G.4 and the client-TRUNCATE release applied; the guard absent; the reviewed
-- get_supply_request_inventory_identities; exactly the reviewed triggers on vendor_products,
-- catalog_vendor_products and supply_request_items; the identity function's grants.
-- Generated by supabase/tests/support/admin_order_prep_release_generate.sh; do not edit by hand.

DO \$admin_order_prep_precheck\$
BEGIN
  IF to_regprocedure('public.tg_guard_requested_vendor_listing()') IS NOT NULL
     AND md5(pg_get_functiondef(to_regprocedure('$IDENTITY'))) = '$post_identity' THEN
    RAISE EXCEPTION 'precheck: already applied';
  END IF;
$(order_checks precheck)
  IF NOT has_schema_privilege(current_user, 'public', 'CREATE')
     OR NOT pg_has_role(current_user, (SELECT relowner FROM pg_class WHERE oid = 'public.vendor_products'::regclass), 'USAGE')
     OR NOT pg_has_role(current_user, (SELECT relowner FROM pg_class WHERE oid = 'public.catalog_vendor_products'::regclass), 'USAGE')
     OR NOT pg_has_role(current_user, (SELECT relowner FROM pg_class WHERE oid = 'public.supply_request_items'::regclass), 'USAGE') THEN
    RAISE EXCEPTION 'precheck: % cannot create the triggers', current_user;
  END IF;
$(state_checks precheck "$pre_identity" "$pre_triggers" absent)
  IF EXISTS (SELECT 1 FROM public.supply_request_items l
             JOIN public.vendor_products v ON v.id = l.vendor_product_id
             WHERE v.organization_id <> l.organization_id) THEN
    RAISE EXCEPTION 'precheck: a request line references another organization''s listing';
  END IF;
END
\$admin_order_prep_precheck\$;

$fingerprint
SQL
} > "$out/precheck.sql"

{
  cat <<SQL
-- Admin Order Prep listing guard: production POSTCHECK. Run AFTER
-- 20261211120000_admin_order_prep_listing_guard.sql.
--
-- Read-only and safe for the Supabase SQL Editor (one DO block of assertions, then the
-- fingerprint SELECT). psql users:
--   psql "\$DATABASE_URL" -v ON_ERROR_STOP=1 -At -F ' | ' -f supabase/release/admin_order_prep/postcheck.sql > admin_order_prep_post.txt
--
-- Success: the fingerprint rows. Download them as CSV (admin_order_prep_post.csv) and compare
-- with admin_order_prep_pre.csv (README, "Expected differences").
-- STOP: any error.
-- Generated by supabase/tests/support/admin_order_prep_release_generate.sh; do not edit by hand.

DO \$admin_order_prep_postcheck\$
BEGIN
$(order_checks postcheck)
$(state_checks postcheck "$post_identity" "$post_triggers" present)
END
\$admin_order_prep_postcheck\$;

$fingerprint
SQL
} > "$out/postcheck.sql"

{
  cat <<SQL
-- Admin Order Prep listing guard: ROLLBACK. Removes the guard and the lock triggers and restores
-- the previous get_supply_request_inventory_identities (owners only see archived items).
-- RE-OPENS the finding: an owner or admin can again rewrite a requested listing's SKU.
--
-- One transaction. It refuses unless the database is exactly in the postcheck state (or already
-- rolled back, when it changes nothing), and checks the precheck state before COMMIT. Writes no
-- row. Afterwards precheck.sql must pass. Safe for the SQL Editor and psql.
-- Generated by supabase/tests/support/admin_order_prep_release_generate.sh; do not edit by hand.
BEGIN;

DO \$admin_order_prep_rollback_preflight\$
BEGIN
  IF to_regprocedure('public.tg_guard_requested_vendor_listing()') IS NULL
     AND md5(pg_get_functiondef(to_regprocedure('$IDENTITY'))) = '$pre_identity' THEN
    RAISE NOTICE 'rollback: already rolled back; nothing to change';
    RETURN;
  END IF;
$(state_checks rollback "$post_identity" "$post_triggers" present)
END
\$admin_order_prep_rollback_preflight\$;

DROP TRIGGER IF EXISTS vendor_products_guard_requested_listing ON public.vendor_products;
DROP TRIGGER IF EXISTS catalog_vendor_products_guard_requested_listing ON public.catalog_vendor_products;
DROP TRIGGER IF EXISTS supply_request_items_lock_requested_listing ON public.supply_request_items;
DROP FUNCTION IF EXISTS public.tg_guard_requested_vendor_listing();
DROP FUNCTION IF EXISTS public.tg_guard_requested_catalog_listing();
DROP FUNCTION IF EXISTS public.tg_lock_requested_listing();

$old_definition;

DO \$admin_order_prep_rollback_check\$
BEGIN
$(state_checks rollback "$pre_identity" "$pre_triggers" absent)
END
\$admin_order_prep_rollback_check\$;

COMMIT;
SQL
} > "$out/rollback.sql"
echo "generated precheck.sql, postcheck.sql and rollback.sql in $out"
