#!/usr/bin/env bash
# Admin Order Prep listing-guard release check, run as the production sequence on a disposable
# Postgres behind a real PostgREST. Never reads .env files or talks to a hosted project.
#
#   1. Static: the migration and every release file pass through the SQL Editor's "Run and
#      enable RLS" rewrite unchanged; nothing follows COMMIT; the migration writes no row.
#   2. Boot Postgres and PostgREST; apply every migration before the guard; commit the fixture.
#   3. Findings reproduced (PostgREST, real handler): a staff request is submitted and approved;
#      an admin rewrites the requested listing SKU and the approved request shows it as
#      verified; the admin cannot read the request's archived inventory item. The SQL behavior
#      suite fails on this schema.
#   4. Release: precheck (passes; postcheck refuses); an induced failure before COMMIT changes
#      nothing; the migration twice (idempotent); postcheck. Pre and post differ only in the
#      documented rows; every row hash is identical. The client-TRUNCATE postcheck still passes.
#   5. Behavior: the SQL suite passes; the PostgREST integration (every rewrite refused, the
#      approved request keeps its SKU and order list through ordering and receiving, archived
#      identity for owner and admin only); two-session races in READ COMMITTED and REPEATABLE READ.
#   6. Rollback: rollback.sql twice; precheck passes and equals the pre fingerprint exactly; the
#      generator, run on that state, reproduces precheck.sql, postcheck.sql and rollback.sql
#      byte for byte; postcheck passes again.
#
# Requires Docker, node, python3, public.ecr.aws/supabase/postgres:17.6.1.167 and
# public.ecr.aws/supabase/postgrest:v14.15.
# Usage: supabase/tests/admin_order_prep_release_check.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
db_container="medspend_aop_release_db_$$"
rest_container="medspend_aop_release_rest_$$"
port="${MEDSPEND_AOP_RELEASE_DB_PORT:-55745}"
rest_port="${MEDSPEND_AOP_RELEASE_REST_PORT:-55746}"
jwt_secret="local-test-only-jwt-secret-not-used-anywhere-else"
work="$(mktemp -d)"
export PGPASSWORD=postgres PGHOST=127.0.0.1 PGPORT="$port" PGOPTIONS="-c client_min_messages=warning"
migration="20261211120000_admin_order_prep_listing_guard.sql"
rewrite="$root/supabase/tests/support/studio_sql_editor_rewrite.mjs"
generate="$root/supabase/tests/support/admin_order_prep_release_generate.sh"
release="$root/supabase/release/admin_order_prep"
suite="$root/supabase/tests/admin_order_prep_listing_guard_behavior.sql"
staff='a0a10000-0000-4000-8000-000000000003'
org='a0a10000-0000-4000-8000-000000000101'
vp='a0a10000-0000-4000-8000-000000000421'

