#!/usr/bin/env bash
# Phase 7F.1B mutation check. Proves the two behavior suites fail when a safety rule of the
# migration is removed or weakened. Disposable databases only: never point this at
# production.
#
# Usage:
#   supabase/tests/phase7f1b_mutation_check.sh <template_database>
#
# <template_database> must have every migration BEFORE
# 20261201120000_phase7f1b_vendor_offers_request_intent.sql applied and no open
# connections. For each mutant the script creates a database from the template, applies
# the mutated migration, runs both suites and drops the database. Connection settings come
# from PGHOST/PGPORT/PGUSER/PGPASSWORD; the user needs CREATEDB. A mutant only counts as
# killed when a suite check fails ("Check N failed"), never on a syntax or setup error.
#
# Not mutated, because no caller can observe it (defense in depth): the access check at the
# start of get_product_offer_context. Its nested list_vendor_offers call makes the same
# check, so the read is refused either way; that nested check IS mutated below.
set -euo pipefail

template="${1:?usage: $0 <template_database>}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
migration="$root/supabase/migrations/20261201120000_phase7f1b_vendor_offers_request_intent.sql"
suites=("$root/supabase/tests/phase7f1b_request_intent_behavior.sql" "$root/supabase/tests/phase7f1b_vendor_offers_behavior.sql")
work="$(mktemp -d)"
db="phase7f1b_mutant_$$"
trap 'psql -q -d postgres -c "DROP DATABASE IF EXISTS $db" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT

