#!/usr/bin/env bash
# Phase 7F.2 release check: proves the release files and the migration behave in the Supabase
# SQL Editor exactly as README.md says, on a seeded production-shaped copy: one global catalog
# ("Henry Schein") with an import batch and source records; FC Cincinnati-like organization
# linked to it with adopted products (including a name twin), SKU mappings, requests, a posted
# invoice and price history; three organizations with no vendor at all. Boots its own
# disposable Postgres. Never reads .env files or talks to a hosted project.
#
# Requires Docker and public.ecr.aws/supabase/postgres:17.6.1.167.
# Usage: supabase/tests/phase7f2_release_check.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
container="medspend_7f2_release_$$"
port="${MEDSPEND_7F2_RELEASE_PORT:-55957}"
work="$(mktemp -d)"
export PGPASSWORD=postgres PGHOST=127.0.0.1 PGPORT="$port" PGOPTIONS="-c client_min_messages=warning"
migration="20261204180000_phase7f2_requester_discovery.sql"
rewrite="$root/supabase/tests/support/studio_sql_editor_rewrite.mjs"
release="$root/supabase/release/phase7f2"

cleanup() { docker rm -f "$container" >/dev/null 2>&1 || true; rm -rf "$work"; }
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
cd "$root"

for file in "supabase/migrations/$migration" "$release"/*.sql; do
  [ -z "$(node "$rewrite" "$file" --tables)" ] || fail "the SQL Editor would offer 'Run and enable RLS' for $file"
  cmp -s "$file" <(node "$rewrite" "$file") || fail "the SQL Editor would rewrite $file"
done
echo "ok - the SQL Editor sends the 7F.2 migration and release files unchanged (no RLS modal)"

docker run -d --log-opt max-size=10m --log-opt max-file=1 --name "$container" -e POSTGRES_PASSWORD=postgres \
  -p "127.0.0.1:$port:5432" public.ecr.aws/supabase/postgres:17.6.1.167 >/dev/null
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

fcc=7f1bc000-0000-4000-8000-000000000101
owner=7f1bc000-0000-4000-8000-000000000001
staff=7f1bc000-0000-4000-8000-000000000003
cv=7f1bc000-0000-4000-8000-000000000201
vendor=7f1bc000-0000-4000-8000-000000000301
batch=7f1bc000-0000-4000-8000-000000000701
psql -q -v ON_ERROR_STOP=1 -U postgres -d postgres >/dev/null <<SQL
INSERT INTO auth.users (id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
SELECT ('7f1bc000-0000-4000-8000-00000000000' || n)::uuid, 'authenticated', 'authenticated', 'release7f1b-' || n || '@example.invalid', '', now(), '{}', '{}', now(), now()
FROM generate_series(1, 6) n;
INSERT INTO public.organizations (id, name, created_by) VALUES
  ('$fcc', 'Release FC', '$owner'),
  ('7f1bc000-0000-4000-8000-000000000102', 'Release Demo 1', '7f1bc000-0000-4000-8000-000000000004'),
  ('7f1bc000-0000-4000-8000-000000000103', 'Release Demo 2', '7f1bc000-0000-4000-8000-000000000005'),
  ('7f1bc000-0000-4000-8000-000000000104', 'Release Demo 3', '7f1bc000-0000-4000-8000-000000000006');
INSERT INTO public.organization_memberships (organization_id, user_id, role, active) VALUES
  ('$fcc', '$owner', 'owner', true), ('$fcc', '7f1bc000-0000-4000-8000-000000000002', 'admin', true), ('$fcc', '$staff', 'staff', true),
  ('7f1bc000-0000-4000-8000-000000000102', '7f1bc000-0000-4000-8000-000000000004', 'owner', true),
  ('7f1bc000-0000-4000-8000-000000000103', '7f1bc000-0000-4000-8000-000000000005', 'owner', true),
  ('7f1bc000-0000-4000-8000-000000000104', '7f1bc000-0000-4000-8000-000000000006', 'owner', true);

-- One global catalog of 300 listings; products 1-40 share 20 names (name twins).
INSERT INTO public.catalog_vendors (id, name, normalized_name, website, domain, active)
VALUES ('$cv', 'Henry Schein', 'x', 'https://www.henryschein.com', 'henryschein.com', true);
INSERT INTO public.catalog_import_batches (id, catalog_vendor_id, source_name, source_version, artifact_name, artifact_sha256, status, raw_record_count, started_at, completed_at)
VALUES ('$batch', '$cv', 'Release guide', 'v28', 'release.xlsx', repeat('a', 64), 'completed', 300, now(), now());
INSERT INTO public.catalog_products (id, name, normalized_name, description, manufacturer, active, verification_status)
SELECT ('7f1bc001-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid,
  CASE WHEN n <= 40 THEN 'Twin Item ' || ((n + 1) / 2) ELSE (ARRAY['Athletic Tape', 'Prewrap', 'Gauze Sponge', 'Nitrile Gloves', 'Cold Pack'])[1 + n % 5] || ' ' || n END,
  'x', CASE WHEN n % 3 = 0 THEN 'Size ' || n END, NULL, true, 'verified'
FROM generate_series(1, 300) n;
INSERT INTO public.catalog_vendor_products (id, catalog_product_id, catalog_vendor_id, vendor_sku, normalized_vendor_sku,
  package_quantity, package_unit, package_description, package_status, active, discontinued, verification_status)
SELECT ('7f1bc002-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, ('7f1bc001-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, '$cv',
  lpad((100 + n)::text, 3, '0') || '-' || lpad(n::text, 4, '0'), 'x',
  CASE WHEN n % 4 = 0 THEN NULL ELSE 12 END, CASE WHEN n % 4 = 0 THEN NULL ELSE 'roll' END,
  CASE WHEN n % 4 = 0 THEN '12/cs' END, CASE WHEN n % 4 = 0 THEN 'source_only' ELSE 'verified' END,
  n <> 300, n = 300, 'verified'
FROM generate_series(1, 300) n;
INSERT INTO public.catalog_source_records (import_batch_id, catalog_vendor_id, source_ordinal, raw_vendor_sku, raw_product_name,
  raw_variant, raw_data, matched_catalog_vendor_product_id, resolution_status, resolved_at)
SELECT '$batch', '$cv', n, lpad((100 + n)::text, 3, '0') || '-' || lpad(n::text, 4, '0'), 'Raw ' || n,
  CASE WHEN n % 2 = 0 THEN '2" x 15 yd' END, jsonb_build_object('row', n),
  ('7f1bc002-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, 'verified_match', now()
FROM generate_series(1, 300) n;

-- FC Cincinnati-like organization: linked vendor, adopted products (one name twin), a local
-- product with two SKUs, requests on both, a posted invoice with price history.
INSERT INTO public.vendors (id, organization_id, name, active, catalog_vendor_id) VALUES ('$vendor', '$fcc', 'Henry Schein', true, '$cv');
SELECT set_config('request.jwt.claim.sub', '$owner', false);
SELECT public.adopt_catalog_vendor_product('$fcc', ('7f1bc002-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid)
FROM generate_series(1, 2) n;
SELECT public.adopt_catalog_vendor_product('$fcc', ('7f1bc002-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid)
FROM generate_series(41, 60) n;
SELECT set_config('request.jwt.claim.sub', '', false);
INSERT INTO public.products (id, organization_id, name, approved, active, staff_requestable, preferred_vendor_id)
VALUES ('7f1bc000-0000-4000-8000-000000000601', '$fcc', 'Local Mixed Tape', true, true, true, '$vendor');
INSERT INTO public.vendor_products (organization_id, product_id, vendor_id, vendor_sku, active) VALUES
  ('$fcc', '7f1bc000-0000-4000-8000-000000000601', '$vendor', 'LOCAL-1', true),
  ('$fcc', '7f1bc000-0000-4000-8000-000000000601', '$vendor', 'LOCAL-2', true);
INSERT INTO public.supply_requests (id, organization_id, requested_by, request_type, status)
VALUES ('7f1bc000-0000-4000-8000-000000000801', '$fcc', '$staff', 'reorder', 'submitted');
INSERT INTO public.supply_request_items (organization_id, supply_request_id, catalog_vendor_product_id, quantity) VALUES
  ('$fcc', '7f1bc000-0000-4000-8000-000000000801', '7f1bc002-0000-4000-8000-000000000099', 2);
INSERT INTO public.supply_request_items (organization_id, supply_request_id, product_id, quantity) VALUES
  ('$fcc', '7f1bc000-0000-4000-8000-000000000801', '7f1bc000-0000-4000-8000-000000000601', 1);
SELECT set_config('sportspend.financial_context', 'post', false);
INSERT INTO public.invoices (id, organization_id, invoice_number, invoice_date, posted_at, processing_status, document_type, vendor_id)
VALUES ('7f1bc000-0000-4000-8000-000000000901', '$fcc', 'R-1', current_date - 5, now() - interval '4 days', 'completed', 'INVOICE', '$vendor');
INSERT INTO public.invoice_items (id, invoice_id, organization_id, description, sku, quantity, unit_price, total_price, unit_of_measure, product_id, vendor_product_id)
SELECT '7f1bc000-0000-4000-8000-000000000911', '7f1bc000-0000-4000-8000-000000000901', '$fcc', 'Local Mixed Tape', 'LOCAL-1', 2, 5, 10, 'RL',
  '7f1bc000-0000-4000-8000-000000000601', id FROM public.vendor_products WHERE vendor_sku = 'LOCAL-1';
INSERT INTO public.inventory_price_history (organization_id, product_id, vendor_id, vendor_product_id, invoice_id, invoice_item_id, purchase_date, unit_price, quantity, extended_price, unit_of_measure)
SELECT '$fcc', '7f1bc000-0000-4000-8000-000000000601', '$vendor', id, '7f1bc000-0000-4000-8000-000000000901',
  '7f1bc000-0000-4000-8000-000000000911', current_date - 5, 5, 2, 10, 'RL' FROM public.vendor_products WHERE vendor_sku = 'LOCAL-1';
SELECT set_config('sportspend.financial_context', '', false);
SQL
echo "seeded: $(psql -U postgres -d postgres -Atc "select (select count(*) from products)||' products, '||(select count(*) from vendor_products)||' mappings, '||(select count(*) from catalog_vendor_products)||' listings, '||(select count(*) from organizations)||' organizations'")"

send() { # file -> run it the way the SQL Editor sends it, as one query, capturing the grid
  node "$rewrite" "$1" > "$work/sent.sql"
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -At -F ' | ' -f "$work/sent.sql"
}

app_snapshot() { # -> what each role reads today: search, discovery and price reads
  for query in tape twin "101-0001" "LOCAL-1" gauze "Twin Item 1"; do
    psql -X -q -U postgres -d postgres -At \
      -c "SELECT set_config('request.jwt.claim.sub', '$staff', false)" -c "SET ROLE authenticated" \
      -c "SELECT '$query', s::text FROM public.search_supply_request_products_with_signals('$fcc', \$q\$$query\$q\$, 50) s"
  done
  psql -X -q -U postgres -d postgres -At \
    -c "SELECT set_config('request.jwt.claim.sub', '$staff', false)" -c "SET ROLE authenticated" \
    -c "SELECT 'discovery', d::text FROM public.get_staff_product_discovery('$fcc', 6) d" \
    -c "SELECT set_config('request.jwt.claim.sub', '$owner', false)" \
    -c "SELECT 'price summary', public.get_price_intelligence_summary('$fcc')" \
    -c "SELECT 'price overview', public.get_price_intelligence_overview('$fcc')" \
    -c "SELECT 'price history', public.get_product_vendor_price_history('$fcc', '7f1bc000-0000-4000-8000-000000000601', NULL, NULL, 50)" \
    -c "SELECT 'request prices', public.get_supply_request_price_context('$fcc', '7f1bc000-0000-4000-8000-000000000801')" \
    -c "SELECT 'request lines', i.id, i.product_id, i.catalog_vendor_product_id, i.quantity FROM public.supply_request_items i ORDER BY i.id"
}

labels() { # -> request-line labels as the 6C.3 notification read builds them
  psql -X -q -U postgres -d postgres -At \
    -c "SELECT 'labels', public.notification_request_items('$fcc', '7f1bc000-0000-4000-8000-000000000801', 10)"
}

send "$release/precheck.sql" > "$work/pre.txt" || fail "precheck failed on the seeded main schema"
app_snapshot > "$work/app_pre.txt" || fail "the read snapshot failed before the migration"
labels > "$work/labels_pre.txt" || fail "the label read failed before the migration"
echo "ok - precheck passes on the seeded main schema ($(wc -l < "$work/pre.txt" | tr -d ' ') fingerprint rows)"
if send "$release/postcheck.sql" > /dev/null 2> "$work/err"; then fail "postcheck passed before the migration"; fi
echo "ok - postcheck refuses the unmigrated schema: $(grep -o 'ERROR: .*' "$work/err" | head -1 | cut -c1-110)"

send "supabase/migrations/$migration" > /dev/null || fail "the migration failed"
echo "ok - migration applied in one SQL Editor submission"
if send "supabase/migrations/$migration" > /dev/null 2> "$work/err"; then fail "the migration ran twice"; fi
grep -q 'Phase 7F.2 is already applied' "$work/err" || fail "second application refused for the wrong reason: $(cat "$work/err")"
echo "ok - a second application is refused by the preflight"
if send "$release/precheck.sql" > /dev/null 2> "$work/err"; then fail "precheck passed after the migration"; fi
grep -q 'precheck: Phase 7F.2 objects already exist' "$work/err" || fail "precheck refused for the wrong reason"
echo "ok - precheck refuses after the migration"
send "$release/postcheck.sql" > "$work/post.txt" || fail "postcheck failed after the migration"
echo "ok - postcheck passes ($(wc -l < "$work/post.txt" | tr -d ' ') fingerprint rows)"

# Only the documented lines differ.
python3 - "$work/pre.txt" "$work/post.txt" <<'PY'
import sys
def load(path):
    rows = {}
    for line in open(path):
        line = line.rstrip("\n")
        if not line or " | " not in line:
            continue
        section, key, value = (line.split(" | ", 2) + [""])[:3]
        rows[(section, key)] = value
    return rows
pre, post = load(sys.argv[1]), load(sys.argv[2])
new_functions = {"search_requestable_products", "list_requestable_concept_products",
                 "list_requestable_certification_types", "resolve_request_line_catalog_identities",
                 "supply_request_item_display_label", "requester_assert_member", "requester_concept_member_rows", "requester_concept_members",
                 "requester_product_rows", "requester_product_attributes", "requester_product_certifications",
                 "requester_certification_filter", "requester_product_availability", "requester_product_concepts"}
changed_functions = {"list_financial_commitments", "get_budget_purchasing_overview", "get_budget_lineage",
                     "notification_request_items"}
bad = []
for key in sorted(set(pre) | set(post)):
    a, b = pre.get(key, "(none)"), post.get(key, "(none)")
    section, name = key
    if a == b:
        continue
    if section == "function" and name in changed_functions:
        continue
    if section in ("function", "overloads") and name in new_functions:
        continue
    if section == "count" and name == "public functions":
        continue
    bad.append(f"{section} | {name}: {a} -> {b}")
for name in changed_functions:
    if pre[("function", name)] == post[("function", name)]:
        bad.append(f"{name} did not change")
if bad:
    print("\n".join(bad))
    sys.exit(1)
rows = [k for k in pre if k[0] == "rows"]
print(f"ok - precheck -> postcheck differs only in documented lines; all {len(rows)} data hashes are identical")
for key in sorted(k for k in pre if k[0] == "count"):
    print(f"     {key[1]}: {pre[key]} -> {post[key]}")
for name in ("inventory_price_history", "supply_request_items", "vendor_products", "invoice_items"):
    print(f"     {name}: {post[('rows', name + ' hash')]} (unchanged)")
PY

app_snapshot > "$work/app_post.txt" || fail "the read snapshot failed after the migration"
diff "$work/app_pre.txt" "$work/app_post.txt" > "$work/app_diff" || { head "$work/app_diff"; fail "existing reads changed"; }
echo "ok - staff search, discovery, request lines and every Price Intelligence read are identical ($(wc -l < "$work/app_pre.txt" | tr -d ' ') lines)"

# Labels: the named line keeps its name; only the generic fallback becomes the listing's product name.
labels > "$work/labels_post.txt" || fail "the label read failed after the migration"
grep -q '"label": "Local Mixed Tape"' "$work/labels_pre.txt" || fail "named label missing before"
grep -q '"label": "Local Mixed Tape"' "$work/labels_post.txt" || fail "named label changed"
grep -q '"label": "Item"' "$work/labels_pre.txt" || fail "expected the generic label before the migration"
listing_name="$(psql -U postgres -d postgres -Atc "select cp.name from catalog_vendor_products l join catalog_products cp on cp.id = l.catalog_product_id where l.id = '7f1bc002-0000-4000-8000-000000000099'")"
grep -q "\"label\": \"$listing_name\"" "$work/labels_post.txt" || fail "the listing line is not labelled $listing_name: $(cat "$work/labels_post.txt")"
grep -q '"label": "Item"' "$work/labels_post.txt" && fail "a generic label remains"
echo "ok - notification labels: 'Local Mixed Tape' unchanged; 'Item' -> '$listing_name'"

# Requester search after the migration: staff of the linked organization see grouped catalog
# rows; organizations without a linked vendor gain nothing; no price-like key in any row.
psql -X -q -U postgres -d postgres -At \
  -c "SELECT set_config('request.jwt.claim.sub', '$staff', false)" -c "SET ROLE authenticated" \
  -c "SELECT count(*), count(*) FILTER (WHERE catalog_product_id IS NOT NULL), bool_or(to_jsonb(s)::text ~* '(price|cost|offer|discount|shipping|quote)') FROM public.search_requestable_products('$fcc', 'tape') s" > "$work/req.txt"
[ "$(sed -n 2p "$work/req.txt")" != "" ] || fail "requester search returned nothing: $(cat "$work/req.txt")"
grep -q '|t$' "$work/req.txt" && fail "a requester row has a price-like key"
for demo in 102 103 104; do
  n="$(psql -X -q -U postgres -d postgres -At -c "SELECT set_config('request.jwt.claim.sub', '7f1bc000-0000-4000-8000-00000000000$((demo - 98))'::text, false)" -c "SET ROLE authenticated" \
    -c "SELECT count(*) FROM public.search_requestable_products('7f1bc000-0000-4000-8000-000000000$demo', 'tape') s WHERE catalog_product_id IS NOT NULL" | tail -1)"
  [ "$n" = "0" ] || fail "organization $demo gained catalog rows: $n"
done
echo "ok - requester search: Release FC $(sed -n 2p "$work/req.txt" | cut -d'|' -f1,2 | tr '|' '/') rows/catalog rows for 'tape'; unlinked organizations 0; no price-like key"
