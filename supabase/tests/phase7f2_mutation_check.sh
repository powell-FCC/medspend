#!/usr/bin/env bash
# Phase 7F.2 mutation check. Proves the tests fail when a safety rule of requester discovery
# is removed or weakened, in the migration (SQL mutants, behavior suite) and in the client
# (TypeScript mutants, unit tests). Disposable databases only: never point this at
# production.
#
# Usage:
#   supabase/tests/phase7f2_mutation_check.sh [<template_database>]
#
# Client mutants always run; they need no database. SQL mutants run when <template_database>
# is given: it must have every migration BEFORE 20261204180000_phase7f2_requester_discovery.sql
# applied and no open connections. For each SQL mutant the script creates a database from the
# template, applies the mutated migration, runs the behavior suite and drops the database.
# Connection settings come from PGHOST/PGPORT/PGUSER/PGPASSWORD; the user needs CREATEDB.
# A mutant only counts as killed when a check fails ("Check N failed" for SQL, an assertion
# for TypeScript), never on a syntax or setup error.
#
# Not mutated, because no caller can observe them (defense in depth):
#   * the availability filter in list_requestable_concept_products: every member row comes
#     from requester_concept_members, which returns only eligible members (that helper's
#     rules ARE mutated below);
#   * the active-type join in requester_concept_members: requester_certification_filter has
#     already refused any retired code, so a retired type can never reach it;
#   * the auth.uid() IS NULL test in requester_assert_member: anon has no EXECUTE on any
#     requester read, and that grant IS mutated below.
set -euo pipefail

template="${1:-}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
migration="$root/supabase/migrations/20261204180000_phase7f2_requester_discovery.sql"
suite="$root/supabase/tests/phase7f2_requester_discovery_behavior.sql"
unit_tests=(tests/phase7f2-requester-discovery.test.ts tests/phase7f2-request-line-loader.test.ts)
work="$(mktemp -d)"
db="phase7f2_mutant_$$"
cleanup() {
  if [ -n "$template" ]; then psql -q -d postgres -c "DROP DATABASE IF EXISTS $db" >/dev/null 2>&1 || true; fi
  rm -rf "$work"
}
trap cleanup EXIT

# name | exact text in the migration (must occur once) | replacement [| text | replacement ...]
sql_mutants=(
  # Organization scope
  "availability: any organization's vendors count|      AND organization_vendor.organization_id = _organization_id
      AND organization_vendor.active
     WHERE catalog_vendor.id = listing.catalog_vendor_id|      AND organization_vendor.active
     WHERE catalog_vendor.id = listing.catalog_vendor_id"
  "availability: inactive organization vendor counts|      AND organization_vendor.organization_id = _organization_id
      AND organization_vendor.active
     WHERE catalog_vendor.id = listing.catalog_vendor_id|      AND organization_vendor.organization_id = _organization_id
     WHERE catalog_vendor.id = listing.catalog_vendor_id"
  "product concepts: organization scope removed|        AND public.organization_can_request_catalog_product(_organization_id, member.catalog_product_id)
|"
  "concept list guard: organization scope removed|      AND public.organization_can_request_catalog_product(_organization_id, link.catalog_product_id)
  ) THEN|  ) THEN"
  "certification types: organization scope removed|        AND public.organization_can_request_catalog_product(_organization_id, held.catalog_product_id)