# name | exact text in the migration (must occur once) | replacement [| text | replacement ...]
mutants=(
  "offer reads: organization filter removed|    WHERE listed.organization_id = _organization_id
      AND listed.catalog_vendor_product_id = ANY (_listing_ids)|    WHERE listed.catalog_vendor_product_id = ANY (_listing_ids)"
  "list: staff allowed|  PERFORM public.financial_assert_access(_organization_id, false);
  SELECT * INTO _target
  FROM public.vendor_offer_target(_organization_id, _product_id, _catalog_product_id);

  WITH offers|  IF NOT public.is_org_member(_organization_id, auth.uid()) THEN RAISE EXCEPTION 'no' USING ERRCODE = '42501'; END IF;
  SELECT * INTO _target
  FROM public.vendor_offer_target(_organization_id, _product_id, _catalog_product_id);

  WITH offers"
  "list: access check removed (cross-organization reads)|  PERFORM public.financial_assert_access(_organization_id, false);
  SELECT * INTO _target
  FROM public.vendor_offer_target(_organization_id, _product_id, _catalog_product_id);

  WITH offers|  SELECT * INTO _target
  FROM public.vendor_offer_target(_organization_id, _product_id, _catalog_product_id);

  WITH offers"
  "read: cross-organization product accepted|    WHERE product.id = _product_id AND product.organization_id = _organization_id;
    IF NOT FOUND|    WHERE product.id = _product_id;
    IF NOT FOUND"
  "offers table keeps authenticated privileges|REVOKE ALL PRIVILEGES ON TABLE public.vendor_offer_sources, public.vendor_offers
  FROM PUBLIC, anon, authenticated, service_role;|REVOKE ALL PRIVILEGES ON TABLE public.vendor_offer_sources, public.vendor_offers
  FROM PUBLIC, anon, service_role;"
  "offers table keeps service_role privileges|REVOKE ALL PRIVILEGES ON TABLE public.vendor_offer_sources, public.vendor_offers
  FROM PUBLIC, anon, authenticated, service_role;|REVOKE ALL PRIVILEGES ON TABLE public.vendor_offer_sources, public.vendor_offers
  FROM PUBLIC, anon, authenticated;"
  "offers RLS off|ALTER TABLE public.vendor_offers ENABLE ROW LEVEL SECURITY;
|"
  "import callable by signed-in users|REVOKE ALL ON FUNCTION public.record_vendor_offers(uuid, jsonb, jsonb, uuid) FROM PUBLIC, anon, authenticated;|REVOKE ALL ON FUNCTION public.record_vendor_offers(uuid, jsonb, jsonb, uuid) FROM PUBLIC, anon;"
  "withdrawal callable by signed-in users|REVOKE ALL ON FUNCTION public.withdraw_vendor_offers(uuid, uuid[], text) FROM PUBLIC, anon, authenticated;|REVOKE ALL ON FUNCTION public.withdraw_vendor_offers(uuid, uuid[], text) FROM PUBLIC, anon;"
  "internal offer rows callable|REVOKE ALL ON FUNCTION public.vendor_offer_rows(uuid, uuid[], uuid[], date)
  FROM PUBLIC, anon, authenticated, service_role;|ALTER FUNCTION public.vendor_offer_rows(uuid, uuid[], uuid[], date) SECURITY DEFINER;"
  "anon can call the list|REVOKE ALL ON FUNCTION public.list_vendor_offers(uuid, uuid, uuid, uuid, boolean, integer, integer)
  FROM PUBLIC, anon, service_role;|REVOKE ALL ON FUNCTION public.list_vendor_offers(uuid, uuid, uuid, uuid, boolean, integer, integer)
  FROM service_role;"
  "import copies the account price to the global listing|    _inserted := _inserted + 1;|    UPDATE public.catalog_vendor_products SET source_catalog_price = _price, currency_code = 'USD' WHERE id = _catalog_vendor_product_id;
    _inserted := _inserted + 1;"
  "global attributes may hold prices|ADD CONSTRAINT catalog_products_attributes_no_price CHECK (
    NOT|ADD CONSTRAINT catalog_products_attributes_no_price CHECK (
    true OR NOT"
  "import rewrites historical purchase evidence|    _inserted := _inserted + 1;|    UPDATE public.inventory_price_history SET unit_price = _price WHERE organization_id = _organization_id AND vendor_id = _vendor_id;
    _inserted := _inserted + 1;"
  "read model presents an offer as a purchase|          'paidUnitPrice', recent.price,|          'paidUnitPrice', COALESCE((SELECT max(offered.price) FROM public.vendor_offers offered WHERE offered.organization_id = _organization_id), recent.price),"
  "import accepts an unlinked catalog|        AND vendor.catalog_vendor_id = _catalog_vendor_id
        AND vendor.active;
      IF NOT FOUND|        AND vendor.active
      ORDER BY (vendor.catalog_vendor_id = _catalog_vendor_id) DESC NULLS LAST, vendor.id LIMIT 1;
      IF NOT FOUND"
  "import accepts an inactive vendor|        AND vendor.catalog_vendor_id = _catalog_vendor_id
        AND vendor.active;
      IF NOT FOUND|        AND vendor.catalog_vendor_id = _catalog_vendor_id;
      IF NOT FOUND"
  "import accepts an inactive source vendor|vendor.organization_id = _organization_id AND vendor.active
  ) THEN|vendor.organization_id = _organization_id
  ) THEN"
  "import ignores the source's vendor|IF _source_row.vendor_id IS NOT NULL AND _source_row.vendor_id <> _vendor_id THEN|IF false THEN"
  "import accepts any importer|IF _imported_by IS NOT NULL AND NOT public.is_org_admin(_organization_id, _imported_by) THEN|IF false THEN"
  "unknown offer fields ignored|'availabilityStatus', 'effectiveFrom', 'effectiveTo'] <> '{}'::jsonb THEN|'availabilityStatus', 'effectiveFrom', 'effectiveTo'] IS NULL THEN"
  "future observations accepted|IF _observed_at > now() + interval '5 minutes' THEN|IF false THEN"
  "re-running one file creates a new source|CASE WHEN _sha256 IS NOT NULL THEN '{}'::jsonb ELSE jsonb_build_object(|CASE WHEN false THEN '{}'::jsonb ELSE jsonb_build_object("
  "a new crawl reuses the old source|      'observedAt', extract(epoch FROM _observed_at)::text) END|      'observedAt', NULL) END"
  "idempotency depends on number format|_price := trim_scale((_offer->>'price')::numeric);|_price := (_offer->>'price')::numeric;"
  "a changed price counts as the same offer|'price', _price::text, 'currency'|'currency'"
  "a relinked SKU duplicates its offers|        AND existing.vendor_product_id = _alias_vendor_product_id|        AND existing.vendor_product_id = _vendor_product_id"
  "offer ignores the source effective date|COALESCE((_offer->>'effectiveFrom')::date, _source_row.effective_date)|(_offer->>'effectiveFrom')::date"
  "offers can be overwritten|  IF (to_jsonb(NEW) - _mutable) IS DISTINCT FROM (to_jsonb(OLD) - _mutable) THEN|  IF false THEN"
  "withdrawn offers can be revived|IF NOT OLD.active OR NEW.active THEN|IF false THEN"
  "another organization can withdraw|WHERE offer.id = requested.id AND offer.organization_id = _organization_id|WHERE offer.id = requested.id"
  "withdrawal promotes older evidence|    WHERE listed.organization_id = _organization_id
      AND listed.catalog_vendor_product_id = ANY (_listing_ids)|    WHERE listed.organization_id = _organization_id AND listed.active
      AND listed.catalog_vendor_product_id = ANY (_listing_ids)"
  "withdrawn offers listed by default|(listed.active AND listed.is_latest)|listed.is_latest"
  "superseded offers listed by default|(listed.active AND listed.is_latest)|listed.active"
  "a future price list hides the present one|          COALESCE(found.effective_from > _as_of, false)