cleanup() { docker rm -f "$rest_container" "$db_container" >/dev/null 2>&1 || true; rm -rf "$work"; }
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# 1. Static checks.
cd "$root"
for file in "supabase/migrations/$migration" "$release"/*.sql; do
  [ -z "$(node "$rewrite" "$file" --tables)" ] || fail "the SQL Editor would append RLS statements to $file"
  cmp -s "$file" <(node "$rewrite" "$file") || fail "the SQL Editor would rewrite $file"
done
for file in "supabase/migrations/$migration" "$release/rollback.sql"; do
  python3 - "$file" <<'PY' || fail "statements follow the final COMMIT in $file"
import re, sys
text = open(sys.argv[1]).read()
tail = text[text.rindex("\nCOMMIT;") + len("\nCOMMIT;"):]
sys.exit(0 if re.sub(r"--[^\n]*", "", tail).strip() == "" else 1)
PY
done
python3 - "supabase/migrations/$migration" <<'PY' || fail "the migration contains a data-changing statement"
import re, sys
sql = re.sub(r"--[^\n]*", "", open(sys.argv[1]).read())
sql = re.sub(r"(\$[a-z_]*\$)[\s\S]*?\1", "", sql)
statements = [s.strip() for s in sql.split(";") if s.strip()]
allowed = re.compile(r"^(BEGIN|COMMIT|DO|CREATE OR REPLACE FUNCTION|REVOKE ALL ON FUNCTION|DROP TRIGGER IF EXISTS|CREATE TRIGGER)\b")
sys.exit(1 if [s for s in statements if not allowed.match(s)] else 0)
PY
grep -qi "create[[:space:]]\+temp" "supabase/migrations/$migration" && fail "the migration creates temp tables"
echo "ok - static: SQL Editor sends every file unchanged; nothing follows COMMIT; no data-changing statement"

# 2. Boot, migrate up to the guard, fixture, PostgREST.
docker run -d --log-opt max-size=10m --log-opt max-file=1 --name "$db_container" -e POSTGRES_PASSWORD=postgres \
  -p "127.0.0.1:$port:5432" -p "127.0.0.1:$rest_port:3000" public.ecr.aws/supabase/postgres:17.6.1.167 >/dev/null
for _ in $(seq 1 60); do
  if psql -U supabase_admin -d postgres -Atc "select 1 from pg_roles where rolname = 'authenticator'" 2>/dev/null | grep -q 1; then break; fi
  sleep 2
done
sleep 5
psql -q -v ON_ERROR_STOP=1 -U supabase_admin -d postgres -f supabase/tests/integration/local_stack_setup.sql >/dev/null
for file in supabase/migrations/*.sql; do
  [[ "$(basename "$file")" < "$migration" ]] || continue
  psql -q -v ON_ERROR_STOP=1 -U postgres -d postgres -f "$file" >/dev/null
done
psql -q -v ON_ERROR_STOP=1 -U postgres -d postgres -f supabase/tests/integration/admin_order_prep_fixture.sql >/dev/null
docker run -d --log-opt max-size=10m --log-opt max-file=1 --name "$rest_container" --network "container:$db_container" \
  -e PGRST_DB_URI="postgres://authenticator:local-test-only@127.0.0.1:5432/postgres" \
  -e PGRST_DB_SCHEMAS=public -e PGRST_DB_ANON_ROLE=anon \
  -e PGRST_JWT_SECRET="$jwt_secret" -e PGRST_SERVER_PORT=3000 \
  public.ecr.aws/supabase/postgrest:v14.15 >/dev/null
for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:$rest_port/" >/dev/null 2>&1; then break; fi
  sleep 1
done
reload_schema() { psql -X -q -U postgres -d postgres -c "NOTIFY pgrst, 'reload schema'" >/dev/null; sleep 2; }

editor() { psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -At -F ' | ' -c "$(node "$rewrite" "$1")"; }
readonly_editor() { PGOPTIONS="$PGOPTIONS -c default_transaction_read_only=on" editor "$@"; }
fingerprint() { readonly_editor "$release/fingerprint.sql"; }
expect_failure() { # <label> <expected message> <command...>
  local label="$1" expected="$2"; shift 2
  if out="$("$@" 2>&1)"; then fail "$label unexpectedly succeeded"; fi
  echo "$out" | grep -qF "$expected" || fail "$label: unexpected error: $out"
  echo "ok - $label refused: $expected"
}
itest() { # <phase>
  MEDSPEND_ITEST_REST_URL="http://127.0.0.1:$rest_port" MEDSPEND_ITEST_JWT_SECRET="$jwt_secret" \
    MEDSPEND_AOP_PHASE="$1" node --test tests/admin-order-prep-integration.test.ts > "$work/itest_$1.txt" 2>&1 \
    || { cat "$work/itest_$1.txt" >&2; fail "integration ($1)"; }
  grep -q '^ℹ fail 0' "$work/itest_$1.txt" || { cat "$work/itest_$1.txt" >&2; fail "integration ($1)"; }
  echo "ok - integration ($1): $(grep -c '^✔' "$work/itest_$1.txt") passed"
}

# 3. The findings, reproduced before the guard.
itest pre
psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -f "$suite" > "$work/suite_pre.txt" 2>&1 \
  && fail "the SQL behavior suite passed without the guard"
grep -q "admin rewrote a requested listing SKU" "$work/suite_pre.txt" || fail "the SQL suite failed for another reason: $(cat "$work/suite_pre.txt")"
echo "ok - the SQL behavior suite fails without the guard (admin rewrote a requested listing SKU)"

# 4. Release.
readonly_editor "$release/precheck.sql" > "$work/pre.txt"
cmp -s "$work/pre.txt" <(fingerprint) || fail "precheck output is not exactly the fingerprint"
grep -qx 'integrity | organization listings requested | 1' "$work/pre.txt" || fail "fixture not requested"
expect_failure "postcheck before the migration" "postcheck: get_supply_request_inventory_identities differs" readonly_editor "$release/postcheck.sql"
editor "$release/rollback.sql" > /dev/null || fail "rollback before the migration"
fingerprint | cmp -s - "$work/pre.txt" || fail "rollback before the migration changed something"
python3 - "supabase/migrations/$migration" "$work/broken.sql" <<'PY'
import sys
text = open(sys.argv[1]).read()
i = text.rindex("\nCOMMIT;")
open(sys.argv[2], "w").write(text[:i] + "\nDO $x$ BEGIN RAISE EXCEPTION 'induced failure'; END $x$;" + text[i:])
PY
expect_failure "induced failure before COMMIT" "induced failure" editor "$work/broken.sql"
fingerprint | cmp -s - "$work/pre.txt" || fail "the failed migration left a change behind"
editor "supabase/migrations/$migration" > /dev/null || fail "migration"
editor "supabase/migrations/$migration" > /dev/null || fail "migration, second run"
expect_failure "precheck after the migration" "precheck: already applied" readonly_editor "$release/precheck.sql"
readonly_editor "$release/postcheck.sql" > "$work/post.txt" || fail "postcheck"
cmp -s "$work/post.txt" <(fingerprint) || fail "postcheck output is not exactly the fingerprint"
readonly_editor supabase/release/security_client_truncate/postcheck.sql > /dev/null || fail "client-TRUNCATE postcheck after the guard"
python3 - "$work/pre.txt" "$work/post.txt" <<'PY' || fail "pre and post differ outside the documented rows"
import sys
pre = set(open(sys.argv[1]).read().splitlines())
post = set(open(sys.argv[2]).read().splitlines())
changed = sorted({line.split(" | ")[0] + " | " + line.split(" | ")[1] for line in pre ^ post})
expected = sorted([
    "function | public.get_supply_request_inventory_identities(uuid, uuid[])",
    "function | public.tg_guard_requested_catalog_listing()",
    "function | public.tg_guard_requested_vendor_listing()",
    "function | public.tg_lock_requested_listing()",
    "trigger | catalog_vendor_products.catalog_vendor_products_guard_requested_listing",
    "trigger | supply_request_items.supply_request_items_lock_requested_listing",
    "trigger | vendor_products.vendor_products_guard_requested_listing",
])
if changed != expected:
    print("\n".join(changed), file=sys.stderr)
    sys.exit(1)
PY
echo "ok - release: precheck, induced failure (no change), migration twice, postcheck; pre/post differ only in the 4 function and 3 trigger rows; every row hash identical; client-TRUNCATE postcheck passes"

# 5. Behavior with the guard.
reload_schema
out="$(psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -At -f "$suite")" || fail "SQL behavior suite"
echo "$out" | grep -qx '9|0' || fail "SQL behavior suite: $out"
echo "ok - SQL behavior suite: 9 checks pass"
itest post

# Races. A committed second request line on a fresh listing, against a concurrent SKU change.
psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c "
  INSERT INTO public.vendor_products (id, organization_id, vendor_id, product_id, vendor_sku, active)
  VALUES ('a0a10000-0000-4000-8000-000000000422', '$org', 'a0a10000-0000-4000-8000-000000000401',
          'a0a10000-0000-4000-8000-000000000411', 'RACE-1', true),
         ('a0a10000-0000-4000-8000-000000000423', '$org', 'a0a10000-0000-4000-8000-000000000401',
          'a0a10000-0000-4000-8000-000000000411', 'RACE-2', true)" >/dev/null
request_id="$(psql -X -At -U postgres -d postgres -c "SELECT id FROM public.supply_requests WHERE organization_id = '$org' LIMIT 1")"
line_sql() { # <line id suffix> <listing id>
  echo "INSERT INTO public.supply_request_items (id, organization_id, supply_request_id, product_id, vendor_product_id, quantity)
        VALUES ('a0a10000-0000-4000-8000-00000000$1', '$org', '$request_id', 'a0a10000-0000-4000-8000-000000000411', '$2', 1)"
}
race() { # <isolation> <listing> <line suffix> <new sku>: line first (held 3 s), then the SKU change
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c "BEGIN" -c "$(line_sql "$3" "$2")" -c "SELECT pg_sleep(3)" -c "COMMIT" >/dev/null &
  local line_pid=$!
  sleep 1
  local result
  result="$(psql -X -q -U postgres -d postgres -c "BEGIN ISOLATION LEVEL $1" \
    -c "UPDATE public.vendor_products SET vendor_sku = '$4' WHERE id = '$2'" -c "COMMIT" 2>&1 | grep -m1 ERROR || echo committed)"
  wait "$line_pid"
  echo "$result"
}
result="$(race "READ COMMITTED" a0a10000-0000-4000-8000-000000000422 0901 RACE-1X)"
echo "$result" | grep -q "its SKU cannot change" || fail "READ COMMITTED race: $result"
result="$(race "REPEATABLE READ" a0a10000-0000-4000-8000-000000000423 0902 RACE-2X)"
echo "$result" | grep -q "in a READ COMMITTED transaction" || fail "REPEATABLE READ race: $result"
[ "$(psql -X -At -U postgres -d postgres -c "SELECT string_agg(vendor_sku, ',' ORDER BY vendor_sku) FROM public.vendor_products WHERE id IN ('a0a10000-0000-4000-8000-000000000422', 'a0a10000-0000-4000-8000-000000000423')")" = "RACE-1,RACE-2" ] \
  || fail "a raced SKU change committed"
# SKU change first (held 3 s), then the line: the line waits and references the committed SKU.
psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c "
  INSERT INTO public.vendor_products (id, organization_id, vendor_id, product_id, vendor_sku, active)
  VALUES ('a0a10000-0000-4000-8000-000000000424', '$org', 'a0a10000-0000-4000-8000-000000000401',
          'a0a10000-0000-4000-8000-000000000411', 'RACE-3', true)" >/dev/null
psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c "BEGIN" \
  -c "UPDATE public.vendor_products SET vendor_sku = 'RACE-3X' WHERE id = 'a0a10000-0000-4000-8000-000000000424'" \
  -c "SELECT pg_sleep(3)" -c "COMMIT" >/dev/null &
update_pid=$!
sleep 1
start=$(date +%s)
psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c "$(line_sql 0903 a0a10000-0000-4000-8000-000000000424)" >/dev/null || fail "line after a committed SKU change"
waited=$(( $(date +%s) - start ))
wait "$update_pid"
[ "$waited" -ge 1 ] || fail "the line did not wait for the concurrent SKU change"
# A listing update that changes no guarded column (invoice posting: package, active) never waits
# for a request line still being written.
psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c "BEGIN" -c "$(line_sql 0904 a0a10000-0000-4000-8000-000000000424)" \
  -c "SELECT pg_sleep(3)" -c "COMMIT" >/dev/null &
line_pid=$!
sleep 1
start=$(date +%s)
psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c "UPDATE public.vendor_products SET package_size = '12/pk', active = true WHERE id = 'a0a10000-0000-4000-8000-000000000424'" >/dev/null \
  || fail "invoice-style listing update"
[ $(( $(date +%s) - start )) -lt 1 ] || fail "an invoice-style listing update waited for a request line"
wait "$line_pid"
expect_failure "SKU change once the line exists" "its SKU cannot change" \
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c "UPDATE public.vendor_products SET vendor_sku = 'RACE-3Y' WHERE id = 'a0a10000-0000-4000-8000-000000000424'"
echo "ok - races: line first then SKU change refused (READ COMMITTED and REPEATABLE READ); SKU change first then the line waits and references the committed SKU; an invoice-style update never waits for a line"
psql -X -q -U postgres -d postgres -c "DELETE FROM public.supply_request_items WHERE id::text LIKE 'a0a10000-0000-4000-8000-0000000009%'" >/dev/null
psql -X -q -U postgres -d postgres -c "DELETE FROM public.vendor_products WHERE id IN ('a0a10000-0000-4000-8000-000000000422', 'a0a10000-0000-4000-8000-000000000423', 'a0a10000-0000-4000-8000-000000000424')" >/dev/null

# 6. Rollback, then the generator reproduces the release files from the rolled-back state.
readonly_editor "$release/fingerprint.sql" > "$work/after_behavior.txt"
editor "$release/rollback.sql" > /dev/null || fail "rollback"
editor "$release/rollback.sql" > /dev/null || fail "rollback, second run"
readonly_editor "$release/precheck.sql" > "$work/rolled_back.txt" || fail "precheck after rollback"
python3 - "$work/pre.txt" "$work/rolled_back.txt" <<'PY' || fail "rollback did not restore the precheck state"
import sys
keep = lambda path: [l for l in open(path).read().splitlines() if not l.startswith(("rows |", "integrity |"))]
sys.exit(0 if keep(sys.argv[1]) == keep(sys.argv[2]) else 1)
PY
"$generate" "$port" "$work" > /dev/null
for name in precheck.sql postcheck.sql rollback.sql; do
  cmp -s "$work/$name" "$release/$name" || fail "the generator does not reproduce $name"
done
readonly_editor "$release/postcheck.sql" > /dev/null || fail "postcheck after the generator re-applied the migration"
echo "ok - rollback twice restores the precheck state (definitions, grants, policies); the generator reproduces precheck.sql, postcheck.sql and rollback.sql; postcheck passes again"
echo "PASS - Admin Order Prep listing guard release check"