|"
  "resolver: any catalog product named|    AND (availability.availability <> 'unavailable' OR EXISTS (|    AND (true OR EXISTS ("
  "resolver: another organization's request lines count|      WHERE item.organization_id = _organization_id AND item.catalog_product_id = catalog_product.id))|      WHERE item.catalog_product_id = catalog_product.id))"
  "resolver: unbounded identity lists|  IF COALESCE(pg_catalog.cardinality(_catalog_product_ids), 0) > 100|  IF false AND COALESCE(pg_catalog.cardinality(_catalog_product_ids), 0) > 100"
  # Who may read
  "membership check removed|  IF NOT EXISTS (
    SELECT 1 FROM public.organization_memberships membership|  IF false AND NOT EXISTS (
    SELECT 1 FROM public.organization_memberships membership"
  "removed members keep reading|      AND membership.user_id = auth.uid()
      AND membership.active|      AND membership.user_id = auth.uid()"
  "search granted to anon|GRANT EXECUTE ON FUNCTION public.search_requestable_products(uuid, text, text[], integer) TO authenticated;|GRANT EXECUTE ON FUNCTION public.search_requestable_products(uuid, text, text[], integer) TO authenticated, anon;"
  "internal row builder callable by signed-in users|REVOKE ALL ON FUNCTION public.requester_product_rows(uuid, jsonb, text[]) FROM PUBLIC, anon, authenticated, service_role;|REVOKE ALL ON FUNCTION public.requester_product_rows(uuid, jsonb, text[]) FROM anon, service_role;"
  "label helper callable by signed-in users|REVOKE ALL ON FUNCTION public.supply_request_item_display_label(public.supply_request_items) FROM PUBLIC, anon, authenticated, service_role;|REVOKE ALL ON FUNCTION public.supply_request_item_display_label(public.supply_request_items) FROM anon, service_role;"
  # Price leaks
  "price leak: listing source price in a text column|    grouped.variant_detail,
    CASE WHEN grouped.packaging_varies|    COALESCE((SELECT listing.source_catalog_price::text FROM public.catalog_vendor_products listing
              WHERE listing.id = grouped.catalog_vendor_product_id), grouped.variant_detail),
    CASE WHEN grouped.packaging_varies"
  "price leak: offer price in the package text|    CASE WHEN grouped.packaging_varies THEN 'Packaging varies by vendor' ELSE grouped.package_display END,|    COALESCE((SELECT offer.price::text FROM public.vendor_offers offer
              WHERE offer.organization_id = _organization_id AND offer.active LIMIT 1),
             CASE WHEN grouped.packaging_varies THEN 'Packaging varies by vendor' ELSE grouped.package_display END),"
  "attributes: allowlist removed|  WHERE attribute.key IN ('size', 'flavor', 'color', 'side', 'width', 'length', 'net_weight',
                          'servings', 'count', 'model', 'body_region')
    AND pg_catalog.jsonb_typeof|  WHERE pg_catalog.jsonb_typeof"
  "attributes: object values returned|    AND pg_catalog.jsonb_typeof(attribute.value) IN ('string', 'number')
|"
  # Grouping
  "duplicate exact-product rows (no catalog-product grouping)|        WHEN resolved.exact_catalog_product_id IS NOT NULL THEN|        WHEN false THEN"
  "same-name products merged|  keyed AS (
    SELECT resolved.*,
      CASE
|  keyed AS (
    SELECT resolved.*,
      CASE
        WHEN resolved.exact_catalog_product_id IS NOT NULL THEN pg_catalog.concat('name:', pg_catalog.lower(resolved.product_name))
"
  "SKU shown for a multi-vendor product|    CASE WHEN grouped.vendor_varies THEN NULL ELSE grouped.vendor_sku END,|    grouped.vendor_sku,"
  "vendor shown for a multi-vendor product|    CASE WHEN grouped.vendor_varies THEN NULL ELSE grouped.vendor_name END,|    grouped.vendor_name,"
  "packaging of one vendor shown for all|    CASE WHEN grouped.packaging_varies THEN 'Packaging varies by vendor' ELSE grouped.package_display END,|    grouped.package_display,"
  # Concepts
  "concept inferred from a product name|  WHERE link.catalog_product_id = _catalog_product_id
    AND (public|  WHERE (link.catalog_product_id = _catalog_product_id
         OR (SELECT pg_catalog.lower(named.name) FROM public.catalog_products named WHERE named.id = _catalog_product_id)
              LIKE pg_catalog.concat('%', pg_catalog.split_part(concept.normalized_name, ' ', 2), '%'))
    AND (public"
  "concept search: inactive concepts|    WHERE concept.active
      AND pg_catalog.length(_normalized_query) >= 2|    WHERE pg_catalog.length(_normalized_query) >= 2"
  "concept members: any organization's vendors count|    WHERE organization_vendor.organization_id = _organization_id
      AND organization_vendor.active
  ),|    WHERE organization_vendor.active
  ),"
  "concept members: inactive catalog vendor counts|      ON catalog_vendor.id = organization_vendor.catalog_vendor_id
     AND catalog_vendor.active
    WHERE|      ON catalog_vendor.id = organization_vendor.catalog_vendor_id
    WHERE"
  "concept members: inactive listing counts|    ON listing.catalog_product_id = link.catalog_product_id
   AND listing.active
   AND NOT listing.discontinued|    ON listing.catalog_product_id = link.catalog_product_id"
  "concept members: certification filter ignored|    AND (_certification_codes IS NULL
         OR link.catalog_product_id IN (SELECT certified.catalog_product_id FROM certified))