|          false
"
  "expired offers look open|WHEN ranked.effective_to < _as_of THEN 'expired'|WHEN false THEN 'expired'"
  "zero or NaN price accepted|CHECK (price > 0 AND price < 1000000000)|CHECK (price >= 0)"
  "quote without a reference accepted|CHECK ((offer_type = 'quote') = (quote_reference IS NOT NULL))|CHECK (true)"
  "a vendor with offers can be deleted|  CONSTRAINT vendor_offers_vendor_org_fk
    FOREIGN KEY (vendor_id, organization_id) REFERENCES public.vendors (id, organization_id),||  CONSTRAINT vendor_offer_sources_vendor_org_fk
    FOREIGN KEY (vendor_id, organization_id) REFERENCES public.vendors (id, organization_id),||REFERENCES public.vendor_products (id, organization_id),|REFERENCES public.vendor_products (id, organization_id) ON DELETE CASCADE,"
  "constraint: concept_only without a concept|        catalog_concept_id IS NOT NULL
        AND free_text_item IS NULL|        free_text_item IS NULL"
  "writer: concept_only without a concept|ELSIF _policy IN ('approved_alternatives', 'concept_only') AND _catalog_concept_id IS NULL THEN|ELSIF false THEN"
  "constraint: vendor_may_vary without an exact product|        AND (catalog_product_id IS NOT NULL) <> (product_id IS NOT NULL)
|"
  "writer: vendor_may_vary with an unlinked inventory item|       AND _product_id IS NULL AND _catalog_product_id IS NULL THEN|       AND false THEN"
  "writer: exactly one product identity not required|    ELSIF _policy <> 'concept_only' AND (_catalog_product_id IS NOT NULL) = (|    ELSIF false AND (_catalog_product_id IS NOT NULL) = ("
  "writer: vendor listing with a flexible vendor|      _vendor_product_id IS NOT NULL OR _catalog_vendor_product_id IS NOT NULL
    ) THEN
      RAISE EXCEPTION 'A vendor-specific|      false
    ) THEN
      RAISE EXCEPTION 'A vendor-specific"
  "constraint: intent columns on legacy lines|        catalog_product_id IS NULL
        AND catalog_concept_id IS NULL
        AND required_certification_codes IS NULL
        AND (
          (
|        (
          (
"
  "certifications: preferred-product check skipped entirely|    IF _certification_codes IS NOT NULL
       AND _policy IN ('exact', 'vendor_may_vary', 'approved_alternatives') THEN|    IF false AND _certification_codes IS NOT NULL
       AND _policy IN ('exact', 'vendor_may_vary', 'approved_alternatives') THEN"
  "certifications: ANY required certification is enough|          WHERE held.catalog_product_id = selected.catalog_product_id
            AND held.certification_code = required.code|          WHERE held.catalog_product_id = selected.catalog_product_id
            AND held.certification_code = ANY (_certification_codes)"
  "certifications: expired certification accepted|            AND held.active
            AND (held.expires_at IS NULL OR held.expires_at >= now())|            AND held.active"
  "certifications: inactive product certification accepted|            AND held.active
            AND (held.expires_at IS NULL OR held.expires_at >= now())|            AND (held.expires_at IS NULL OR held.expires_at >= now())"
  "certifications: alternatives check concept membership only|       AND _policy IN ('exact', 'vendor_may_vary', 'approved_alternatives') THEN|       AND _policy IN ('exact', 'vendor_may_vary') THEN"
  "certifications: vendor_may_vary skips the exact product|       AND _policy IN ('exact', 'vendor_may_vary', 'approved_alternatives') THEN|       AND _policy IN ('exact', 'approved_alternatives') THEN"
  "certifications: a line without a catalog product passes|      IF cardinality(_certified_product_ids) = 0 OR EXISTS (|      IF EXISTS ("
  "certifications: organization product's catalog link ignored|         WHERE product.id = _product_id AND product.organization_id = _organization_id),
        (SELECT listing.catalog_product_id|         WHERE false),
        (SELECT listing.catalog_product_id"
  "certifications: listing's catalog product ignored|         WHERE listing.id = _catalog_vendor_product_id)
      ], NULL)|         WHERE false)
      ], NULL)"
  "constraint: empty certification list|cardinality(required_certification_codes) BETWEEN 1 AND 10|cardinality(required_certification_codes) BETWEEN 0 AND 10|pg_catalog.array_ndims(required_certification_codes) IS NOT DISTINCT FROM 1|true"
  "unlinked listing accepted on request lines|            AND organization_vendor.catalog_vendor_id = catalog_vendor.id
        );|        );"
  "unlinked catalog product accepted on request lines|    IF _catalog_product_id IS NOT NULL
       AND NOT public.organization_can_request_catalog_product(_organization_id, _catalog_product_id) THEN|    IF false THEN"
  "request scope uses every organization's vendors|     AND organization_vendor.organization_id = _organization_id
     AND organization_vendor.active = true
    WHERE catalog_product.id|     AND organization_vendor.active = true
    WHERE catalog_product.id"
  "request scope accepts an inactive vendor|     AND organization_vendor.organization_id = _organization_id
     AND organization_vendor.active = true
    WHERE catalog_product.id|     AND organization_vendor.organization_id = _organization_id
    WHERE catalog_product.id"
  "request scope accepts discontinued listings|     AND listing.active = true
     AND listing.discontinued = false
