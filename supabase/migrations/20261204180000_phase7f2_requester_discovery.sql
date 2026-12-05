-- Phase 7F.2: Requester product discovery and flexible request reads.
--
-- Read-only and additive. No table, column, index, policy, trigger or row changes. The
-- request writer (replace_supply_request_items) and its old-client guard are unchanged: this
-- migration only adds what a requester needs to find and name products, and better names
-- for request lines in four existing read functions.
--
-- Requester reads (authenticated; the caller must be an active member of the organization):
--   * search_requestable_products       concepts matching the words, then one row per exact
--                                       product: a catalog product sold by several vendors is
--                                       one row; an organization product linked to it
--                                       represents it (so its request keeps today's identity).
--                                       Built on search_supply_request_products_with_signals
--                                       (today's staff search), so SKU, typo, phrase, token,
--                                       Saved and Phase 7F.1A catalog scoping are exactly
--                                       today's. Rows that are not the same proven
--                                       catalog product are never merged, whatever their names.
--   * list_requestable_concept_products the exact products an organization can request in one
--                                       concept (catalog_product_concepts only).
--   * list_requestable_certification_types  certification types held by a requestable product.
--   * resolve_request_line_catalog_identities  names, certifications and availability of the
--                                       catalog products and concepts saved request lines
--                                       point at (labels, editing, Request Again).
-- None returns a price, offer, purchase history, account, quote, discount or shipping fact,
-- or any vendor offer data; attributes are limited to the Phase 7F.1A V1 keys.
--   * Concepts come only from catalog_product_concepts; nothing is inferred from names and
--     nothing is created. A concept is shown only when the organization can request at least
--     one of its products (the writer's rule).
--   * Certifications: active type, active row on that exact product, not expired now (the
--     writer's rule). A filter keeps only products holding every code. This is what the
--     catalog says today; fulfilment must check again.
--   * Availability is conservative and never real-time stock: requestable (an eligible
--     listing not reported unavailable), limited (every eligible listing was reported out of
--     stock or backordered), unavailable (no eligible listing).
--
-- Labels: list_financial_commitments, get_budget_purchasing_overview, get_budget_lineage and
-- notification_request_items keep their text except one expression each: where a line had
-- no organization product name and no free text they said 'Catalog item' / 'Item'; they now
-- use supply_request_item_display_label (catalog product, listing's catalog product,
-- inventory item, then "<concept> (any approved product)") before that fallback. Lines that
-- already had a name are labelled exactly as before.
--
-- Rollback: drop the new functions and re-run the four previous definitions (Phase 7E and
-- Phase 6C.3). Nothing is stored, so rollback is safe at any time.

BEGIN;

DO $preflight$
DECLARE
  _expected constant jsonb := '{
    "get_budget_lineage": "a29258520aa01df37cb7eae34c18c9d0",
    "get_budget_purchasing_overview": "468a654daaa35b7ab10fb54678e21836",
    "list_financial_commitments": "293d4cffb39dc972901cfe2975a4dc75",
    "notification_request_items": "23355bc792aae27c6873fd20c42e9adc"
  }';
  _problem text;
BEGIN
  IF pg_catalog.to_regprocedure('public.supply_request_product_search(uuid, text, integer)') IS NULL
     OR pg_catalog.to_regprocedure('public.organization_can_request_catalog_product(uuid, uuid)') IS NULL
     OR pg_catalog.to_regclass('public.catalog_product_concepts') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = 'public' AND table_name = 'supply_request_items'
                      AND column_name = 'substitution_policy') THEN
    RAISE EXCEPTION 'Phase 7F.2 requires Phase 7F.1A and Phase 7F.1B';
  END IF;
  IF pg_catalog.to_regprocedure('public.search_requestable_products(uuid, text, text[], integer)') IS NOT NULL THEN
    RAISE EXCEPTION 'Phase 7F.2 is already applied';
  END IF;
  -- The four label functions must be exactly the reviewed definitions this migration edits.
  SELECT pg_catalog.string_agg(expected.key, ', ' ORDER BY expected.key)
  INTO _problem
  FROM pg_catalog.jsonb_each_text(_expected) expected
  WHERE NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc proc
    WHERE proc.pronamespace = 'public'::regnamespace
      AND proc.proname = expected.key
      AND pg_catalog.md5(proc.prosrc) = expected.value
  ) OR (SELECT pg_catalog.count(*) FROM pg_catalog.pg_proc proc
        WHERE proc.pronamespace = 'public'::regnamespace AND proc.proname = expected.key) <> 1;
  IF _problem IS NOT NULL THEN
    RAISE EXCEPTION 'Phase 7F.2 expected the reviewed definitions of %', _problem;
  END IF;
END
$preflight$;

-- ---------------------------------------------------------------------------------------
-- Requester-safe helpers (internal: no client role may call them)
-- ---------------------------------------------------------------------------------------

-- The variant attributes a requester may see: the 7F.1A V1 keys with scalar values only.
-- Anything else (including any price-like key) is dropped.
CREATE FUNCTION public.requester_product_attributes(_attributes jsonb)
RETURNS jsonb
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT COALESCE(pg_catalog.jsonb_object_agg(attribute.key, attribute.value ORDER BY attribute.key), '{}'::jsonb)
  FROM pg_catalog.jsonb_each(COALESCE(_attributes, '{}'::jsonb)) attribute
  WHERE attribute.key IN ('size', 'flavor', 'color', 'side', 'width', 'length', 'net_weight',
                          'servings', 'count', 'model', 'body_region')
    AND pg_catalog.jsonb_typeof(attribute.value) IN ('string', 'number')
$$;
REVOKE ALL ON FUNCTION public.requester_product_attributes(jsonb) FROM PUBLIC, anon, authenticated, service_role;

-- Certifications an exact catalog product holds right now, under exactly the rule the request
-- writer enforces: active type, active row on that exact product, not expired at now().
CREATE FUNCTION public.requester_product_certifications(_catalog_product_id uuid)
RETURNS text[]
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT COALESCE(pg_catalog.array_agg(DISTINCT held.certification_code ORDER BY held.certification_code), '{}'::text[])
  FROM public.catalog_product_certifications held
  JOIN public.catalog_certification_types certification
    ON certification.code = held.certification_code AND certification.active
  WHERE held.catalog_product_id = _catalog_product_id
    AND held.active
    AND (held.expires_at IS NULL OR held.expires_at >= pg_catalog.now())
$$;
REVOKE ALL ON FUNCTION public.requester_product_certifications(uuid) FROM PUBLIC, anon, authenticated, service_role;

-- Validates a requester certification filter: NULL or empty means no filter; otherwise
-- active certification types only, at most 10, returned sorted and distinct.
CREATE FUNCTION public.requester_certification_filter(_codes text[])
RETURNS text[]
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
  _normalized text[];
BEGIN
  IF _codes IS NULL OR pg_catalog.cardinality(_codes) = 0 THEN
    RETURN NULL;
  END IF;
  IF pg_catalog.array_position(_codes, NULL) IS NOT NULL THEN
    RAISE EXCEPTION 'A certification filter is not available' USING ERRCODE = '22023';
  END IF;
  SELECT pg_catalog.array_agg(DISTINCT code ORDER BY code) INTO _normalized FROM pg_catalog.unnest(_codes) code;
  IF pg_catalog.cardinality(_normalized) > 10 OR EXISTS (
    SELECT 1 FROM pg_catalog.unnest(_normalized) requested(code)
    WHERE NOT EXISTS (
      SELECT 1 FROM public.catalog_certification_types certification
      WHERE certification.code = requested.code AND certification.active
    )
  ) THEN
    RAISE EXCEPTION 'A certification filter is not available' USING ERRCODE = '22023';
  END IF;
  RETURN _normalized;
END;
$$;
REVOKE ALL ON FUNCTION public.requester_certification_filter(text[]) FROM PUBLIC, anon, authenticated, service_role;

-- The listings through which an organization can request an exact catalog product (the
-- Phase 7F.1A listing rule used by organization_can_request_catalog_product), summarized
-- without any price: how many there are and a conservative availability word.
--   requestable  at least one eligible listing that its source did not report unavailable
--   limited      eligible listings exist, but every one was reported out of stock or backordered
--   unavailable  no eligible listing (inactive, discontinued or outside the organization's catalogs)
-- Availability is what a source said at some time, never real-time stock.
CREATE FUNCTION public.requester_product_availability(_organization_id uuid, _catalog_product_id uuid)
RETURNS TABLE (availability text, eligible_listing_count integer)
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT
    CASE
      WHEN pg_catalog.count(listing.id) = 0 THEN 'unavailable'
      WHEN pg_catalog.bool_or(listing.availability_status IS NULL
                              OR listing.availability_status NOT IN ('out_of_stock', 'backorder', 'discontinued'))
        THEN 'requestable'
      ELSE 'limited'
    END,
    pg_catalog.count(listing.id)::integer
  FROM public.catalog_products catalog_product
  LEFT JOIN public.catalog_vendor_products listing
    ON listing.catalog_product_id = catalog_product.id
   AND listing.active
   AND NOT listing.discontinued
   AND catalog_product.active
   AND EXISTS (
     SELECT 1
     FROM public.catalog_vendors catalog_vendor
     JOIN public.vendors organization_vendor
       ON organization_vendor.catalog_vendor_id = catalog_vendor.id
      AND organization_vendor.organization_id = _organization_id
      AND organization_vendor.active
     WHERE catalog_vendor.id = listing.catalog_vendor_id
       AND catalog_vendor.active
   )
  WHERE catalog_product.id = _catalog_product_id
$$;
REVOKE ALL ON FUNCTION public.requester_product_availability(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;

-- Active concepts an exact catalog product is explicitly linked to (catalog_product_concepts),
-- that the organization can request at least one product of. Never inferred from names.
CREATE FUNCTION public.requester_product_concepts(_organization_id uuid, _catalog_product_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('id', concept.id, 'name', concept.name)
                                       ORDER BY pg_catalog.lower(concept.name), concept.id), '[]'::jsonb)
  FROM public.catalog_product_concepts link
  JOIN public.catalog_concepts concept ON concept.id = link.concept_id AND concept.active
  WHERE link.catalog_product_id = _catalog_product_id
    AND (public.organization_can_request_catalog_product(_organization_id, _catalog_product_id) OR EXISTS (
      SELECT 1 FROM public.catalog_product_concepts member
      WHERE member.concept_id = concept.id
        AND public.organization_can_request_catalog_product(_organization_id, member.catalog_product_id)
    ))
$$;
REVOKE ALL ON FUNCTION public.requester_product_concepts(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;

-- The members of some concepts an organization can request, in one set-based pass (a concept
-- can hold thousands of products, so nothing here is checked one product at a time). The
-- writer's rule: an active catalog product with an active, non-discontinued listing from an
-- active catalog vendor the organization has an active link to. Each row carries that
-- product's conservative availability (as requester_product_availability) and, when codes
-- are given, only products holding every one of them (as requester_product_certifications).
CREATE FUNCTION public.requester_concept_members(_organization_id uuid, _concept_ids uuid[], _certification_codes text[])
RETURNS TABLE (concept_id uuid, catalog_product_id uuid, availability text, eligible_listing_count integer)
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  WITH linked_vendors AS (
    SELECT organization_vendor.catalog_vendor_id
    FROM public.vendors organization_vendor
    JOIN public.catalog_vendors catalog_vendor
      ON catalog_vendor.id = organization_vendor.catalog_vendor_id
     AND catalog_vendor.active
    WHERE organization_vendor.organization_id = _organization_id
      AND organization_vendor.active
  ),
  certified AS (
    SELECT held.catalog_product_id
    FROM public.catalog_product_certifications held
    JOIN public.catalog_certification_types certification
      ON certification.code = held.certification_code AND certification.active
    WHERE _certification_codes IS NOT NULL
      AND held.certification_code = ANY (_certification_codes)
      AND held.active
      AND (held.expires_at IS NULL OR held.expires_at >= pg_catalog.now())
    GROUP BY held.catalog_product_id
    HAVING pg_catalog.count(DISTINCT held.certification_code) = pg_catalog.cardinality(_certification_codes)
  )
  SELECT
    link.concept_id,
    link.catalog_product_id,
    CASE
      WHEN pg_catalog.bool_or(listing.availability_status IS NULL
                              OR listing.availability_status NOT IN ('out_of_stock', 'backorder', 'discontinued'))
        THEN 'requestable'
      ELSE 'limited'
    END,
    pg_catalog.count(*)::integer
  FROM public.catalog_product_concepts link
  JOIN public.catalog_products catalog_product
    ON catalog_product.id = link.catalog_product_id
   AND catalog_product.active
  JOIN public.catalog_vendor_products listing
    ON listing.catalog_product_id = link.catalog_product_id
   AND listing.active
   AND NOT listing.discontinued
  WHERE link.concept_id = ANY (_concept_ids)
    AND listing.catalog_vendor_id IN (SELECT linked_vendors.catalog_vendor_id FROM linked_vendors)
    AND (_certification_codes IS NULL
         OR link.catalog_product_id IN (SELECT certified.catalog_product_id FROM certified))
  GROUP BY link.concept_id, link.catalog_product_id
$$;
REVOKE ALL ON FUNCTION public.requester_concept_members(uuid, uuid[], text[]) FROM PUBLIC, anon, authenticated, service_role;

-- One requester-facing row per exact product (catalog product, organization product or
-- product-less inventory item) from staff search rows. Shared by search and concept browse.
-- One requester-facing row per exact product (catalog product, organization product or
-- product-less inventory item) from staff search rows. Shared by search and concept browse.
-- result_key is the representative row's staff identity key (Saved Items use it); group_key
-- names the exact product. Signals (Saved, approved requests, purchases) are counts and
-- dates the staff search already returns; never a price.
CREATE FUNCTION public.requester_product_rows(_organization_id uuid, _rows jsonb, _certification_codes text[])
RETURNS TABLE (
  result_type text,
  result_key text,
  group_key text,
  rank integer,
  catalog_concept_id uuid,
  catalog_product_id uuid,
  product_id uuid,
  inventory_item_id uuid,
  vendor_product_id uuid,
  catalog_vendor_product_id uuid,
  identity_source text,
  display_name text,
  brand_name text,
  manufacturer text,
  vendor_name text,
  variant_detail text,
  package_display text,
  package_status text,
  pack_size text,
  unit text,
  attributes jsonb,
  certification_codes text[],
  availability text,
  eligible_listing_count integer,
  member_product_count integer,
  concepts jsonb,
  purchase_restriction text,
  reference_code text,
  is_saved boolean,
  approved_request_count integer,
  last_approved_at timestamptz,
  purchase_count integer,
  last_purchased_at timestamptz,
  match_tier integer
)
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  WITH base AS (
    SELECT
      (row_value->>'ord')::integer AS ord,
      row_value->>'result_key' AS base_key,
      row_value->>'identity_source' AS identity_source,
      row_value->>'product_name' AS product_name,
      row_value->>'manufacturer' AS manufacturer,
      row_value->>'vendor_name' AS vendor_name,
      row_value->>'vendor_sku' AS vendor_sku,
      row_value->>'package_display' AS package_display,
      row_value->>'package_status' AS package_status,
      row_value->>'pack_size' AS pack_size,
      NULLIF(row_value->>'inventory_item_id', '')::uuid AS inventory_item_id,
      NULLIF(row_value->>'product_id', '')::uuid AS product_id,
      NULLIF(row_value->>'vendor_product_id', '')::uuid AS vendor_product_id,
      NULLIF(row_value->>'catalog_vendor_product_id', '')::uuid AS catalog_vendor_product_id,
      NULLIF(row_value->>'catalog_product_id', '')::uuid AS listed_catalog_product_id,
      row_value->>'variant_detail' AS variant_detail,
      row_value->>'unit' AS unit,
      COALESCE((row_value->>'is_saved')::boolean, false) AS is_saved,
      COALESCE((row_value->>'approved_request_count')::integer, 0) AS approved_request_count,
      (row_value->>'last_approved_at')::timestamptz AS last_approved_at,
      COALESCE((row_value->>'purchase_count')::integer, 0) AS purchase_count,
      (row_value->>'last_purchased_at')::timestamptz AS last_purchased_at,
      (row_value->>'match_tier')::integer AS match_tier
    FROM pg_catalog.jsonb_array_elements(_rows) row_value
  ),
  resolved AS (
    -- The exact catalog product a row is: its listing's product, or the organization
    -- product's validated catalog link. Never a name match.
    SELECT base.*,
      COALESCE(listing.catalog_product_id, product.catalog_product_id, base.listed_catalog_product_id) AS exact_catalog_product_id
    FROM base
    LEFT JOIN public.catalog_vendor_products listing ON listing.id = base.catalog_vendor_product_id
    LEFT JOIN public.products product
      ON product.id = base.product_id AND product.organization_id = _organization_id
  ),
  keyed AS (
    SELECT resolved.*,
      CASE
        WHEN resolved.exact_catalog_product_id IS NOT NULL THEN 'catalog-product:' || resolved.exact_catalog_product_id
        WHEN resolved.product_id IS NOT NULL THEN 'organization-product:' || resolved.product_id
        ELSE 'row:' || resolved.base_key
      END AS group_key
    FROM resolved
  ),
  grouped AS (
    -- The organization's own product represents a group when it has one (its request keeps
    -- today's behaviour); otherwise the best-ranked row.
    SELECT DISTINCT ON (keyed.group_key)
      keyed.*,
      pg_catalog.min(keyed.ord) OVER (PARTITION BY keyed.group_key) AS group_rank,
      pg_catalog.min(keyed.match_tier) OVER (PARTITION BY keyed.group_key) AS group_tier,
      pg_catalog.bool_or(keyed.is_saved) OVER (PARTITION BY keyed.group_key) AS group_saved,
      (pg_catalog.min(COALESCE(keyed.package_display, '')) OVER (PARTITION BY keyed.group_key)
        <> pg_catalog.max(COALESCE(keyed.package_display, '')) OVER (PARTITION BY keyed.group_key)) AS packaging_varies,
      (pg_catalog.min(COALESCE(keyed.vendor_name, '')) OVER (PARTITION BY keyed.group_key)
        <> pg_catalog.max(COALESCE(keyed.vendor_name, '')) OVER (PARTITION BY keyed.group_key)) AS vendor_varies
    FROM keyed
    ORDER BY keyed.group_key, (keyed.product_id IS NULL), keyed.ord
  )
  SELECT
    CASE
      WHEN grouped.product_id IS NOT NULL THEN 'organization_product'
      WHEN grouped.exact_catalog_product_id IS NOT NULL THEN 'catalog_product'
      ELSE 'inventory_item'
    END,
    grouped.base_key,
    grouped.group_key,
    grouped.group_rank::integer,
    NULL::uuid,
    grouped.exact_catalog_product_id,
    grouped.product_id,
    grouped.inventory_item_id,
    grouped.vendor_product_id,
    grouped.catalog_vendor_product_id,
    grouped.identity_source,
    COALESCE(CASE WHEN grouped.product_id IS NULL THEN catalog_product.name END, grouped.product_name),
    brand.name,
    COALESCE(grouped.manufacturer, catalog_product.manufacturer),
    CASE WHEN grouped.vendor_varies THEN NULL ELSE grouped.vendor_name END,
    grouped.variant_detail,
    CASE WHEN grouped.packaging_varies THEN 'Packaging varies by vendor' ELSE grouped.package_display END,
    COALESCE(grouped.package_status, 'unknown'),
    grouped.pack_size,
    grouped.unit,
    public.requester_product_attributes(catalog_product.attributes),
    CASE WHEN grouped.exact_catalog_product_id IS NOT NULL
      THEN public.requester_product_certifications(grouped.exact_catalog_product_id) ELSE '{}'::text[] END,
    COALESCE(availability.availability, 'requestable'),
    availability.eligible_listing_count,
    NULL::integer,
    CASE WHEN grouped.exact_catalog_product_id IS NOT NULL
      THEN public.requester_product_concepts(_organization_id, grouped.exact_catalog_product_id) ELSE '[]'::jsonb END,
    CASE WHEN catalog_product.purchase_restriction IN ('licensed_professional', 'prescription', 'restricted')
      THEN catalog_product.purchase_restriction END,
    -- A SKU only identifies one vendor's listing: shown only when the group has one vendor.
    CASE WHEN grouped.vendor_varies THEN NULL ELSE grouped.vendor_sku END,
    grouped.group_saved,
    grouped.approved_request_count,
    grouped.last_approved_at,
    grouped.purchase_count,
    grouped.last_purchased_at,
    grouped.group_tier
  FROM grouped
  LEFT JOIN public.catalog_products catalog_product ON catalog_product.id = grouped.exact_catalog_product_id
  LEFT JOIN public.catalog_brands brand ON brand.id = catalog_product.brand_id
  LEFT JOIN LATERAL public.requester_product_availability(_organization_id, grouped.exact_catalog_product_id) availability
    ON grouped.exact_catalog_product_id IS NOT NULL
  WHERE _certification_codes IS NULL
     OR (grouped.exact_catalog_product_id IS NOT NULL
         AND public.requester_product_certifications(grouped.exact_catalog_product_id) @> _certification_codes)
$$;
REVOKE ALL ON FUNCTION public.requester_product_rows(uuid, jsonb, text[]) FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------------------
-- Requester-facing reads (authenticated, active members only; no prices of any kind)
-- ---------------------------------------------------------------------------------------

CREATE FUNCTION public.requester_assert_member(_organization_id uuid)
RETURNS void
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '42501';
  END IF;
  IF _organization_id IS NULL THEN
    RAISE EXCEPTION 'organization_id is required' USING ERRCODE = '22004';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.organization_memberships membership
    WHERE membership.organization_id = _organization_id
      AND membership.user_id = auth.uid()
      AND membership.active
  ) THEN
    RAISE EXCEPTION 'Not a member of this organization' USING ERRCODE = '42501';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.requester_assert_member(uuid) FROM PUBLIC, anon, authenticated, service_role;

-- Exact products an organization can request in one concept, as requester rows: the
-- organization's own product when it has an active, requestable one linked to the exact
-- catalog product (so the request keeps today's identity), otherwise the catalog product.
CREATE FUNCTION public.requester_concept_member_rows(_organization_id uuid, _concept_id uuid, _certification_codes text[], _limit integer)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
      'ord', member.ord,
      'result_key', CASE WHEN member.product_id IS NOT NULL
        THEN 'organization-product:' || member.product_id ELSE 'catalog-product:' || member.catalog_product_id END,
      'identity_source', CASE WHEN member.product_id IS NOT NULL THEN 'organization_product' ELSE 'global_catalog' END,
      'product_name', COALESCE(member.product_name, member.catalog_name),
      'manufacturer', member.manufacturer,
      'product_id', member.product_id,
      'catalog_product_id', member.catalog_product_id,
      'unit', member.unit,
      'is_saved', false
    ) ORDER BY member.ord), '[]'::jsonb)
  FROM (
    SELECT
      pg_catalog.row_number() OVER (ORDER BY catalog_product.normalized_name, catalog_product.id) AS ord,
      catalog_product.id AS catalog_product_id,
      catalog_product.name AS catalog_name,
      COALESCE(organization_product.manufacturer, catalog_product.manufacturer) AS manufacturer,
      organization_product.id AS product_id,
      organization_product.name AS product_name,
      organization_product.unit AS unit
    FROM public.requester_concept_members(_organization_id, ARRAY[_concept_id], _certification_codes) link
    JOIN public.catalog_concepts concept ON concept.id = link.concept_id AND concept.active
    JOIN public.catalog_products catalog_product ON catalog_product.id = link.catalog_product_id
    LEFT JOIN public.products organization_product
      ON organization_product.organization_id = _organization_id
     AND organization_product.catalog_product_id = catalog_product.id
     AND organization_product.active
     AND organization_product.staff_requestable
    -- Only the page being shown is turned into rows.
    ORDER BY catalog_product.normalized_name, catalog_product.id
    LIMIT _limit
  ) member
