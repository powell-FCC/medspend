#!/usr/bin/env bash
# Phase 7F.1B benchmark. Owner offer reads with 10k, 100k and 1M offers (one product listed
# by 1 and by 10 vendors, with 1 and with 50 observations each), and request submit/edit
# before and after the migration. Boots its own disposable Postgres. Never reads .env files
# or talks to a hosted project.
#
# Requires Docker and public.ecr.aws/supabase/postgres:17.6.1.167.
# Usage: supabase/tests/phase7f1b_benchmark.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
container="medspend_7f1b_bench_$$"
export PGPASSWORD=postgres PGHOST=127.0.0.1 PGPORT="${MEDSPEND_7F1B_BENCH_PORT:-55955}" PGOPTIONS="-c client_min_messages=warning"
migration="20261201120000_phase7f1b_vendor_offers_request_intent.sql"
trap 'docker rm -f "$container" >/dev/null 2>&1 || true' EXIT
cd "$root"

docker run -d --log-opt max-size=10m --log-opt max-file=1 --name "$container" -e POSTGRES_PASSWORD=postgres \
  -p "127.0.0.1:$PGPORT:5432" public.ecr.aws/supabase/postgres:17.6.1.167 >/dev/null
for _ in $(seq 1 60); do
  if psql -U supabase_admin -d postgres -Atc "select 1 from pg_roles where rolname = 'authenticator'" 2>/dev/null | grep -q 1; then break; fi
  sleep 2