|"
  "concept outside the organization's catalogs accepted|        AND public.organization_can_request_catalog_product(_organization_id, link.catalog_product_id)
|"
  "inactive concept accepted|        AND concept.active
|"
  "alternatives without a concept link accepted|    IF _policy = 'approved_alternatives' AND NOT EXISTS (|    IF false AND NOT EXISTS ("
  "inactive certification accepted|WHERE certification.code = required.code AND certification.active|WHERE certification.code = required.code"
  "certification requirement dropped|      _catalog_concept_id,
      _certification_codes
|      _catalog_concept_id,
      NULL
"
  "old clients can erase intent|      AND NOT submitted.value ? 'substitutionPolicy'
|      AND false
"
  "the intent guard blocks legacy edits|      AND line.substitution_policy IS NOT NULL
|"
)

mutate() {
  python3 - "$migration" "$work/mutant.sql" "$1" <<'PY'
import sys
source, target, spec = sys.argv[1:4]
text = open(source).read()
parts = spec.split("|")[1:]
assert len(parts) % 2 == 0, "mutant spec needs text/replacement pairs"
for old, new in zip(parts[0::2], parts[1::2]):
    if text.count(old) != 1:
        sys.exit(f"mutant text found {text.count(old)} times: {old[:80]!r}")
    text = text.replace(old, new)
open(target, "w").write(text)
PY
}

run_mutant() {
  local name="$1" sql="$2"
  psql -q -d postgres -c "DROP DATABASE IF EXISTS $db" >/dev/null
  psql -q -d postgres -c "CREATE DATABASE $db TEMPLATE $template" >/dev/null
  if ! psql -q -v ON_ERROR_STOP=1 -d "$db" -f "$sql" >/dev/null 2>"$work/err"; then
    echo "SETUP ERROR - $name: $(grep -m1 -o 'ERROR: .*' "$work/err" | head -c 160)"
    return 2
  fi
  : >"$work/err"
  for suite in "${suites[@]}"; do
    psql -q -v ON_ERROR_STOP=1 -d "$db" -o /dev/null -f "$suite" >/dev/null 2>>"$work/err" || true
  done
  psql -q -d postgres -c "DROP DATABASE IF EXISTS $db" >/dev/null
}

# The unmutated migration must pass the suite.
run_mutant "unmutated" "$migration"
if grep -q 'ERROR' "$work/err"; then
  echo "FAIL - the unmutated migration fails the suite: $(grep -m1 -o 'ERROR: .*' "$work/err")"
  exit 1
fi
echo "ok - unmutated migration passes the suite"

total=0
survived=0
for spec in "${mutants[@]}"; do
  name="${spec%%|*}"
  total=$((total + 1))
  mutate "$spec"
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

echo "$((total - survived))/$total mutants killed"
[ "$survived" -eq 0 ]