$$;
REVOKE ALL ON FUNCTION public.requester_concept_member_rows(uuid, uuid, text[], integer) FROM PUBLIC, anon, authenticated, service_role;

-- Requester search organized around what is being asked for: concepts that match the words,
-- then one row per exact product (the same catalog product from several vendors is one row).
-- Built on search_supply_request_products_with_signals (the staff search today), so exact
-- SKU, typo, phrase, token, Saved and catalog scoping behave exactly as they do now.
CREATE FUNCTION public.search_requestable_products(
  _organization_id uuid,
  _query text,
  _certification_codes text[] DEFAULT NULL,
  _limit integer DEFAULT 20
)
RETURNS TABLE (
  result_type text,
  result_key text,
  group_key text,
  rank integer,
  catalog_concept_id uuid,
  catalog_product_id uuid,
  product_id uuid,
  inventory_item_id uuid,
  vendor_product_id uuid,
  catalog_vendor_product_id uuid,
  identity_source text,
  display_name text,
  brand_name text,
  manufacturer text,
  vendor_name text,
  variant_detail text,
  package_display text,
  package_status text,
  pack_size text,
  unit text,
  attributes jsonb,
  certification_codes text[],
  availability text,
  eligible_listing_count integer,
  member_product_count integer,
  concepts jsonb,
  purchase_restriction text,
  reference_code text,
  is_saved boolean,
  approved_request_count integer,
  last_approved_at timestamptz,
  purchase_count integer,
  last_purchased_at timestamptz,
  match_tier integer
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _filter text[];
  _rows jsonb;
  _bounded_limit integer := LEAST(GREATEST(COALESCE(_limit, 20), 1), 50);
  _normalized_query text := public.normalize_catalog_text(_query);
BEGIN
  PERFORM public.requester_assert_member(_organization_id);
  _filter := public.requester_certification_filter(_certification_codes);

  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(search) || pg_catalog.jsonb_build_object('ord', search.ord)), '[]'::jsonb)
  INTO _rows
  FROM public.search_supply_request_products_with_signals(_organization_id, _query, 50) WITH ORDINALITY AS search(
    result_key, identity_source, product_name, manufacturer, vendor_name, vendor_sku, package_display,
    package_status, inventory_item_id, product_id, vendor_product_id, catalog_vendor_product_id,
    variant_detail, unit, pack_size, match_tier, is_saved, approved_request_count, last_approved_at,
    purchase_count, last_purchased_at, ord
  );

  RETURN QUERY
  WITH matched_concepts AS (
    SELECT concept.id, concept.name,
      CASE
        WHEN concept.normalized_name = _normalized_query
          OR EXISTS (SELECT 1 FROM public.catalog_concept_synonyms synonym
                     WHERE synonym.concept_id = concept.id AND synonym.normalized_synonym = _normalized_query) THEN 0
        WHEN concept.normalized_name LIKE _normalized_query || '%'
          OR (' ' || concept.normalized_name || ' ') LIKE ('% ' || _normalized_query || ' %') THEN 1
        WHEN EXISTS (SELECT 1 FROM public.catalog_concept_synonyms synonym
                     WHERE synonym.concept_id = concept.id
                       AND (synonym.normalized_synonym LIKE _normalized_query || '%'
                            OR (' ' || synonym.normalized_synonym || ' ') LIKE ('% ' || _normalized_query || ' %'))) THEN 2
        ELSE 3
      END AS concept_tier
    FROM public.catalog_concepts concept
    WHERE concept.active
      AND pg_catalog.length(_normalized_query) >= 2
      AND (
        concept.normalized_name LIKE _normalized_query || '%'
        OR (' ' || concept.normalized_name || ' ') LIKE ('% ' || _normalized_query || ' %')
        OR (pg_catalog.length(_normalized_query) >= 4
            AND extensions.word_similarity(_normalized_query, concept.normalized_name) >= 0.6)
        OR EXISTS (
          SELECT 1 FROM public.catalog_concept_synonyms synonym
          WHERE synonym.concept_id = concept.id
            AND (synonym.normalized_synonym LIKE _normalized_query || '%'
                 OR (' ' || synonym.normalized_synonym || ' ') LIKE ('% ' || _normalized_query || ' %')
                 OR (pg_catalog.length(_normalized_query) >= 4
                     AND extensions.word_similarity(_normalized_query, synonym.normalized_synonym) >= 0.6))
        )
      )
  ),
  concept_results AS (
    SELECT matched.id, matched.name, matched.concept_tier,
      pg_catalog.count(*)::integer AS member_count,
      CASE WHEN pg_catalog.bool_or(member.availability = 'requestable') THEN 'requestable' ELSE 'limited' END AS availability
    FROM matched_concepts matched
    JOIN public.requester_concept_members(
      _organization_id, ARRAY(SELECT matched_id.id FROM matched_concepts matched_id), _filter
    ) member ON member.concept_id = matched.id
    GROUP BY matched.id, matched.name, matched.concept_tier
    ORDER BY matched.concept_tier, pg_catalog.lower(matched.name), matched.id
    LIMIT 3
  )
  SELECT
    'concept'::text, 'concept:' || concept_result.id, 'concept:' || concept_result.id,
    (pg_catalog.row_number() OVER (ORDER BY concept_result.concept_tier, pg_catalog.lower(concept_result.name), concept_result.id))::integer - 100,
    concept_result.id, NULL::uuid, NULL::uuid, NULL::uuid, NULL::uuid, NULL::uuid, NULL::text,
    concept_result.name, NULL::text, NULL::text, NULL::text, NULL::text, NULL::text, NULL::text, NULL::text, NULL::text,
    '{}'::jsonb, '{}'::text[], concept_result.availability, NULL::integer, concept_result.member_count,
    '[]'::jsonb, NULL::text, NULL::text, false, 0, NULL::timestamptz, 0, NULL::timestamptz, NULL::integer
  FROM concept_results concept_result
  UNION ALL
  SELECT product_row.*
  FROM (
    SELECT * FROM public.requester_product_rows(_organization_id, _rows, _filter) row_value
    ORDER BY row_value.rank
    LIMIT _bounded_limit
  ) product_row
  ORDER BY 4;
