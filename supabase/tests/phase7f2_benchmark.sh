#!/usr/bin/env bash
# Phase 7F.2 benchmark. Requester search (concept, exact, typo, SKU, certification filter,
# grouped multi-vendor products), the concept drill-in, the line resolver, and 10-line request
# submits for every substitution policy, at four catalog sizes:
#   * 9,059 listings: the real Henry Schein v28 catalog (untracked dry-run artifacts) plus a
#     second linked vendor re-listing 2,000 of its products (multi-vendor groups);
#   * ~25k and ~100k: synthetic listings of three catalog vendors added; one of them is linked
#     to the organization, so a third of the growth is in scope;
#   * "Medco scale" (~250k): a further 150k synthetic listings from one LINKED vendor, half of
#     them re-listing products already sold by another vendor. No Medco catalog exists in this
#     repository; this tier is an assumed stress size, not a measured catalog.
# Concepts, synonyms and certifications are benchmark fixtures assigned by name pattern here,
# in setup SQL only (the product never infers concepts from names). Each tier also checks that
# no exact product appears twice and that no row carries a price-like column.
#
# Boots its own disposable Postgres. Never reads .env files or talks to a hosted project.
# Requires Docker and public.ecr.aws/supabase/postgres:17.6.1.167.
# Usage: supabase/tests/phase7f2_benchmark.sh <outputs/catalog/henry-schein/v28 directory>
set -euo pipefail

artifacts="${1:?usage: $0 <outputs/catalog/henry-schein/v28 directory>}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
container="${MEDSPEND_7F2_BENCH_CONTAINER:-medspend_7f2_bench_$$}"
port="${MEDSPEND_7F2_BENCH_PORT:-55965}"
runs="${MEDSPEND_7F2_BENCH_RUNS:-5}"
work="$(mktemp -d)"
export PGPASSWORD=postgres PGHOST=127.0.0.1 PGPORT="$port" PGOPTIONS="-c client_min_messages=warning"
migration="20261204180000_phase7f2_requester_discovery.sql"
# MEDSPEND_7F2_BENCH_KEEP=1 keeps the container for profiling; MEDSPEND_7F2_BENCH_STOP_AFTER=25k|100k
# stops after that tier.
keep="${MEDSPEND_7F2_BENCH_KEEP:-}"
stop_after="${MEDSPEND_7F2_BENCH_STOP_AFTER:-}"
cleanup() { [ -n "$keep" ] || docker rm -f "$container" >/dev/null 2>&1 || true; rm -rf "$work"; }
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
cd "$root"

docker run -d --log-opt max-size=10m --log-opt max-file=1 --name "$container" -e POSTGRES_PASSWORD=postgres \
  -p "127.0.0.1:$port:5432" public.ecr.aws/supabase/postgres:17.6.1.167 >/dev/null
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
python3 supabase/tests/support/phase7f1a_henry_schein_fixture.py "$artifacts" > "$work/hs.sql"
run -f "$work/hs.sql" >/dev/null
run -f "supabase/migrations/$migration" >/dev/null