done
sleep 5
run() { psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -At "$@"; }
psql -q -v ON_ERROR_STOP=1 -U supabase_admin -d postgres -f supabase/tests/integration/local_stack_setup.sql >/dev/null
for file in supabase/migrations/*.sql; do
  [[ "$(basename "$file")" < "$migration" ]] || continue
  run -f "$file" >/dev/null
done

# Fixture: organization A with 10 linked catalog vendors. Each lists 1,000 products; product
# 1 is the 10-vendor product and product 2 is listed by one vendor only.
run >/dev/null <<'SQL'
CREATE FUNCTION public.bid(_kind int, _n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
$$ SELECT (lpad(to_hex(_kind), 8, '0') || '-0000-4000-8000-' || lpad(_n::text, 12, '0'))::uuid $$;
INSERT INTO auth.users (id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
SELECT bid(1, n), 'authenticated', 'authenticated', 'bench' || n || '@example.invalid', '', now(), '{}', '{}', now(), now() FROM generate_series(1, 2) n;
INSERT INTO organizations (id, name, created_by) VALUES (bid(2, 1), 'Bench A', bid(1, 1));
INSERT INTO organization_memberships (organization_id, user_id, role, active) VALUES (bid(2, 1), bid(1, 1), 'owner', true), (bid(2, 1), bid(1, 2), 'staff', true);
INSERT INTO teams (id, organization_id, name, active) VALUES (bid(3, 1), bid(2, 1), 'T', true);
INSERT INTO locations (id, organization_id, name, active) VALUES (bid(4, 1), bid(2, 1), 'L', true);
INSERT INTO catalog_vendors (id, name, normalized_name, active) SELECT bid(5, n), 'Bench Vendor ' || n, 'x', true FROM generate_series(1, 10) n;
INSERT INTO vendors (id, organization_id, name, active, catalog_vendor_id) SELECT bid(6, n), bid(2, 1), 'Vendor ' || n, true, bid(5, n) FROM generate_series(1, 10) n;
INSERT INTO catalog_products (id, name, normalized_name, active, verification_status)
SELECT bid(7, n), 'Bench Product ' || n, 'x', true, 'verified' FROM generate_series(1, 10000) n;
INSERT INTO catalog_vendor_products (id, catalog_product_id, catalog_vendor_id, vendor_sku, normalized_vendor_sku, package_status, active, verification_status)
SELECT bid(8, n), CASE WHEN n % 1000 = 1 THEN bid(7, 1) ELSE bid(7, n) END, bid(5, 1 + (n - 1) / 1000), 'V' || n, 'x', 'unknown', true, 'verified'
FROM generate_series(1, 10000) n;
INSERT INTO catalog_concepts (id, name) VALUES (bid(9, 1), 'Bench Concept');
INSERT INTO catalog_product_concepts (catalog_product_id, concept_id, assignment_source) SELECT bid(7, n), bid(9, 1), 'manual' FROM generate_series(2, 500) n;
SET client_min_messages = error;
ANALYZE;

-- Times 300 runs (after 20 warm-up runs) of a statement as one signed-in user.
CREATE FUNCTION public.bench(_label text, _user uuid, _sql text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE _t timestamptz; _ms numeric[] := '{}'; _out text;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', _user::text, true);
  FOR i IN 1..320 LOOP
    _t := clock_timestamp();
    EXECUTE _sql;
    IF i > 20 THEN _ms := _ms || (extract(epoch FROM clock_timestamp() - _t) * 1000)::numeric; END IF;
  END LOOP;
  SELECT format('%s | p50 %s ms | p95 %s ms', _label,
    round(percentile_cont(0.5) WITHIN GROUP (ORDER BY v)::numeric, 2), round(percentile_cont(0.95) WITHIN GROUP (ORDER BY v)::numeric, 2))
  INTO _out FROM unnest(_ms) v;
  RETURN _out;
END $$;
SQL

submit() { # label, line JSON
  run -c "BEGIN" -c "SET LOCAL client_min_messages = warning" -c "SELECT public.bench('$1', bid(1, 2), \$q\$SELECT public.submit_supply_request(bid(2, 1), 'reorder', bid(3, 1), bid(4, 1), NULL, (SELECT jsonb_agg($2) FROM generate_series(1, 10)))\$q\$)" -c "ROLLBACK"
}
edit() { # label, line JSON
  run -c "BEGIN" \
    -c "SELECT set_config('request.jwt.claim.sub', bid(1, 2)::text, true)" \
    -c "SELECT set_config('bench.request', public.submit_supply_request(bid(2, 1), 'reorder', bid(3, 1), bid(4, 1), NULL, (SELECT jsonb_agg($2) FROM generate_series(1, 10)))::text, true)" \
    -c "SELECT public.bench('$1', bid(1, 2), \$q\$SELECT public.update_submitted_supply_request(bid(2, 1), current_setting('bench.request')::uuid, 'reorder', bid(3, 1), bid(4, 1), NULL, (SELECT jsonb_agg($2) FROM generate_series(1, 10)))\$q\$)" \
    -c "ROLLBACK" | grep 'p50'
}
legacy="jsonb_build_object('catalogVendorProductId', bid(8, 5), 'quantity', 1)"
echo "== 10-line requests, 7F.1A schema"
submit "submit legacy listing lines" "$legacy"
edit "edit legacy listing lines" "$legacy"
run -f "supabase/migrations/$migration" >/dev/null
echo "== 10-line requests, 7F.1B schema"
submit "submit legacy listing lines" "$legacy"
edit "edit legacy listing lines" "$legacy"
vary="jsonb_build_object('substitutionPolicy', 'vendor_may_vary', 'catalogProductId', bid(7, 1), 'quantity', 1)"
alternatives="jsonb_build_object('substitutionPolicy', 'approved_alternatives', 'catalogProductId', bid(7, 5), 'catalogConceptId', bid(9, 1), 'requiredCertificationCodes', jsonb_build_array('nsf_certified_for_sport'), 'quantity', 1)"
concept="jsonb_build_object('substitutionPolicy', 'concept_only', 'catalogConceptId', bid(9, 1), 'quantity', 1)"
submit "submit vendor_may_vary lines" "$vary"
submit "submit approved_alternatives lines" "$alternatives"
submit "submit concept_only lines (500-product concept)" "$concept"
edit "edit concept_only lines" "$concept"

# Offers: the 10-vendor product has 50 observations per listing at every size; product 2 has
# one; the rest is spread over the other listings, with the sources split across crawls.
run >/dev/null <<'SQL'
INSERT INTO vendor_offer_sources (id, organization_id, source_type, source_name, observed_at, source_key)
SELECT bid(10, n), bid(2, 1), 'other', 'Crawl ' || n, now() - n * interval '1 day', 'bench-' || n FROM generate_series(1, 200) n;
INSERT INTO vendor_offers (organization_id, source_id, vendor_id, catalog_vendor_product_id, offer_type, price, currency, observed_at, observation_key)
SELECT bid(2, 1), bid(10, o), bid(6, 1 + (l - 1) / 1000), bid(8, l), 'account', 10 + o, 'USD', now() - o * interval '1 day', 'hot-' || o
FROM generate_series(1, 9001, 1000) l, generate_series(1, 50) o;
INSERT INTO vendor_offers (organization_id, source_id, vendor_id, catalog_vendor_product_id, offer_type, price, currency, observed_at, observation_key)
VALUES (bid(2, 1), bid(10, 1), bid(6, 1), bid(8, 2), 'account', 10, 'USD', now() - interval '1 day', 'one');
SQL
from=1
for size in 10000 100000 1000000; do
  run >/dev/null -c "INSERT INTO vendor_offers (organization_id, source_id, vendor_id, catalog_vendor_product_id, offer_type, price, currency, observed_at, observation_key)
    SELECT bid(2, 1), bid(10, 1 + n % 200), bid(6, 1 + (l - 1) / 1000), bid(8, l), (ARRAY['account', 'retail', 'wholesale'])[1 + n % 3], 1 + n % 90, 'USD', now() - (1 + n % 200) * interval '1 day', 'bulk-' || n
    FROM (SELECT n, 10 + (n % 990) + 1000 * ((n / 990) % 10) AS l FROM generate_series($from, $size - 501) n) spread" -c "ANALYZE vendor_offers, vendor_offer_sources"
  from=$((size - 500))
  echo "== owner reads, $(run -c 'select count(*) from vendor_offers') offers"
  run -c "SELECT public.bench('list: 1 vendor, 1 offer', bid(1, 1), 'SELECT public.list_vendor_offers(bid(2, 1), NULL, bid(7, 2))')"
  run -c "SELECT public.bench('list: ordinary product', bid(1, 1), 'SELECT public.list_vendor_offers(bid(2, 1), NULL, bid(7, 500))')"
  run -c "SELECT public.bench('list: 10 vendors (500 observations read)', bid(1, 1), 'SELECT public.list_vendor_offers(bid(2, 1), NULL, bid(7, 1))')"
  run -c "SELECT public.bench('list: 10 vendors with history', bid(1, 1), 'SELECT public.list_vendor_offers(bid(2, 1), NULL, bid(7, 1), NULL, true, 500, 0)')"
  run -c "SELECT public.bench('read model: 10 vendors', bid(1, 1), 'SELECT public.get_product_offer_context(bid(2, 1), NULL, bid(7, 1))')"
done
echo "10-vendor product: $(run -c "SELECT set_config('request.jwt.claim.sub', bid(1, 1)::text, false)" -c "SELECT (r->>'totalCount') || ' current offers' FROM public.list_vendor_offers(bid(2, 1), NULL, bid(7, 1)) r" | tail -1)"