|"
  "concept members: certification filter matches ANY code|    HAVING pg_catalog.count(DISTINCT held.certification_code) = pg_catalog.cardinality(_certification_codes)|    HAVING true"
  "concept members: expired certification counts|      AND (held.expires_at IS NULL OR held.expires_at >= pg_catalog.now())
    GROUP BY held.catalog_product_id|    GROUP BY held.catalog_product_id"
  "concept members: out-of-stock member counted as requestable|NOT IN ('out_of_stock', 'backorder', 'discontinued'))
        THEN 'requestable'
      ELSE 'limited'
    END,
    pg_catalog.count(*)::integer|NOT IN ('backorder', 'discontinued'))
        THEN 'requestable'
      ELSE 'limited'
    END,
    pg_catalog.count(*)::integer"
  "concept search: typo matching removed|        OR (pg_catalog.length(_normalized_query) >= 4
            AND extensions.word_similarity(_normalized_query, concept.normalized_name) >= 0.6)
|"
  "concept search: synonyms ignored|        OR EXISTS (
          SELECT 1 FROM public.catalog_concept_synonyms synonym
          WHERE synonym.concept_id = concept.id
            AND (synonym.normalized_synonym LIKE|        OR EXISTS (
          SELECT 1 FROM public.catalog_concept_synonyms synonym
          WHERE false
            AND (synonym.normalized_synonym LIKE"
  "concept ranked among products|    (pg_catalog.row_number() OVER (ORDER BY concept_result.concept_tier, pg_catalog.lower(concept_result.name), concept_result.id))::integer - 100,|    (pg_catalog.row_number() OVER (ORDER BY concept_result.concept_tier, pg_catalog.lower(concept_result.name), concept_result.id))::integer + 100,"
  "concept list: organization product does not represent its catalog product|     AND organization_product.catalog_product_id = catalog_product.id
     AND organization_product.active|     AND organization_product.catalog_product_id = catalog_product.id
     AND false"
  # Certifications
  "certifications: expired reported as held|    AND held.active
    AND (held.expires_at IS NULL OR held.expires_at >= pg_catalog.now())
|    AND held.active
"
  "certifications: inactive product certification reported|    AND held.active
    AND (held.expires_at IS NULL OR held.expires_at >= pg_catalog.now())
|    AND (held.expires_at IS NULL OR held.expires_at >= pg_catalog.now())
"
  "certifications: retired type reported|    ON certification.code = held.certification_code AND certification.active
  WHERE held.catalog_product_id = _catalog_product_id|    ON certification.code = held.certification_code
  WHERE held.catalog_product_id = _catalog_product_id"
  "certification filter ignored|  WHERE _certification_codes IS NULL
     OR (grouped|  WHERE true
     OR (grouped"
  "certification filter matches ANY code|public.requester_product_certifications(grouped.exact_catalog_product_id) @> _certification_codes)|public.requester_product_certifications(grouped.exact_catalog_product_id) && _certification_codes)"
  "certification filter accepts unknown codes|      WHERE certification.code = requested.code AND certification.active
    )
  ) THEN|      WHERE certification.code = requested.code AND certification.active
    ) AND false
  ) THEN"
  # Availability
  "availability: out-of-stock listing counted as requestable|NOT IN ('out_of_stock', 'backorder', 'discontinued'))
        THEN 'requestable'
      ELSE 'limited'
    END,
    pg_catalog.count(listing.id)::integer|NOT IN ('backorder', 'discontinued'))
        THEN 'requestable'
      ELSE 'limited'
    END,
    pg_catalog.count(listing.id)::integer"
  "availability: every reported listing counted as requestable|      WHEN pg_catalog.count(listing.id) = 0 THEN 'unavailable'
      WHEN pg_catalog.bool_or(|      WHEN pg_catalog.count(listing.id) = 0 THEN 'unavailable'
      WHEN true OR pg_catalog.bool_or("
  # Labels
  "label: concept line named as a product (wording dropped)|' (any approved product)' FROM public.catalog_concepts concept|'' FROM public.catalog_concepts concept"
  "label: catalog product name not used|    (SELECT NULLIF(pg_catalog.btrim(catalog_product.name), '') FROM public.catalog_products catalog_product
      WHERE catalog_product.id = _item.catalog_product_id),
|"
  "label: notifications keep the generic fallback|public.supply_request_item_display_label(i), 'Item'), 200) AS label|'Item'), 200) AS label"
)