# Organization A (linked to Henry Schein, the second vendor and later Distributor North and the
# Medco-scale vendor), its staff member, a team and a location.
run >/dev/null <<'SQL'
CREATE FUNCTION public.bid(_kind int, _n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
$$ SELECT (lpad(to_hex(_kind), 8, '0') || '-0000-4000-8000-' || lpad(_n::text, 12, '0'))::uuid $$;
INSERT INTO auth.users (id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
SELECT bid(1, n), 'authenticated', 'authenticated', 'bench7f2-' || n || '@example.invalid', '', now(), '{}', '{}', now(), now() FROM generate_series(1, 2) n;
INSERT INTO organizations (id, name, created_by) VALUES (bid(2, 1), 'Bench A', bid(1, 1));
INSERT INTO organization_memberships (organization_id, user_id, role, active) VALUES (bid(2, 1), bid(1, 1), 'owner', true), (bid(2, 1), bid(1, 2), 'staff', true);
INSERT INTO teams (id, organization_id, name, active) VALUES (bid(3, 1), bid(2, 1), 'T', true);
INSERT INTO locations (id, organization_id, name, active) VALUES (bid(4, 1), bid(2, 1), 'L', true);
INSERT INTO vendors (organization_id, name, active, catalog_vendor_id)
SELECT bid(2, 1), 'Henry Schein', true, id FROM catalog_vendors WHERE normalized_name = 'henry schein';
-- Second linked vendor re-listing 2,000 Henry Schein products (one exact product, two vendors).
INSERT INTO catalog_vendors (id, name, normalized_name, active) VALUES (bid(5, 1), 'Bench Second Vendor', 'bench second vendor', true);
INSERT INTO vendors (organization_id, name, active, catalog_vendor_id) VALUES (bid(2, 1), 'Second Vendor', true, bid(5, 1));
INSERT INTO catalog_vendor_products (id, catalog_product_id, catalog_vendor_id, vendor_sku, normalized_vendor_sku,
  package_quantity, package_unit, package_status, active, discontinued, verification_status)
SELECT bid(6, n), listing.catalog_product_id, bid(5, 1), 'SV-' || lpad(n::text, 6, '0'), 'x',
  (ARRAY[1, 12])[1 + n % 2], (ARRAY['each', 'box'])[1 + n % 2], 'verified', true, false, 'verified'
FROM (SELECT catalog_product_id, (row_number() OVER (ORDER BY id))::integer AS n FROM catalog_vendor_products WHERE active LIMIT 2000) listing;
-- Benchmark-only concepts and synonyms.
INSERT INTO catalog_concepts (id, name) VALUES
  (bid(9, 1), 'Athletic Tape'), (bid(9, 2), 'Exam Gloves'), (bid(9, 3), 'Gauze Sponges'),
  (bid(9, 4), 'Cold Pack'), (bid(9, 5), 'Elastic Bandage'), (bid(9, 6), 'Creatine Monohydrate');
INSERT INTO catalog_concept_synonyms (concept_id, synonym) VALUES
  (bid(9, 1), 'zinc oxide tape'), (bid(9, 2), 'nitrile gloves'), (bid(9, 3), 'gauze pads'),
  (bid(9, 4), 'instant ice'), (bid(9, 5), 'ace wrap'), (bid(9, 6), 'creatine powder');
CREATE TABLE bench_concept_pattern (concept_id uuid, pattern text);
INSERT INTO bench_concept_pattern VALUES
  (bid(9, 1), '%tape%'), (bid(9, 2), '%glove%'), (bid(9, 3), '%gauze%'), (bid(9, 4), '%cold pack%'),
  (bid(9, 4), '%ice bag%'), (bid(9, 5), '%elastic bandage%'), (bid(9, 6), '%creatine%');
-- Assigns concepts and the NSF certification to every product (old and new) by pattern.
CREATE FUNCTION bench_assign() RETURNS void LANGUAGE sql AS $$
  INSERT INTO catalog_product_concepts (catalog_product_id, concept_id, assignment_source)
  SELECT product.id, pattern.concept_id, 'manual'
  FROM catalog_products product JOIN bench_concept_pattern pattern ON lower(product.name) LIKE pattern.pattern
  ON CONFLICT DO NOTHING;
  INSERT INTO catalog_product_certifications (catalog_product_id, certification_code, evidence_reference, verified_at)
  SELECT link.catalog_product_id, 'nsf_certified_for_sport', 'benchmark fixture', now() - interval '1 day'
  FROM catalog_product_concepts link
  WHERE (link.concept_id = bid(9, 6) OR get_byte(decode(md5(link.catalog_product_id::text), 'hex'), 0) < 51)
    AND NOT EXISTS (SELECT 1 FROM catalog_product_certifications held WHERE held.catalog_product_id = link.catalog_product_id);
$$;
-- Times every query of a battery ($Q is replaced by each query, quoted) as the staff member.
CREATE FUNCTION bench(_label text, _template text, _queries text[], _runs integer) RETURNS text LANGUAGE plpgsql AS $$
DECLARE _q text; _sql text; _t timestamptz; _ms numeric[] := '{}';
BEGIN
  PERFORM set_config('request.jwt.claim.sub', bid(1, 2)::text, true);
  FOREACH _q IN ARRAY _queries LOOP
    _sql := replace(_template, '$Q', quote_literal(_q));
    EXECUTE _sql;
    FOR i IN 1 .. _runs LOOP
      _t := clock_timestamp();
      EXECUTE _sql;
      _ms := _ms || (extract(epoch FROM clock_timestamp() - _t) * 1000)::numeric;
    END LOOP;
  END LOOP;
  RETURN format('  %-46s p50 %6s  p95 %6s  max %6s ms', _label,
    round((SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY v) FROM unnest(_ms) v)::numeric, 1),
    round((SELECT percentile_cont(0.95) WITHIN GROUP (ORDER BY v) FROM unnest(_ms) v)::numeric, 1),
    round((SELECT max(v) FROM unnest(_ms) v)::numeric, 1));
END $$;
GRANT EXECUTE ON FUNCTION bench(text, text, text[], integer) TO authenticated;
SELECT bench_assign();
ANALYZE;
SQL

add_synthetic() { # first last vendor-expression (n -> catalog vendor number 1..4) relist-every
  run >/dev/null <<SQL
INSERT INTO catalog_vendors (id, name, normalized_name, active)
SELECT bid(7, v), (ARRAY['Distributor North', 'Distributor South', 'Brand Direct', 'Medco-scale synthetic'])[v],
  (ARRAY['distributor north', 'distributor south', 'brand direct', 'medco-scale synthetic'])[v], true
FROM generate_series(1, 4) v ON CONFLICT DO NOTHING;
INSERT INTO vendors (organization_id, name, active, catalog_vendor_id)
SELECT bid(2, 1), name, true, id FROM catalog_vendors WHERE id IN (bid(7, 1), bid(7, 4))
  AND NOT EXISTS (SELECT 1 FROM vendors WHERE catalog_vendor_id = catalog_vendors.id);
INSERT INTO catalog_products (id, name, normalized_name, manufacturer, active, verification_status)
SELECT bid(8, n),
  (ARRAY['Pro', 'Elite', 'Classic', 'Ultra', 'Team', 'Clinic', 'Trainer', 'Field', 'Premium', 'Basic', 'Flex', 'Sport', 'Active'])[1 + n % 13]
  || ' ' || (ARRAY['Athletic Tape', 'Elastic Bandage', 'Nitrile Exam Gloves', 'Cold Pack', 'Gauze Sponge', 'Prewrap', 'Heel Cup',
     'Ankle Brace', 'Kinesiology Tape', 'Alcohol Prep Pad', 'Cohesive Wrap', 'Underwrap', 'Trauma Shears', 'Moleskin', 'Splint',
     'Creatine Monohydrate', 'Whey Isolate', 'Electrolyte Mix', 'Ice Bag', 'Foam Roller'])[1 + (n / 13) % 20]
  || ' ' || (ARRAY['1"', '2"', '3"', 'Small', 'Medium', 'Large', 'X-Large', '1/2"', '10 yd', '4" x 4"', 'One Size', 'White', 'Beige'])[1 + (n / 260) % 13]
  || ' #' || n,
  'x', (ARRAY['Acme Health', 'Rivera Labs', 'Brightline', 'Kestrel Medical'])[1 + n % 4], true, 'verified'
FROM generate_series($1, $2) n
WHERE CASE WHEN $4 = 0 THEN true ELSE n % $4 <> 0 END;
INSERT INTO catalog_vendor_products (id, catalog_product_id, catalog_vendor_id, vendor_sku, normalized_vendor_sku,
  package_quantity, package_unit, package_status, active, discontinued, verification_status)
SELECT bid(10, n),
  -- Every relist-every-th listing re-lists an earlier product: the same exact product from another vendor.
  CASE WHEN $4 = 0 THEN bid(8, n) WHEN n % $4 = 0 THEN bid(8, n - 1) ELSE bid(8, n) END,
  bid(7, $3), 'SY-' || lpad(n::text, 7, '0'), 'x',
  (ARRAY[1, 6, 12, 24])[1 + n % 4], (ARRAY['each', 'roll', 'box', 'case'])[1 + n % 4], 'verified', true, false, 'verified'
FROM generate_series($1, $2) n;
SELECT bench_assign();
ANALYZE;
SQL
}

concept_queries="athletic tape|gloves|gauze|cold pack|creatine|ace wrap|instant ice|zinc oxide tape"
exact_queries="Elastic Bandage|Kinesiology Tape|Trauma Shears|Heel Cup|Alcohol Prep Pad|Moleskin"
typo_queries="athletc tape|nitril gloves|gauz|bandge|kinesology|creatne"
sku_queries="128-5853|1285853|398-0144|SV-000017|SY-0000042"
filter_queries="tape|creatine|gloves|gauze"
grouped_queries="tape|bandage|gloves|pack|sponge|wrap"

measure_tier() { # label
  local listings
  listings="$(run -c 'select count(*) from catalog_vendor_products')"
  echo "== $1: $listings listings, $(run -c 'select count(*) from catalog_products') catalog products, $(run -c "select count(*) from catalog_product_concepts") concept links"
  local org="bid(2, 1)"
  run -c "SET ROLE authenticated" \
    -c "SELECT bench('staff search (today, baseline)', 'SELECT count(*) FROM public.search_supply_request_products_with_signals($org, \$Q, 50)', string_to_array('$concept_queries|$exact_queries|$typo_queries', '|'), $runs)" \
    -c "SELECT bench('requester: concept words', 'SELECT count(*) FROM public.search_requestable_products($org, \$Q)', string_to_array('$concept_queries', '|'), $runs)" \
    -c "SELECT bench('requester: exact product words', 'SELECT count(*) FROM public.search_requestable_products($org, \$Q)', string_to_array('$exact_queries', '|'), $runs)" \
    -c "SELECT bench('requester: typos', 'SELECT count(*) FROM public.search_requestable_products($org, \$Q)', string_to_array('$typo_queries', '|'), $runs)" \
    -c "SELECT bench('requester: SKU', 'SELECT count(*) FROM public.search_requestable_products($org, \$Q)', string_to_array('$sku_queries', '|'), $runs)" \
    -c "SELECT bench('requester: NSF certification filter', 'SELECT count(*) FROM public.search_requestable_products($org, \$Q, ARRAY[''nsf_certified_for_sport''])', string_to_array('$filter_queries', '|'), $runs)" \
    -c "SELECT bench('requester: grouped multi-vendor results', 'SELECT count(*) FROM public.search_requestable_products($org, \$Q, NULL, 50)', string_to_array('$grouped_queries', '|'), $runs)" \
    -c "SELECT bench('concept drill-in (50 products)', 'SELECT count(*) FROM public.list_requestable_concept_products($org, \$Q::uuid)', ARRAY[bid(9, 1)::text, bid(9, 2)::text, bid(9, 3)::text], $runs)" \
    -c "SELECT bench('certification types', 'SELECT count(*) FROM public.list_requestable_certification_types($org) WHERE \$Q IS NOT NULL', ARRAY['x'], $runs)" \
    -c "SELECT bench('resolver: 100 products + 6 concepts', 'SELECT count(*) FROM public.resolve_request_line_catalog_identities($org, (SELECT array_agg(catalog_product_id) FROM (SELECT catalog_product_id FROM catalog_product_concepts ORDER BY 1 LIMIT 100) x), ARRAY(SELECT id FROM catalog_concepts)) WHERE \$Q IS NOT NULL', ARRAY['x'], $runs)"

  # Correctness at this size: one row per exact product and per group, no price-like column.
  local problems
  problems="$(run -c "SELECT set_config('request.jwt.claim.sub', bid(1, 2)::text, false)" -c "SET ROLE authenticated" -c "
    WITH rows AS (
      SELECT q, to_jsonb(r) AS r FROM (SELECT DISTINCT unnest(string_to_array('$concept_queries|$grouped_queries|$typo_queries', '|'))) queries(q),
        LATERAL public.search_requestable_products(bid(2, 1), q, NULL, 50) r)
    SELECT count(*) FROM (
      SELECT q FROM rows WHERE r->>'catalog_product_id' IS NOT NULL AND r->>'result_type' <> 'concept'
        GROUP BY q, r->>'catalog_product_id' HAVING count(*) > 1
      UNION ALL SELECT q FROM rows GROUP BY q, r->>'group_key' HAVING count(*) > 1
      UNION ALL SELECT q FROM rows, jsonb_object_keys(r) key WHERE key ~* '(price|cost|offer|discount|shipping|quote|account|amount|msrp|spend|total)'
    ) bad" | tail -1)"
  [ "$problems" = 0 ] || fail "$1: $problems duplicate or price-like rows"
  local grouped
  grouped="$(run -c "SELECT set_config('request.jwt.claim.sub', bid(1, 2)::text, false)" -c "SET ROLE authenticated" -c "
    SELECT count(*) FILTER (WHERE r.eligible_listing_count > 1) || ' of ' || count(*)
    FROM unnest(string_to_array('$grouped_queries', '|')) q, LATERAL public.search_requestable_products(bid(2, 1), q, NULL, 50) r
    WHERE r.result_type <> 'concept'" | tail -1)"
  echo "  ok - no exact product or group twice, no price-like column; multi-vendor rows in grouped battery: $grouped"
}

submit_all() {
  run >/dev/null -c "CREATE TABLE IF NOT EXISTS bench_pick AS
    SELECT
      (SELECT listing.id FROM catalog_vendor_products listing JOIN vendors v ON v.catalog_vendor_id = listing.catalog_vendor_id AND v.organization_id = bid(2, 1)
        WHERE listing.active ORDER BY listing.id LIMIT 1) AS listing_id,
      (SELECT product.id FROM catalog_products product WHERE organization_can_request_catalog_product(bid(2, 1), product.id)
        AND (SELECT count(*) FROM catalog_vendor_products l WHERE l.catalog_product_id = product.id AND l.active) > 1 ORDER BY product.id LIMIT 1) AS multi_id,
      (SELECT link.catalog_product_id FROM catalog_product_concepts link JOIN catalog_product_certifications held ON held.catalog_product_id = link.catalog_product_id
        WHERE link.concept_id = bid(9, 1) AND organization_can_request_catalog_product(bid(2, 1), link.catalog_product_id) ORDER BY 1 LIMIT 1) AS certified_id"
  local legacy="jsonb_build_object('substitutionPolicy', NULL, 'catalogVendorProductId', (SELECT listing_id FROM bench_pick), 'quantity', 1)"
  local exact="jsonb_build_object('substitutionPolicy', 'exact', 'catalogProductId', (SELECT multi_id FROM bench_pick), 'quantity', 1)"
  local vary="jsonb_build_object('substitutionPolicy', 'vendor_may_vary', 'catalogProductId', (SELECT multi_id FROM bench_pick), 'quantity', 1)"
  local alternatives="jsonb_build_object('substitutionPolicy', 'approved_alternatives', 'catalogProductId', (SELECT certified_id FROM bench_pick), 'catalogConceptId', bid(9, 1), 'requiredCertificationCodes', jsonb_build_array('nsf_certified_for_sport'), 'quantity', 1)"
  local concept="jsonb_build_object('substitutionPolicy', 'concept_only', 'catalogConceptId', bid(9, 1), 'requiredCertificationCodes', jsonb_build_array('nsf_certified_for_sport'), 'quantity', 1)"
  local label line
  for pair in "legacy listing:$legacy" "exact catalog product:$exact" "vendor_may_vary:$vary" "approved_alternatives + NSF:$alternatives" "concept_only + NSF (largest concept):$concept"; do
    label="${pair%%:*}"; line="${pair#*:}"
    run -c "BEGIN" -c "SET ROLE authenticated" \
      -c "SELECT bench('submit 10 lines: $label', \$s\$SELECT public.submit_supply_request(bid(2, 1), 'reorder', bid(3, 1), bid(4, 1), NULL, (SELECT jsonb_agg($line) FROM generate_series(1, 10))) WHERE \$Q IS NOT NULL\$s\$, ARRAY['x'], 30)" \
      -c "ROLLBACK"
  done
}

measure_tier "Henry Schein + second vendor"
submit_all
add_synthetic 1 16000 "1 + n % 3" 0
measure_tier "~25k"
[ "$stop_after" != 25k ] || exit 0
add_synthetic 16001 91000 "1 + n % 3" 0
measure_tier "~100k"
[ "$stop_after" != 100k ] || exit 0
add_synthetic 91001 241000 4 2
measure_tier "Medco scale (assumed ~250k, synthetic)"
submit_all