END;
$$;
REVOKE ALL ON FUNCTION public.search_requestable_products(uuid, text, text[], integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.search_requestable_products(uuid, text, text[], integer) TO authenticated;

-- The exact products an organization can request within one concept.
CREATE FUNCTION public.list_requestable_concept_products(
  _organization_id uuid,
  _concept_id uuid,
  _certification_codes text[] DEFAULT NULL,
  _limit integer DEFAULT 50
)
RETURNS TABLE (
  result_type text,
  result_key text,
  group_key text,
  rank integer,
  catalog_concept_id uuid,
  catalog_product_id uuid,
  product_id uuid,
  inventory_item_id uuid,
  vendor_product_id uuid,
  catalog_vendor_product_id uuid,
  identity_source text,
  display_name text,
  brand_name text,
  manufacturer text,
  vendor_name text,
  variant_detail text,
  package_display text,
  package_status text,
  pack_size text,
  unit text,
  attributes jsonb,
  certification_codes text[],
  availability text,
  eligible_listing_count integer,
  member_product_count integer,
  concepts jsonb,
  purchase_restriction text,
  reference_code text,
  is_saved boolean,
  approved_request_count integer,
  last_approved_at timestamptz,
  purchase_count integer,
  last_purchased_at timestamptz,
  match_tier integer
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _filter text[];
BEGIN
  PERFORM public.requester_assert_member(_organization_id);
  _filter := public.requester_certification_filter(_certification_codes);
  IF _concept_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.catalog_concepts concept
    JOIN public.catalog_product_concepts link ON link.concept_id = concept.id
    WHERE concept.id = _concept_id AND concept.active
      AND public.organization_can_request_catalog_product(_organization_id, link.catalog_product_id)
  ) THEN
    RAISE EXCEPTION 'This product group is not available' USING ERRCODE = 'P0002';
  END IF;

  RETURN QUERY
  SELECT member_row.*
  FROM public.requester_product_rows(
    _organization_id,
    public.requester_concept_member_rows(_organization_id, _concept_id, _filter, LEAST(GREATEST(COALESCE(_limit, 50), 1), 100)),
    _filter
  ) member_row
  WHERE member_row.availability <> 'unavailable'
  ORDER BY member_row.rank;
END;
$$;
REVOKE ALL ON FUNCTION public.list_requestable_concept_products(uuid, uuid, text[], integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_requestable_concept_products(uuid, uuid, text[], integer) TO authenticated;

-- Certification types a requester can usefully filter or require: active types held (active,
-- unexpired) by at least one exact product the organization can request.
CREATE FUNCTION public.list_requestable_certification_types(_organization_id uuid)
RETURNS TABLE (code text, name text, issuing_body text, description text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.requester_assert_member(_organization_id);
  RETURN QUERY
  SELECT certification.code, certification.name, certification.issuing_body, certification.description
  FROM public.catalog_certification_types certification
  WHERE certification.active
    AND EXISTS (
      SELECT 1 FROM public.catalog_product_certifications held
      WHERE held.certification_code = certification.code
        AND held.active
        AND (held.expires_at IS NULL OR held.expires_at >= pg_catalog.now())
        AND public.organization_can_request_catalog_product(_organization_id, held.catalog_product_id)
    )
  ORDER BY pg_catalog.lower(certification.name), certification.code;
END;
$$;
REVOKE ALL ON FUNCTION public.list_requestable_certification_types(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_requestable_certification_types(uuid) TO authenticated;

-- Names and current requestability of the catalog products and concepts that saved request
-- lines point at, for labels, editing and Request Again. Never prices.
CREATE FUNCTION public.resolve_request_line_catalog_identities(
  _organization_id uuid,
  _catalog_product_ids uuid[] DEFAULT NULL,
  _concept_ids uuid[] DEFAULT NULL
)
RETURNS TABLE (
  identity_type text,
  id uuid,
  display_name text,
  brand_name text,
  manufacturer text,
  attributes jsonb,
  certification_codes text[],
  availability text,
  member_product_count integer,
  concepts jsonb
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.requester_assert_member(_organization_id);
  IF COALESCE(pg_catalog.cardinality(_catalog_product_ids), 0) > 100
     OR COALESCE(pg_catalog.cardinality(_concept_ids), 0) > 100 THEN
    RAISE EXCEPTION 'Too many catalog identities' USING ERRCODE = '22023';
  END IF;

  RETURN QUERY
  SELECT 'catalog_product'::text, catalog_product.id, catalog_product.name, brand.name, catalog_product.manufacturer,
    public.requester_product_attributes(catalog_product.attributes),
    public.requester_product_certifications(catalog_product.id),
    availability.availability, NULL::integer,
    public.requester_product_concepts(_organization_id, catalog_product.id)
  FROM public.catalog_products catalog_product
  LEFT JOIN public.catalog_brands brand ON brand.id = catalog_product.brand_id
  CROSS JOIN LATERAL public.requester_product_availability(_organization_id, catalog_product.id) availability
  WHERE catalog_product.id = ANY (COALESCE(_catalog_product_ids, '{}'::uuid[]))
    -- Only identities this organization could see: requestable now, or already on one of its requests.
    AND (availability.availability <> 'unavailable' OR EXISTS (
      SELECT 1 FROM public.supply_request_items item
      WHERE item.organization_id = _organization_id AND item.catalog_product_id = catalog_product.id))
  UNION ALL
  SELECT 'concept'::text, concept.id, concept.name, NULL::text, NULL::text, '{}'::jsonb, '{}'::text[],
    CASE
      WHEN NOT concept.active THEN 'unavailable'
      WHEN pg_catalog.bool_or(member.availability = 'requestable') THEN 'requestable'
      WHEN pg_catalog.count(member.catalog_product_id) > 0 THEN 'limited'
      ELSE 'unavailable'
    END,
    pg_catalog.count(member.catalog_product_id)::integer,
    '[]'::jsonb
  FROM public.catalog_concepts concept
  LEFT JOIN public.requester_concept_members(_organization_id, COALESCE(_concept_ids, '{}'::uuid[]), NULL) member
    ON member.concept_id = concept.id
  WHERE concept.id = ANY (COALESCE(_concept_ids, '{}'::uuid[]))
  GROUP BY concept.id, concept.name, concept.active
  HAVING pg_catalog.count(member.catalog_product_id) > 0 OR EXISTS (
    SELECT 1 FROM public.supply_request_items item
    WHERE item.organization_id = _organization_id AND item.catalog_concept_id = concept.id);
END;
$$;
REVOKE ALL ON FUNCTION public.resolve_request_line_catalog_identities(uuid, uuid[], uuid[]) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.resolve_request_line_catalog_identities(uuid, uuid[], uuid[]) TO authenticated;

-- The most specific name a saved request line has, for labels where the line has no
-- organization product name or free text: its exact catalog product, its listing's catalog
-- product, its inventory item, then its concept.
CREATE FUNCTION public.supply_request_item_display_label(_item public.supply_request_items)
RETURNS text
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT COALESCE(
    (SELECT NULLIF(pg_catalog.btrim(catalog_product.name), '') FROM public.catalog_products catalog_product
      WHERE catalog_product.id = _item.catalog_product_id),
    (SELECT NULLIF(pg_catalog.btrim(catalog_product.name), '') FROM public.catalog_vendor_products listing
      JOIN public.catalog_products catalog_product ON catalog_product.id = listing.catalog_product_id
      WHERE listing.id = _item.catalog_vendor_product_id),
    (SELECT NULLIF(pg_catalog.btrim(inventory_item.name), '') FROM public.inventory_items inventory_item
      WHERE inventory_item.id = _item.inventory_item_id AND inventory_item.organization_id = _item.organization_id),
    (SELECT NULLIF(pg_catalog.btrim(concept.name), '') || ' (any approved product)' FROM public.catalog_concepts concept
      WHERE concept.id = _item.catalog_concept_id)
  )
$$;
REVOKE ALL ON FUNCTION public.supply_request_item_display_label(public.supply_request_items) FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------------------
-- Request line labels: one expression each, otherwise the deployed definitions unchanged
-- ---------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.list_financial_commitments(_organization_id uuid, _from date, _to date, _bucket text DEFAULT 'all'::text, _limit integer DEFAULT 50, _offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM public.financial_assert_access(_organization_id, false);
  PERFORM public.financial_assert_range(_from, _to);
  IF _bucket IS NULL OR _bucket NOT IN ('all', 'open', 'received_not_settled') THEN
    RAISE EXCEPTION 'bucket must be all, open or received_not_settled' USING ERRCODE = '22023';
  END IF;
  IF _limit IS NULL OR _limit < 1 OR _limit > 200 OR _offset IS NULL OR _offset < 0 THEN
    RAISE EXCEPTION 'limit must be 1 to 200 and offset at least 0' USING ERRCODE = '22023';
  END IF;
  RETURN (
    WITH rows AS MATERIALIZED (
      SELECT * FROM public.financial_commitment_rows(_organization_id, _from, _to)
      WHERE _bucket = 'all' OR bucket = _bucket
    )
    SELECT jsonb_build_object(
      'bucket', _bucket,
      'totalCount', (SELECT count(*) FROM rows),
      'pricedAmount', (SELECT COALESCE(sum(amount) FILTER (WHERE pricing_status <> 'unpriced'), 0) FROM rows),
      'rows', COALESCE((
        SELECT jsonb_agg(jsonb_build_object(
          'commitmentId', page.commitment_id,
          'requestId', page.supply_request_id,
          'requestStatus', page.request_status,
          'bucket', page.bucket,
          'committedAt', page.committed_at,
          'commitmentDate', page.commitment_date,
          'amount', CASE WHEN page.pricing_status = 'unpriced' THEN NULL ELSE page.amount END,
          'pricingStatus', page.pricing_status,
          'itemCount', page.total_item_count,
          'pricedItemCount', page.priced_item_count,
          'teamName', (
            SELECT team.name FROM public.supply_requests request
            JOIN public.teams team ON team.id = request.team_id
            WHERE request.id = page.supply_request_id
          ),
          'itemLabel', (
            SELECT COALESCE(product.name, NULLIF(btrim(item.free_text_item), ''), public.supply_request_item_display_label(item), 'Catalog item')
            FROM public.supply_request_items item
            LEFT JOIN public.products product
              ON product.id = item.product_id AND product.organization_id = item.organization_id
            WHERE item.supply_request_id = page.supply_request_id
              AND item.organization_id = _organization_id
            ORDER BY item.created_at, item.id
            LIMIT 1
          )
        ) ORDER BY page.committed_at, page.commitment_id)
        FROM (
          SELECT * FROM rows ORDER BY committed_at, commitment_id LIMIT _limit OFFSET _offset
        ) page
      ), '[]'::jsonb)
    )
  );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.get_budget_purchasing_overview(_organization_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _is_owner boolean;
  _result jsonb;
BEGIN
  IF _organization_id IS NULL THEN
    RAISE EXCEPTION 'organization_id is required' USING ERRCODE = '22004';
  END IF;
  IF NOT COALESCE(public.is_org_admin(_organization_id, auth.uid()), false) THEN
    RAISE EXCEPTION 'Forbidden: owner or admin access required' USING ERRCODE = '42501';
  END IF;
  _is_owner := COALESCE(
    public.has_org_role(_organization_id, auth.uid(), ARRAY['owner']::public.org_role[]),
    false
  );

  WITH budget_rows AS (
    SELECT summary.*
    FROM public.organization_budgets budget
    CROSS JOIN LATERAL public.get_budget_summary(_organization_id, budget.id) summary
    WHERE budget.organization_id = _organization_id
      AND budget.active = true
  ),
  -- Settlement candidates: active commitments whose request is received or completed
  -- (Phase 7E "received, not settled"). Surfaced for review only.
  active_commitments AS (
    SELECT
      commitment.commitment_id AS id,
      commitment.supply_request_id,
      commitment.amount,
      commitment.pricing_status,
      commitment.total_item_count,
      commitment.committed_at,
      commitment.commitment_date,
      commitment.request_status,
      commitment.bucket = 'received_not_settled' AS settlement_candidate
    FROM public.financial_commitment_rows(_organization_id, NULL, NULL) commitment
  ),
  -- The newest 50 posted documents come straight off invoices_org_posted_spend_idx; only those
  -- are resolved, and the first 8 that count as spend are shown.
  recent_invoices AS (
    SELECT document.*
    FROM (
      SELECT invoice.id
      FROM public.invoices invoice
      WHERE _is_owner
        AND invoice.organization_id = _organization_id
        AND invoice.posted_at IS NOT NULL
      ORDER BY COALESCE(invoice.invoice_date, (invoice.posted_at AT TIME ZONE 'UTC')::date) DESC
      LIMIT 50
    ) candidate
    CROSS JOIN LATERAL public.financial_spend_rows(_organization_id, NULL, NULL, candidate.id) document
    WHERE document.counted
    ORDER BY document.spend_date DESC, document.posted_at DESC, document.invoice_id DESC
    LIMIT 8
  )
  SELECT jsonb_build_object(
    'organizationId', _organization_id,
    'viewerIsOwner', _is_owner,
    'budgets', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'budgetId', budget_row.budget_id,
        'budgetName', budget_row.budget_name,
        'periodStart', budget_row.period_start,
        'periodEnd', budget_row.period_end,
        'budgetAmount', budget_row.budget_amount,
        'actualSpend', budget_row.actual_spend,
        'committedSpend', budget_row.committed_spend,
        'availableAmount', budget_row.available_amount,
        'postedInvoiceCount', budget_row.posted_invoice_count,
        'activeCommitmentCount', budget_row.active_commitment_count,
        'incompleteCommitmentCount', budget_row.incomplete_commitment_count,
        'settlementCandidateCount', (
          SELECT count(*) FROM active_commitments candidate
          WHERE candidate.settlement_candidate
            AND candidate.commitment_date BETWEEN budget_row.period_start AND budget_row.period_end
        ),
        'settlementCandidateAmount', (
          SELECT COALESCE(SUM(candidate.amount), 0) FROM active_commitments candidate
          WHERE candidate.settlement_candidate
            AND candidate.commitment_date BETWEEN budget_row.period_start AND budget_row.period_end
        )
      ) ORDER BY budget_row.period_start DESC, budget_row.period_end DESC, budget_row.budget_id)
      FROM budget_rows budget_row
    ), '[]'::jsonb),
    'attention', jsonb_build_object(
      'awaitingApprovalCount', (
        SELECT count(*) FROM public.supply_requests request
        WHERE request.organization_id = _organization_id
          AND request.status IN ('submitted', 'under_review')
      ),
      'commitmentsToSettleCount', (
        SELECT count(*) FROM active_commitments WHERE settlement_candidate
      ),
      'commitmentsToSettleAmount', (
        SELECT COALESCE(SUM(amount), 0) FROM active_commitments WHERE settlement_candidate
      ),
      'unpricedCommitmentCount', (
        SELECT count(*) FROM active_commitments WHERE pricing_status <> 'fully_priced'
      ),
      'invoiceReviewCount', CASE WHEN _is_owner THEN (
        SELECT count(*) FROM public.invoice_processing_jobs job
        WHERE job.organization_id = _organization_id
          AND job.status = 'review_required'
      ) END
    ),
    'settlementCandidates', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'requestId', listed.supply_request_id,
        'requestStatus', listed.request_status,
        'committedAt', listed.committed_at,
        'amount', listed.amount,
        'pricingStatus', listed.pricing_status,
        'itemCount', listed.total_item_count,
        'itemLabel', (
          SELECT COALESCE(product.name, NULLIF(btrim(item.free_text_item), ''), public.supply_request_item_display_label(item), 'Catalog item')
          FROM public.supply_request_items item
          LEFT JOIN public.products product
            ON product.id = item.product_id AND product.organization_id = item.organization_id
          WHERE item.supply_request_id = listed.supply_request_id
            AND item.organization_id = _organization_id
          ORDER BY item.created_at, item.id
          LIMIT 1
        )
      ) ORDER BY listed.committed_at, listed.id)
      FROM (
        SELECT * FROM active_commitments WHERE settlement_candidate
        ORDER BY committed_at, id
        LIMIT 25
      ) listed
    ), '[]'::jsonb),
    'settlementCandidateLimit', 25,
    'recentPurchases', CASE WHEN _is_owner THEN COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'invoiceId', recent.invoice_id,
        'sourceFileId', recent.source_file_id,
        'vendorName', recent.vendor_name,
        'invoiceNumber', recent.document_number,
        'spendDate', recent.spend_date,
        'amount', recent.amount
      ) ORDER BY recent.spend_date DESC, recent.posted_at DESC, recent.invoice_id DESC)
      FROM recent_invoices recent
    ), '[]'::jsonb) END
  ) INTO _result;

  RETURN _result;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.get_budget_lineage(_organization_id uuid, _budget_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _budget public.organization_budgets%ROWTYPE;
  _is_owner boolean;
  _result jsonb;
BEGIN
  IF _organization_id IS NULL OR _budget_id IS NULL THEN
    RAISE EXCEPTION 'organization_id and budget_id are required' USING ERRCODE = '22004';
  END IF;
  IF NOT COALESCE(public.is_org_admin(_organization_id, auth.uid()), false) THEN
    RAISE EXCEPTION 'Forbidden: owner or admin access required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO _budget FROM public.organization_budgets budget
  WHERE budget.id = _budget_id AND budget.organization_id = _organization_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Budget not found' USING ERRCODE = 'P0002';
  END IF;
  _is_owner := COALESCE(
    public.has_org_role(_organization_id, auth.uid(), ARRAY['owner']::public.org_role[]),
    false
  );

  WITH commitments AS (
    SELECT
      commitment.commitment_id AS id,
      commitment.supply_request_id,
      commitment.committed_at,
      commitment.amount,
      commitment.pricing_status,
      commitment.total_item_count,
      commitment.request_status
    FROM public.financial_commitment_rows(_organization_id, _budget.period_start, _budget.period_end) commitment
  ),
  listed_commitments AS (
    SELECT * FROM commitments
    ORDER BY committed_at DESC, id DESC
    LIMIT 50
  ),
  posted AS (
    SELECT document.*
    FROM public.financial_spend_rows(_organization_id, _budget.period_start, _budget.period_end) document
    WHERE _is_owner AND document.counted
  ),
  listed_posted AS (
    SELECT * FROM posted ORDER BY spend_date DESC, invoice_id DESC LIMIT 50
  )
  SELECT jsonb_build_object(
    'budgetId', _budget.id,
    'commitmentCount', (SELECT count(*) FROM commitments),
    'commitmentTotal', (SELECT COALESCE(sum(amount), 0) FROM commitments),
    'settlementCandidateCount', (
      SELECT count(*) FROM commitments WHERE request_status IN ('received', 'completed')
    ),
    'settlementCandidateTotal', (
      SELECT COALESCE(sum(amount), 0) FROM commitments
      WHERE request_status IN ('received', 'completed')
    ),
    'commitments', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'requestId', listed.supply_request_id,
        'requestStatus', listed.request_status,
        'committedAt', listed.committed_at,
        'amount', listed.amount,
        'pricingStatus', listed.pricing_status,
        'itemCount', listed.total_item_count,
        'settlementCandidate', listed.request_status IN ('received', 'completed'),
        'itemLabel', (
          SELECT COALESCE(product.name, NULLIF(btrim(item.free_text_item), ''), public.supply_request_item_display_label(item), 'Catalog item')
          FROM public.supply_request_items item
          LEFT JOIN public.products product
            ON product.id = item.product_id AND product.organization_id = item.organization_id
          WHERE item.supply_request_id = listed.supply_request_id
            AND item.organization_id = _organization_id
          ORDER BY item.created_at, item.id
          LIMIT 1
        )
      ) ORDER BY listed.committed_at DESC, listed.id DESC)
      FROM listed_commitments listed
    ), '[]'::jsonb),
    'postedInvoiceCount', CASE WHEN _is_owner THEN (SELECT count(*) FROM posted) END,
    'postedTotal', CASE WHEN _is_owner THEN (SELECT COALESCE(sum(amount), 0) FROM posted) END,
    'postedInvoices', CASE WHEN _is_owner THEN COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'invoiceId', listed.invoice_id,
        'sourceFileId', listed.source_file_id,
        'vendorName', listed.vendor_name,
        'invoiceNumber', listed.document_number,
        'spendDate', listed.spend_date,
        'amount', listed.amount
      ) ORDER BY listed.spend_date DESC, listed.invoice_id DESC)
      FROM listed_posted listed
    ), '[]'::jsonb) END,
    'listLimit', 50
  ) INTO _result;

  RETURN _result;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.notification_request_items(_organization_id uuid, _request_id uuid, _limit integer DEFAULT 10)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object(
    'itemCount', (SELECT count(*) FROM public.supply_request_items i
                  WHERE i.supply_request_id = _request_id AND i.organization_id = _organization_id),
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('label', listed.label, 'quantity', listed.quantity, 'unit', listed.unit)
                       ORDER BY listed.created_at, listed.id)
      FROM (
        SELECT i.id, i.created_at, i.quantity, i.unit,
          left(COALESCE(nullif(btrim(p.name), ''), nullif(btrim(i.free_text_item), ''), public.supply_request_item_display_label(i), 'Item'), 200) AS label
        FROM public.supply_request_items i
        LEFT JOIN public.products p ON p.id = i.product_id AND p.organization_id = i.organization_id
        WHERE i.supply_request_id = _request_id AND i.organization_id = _organization_id
        ORDER BY i.created_at, i.id
        LIMIT GREATEST(_limit, 0)
      ) listed
    ), '[]'::jsonb)
  )
$function$
;

COMMIT;