# name | file (relative to the repository) | exact text (once) | replacement [| text | replacement ...]
ts_mutants=(
  "edit drops the stored policy|src/supply-requests/staff-request-cart.ts|      substitutionPolicy: item.substitutionPolicy ?? null,
      catalogConceptId: item.catalogConceptId ?? null,|      substitutionPolicy: null,
      catalogConceptId: item.catalogConceptId ?? null,"
  "edit drops required certifications|src/supply-requests/staff-request-cart.ts|      conceptName: item.conceptName ?? null,
      requiredCertificationCodes,
    },|      conceptName: item.conceptName ?? null,
      requiredCertificationCodes: [],
    },"
  "edit turns a concept line into free text|src/supply-requests/staff-request-cart.ts|  if (item.substitutionPolicy === \"concept_only\" && item.catalogConceptId) {|  if (false) {"
  "submission drops required certifications|src/supply-requests/staff-request-cart.ts|    requiredCertificationCodes: policy !== null && certifications.length ? certifications : null,|    requiredCertificationCodes: null,"
  "submission drops the policy key|src/supply-requests/staff-request-cart.ts|    substitutionPolicy: policy,
    catalogProductId: asCatalogProduct|    catalogProductId: asCatalogProduct"
  "submission broadens exact to vendor_may_vary|src/supply-requests/staff-request-cart.ts|    substitutionPolicy: policy,
    catalogProductId: asCatalogProduct|    substitutionPolicy: policy === \"exact\" ? \"vendor_may_vary\" : policy,
    catalogProductId: asCatalogProduct"
  "submission keeps a vendor listing on a flexible line|src/supply-requests/staff-request-cart.ts|  const keepsListing = policy === null|  const keepsListing = true as boolean; void null"
  "concept line submitted as alternatives (treated as a chosen product)|src/supply-requests/staff-request-cart.ts|      substitutionPolicy: \"concept_only\",
      catalogProductId: null,
      catalogConceptId: item.catalogConceptId,|      substitutionPolicy: \"approved_alternatives\",
      catalogProductId: null,
      catalogConceptId: item.catalogConceptId,"
  "new catalog product defaults to vendor_may_vary|src/supply-requests/staff-request-cart.ts|substitutionPolicy: catalogOnly ? \"exact\" : null|substitutionPolicy: catalogOnly ? \"vendor_may_vary\" : null"
  "Request Again turns a flexible line into free text|src/supply-requests/staff-workspace.ts|    const availability = classifyFlexibleLine(item, lookups);
    const available = availability.status === \"available\";|    if (policy) return { lineId: item.id, name: item.name, quantity: item.quantity, availability: { status: \"custom\" } as LineAvailability, selection: null, freeTextItem: item.name, intent: null, concept: null };
    const availability = classifyFlexibleLine(item, lookups);
    const available = availability.status === \"available\";"
  "Request Again drops the policy|src/supply-requests/staff-workspace.ts|    const intent: StaffRequestIntent = {
      substitutionPolicy: policy,|    const intent: StaffRequestIntent = {
      substitutionPolicy: null,"
  "Request Again drops required certifications|src/supply-requests/staff-workspace.ts|      requiredCertificationCodes: normalizeCertificationCodes(item.requiredCertificationCodes),
    };
    const catalogOnly|      requiredCertificationCodes: [],
    };
    const catalogOnly"
  "Request Again ignores unmet certifications|src/supply-requests/staff-workspace.ts|    if (!required.every((code) => held.includes(code))) {|    if (false) {"
  "Request Again accepts an unavailable concept|src/supply-requests/staff-workspace.ts|    if (item.catalogAvailability !== \"requestable\" && item.catalogAvailability !== \"limited\") {|    if (false) {"
  "concept shown to reviewers as an approval|src/supply-requests/request-intent.ts|  concept_only: \"Any approved product\",|  concept_only: \"Approved\","
  "certification contradiction allowed|src/supply-requests/request-intent.ts|      return \"certifications_not_held\";|      return null;"
  "concept line shown as a custom item|src/supply-requests/admin-request-inbox.ts|    item.catalogConceptId,|"
  "price column accepted from the server|src/supply-requests/requester-discovery.ts|    match_tier: z.number().int().nullable(),
  })
  .strict();|    match_tier: z.number().int().nullable(),
  })
  .passthrough();"
  "multi-vendor product keeps one vendor's listing|src/supply-requests/requester-discovery.ts|  const catalogOnly = row.result_type === \"catalog_product\" && multiListing;|  const catalogOnly = false;"
  "B1: loader ignores the listing's catalog product|src/lib/supply-requests.functions.ts|      linkedCatalogProductId(row) ??
      (row.substitution_policy !== null && row.catalog_vendor_product_id
        ? (listingCatalogProductById.get(row.catalog_vendor_product_id) ?? null)
        : null);|      linkedCatalogProductId(row);"
  "B1: loader does not read the listing's catalog product|src/lib/supply-requests.functions.ts|.select(\"id,catalog_product_id,vendor_sku,|.select(\"id,vendor_sku,"
  "B1: saved exact on a listing opens as a refused choice|src/supply-requests/request-intent.ts|  return policy === \"exact\" && !allowed.includes(\"exact\") && allowed.includes(null)|  return false"
  "B1: unchanged sheet save rewrites exact to legacy|src/supply-requests/request-intent.ts|  return chosen === null && saved === \"exact\" ? \"exact\" : chosen;|  return chosen;"
  "B2: vendor flexibility re-enabled for unlinked products|src/supply-requests/request-intent.ts|  if (identity.exactCatalogProductId !== null) {
    return [null, \"vendor_may_vary\", ...alternatives];|  if (identity.productId !== null ? true : identity.exactCatalogProductId !== null) {
    return [null, \"vendor_may_vary\", ...alternatives];"
  "B2: saved unlinked flexible line silently downgraded to exact|src/supply-requests/request-intent.ts|  return policy === \"exact\" && !allowed.includes(\"exact\") && allowed.includes(null)|  return (policy === \"exact\" ? true : !allowed.includes(policy)) && !allowed.includes(\"exact\") && allowed.includes(null)"
  "B2: saved unlinked flexible line not explained|src/supply-requests/request-intent.ts|    return VENDOR_FLEX_UNLINKED_NOTICE;|    return null;"
  "B2: Request Again copies an unlinked flexible line|src/supply-requests/staff-workspace.ts|    return { status: \"unavailable\", reason: VENDOR_FLEX_UNLINKED_REASON };|    void VENDOR_FLEX_UNLINKED_REASON;"
)

apply_mutation() { # source target spec-without-name
  python3 - "$1" "$2" "$3" <<'PY'
import sys
source, target, spec = sys.argv[1:4]
text = open(source).read()
parts = spec.split("|")
assert len(parts) % 2 == 0, "mutant spec needs text/replacement pairs"
for old, new in zip(parts[0::2], parts[1::2]):
    if text.count(old) != 1:
        sys.exit(f"mutant text found {text.count(old)} times: {old[:80]!r}")
    text = text.replace(old, new)
open(target, "w").write(text)
PY
}

total=0
survived=0

# ---- Client mutants ---------------------------------------------------------------------
# A copy of the client sources; each mutant edits one file in the copy and runs the unit tests.
mkdir -p "$work/client"
cp -R "$root/src" "$root/tests" "$root/package.json" "$root/tsconfig.json" "$work/client/"
ln -s "$root/node_modules" "$work/client/node_modules"

run_unit_tests() {
  (cd "$work/client" && node --test "${unit_tests[@]}") >"$work/unit.out" 2>&1
}

if ! run_unit_tests; then
  echo "FAIL - the unmutated client fails the unit tests"
  tail -40 "$work/unit.out"
  exit 1
fi
echo "ok - unmutated client passes the unit tests"

for spec in "${ts_mutants[@]}"; do
  name="${spec%%|*}"
  rest="${spec#*|}"
  file="${rest%%|*}"
  pairs="${rest#*|}"
  total=$((total + 1))
  cp "$root/$file" "$work/original"
  if ! apply_mutation "$root/$file" "$work/client/$file" "$pairs" 2>"$work/err"; then
    echo "SETUP ERROR - $name: $(cat "$work/err")"
    survived=$((survived + 1))
    continue
  fi
  if run_unit_tests; then
    echo "SURVIVED - $name"
    survived=$((survived + 1))
  elif grep -q 'ERR_ASSERTION' "$work/unit.out"; then
    echo "KILLED - $name: $(grep -m1 '✖' "$work/unit.out" | sed 's/^ *//' | head -c 160)"
  else
    echo "SETUP ERROR - $name: $(grep -m1 -E 'Error' "$work/unit.out" | head -c 160)"
    survived=$((survived + 1))
  fi
  cp "$work/original" "$work/client/$file"
done

# ---- SQL mutants ------------------------------------------------------------------------
if [ -z "$template" ]; then
  echo "(SQL mutants skipped: no template database given)"
else
  run_mutant() {
    local name="$1" sql="$2"
    psql -q -d postgres -c "DROP DATABASE IF EXISTS $db" >/dev/null
    psql -q -d postgres -c "CREATE DATABASE $db TEMPLATE $template" >/dev/null
    if ! psql -q -v ON_ERROR_STOP=1 -d "$db" -f "$sql" >/dev/null 2>"$work/err"; then
      echo "SETUP ERROR - $name: $(grep -m1 -o 'ERROR: .*' "$work/err" | head -c 160)"
      return 2
    fi
    : >"$work/err"
    psql -q -v ON_ERROR_STOP=1 -d "$db" -o /dev/null -f "$suite" >/dev/null 2>>"$work/err" || true
    psql -q -d postgres -c "DROP DATABASE IF EXISTS $db" >/dev/null
  }

  run_mutant "unmutated" "$migration"
  if grep -q 'ERROR' "$work/err"; then
    echo "FAIL - the unmutated migration fails the suite: $(grep -m1 -o 'ERROR: .*' "$work/err")"
    exit 1
  fi
  echo "ok - unmutated migration passes the suite"

  for spec in "${sql_mutants[@]}"; do
    name="${spec%%|*}"
    total=$((total + 1))
    if ! apply_mutation "$migration" "$work/mutant.sql" "${spec#*|}" 2>"$work/err"; then
      echo "SETUP ERROR - $name: $(cat "$work/err")"
      survived=$((survived + 1))
      continue
    fi
    if ! run_mutant "$name" "$work/mutant.sql"; then
      survived=$((survived + 1))
      continue
    fi
    if grep -q 'Check [0-9]*[a-z]* failed' "$work/err"; then
      echo "KILLED - $name: $(grep -m1 -o 'Check [0-9]*[a-z]* failed[^:]*' "$work/err")"
    else
      echo "SURVIVED - $name: $(grep -m1 -o 'ERROR: .*' "$work/err" | head -c 160)"
      survived=$((survived + 1))
    fi
  done
fi

echo "$((total - survived))/$total mutants killed"
[ "$survived" -eq 0 ]
