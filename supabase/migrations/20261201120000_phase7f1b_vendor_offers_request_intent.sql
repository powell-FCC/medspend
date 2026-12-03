-- Phase 7F.1B: Vendor offers and request flexibility.
--
-- Four kinds of fact, never conflated:
--   * Historical price   what the organization actually paid on a posted document
--                        (inventory_price_history, Phase 6B.1). Not touched here.
--   * Vendor offer       commercial evidence: a source said, at a time, that a vendor offers
--                        a listing at a price under conditions (vendor_offers). Never a
--                        purchase, never an input to price history, Price Intelligence,
--                        commitments or budgets.
--   * Catalog identity   which product / listing something is (catalog_*). Never a price.
--   * Request intent     how much discretion the requester gives the buyer
--                        (supply_request_items.substitution_policy). Never an identity
--                        match, a substitution or a vendor choice.
--
-- Additive: no backfill and no rewritten row. Existing request lines keep
-- substitution_policy NULL, which means exactly what it meant before.
--
-- Vendor offers (organization-confidential, including public retail prices):
--   * vendor_offer_sources  where the information came from. Immutable.
--   * vendor_offers         one observation from one source. Append-only; the only change
--                           allowed is a one-way withdrawal.
--   * RLS is on with no policy, and NO role (anon, authenticated or service_role) has any
--     table privilege. Reads: list_vendor_offers and get_product_offer_context, owner/admin
--     only. Writes: record_vendor_offers and withdraw_vendor_offers, service_role only.
--   * Listing: exactly one of catalog_vendor_product_id and vendor_product_id. The global
--     listing is the canonical identity whenever it exists: an organization SKU linked to a
--     listing is stored as that listing; vendor_product_id only holds unlinked SKUs.
--   * A global listing is accepted only for a catalog vendor the organization uses (an
--     active linked vendor, the Phase 7F.1A rule).
--   * Idempotency: a source is identified by its content. With a file hash: vendor, type,
--     sha256, effective date and terms (a rename or a later run is the same source, and its
--     first observed_at is kept). Without one: every given field including observed_at, so a
--     new crawl is a new source. An offer is identified by its source, listing and full
--     content; re-importing it changes nothing, and never revives a withdrawn offer. A
--     changed price is a new row, never an overwrite.
--   * observed_at is copied from the source. effective_from falls back to the effective date
--     the source states. Validity is derived only from stated dates, against the UTC date;
--     nothing is assumed current, and there are no age thresholds (the Phase 6B.1 recency
--     rules are for purchases only).
--   * "Latest observation" = the newest source per series (listing, type, currency, unit,
--     package text, minimum quantity, quote reference). It is computed separately for offers
--     that have not started yet, so a future price list never hides the present one.
--     Withdrawn offers keep their place, so a withdrawal never promotes older evidence.
--     Conflicting prices from one source are all shown.
--   * No offer type outranks another. Nothing is ranked by price, converted, normalized or
--     recommended. Commercial terms are stored on the source and never calculated.
--
-- Request intent (supply_request_items_identity_check is the authority):
--   policy                  identity
--   NULL (legacy)           exactly the Phase 5A.7 shapes; treated as exact
--   exact                   the Phase 5A.7 structured shapes, or a catalog_product_id alone;
--                           certification requirements optional
--   vendor_may_vary         an exact product: catalog_product_id, or product_id (optionally
--                           with its inventory item); certification requirements optional
--   approved_alternatives   the same exact product, as a preference, plus a concept;
--                           certification requirements optional
--   concept_only            a concept and no product; certification requirements optional
-- A vendor listing (vendor_product_id, catalog_vendor_product_id) names a vendor, so it is
-- only valid when the policy is NULL or exact. Free text never carries a policy.
--   * catalog_product_id      "this exact product; vendor deferred". Distinct from
--                             catalog_vendor_product_id, "this vendor's listing".
--   * catalog_concept_id      search grouping only; never product identity. Nothing
--                             resolves it to a product or vendor, and no invoice code reads it.
--   * required_certification_codes  certifications (all of them, never any one) that the
--                             requested product must have. They constrain the selected
--                             exact or preferred product whenever one is present, and must
--                             also constrain the product eventually fulfilled. A concept-only
--                             line names no product, so only fulfilment can check it.
-- replace_supply_request_items (still the only line writer) adds the scope rules:
--   * catalog products and concepts must be reachable through a catalog the organization uses;
--   * a preferred product must be linked to the concept by catalog_product_concepts (an
--     organization product through products.catalog_product_id);
--   * certification codes must be active reference rows;
--   * when a line names an exact or preferred product (exact, vendor_may_vary,
--     approved_alternatives) and requires certifications, that product must hold every one:
--     an active catalog_product_certifications row for the same catalog product, not expired
--     at validation time (expires_at IS NULL OR expires_at >= now()). The product is the
--     catalog product the line resolves to (catalog_product_id, the organization product's
--     catalog_product_id, or the listing's catalog product); every one of these that is
--     present must qualify, and a line that resolves to none cannot prove a certification
--     and is refused. Concept membership is not checked here: a concept only names
--     candidates, and fulfilment must verify the product it actually chooses.
-- The row CHECK validates shape only. Whether a product holds a certification is a fact in
-- other tables, so the writer, not the CHECK, enforces it.
-- It also refuses an edit that would silently drop intent: when a request already has a
-- line with a policy, every submitted line must include the substitutionPolicy key (null is
-- allowed). The deployed app does not send the key, and would otherwise turn a concept-only
-- line into free text. Requests without a policy are unaffected.
--
-- Rollback:
--   before any use: re-run the Phase 7F.1A replace_supply_request_items; drop the new
--   functions, vendor_offers and vendor_offer_sources; restore the Phase 5A.7
--   supply_request_items_identity_check; drop the four new columns and
--   catalog_products_attributes_no_price.
--   after use: request lines with a policy cannot be represented by the old CHECK, and
--   offers are confidential evidence. Keep the schema and fix forward.

BEGIN;

DO $preflight$
DECLARE
  _problem text;
BEGIN
  SELECT pg_catalog.string_agg(name, ', ')
  INTO _problem
  FROM pg_catalog.unnest(ARRAY[
    'public.catalog_concepts', 'public.catalog_product_concepts',
    'public.catalog_certification_types', 'public.catalog_product_certifications',
    'public.catalog_brands', 'public.supply_request_items', 'public.vendor_products',
    'public.vendor_products_id_org_uq', 'public.vendors_id_org_uq',
    'public.vendors_org_catalog_vendor_uq', 'public.vendor_products_org_catalog_vendor_product_uq'
  ]) name
  WHERE pg_catalog.to_regclass(name) IS NULL;
  IF _problem IS NOT NULL THEN
    RAISE EXCEPTION 'Phase 7F.1B requires %', _problem;
  END IF;
  IF pg_catalog.to_regprocedure('public.replace_supply_request_items(uuid, uuid, jsonb)') IS NULL
     OR pg_catalog.to_regprocedure('public.financial_assert_access(uuid, boolean)') IS NULL
     OR pg_catalog.to_regprocedure('public.price_observation_rows(uuid, uuid[])') IS NULL THEN
    RAISE EXCEPTION 'Phase 7F.1B requires Phase 7F.1A, Phase 7E and Phase 6B.1';
  END IF;
  IF (SELECT pg_catalog.strpos(prosrc, 'Phase 7F.1A: only catalog vendors this organization uses') = 0
      FROM pg_catalog.pg_proc
      WHERE oid = 'public.replace_supply_request_items(uuid, uuid, jsonb)'::pg_catalog.regprocedure) THEN
    RAISE EXCEPTION 'Phase 7F.1B requires the Phase 7F.1A replace_supply_request_items';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.supply_request_items'::pg_catalog.regclass
      AND conname = 'supply_request_items_identity_check'
  ) THEN
    RAISE EXCEPTION 'Phase 7F.1B requires supply_request_items_identity_check';
  END IF;
  IF pg_catalog.to_regclass('public.vendor_offers') IS NOT NULL
     OR pg_catalog.to_regclass('public.vendor_offer_sources') IS NOT NULL
     OR EXISTS (
       SELECT 1 FROM information_schema.columns c
       WHERE c.table_schema = 'public' AND c.table_name = 'supply_request_items'
         AND c.column_name IN ('substitution_policy', 'catalog_product_id', 'catalog_concept_id',
                               'required_certification_codes')
     ) THEN
    RAISE EXCEPTION 'Phase 7F.1B objects already exist unexpectedly';
  END IF;
END
$preflight$;

-- ---------------------------------------------------------------------------------------
-- Price boundary: no prices in global catalog metadata.
-- ---------------------------------------------------------------------------------------

ALTER TABLE public.catalog_products
  ADD CONSTRAINT catalog_products_attributes_no_price CHECK (
    NOT (attributes ?| ARRAY[
      'price', 'prices', 'pricing', 'cost', 'msrp', 'list_price', 'unit_price', 'account_price',
      'wholesale_price', 'retail_price', 'promotional_price', 'subscription_price',
      'quote_price', 'discount', 'discounts', 'offer', 'offers'
    ])
  );
COMMENT ON COLUMN public.catalog_products.attributes IS
  'Phase 7F.1A structured variant attributes (JSON object). V1 keys, validated by the shared importer: size, flavor, color, side, width, length, net_weight, servings, count, model, body_region. Certifications never go here (catalog_product_certifications). Prices never go here: this table is readable by every organization (Phase 7F.1B, vendor_offers).';
COMMENT ON COLUMN public.catalog_vendor_products.source_catalog_price IS
  'Public catalog list price only. Readable by every authenticated user of every organization: NEVER store account-specific, wholesale, quoted, promotional or otherwise confidential prices here. Commercial prices belong in vendor_offers (Phase 7F.1B), which never writes this column. Kept for deployed compatibility.';
COMMENT ON COLUMN public.catalog_vendor_products.listing_url IS
  'Phase 7F.1A public product page of this listing, when the source gives one. Never an account, quote or signed price link (those belong in vendor_offer_sources).';

-- ---------------------------------------------------------------------------------------
-- Offer sources and offers
-- ---------------------------------------------------------------------------------------

CREATE TABLE public.vendor_offer_sources (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  vendor_id uuid,
  source_type text NOT NULL,
  source_name text NOT NULL,
  source_url text,
  file_name text,
  sha256 text,
  effective_date date,
  observed_at timestamptz NOT NULL,
  imported_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  imported_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  terms jsonb NOT NULL DEFAULT '{}'::jsonb,
  source_key text NOT NULL,
  -- NO ACTION (not RESTRICT) on organization-scoped references, so deleting an
  -- organization still cascades.
  CONSTRAINT vendor_offer_sources_vendor_org_fk
    FOREIGN KEY (vendor_id, organization_id) REFERENCES public.vendors (id, organization_id),
  CONSTRAINT vendor_offer_sources_type_check CHECK (source_type IN (
    'account_price_list', 'wholesale_price_list', 'public_website', 'quote', 'manual', 'api', 'other'
  )),
  CONSTRAINT vendor_offer_sources_name_present CHECK (pg_catalog.btrim(source_name) <> ''),
  CONSTRAINT vendor_offer_sources_url_format CHECK (source_url IS NULL OR source_url ~ '^https?://'),
  CONSTRAINT vendor_offer_sources_website_url CHECK (source_type <> 'public_website' OR source_url IS NOT NULL),
  CONSTRAINT vendor_offer_sources_file_name_present CHECK (file_name IS NULL OR pg_catalog.btrim(file_name) <> ''),
  CONSTRAINT vendor_offer_sources_sha256_format CHECK (
    sha256 IS NULL OR (sha256 ~ '^[0-9a-f]{64}$' AND file_name IS NOT NULL)
  ),
  CONSTRAINT vendor_offer_sources_terms_object CHECK (pg_catalog.jsonb_typeof(terms) = 'object'),
  CONSTRAINT vendor_offer_sources_org_key_uq UNIQUE (organization_id, source_key),
  CONSTRAINT vendor_offer_sources_id_org_uq UNIQUE (id, organization_id)
);
CREATE INDEX vendor_offer_sources_vendor_idx
  ON public.vendor_offer_sources (vendor_id, organization_id) WHERE vendor_id IS NOT NULL;
COMMENT ON TABLE public.vendor_offer_sources IS
  'Phase 7F.1B organization-confidential provenance of vendor offers. Immutable. No role has table access; written only by record_vendor_offers.';
COMMENT ON COLUMN public.vendor_offer_sources.effective_date IS
  'Date the source states it takes effect, only when it states one. Never guessed.';
COMMENT ON COLUMN public.vendor_offer_sources.observed_at IS
  'When the source was obtained or viewed. For a file, the first import of the same content.';
COMMENT ON COLUMN public.vendor_offer_sources.terms IS
  'Commercial terms as the source states them, stored only and never calculated. Documented keys: free_shipping_threshold, coupon_requirement, order_volume_tiers, quarterly_performance_tiers, shipping_notes, geographic_restrictions, notes.';

CREATE TABLE public.vendor_offers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  source_id uuid NOT NULL,
  vendor_id uuid NOT NULL,
  vendor_product_id uuid,
  catalog_vendor_product_id uuid REFERENCES public.catalog_vendor_products(id) ON DELETE RESTRICT,
  offer_type text NOT NULL,
  price numeric NOT NULL,
  currency text NOT NULL,
  unit_basis text,
  package_text text,
  minimum_order_quantity numeric,
  quote_reference text,
  availability_status text,
  effective_from date,
  effective_to date,
  observed_at timestamptz NOT NULL,
  observation_key text NOT NULL,
  active boolean NOT NULL DEFAULT true,
  withdrawn_at timestamptz,
  withdrawn_reason text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT vendor_offers_source_org_fk
    FOREIGN KEY (source_id, organization_id) REFERENCES public.vendor_offer_sources (id, organization_id),
  CONSTRAINT vendor_offers_vendor_org_fk
    FOREIGN KEY (vendor_id, organization_id) REFERENCES public.vendors (id, organization_id),
  CONSTRAINT vendor_offers_vendor_product_org_fk
    FOREIGN KEY (vendor_product_id, organization_id) REFERENCES public.vendor_products (id, organization_id),
  CONSTRAINT vendor_offers_one_listing CHECK (
    pg_catalog.num_nonnulls(vendor_product_id, catalog_vendor_product_id) = 1
  ),
  CONSTRAINT vendor_offers_type_check CHECK (offer_type IN (
    'account', 'wholesale', 'retail', 'promotional', 'subscription', 'quote'
  )),
  -- The upper bounds also reject NaN and Infinity, which sort above every number.
  CONSTRAINT vendor_offers_price_range CHECK (price > 0 AND price < 1000000000),
  CONSTRAINT vendor_offers_currency_format CHECK (currency ~ '^[A-Z]{3}$'),
  CONSTRAINT vendor_offers_minimum_quantity_range CHECK (
    minimum_order_quantity IS NULL OR (minimum_order_quantity > 0 AND minimum_order_quantity < 1000000000)
  ),
  CONSTRAINT vendor_offers_text_present CHECK (
    (unit_basis IS NULL OR pg_catalog.btrim(unit_basis) <> '')
    AND (package_text IS NULL OR pg_catalog.btrim(package_text) <> '')
    AND (quote_reference IS NULL OR pg_catalog.btrim(quote_reference) <> '')
  ),
  CONSTRAINT vendor_offers_quote_reference CHECK ((offer_type = 'quote') = (quote_reference IS NOT NULL)),
  CONSTRAINT vendor_offers_availability_check CHECK (
    availability_status IS NULL
    OR availability_status IN ('in_stock', 'out_of_stock', 'backorder', 'discontinued', 'unknown')
  ),
  CONSTRAINT vendor_offers_effective_order CHECK (
    effective_from IS NULL OR effective_to IS NULL OR effective_to >= effective_from
  ),
  CONSTRAINT vendor_offers_withdrawal_consistent CHECK (
    active = (withdrawn_at IS NULL)
    AND (withdrawn_at IS NULL) = (withdrawn_reason IS NULL)
    AND (withdrawn_reason IS NULL OR pg_catalog.btrim(withdrawn_reason) <> '')
  )
);
CREATE UNIQUE INDEX vendor_offers_listing_observation_uq
  ON public.vendor_offers (source_id, catalog_vendor_product_id, observation_key)
  WHERE catalog_vendor_product_id IS NOT NULL;
CREATE UNIQUE INDEX vendor_offers_sku_observation_uq
  ON public.vendor_offers (source_id, vendor_product_id, observation_key)
  WHERE vendor_product_id IS NOT NULL;
CREATE INDEX vendor_offers_listing_idx
  ON public.vendor_offers (catalog_vendor_product_id, organization_id)
  WHERE catalog_vendor_product_id IS NOT NULL;
CREATE INDEX vendor_offers_sku_idx
  ON public.vendor_offers (vendor_product_id, organization_id)
  WHERE vendor_product_id IS NOT NULL;
CREATE INDEX vendor_offers_vendor_idx
  ON public.vendor_offers (vendor_id, organization_id);
COMMENT ON TABLE public.vendor_offers IS
  'Phase 7F.1B organization-confidential commercial evidence: a source reported that a vendor offers a listing at a price. NOT a purchase (that is inventory_price_history) and never an input to it. Append-only with one-way withdrawal. No role has table access; written only by record_vendor_offers and withdraw_vendor_offers.';
COMMENT ON COLUMN public.vendor_offers.vendor_product_id IS
  'Organization SKU, only when it is not linked to a global listing. A linked SKU is stored as its catalog_vendor_product_id.';
COMMENT ON COLUMN public.vendor_offers.offer_type IS
  'What the source calls the price: account | wholesale | retail | promotional | subscription | quote. No type outranks another.';
COMMENT ON COLUMN public.vendor_offers.unit_basis IS
  'Pricing unit exactly as the source gives it. Never normalized or converted.';
COMMENT ON COLUMN public.vendor_offers.package_text IS
  'Package text exactly as the source gives it. Never normalized or treated as equivalent to another package.';
COMMENT ON COLUMN public.vendor_offers.availability_status IS
  'Availability this source reported to this organization at observed_at. Separate from the global listing availability; never real-time stock.';
COMMENT ON COLUMN public.vendor_offers.observed_at IS
  'Copied from the source. An offer is never assumed to stay current after it.';

-- Evidence is append-only. Offers allow a one-way withdrawal; sources allow only the
-- imported_by reference to be cleared when that user is deleted.
CREATE FUNCTION public.tg_guard_vendor_offer_evidence()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  _mutable text[];
BEGIN
  IF TG_TABLE_NAME = 'vendor_offers' THEN
    _mutable := ARRAY['active', 'withdrawn_at', 'withdrawn_reason'];
    IF NOT OLD.active OR NEW.active THEN
      RAISE EXCEPTION 'Vendor offers are append-only; an active offer can only be withdrawn once'
        USING ERRCODE = '55000';
    END IF;
  ELSE
    _mutable := ARRAY['imported_by'];
    IF NEW.imported_by IS NOT NULL AND NEW.imported_by IS DISTINCT FROM OLD.imported_by THEN
      RAISE EXCEPTION 'Vendor offer sources are immutable' USING ERRCODE = '55000';
    END IF;
  END IF;
  IF (to_jsonb(NEW) - _mutable) IS DISTINCT FROM (to_jsonb(OLD) - _mutable) THEN
    RAISE EXCEPTION 'Vendor offer evidence is append-only' USING ERRCODE = '55000';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.tg_guard_vendor_offer_evidence() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER vendor_offer_sources_append_only
  BEFORE UPDATE ON public.vendor_offer_sources
  FOR EACH ROW EXECUTE FUNCTION public.tg_guard_vendor_offer_evidence();
CREATE TRIGGER vendor_offers_append_only
  BEFORE UPDATE ON public.vendor_offers
  FOR EACH ROW EXECUTE FUNCTION public.tg_guard_vendor_offer_evidence();

ALTER TABLE public.vendor_offer_sources ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.vendor_offers ENABLE ROW LEVEL SECURITY;
REVOKE ALL PRIVILEGES ON TABLE public.vendor_offer_sources, public.vendor_offers
  FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------------------
-- Trusted write path (service_role only)
-- ---------------------------------------------------------------------------------------

CREATE FUNCTION public.record_vendor_offers(
  _organization_id uuid,
  _source jsonb,
  _offers jsonb DEFAULT '[]'::jsonb,
  _imported_by uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _timestamp_pattern constant text := '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(:\d{2}(\.\d{1,6})?)?(Z|[+-]\d{2}:?\d{2})$';
  _date_pattern constant text := '^\d{4}-\d{2}-\d{2}$';
  _source_row public.vendor_offer_sources%ROWTYPE;
  _source_id uuid;
  _source_vendor_id uuid;
  _source_key text;
  _source_created boolean := false;
  _observed_at timestamptz;
  _effective_date date;
  _sha256 text;
  _terms jsonb;
  _offer jsonb;
  _catalog_vendor_product_id uuid;
  _vendor_product_id uuid;
  _alias_vendor_product_id uuid;
  _vendor_id uuid;
  _catalog_vendor_id uuid;
  _effective_from date;
  _effective_to date;
  _price numeric;
  _minimum numeric;
  _observation_key text;
  _inserted integer := 0;
  _existing integer := 0;
BEGIN
  IF _organization_id IS NULL
     OR NOT EXISTS (SELECT 1 FROM public.organizations WHERE id = _organization_id) THEN
    RAISE EXCEPTION 'Organization not found' USING ERRCODE = 'P0002';
  END IF;
  IF _imported_by IS NOT NULL AND NOT public.is_org_admin(_organization_id, _imported_by) THEN
    RAISE EXCEPTION 'The importing user must be an active owner or admin of the organization'
      USING ERRCODE = '42501';
  END IF;
  IF _source IS NULL OR jsonb_typeof(_source) <> 'object'
     OR _offers IS NULL OR jsonb_typeof(_offers) <> 'array' THEN
    RAISE EXCEPTION 'A source object and an offers array are required' USING ERRCODE = '22023';
  END IF;
  IF jsonb_array_length(_offers) > 1000 THEN
    RAISE EXCEPTION 'At most 1000 offers can be recorded at once' USING ERRCODE = '22023';
  END IF;
  -- Unknown keys are refused: a misspelled expiry must never become an open-ended offer.
  IF _source - ARRAY['vendorId', 'sourceType', 'sourceName', 'sourceUrl', 'fileName', 'sha256',
                     'effectiveDate', 'observedAt', 'terms'] <> '{}'::jsonb THEN
    RAISE EXCEPTION 'Unknown vendor offer source field' USING ERRCODE = '22023';
  END IF;
  IF COALESCE(_source->>'observedAt', '') !~ _timestamp_pattern
     OR COALESCE(_source->>'effectiveDate', '2000-01-01') !~ _date_pattern THEN
    RAISE EXCEPTION 'observedAt needs a timestamp with a time zone; effectiveDate needs YYYY-MM-DD'
      USING ERRCODE = '22023';
  END IF;

  _observed_at := (_source->>'observedAt')::timestamptz;
  _effective_date := (_source->>'effectiveDate')::date;
  _sha256 := lower(_source->>'sha256');
  _terms := COALESCE(NULLIF(_source->'terms', 'null'::jsonb), '{}'::jsonb);
  _source_vendor_id := (_source->>'vendorId')::uuid;
  IF _observed_at > now() + interval '5 minutes' THEN
    RAISE EXCEPTION 'A source cannot be observed in the future' USING ERRCODE = '22023';
  END IF;
  IF _source_vendor_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.vendors vendor
    WHERE vendor.id = _source_vendor_id AND vendor.organization_id = _organization_id AND vendor.active
  ) THEN
    RAISE EXCEPTION 'The source vendor is unavailable for this organization' USING ERRCODE = 'P0002';
  END IF;

  _source_key := encode(sha256(convert_to((
    jsonb_build_object(
      'vendor', _source_vendor_id, 'type', _source->>'sourceType', 'sha256', _sha256,
      'effectiveDate', _effective_date, 'terms', _terms)
    || CASE WHEN _sha256 IS NOT NULL THEN '{}'::jsonb ELSE jsonb_build_object(
      'name', _source->>'sourceName', 'url', _source->>'sourceUrl', 'file', _source->>'fileName',
      'observedAt', extract(epoch FROM _observed_at)::text) END
  )::text, 'UTF8')), 'hex');

  INSERT INTO public.vendor_offer_sources (
    organization_id, vendor_id, source_type, source_name, source_url, file_name, sha256,
    effective_date, observed_at, imported_by, terms, source_key
  ) VALUES (
    _organization_id, _source_vendor_id, _source->>'sourceType', _source->>'sourceName',
    _source->>'sourceUrl', _source->>'fileName', _sha256,
    _effective_date, _observed_at, _imported_by, _terms, _source_key
  )
  ON CONFLICT (organization_id, source_key) DO NOTHING
  RETURNING id INTO _source_id;
  _source_created := _source_id IS NOT NULL;

  -- Serializes imports of one source, so the existence check below cannot race.
  SELECT * INTO STRICT _source_row
  FROM public.vendor_offer_sources source
  WHERE source.organization_id = _organization_id AND source.source_key = _source_key
  FOR UPDATE;

  FOR _offer IN SELECT value FROM jsonb_array_elements(_offers)
  LOOP
    IF jsonb_typeof(_offer) <> 'object' THEN
      RAISE EXCEPTION 'Each offer must be an object' USING ERRCODE = '22023';
    END IF;
    IF _offer - ARRAY['vendorProductId', 'catalogVendorProductId', 'offerType', 'price', 'currency',
                      'unitBasis', 'packageText', 'minimumOrderQuantity', 'quoteReference',
                      'availabilityStatus', 'effectiveFrom', 'effectiveTo'] <> '{}'::jsonb THEN
      RAISE EXCEPTION 'Unknown vendor offer field' USING ERRCODE = '22023';
    END IF;
    IF COALESCE(_offer->>'effectiveFrom', '2000-01-01') !~ _date_pattern
       OR COALESCE(_offer->>'effectiveTo', '2000-01-01') !~ _date_pattern THEN
      RAISE EXCEPTION 'Offer dates need YYYY-MM-DD' USING ERRCODE = '22023';
    END IF;
    _catalog_vendor_product_id := (_offer->>'catalogVendorProductId')::uuid;
    _vendor_product_id := (_offer->>'vendorProductId')::uuid;
    IF num_nonnulls(_catalog_vendor_product_id, _vendor_product_id) <> 1 THEN
      RAISE EXCEPTION 'Each offer needs exactly one listing: a catalog listing or an organization SKU'
        USING ERRCODE = '22023';
    END IF;
    _vendor_id := NULL;
    _alias_vendor_product_id := NULL;

    IF _vendor_product_id IS NOT NULL THEN
      SELECT mapping.vendor_id, mapping.catalog_vendor_product_id
      INTO _vendor_id, _catalog_vendor_product_id
      FROM public.vendor_products mapping
      JOIN public.vendors vendor
        ON vendor.id = mapping.vendor_id
       AND vendor.organization_id = mapping.organization_id
       AND vendor.active
      WHERE mapping.id = _vendor_product_id
        AND mapping.organization_id = _organization_id
        AND mapping.active;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'An offered vendor product is unavailable for this organization'
          USING ERRCODE = 'P0002';
      END IF;
      _alias_vendor_product_id := _vendor_product_id;
      IF _catalog_vendor_product_id IS NOT NULL THEN
        _vendor_product_id := NULL;
      END IF;
    END IF;

    IF _catalog_vendor_product_id IS NOT NULL THEN
      SELECT listing.catalog_vendor_id INTO _catalog_vendor_id
      FROM public.catalog_vendor_products listing
      WHERE listing.id = _catalog_vendor_product_id;
      SELECT vendor.id INTO _vendor_id
      FROM public.vendors vendor
      WHERE vendor.organization_id = _organization_id
        AND vendor.catalog_vendor_id = _catalog_vendor_id
        AND vendor.active;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'An offered catalog listing is unavailable for this organization'
          USING ERRCODE = 'P0002';
      END IF;
      -- An offer recorded before its SKU was linked keeps its SKU key; find it too.
      SELECT mapping.id INTO _alias_vendor_product_id
      FROM public.vendor_products mapping
      WHERE mapping.organization_id = _organization_id
        AND mapping.catalog_vendor_product_id = _catalog_vendor_product_id;
    END IF;

    IF _source_row.vendor_id IS NOT NULL AND _source_row.vendor_id <> _vendor_id THEN
      RAISE EXCEPTION 'An offer does not belong to the vendor of its source' USING ERRCODE = '22023';
    END IF;

    _price := trim_scale((_offer->>'price')::numeric);
    _minimum := trim_scale((_offer->>'minimumOrderQuantity')::numeric);
    _effective_from := COALESCE((_offer->>'effectiveFrom')::date, _source_row.effective_date);
    _effective_to := (_offer->>'effectiveTo')::date;
    _observation_key := encode(sha256(convert_to(jsonb_build_object(
      'type', _offer->>'offerType', 'price', _price::text, 'currency', _offer->>'currency',
      'unit', _offer->>'unitBasis', 'package', _offer->>'packageText', 'minimum', _minimum::text,
      'quote', _offer->>'quoteReference', 'availability', _offer->>'availabilityStatus',
      'from', _effective_from, 'to', _effective_to
    )::text, 'UTF8')), 'hex');

    IF EXISTS (
      SELECT 1 FROM public.vendor_offers existing
      WHERE existing.source_id = _source_row.id
        AND existing.observation_key = _observation_key
        AND existing.catalog_vendor_product_id = _catalog_vendor_product_id
    ) OR EXISTS (
      SELECT 1 FROM public.vendor_offers existing
      WHERE existing.source_id = _source_row.id
        AND existing.observation_key = _observation_key
        AND existing.vendor_product_id = _alias_vendor_product_id
    ) THEN
      _existing := _existing + 1;
      CONTINUE;
    END IF;

    INSERT INTO public.vendor_offers (
      organization_id, source_id, vendor_id, vendor_product_id, catalog_vendor_product_id,
      offer_type, price, currency, unit_basis, package_text, minimum_order_quantity,
      quote_reference, availability_status, effective_from, effective_to, observed_at,
      observation_key
    ) VALUES (
      _organization_id, _source_row.id, _vendor_id, _vendor_product_id, _catalog_vendor_product_id,
      _offer->>'offerType', _price, _offer->>'currency', _offer->>'unitBasis',
      _offer->>'packageText', _minimum, _offer->>'quoteReference',
      _offer->>'availabilityStatus', _effective_from, _effective_to, _source_row.observed_at,
      _observation_key
    );
    _inserted := _inserted + 1;
  END LOOP;

  RETURN jsonb_build_object(
    'sourceId', _source_row.id,
    'sourceCreated', _source_created,
    'observedAt', _source_row.observed_at,
    'offersInserted', _inserted,
    'offersExisting', _existing
  );
END;
$$;
REVOKE ALL ON FUNCTION public.record_vendor_offers(uuid, jsonb, jsonb, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.record_vendor_offers(uuid, jsonb, jsonb, uuid) TO service_role;
COMMENT ON FUNCTION public.record_vendor_offers(uuid, jsonb, jsonb, uuid) IS
  'Phase 7F.1B trusted import (service_role only): records one source and its offers for one organization, all or nothing and idempotently. Never writes global catalog tables or price history.';

CREATE FUNCTION public.withdraw_vendor_offers(_organization_id uuid, _offer_ids uuid[], _reason text)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _withdrawn integer;
BEGIN
  IF NULLIF(btrim(_reason), '') IS NULL OR COALESCE(cardinality(_offer_ids), 0) = 0 THEN
    RAISE EXCEPTION 'Offer ids and a reason are required' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (
    SELECT 1 FROM unnest(_offer_ids) requested(id)
    WHERE NOT EXISTS (
      SELECT 1 FROM public.vendor_offers offer
      WHERE offer.id = requested.id AND offer.organization_id = _organization_id
    )
  ) THEN
    RAISE EXCEPTION 'Vendor offer not found' USING ERRCODE = 'P0002';
  END IF;
  UPDATE public.vendor_offers
  SET active = false, withdrawn_at = now(), withdrawn_reason = btrim(_reason)
  WHERE organization_id = _organization_id AND id = ANY (_offer_ids) AND active;
  GET DIAGNOSTICS _withdrawn = ROW_COUNT;
  RETURN _withdrawn;
END;
$$;
REVOKE ALL ON FUNCTION public.withdraw_vendor_offers(uuid, uuid[], text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.withdraw_vendor_offers(uuid, uuid[], text) TO service_role;
COMMENT ON FUNCTION public.withdraw_vendor_offers(uuid, uuid[], text) IS
  'Phase 7F.1B one-way, idempotent withdrawal of offers with a reason (service_role only). Rows and provenance are kept.';

-- ---------------------------------------------------------------------------------------
-- Owner/admin reads
-- ---------------------------------------------------------------------------------------

-- The listings and organization SKUs of one exact product (internal). An organization
-- product reaches a global product only through its own validated link
-- (products.catalog_product_id); names, MPNs, GTINs, families and concepts are never used.
-- A catalog product never reaches the organization's unlinked SKUs.
CREATE FUNCTION public.vendor_offer_target(
  _organization_id uuid,
  _product_id uuid,
  _catalog_product_id uuid,
  OUT exact_catalog_product_id uuid,
  OUT listing_ids uuid[],
  OUT sku_ids uuid[]
)
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
BEGIN
  IF num_nonnulls(_product_id, _catalog_product_id) <> 1 THEN
    RAISE EXCEPTION 'Choose one product: an organization product or a catalog product'
      USING ERRCODE = '22023';
  END IF;
  IF _product_id IS NOT NULL THEN
    SELECT product.catalog_product_id INTO exact_catalog_product_id
    FROM public.products product
    WHERE product.id = _product_id AND product.organization_id = _organization_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Product not found' USING ERRCODE = 'P0002';
    END IF;
  ELSE
    IF NOT EXISTS (SELECT 1 FROM public.catalog_products WHERE id = _catalog_product_id) THEN
      RAISE EXCEPTION 'Product not found' USING ERRCODE = 'P0002';
    END IF;
    exact_catalog_product_id := _catalog_product_id;
  END IF;

  SELECT COALESCE(array_agg(listing.id), '{}')
  INTO listing_ids
  FROM public.catalog_vendor_products listing
  WHERE listing.catalog_product_id = exact_catalog_product_id;

  SELECT COALESCE(array_agg(found.id), '{}')
  INTO sku_ids
  FROM (
    SELECT mapping.id FROM public.vendor_products mapping
    WHERE mapping.organization_id = _organization_id AND mapping.active
      AND mapping.product_id = _product_id
    UNION
    SELECT mapping.id FROM public.vendor_products mapping
    WHERE mapping.organization_id = _organization_id AND mapping.active
      AND mapping.catalog_vendor_product_id = ANY (listing_ids)
  ) found;
END;
$$;
REVOKE ALL ON FUNCTION public.vendor_offer_target(uuid, uuid, uuid)
  FROM PUBLIC, anon, authenticated, service_role;

-- One organization's offers for the given listings and SKUs (internal), as client JSON plus
-- the fields callers filter and order by.
CREATE FUNCTION public.vendor_offer_rows(
  _organization_id uuid,
  _listing_ids uuid[],
  _sku_ids uuid[],
  _as_of date
)
RETURNS TABLE (
  offer_id uuid,
  vendor_id uuid,
  vendor_name text,
  listing_key uuid,
  offer_type text,
  observed_at timestamptz,
  active boolean,
  is_latest boolean,
  offer jsonb
)
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  WITH found AS (
    SELECT listed.* FROM public.vendor_offers listed
    WHERE listed.organization_id = _organization_id
      AND listed.catalog_vendor_product_id = ANY (_listing_ids)
    UNION ALL
    SELECT listed.* FROM public.vendor_offers listed
    WHERE listed.organization_id = _organization_id
      AND listed.vendor_product_id = ANY (_sku_ids)
  ),
  ranked AS (
    SELECT found.*,
      COALESCE(found.catalog_vendor_product_id, mapping.catalog_vendor_product_id) AS listing_id,
      mapping.vendor_sku AS mapping_sku,
      source.source_type, source.source_name, source.source_url, source.file_name, source.sha256,
      source.effective_date, source.imported_at, source.terms,
      dense_rank() OVER (
        PARTITION BY
          COALESCE(found.catalog_vendor_product_id, mapping.catalog_vendor_product_id, found.vendor_product_id),
          found.offer_type, found.currency, found.unit_basis, found.package_text,
          found.minimum_order_quantity, found.quote_reference,
          COALESCE(found.effective_from > _as_of, false)
        ORDER BY found.observed_at DESC, source.imported_at DESC, found.source_id DESC
      ) = 1 AS latest
    FROM found
    JOIN public.vendor_offer_sources source
      ON source.id = found.source_id AND source.organization_id = found.organization_id
    LEFT JOIN public.vendor_products mapping
      ON mapping.id = found.vendor_product_id AND mapping.organization_id = found.organization_id
  )
  SELECT
    ranked.id, ranked.vendor_id, vendor.name,
    COALESCE(ranked.listing_id, ranked.vendor_product_id),
    ranked.offer_type, ranked.observed_at, ranked.active, ranked.latest,
    jsonb_build_object(
      'offerId', ranked.id,
      'vendorId', ranked.vendor_id,
      'vendorName', vendor.name,
      'vendorActive', vendor.active,
      'catalogVendorProductId', ranked.listing_id,
      'catalogProductId', listing.catalog_product_id,
      'vendorProductId', ranked.vendor_product_id,
      'vendorSku', COALESCE(listing.vendor_sku, ranked.mapping_sku),
      'offerType', ranked.offer_type,
      'price', ranked.price,
      'currency', ranked.currency,
      'unitBasis', ranked.unit_basis,
      'packageText', ranked.package_text,
      'minimumOrderQuantity', ranked.minimum_order_quantity,
      'quoteReference', ranked.quote_reference,
      'availabilityStatus', ranked.availability_status,
      'effectiveFrom', ranked.effective_from,
      'effectiveTo', ranked.effective_to,
      'validity', CASE
        WHEN ranked.effective_from > _as_of THEN 'not_yet_effective'
        WHEN ranked.effective_to < _as_of THEN 'expired'
        WHEN ranked.effective_to IS NOT NULL THEN 'within_stated_dates'
        WHEN ranked.effective_from IS NOT NULL THEN 'open_ended'
        ELSE 'undated'
      END,
      'observedAt', ranked.observed_at,
      'observedAgeDays', GREATEST(_as_of - (ranked.observed_at AT TIME ZONE 'UTC')::date, 0),
      'isLatestObservation', ranked.latest,
      'active', ranked.active,
      'withdrawnAt', ranked.withdrawn_at,
      'withdrawnReason', ranked.withdrawn_reason,
      'source', jsonb_build_object(
        'sourceId', ranked.source_id,
        'sourceType', ranked.source_type,
        'sourceName', ranked.source_name,
        'sourceUrl', ranked.source_url,
        'fileName', ranked.file_name,
        'sha256', ranked.sha256,
        'effectiveDate', ranked.effective_date,
        'importedAt', ranked.imported_at,
        'terms', ranked.terms
      )
    )
  FROM ranked
  JOIN public.vendors vendor
    ON vendor.id = ranked.vendor_id AND vendor.organization_id = ranked.organization_id
  LEFT JOIN public.catalog_vendor_products listing ON listing.id = ranked.listing_id
$$;
REVOKE ALL ON FUNCTION public.vendor_offer_rows(uuid, uuid[], uuid[], date)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION public.list_vendor_offers(
  _organization_id uuid,
  _product_id uuid DEFAULT NULL,
  _catalog_product_id uuid DEFAULT NULL,
  _vendor_id uuid DEFAULT NULL,
  _include_history boolean DEFAULT false,
  _limit integer DEFAULT 100,
  _offset integer DEFAULT 0
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _as_of date := (now() AT TIME ZONE 'UTC')::date;
  _bounded_limit integer := LEAST(GREATEST(COALESCE(_limit, 100), 1), 500);
  _bounded_offset integer := GREATEST(COALESCE(_offset, 0), 0);
  _target record;
  _result jsonb;
BEGIN
  PERFORM public.financial_assert_access(_organization_id, false);
  SELECT * INTO _target
  FROM public.vendor_offer_target(_organization_id, _product_id, _catalog_product_id);

  WITH offers AS MATERIALIZED (
    SELECT * FROM public.vendor_offer_rows(
      _organization_id, _target.listing_ids, _target.sku_ids, _as_of) listed
    WHERE (_vendor_id IS NULL OR listed.vendor_id = _vendor_id)
      AND (COALESCE(_include_history, false) OR (listed.active AND listed.is_latest))
  )
  SELECT jsonb_build_object(
    'organizationId', _organization_id,
    'evidenceKind', 'vendor_offer',
    'asOf', _as_of,
    'includesHistory', COALESCE(_include_history, false),
    'totalCount', (SELECT count(*) FROM offers),
    'limit', _bounded_limit,
    'offset', _bounded_offset,
    'offers', COALESCE((
      SELECT jsonb_agg(page.offer ORDER BY lower(page.vendor_name), page.vendor_id, page.listing_key,
                       page.offer_type, page.observed_at DESC, page.offer_id)
      FROM (
        SELECT * FROM offers
        ORDER BY lower(offers.vendor_name), offers.vendor_id, offers.listing_key,
          offers.offer_type, offers.observed_at DESC, offers.offer_id
        LIMIT _bounded_limit OFFSET _bounded_offset
      ) page
    ), '[]'::jsonb)
  ) INTO _result;
  RETURN _result;
END;
$$;
REVOKE ALL ON FUNCTION public.list_vendor_offers(uuid, uuid, uuid, uuid, boolean, integer, integer)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.list_vendor_offers(uuid, uuid, uuid, uuid, boolean, integer, integer)
  TO authenticated;
COMMENT ON FUNCTION public.list_vendor_offers(uuid, uuid, uuid, uuid, boolean, integer, integer) IS
  'Phase 7F.1B owner/admin read of one organization''s vendor offers for one exact product. By default, active latest observations, including expired ones (labelled by validity); history adds older and withdrawn offers. Ordered by vendor, never by price. Contains no purchase prices.';

CREATE FUNCTION public.get_product_offer_context(
  _organization_id uuid,
  _product_id uuid DEFAULT NULL,
  _catalog_product_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _as_of date := (now() AT TIME ZONE 'UTC')::date;
  _target record;
  _history_product_ids uuid[];
  _result jsonb;
BEGIN
  PERFORM public.financial_assert_access(_organization_id, false);
  SELECT * INTO _target
  FROM public.vendor_offer_target(_organization_id, _product_id, _catalog_product_id);
  SELECT COALESCE(array_agg(DISTINCT ids.product_id), '{}')
  INTO _history_product_ids
  FROM (
    SELECT mapping.product_id FROM public.vendor_products mapping
    WHERE mapping.organization_id = _organization_id AND mapping.id = ANY (_target.sku_ids)
    UNION
    SELECT _product_id WHERE _product_id IS NOT NULL
  ) ids;

  WITH purchases AS MATERIALIZED (
    -- Phase 6B.1 observations, only for this exact product's SKUs (or the chosen
    -- organization product itself). Never mixed with offers.
    SELECT observed.* FROM public.price_observation_rows(_organization_id, _history_product_ids) observed
    WHERE observed.valid
      AND (observed.product_id = _product_id OR observed.vendor_product_id = ANY (_target.sku_ids))
  )
  SELECT jsonb_build_object(
    'organizationId', _organization_id,
    'productId', _product_id,
    'catalogProductId', _catalog_product_id,
    'asOf', _as_of,
    'catalogProducts', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'catalogProductId', product.id,
        'name', product.name,
        'brandName', brand.name,
        'manufacturer', product.manufacturer,
        'normalizedMpn', product.normalized_mpn,
        'gtin', product.gtin,
        'attributes', product.attributes,
        'productKind', product.product_kind,
        'purchaseRestriction', product.purchase_restriction,
        'active', product.active,
        'certifications', COALESCE((
          SELECT jsonb_agg(jsonb_build_object(
            'code', certification.certification_code,
            'verifiedAt', certification.verified_at,
            'expiresAt', certification.expires_at,
            'evidenceUrl', certification.evidence_url,
            'evidenceReference', certification.evidence_reference
          ) ORDER BY certification.certification_code)
          FROM public.catalog_product_certifications certification
          WHERE certification.catalog_product_id = product.id AND certification.active
        ), '[]'::jsonb)
      ) ORDER BY lower(product.name), product.id)
      FROM public.catalog_products product
      LEFT JOIN public.catalog_brands brand ON brand.id = product.brand_id
      WHERE product.id = _target.exact_catalog_product_id
    ), '[]'::jsonb),
    'listings', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'catalogVendorProductId', listing.id,
        'catalogProductId', listing.catalog_product_id,
        'vendorId', vendor.id,
        'vendorName', vendor.name,
        'vendorSku', listing.vendor_sku,
        'listingUrl', listing.listing_url,
        'packageStatus', listing.package_status,
        'packageQuantity', listing.package_quantity,
        'packageUnit', listing.package_unit,
        'packageDescription', listing.package_description,
        'active', listing.active,
        'discontinued', listing.discontinued,
        'listingAvailabilityStatus', listing.availability_status,
        'listingAvailabilityObservedAt', listing.availability_observed_at,
        'lastSeenAt', listing.last_seen_at
      ) ORDER BY lower(vendor.name), listing.vendor_sku, listing.id)
      FROM public.catalog_vendor_products listing
      JOIN public.vendors vendor
        ON vendor.organization_id = _organization_id
       AND vendor.catalog_vendor_id = listing.catalog_vendor_id
       AND vendor.active
      WHERE listing.id = ANY (_target.listing_ids)
    ), '[]'::jsonb),
    'currentOffers', public.list_vendor_offers(
      _organization_id, _product_id, _catalog_product_id, NULL, false, 500, 0),
    'historicalPurchases', jsonb_build_object(
      'evidenceKind', 'posted_purchase',
      'totalCount', (SELECT count(*) FROM purchases),
      'limit', 50,
      'observations', COALESCE((
        SELECT jsonb_agg(jsonb_build_object(
          'observationId', recent.observation_id,
          'productId', recent.product_id,
          'vendorId', recent.vendor_id,
          'vendorName', recent.vendor_name,
          'vendorSku', recent.sku_display,
          'paidUnitPrice', recent.price,
          'unitOfMeasure', recent.unit_raw,
          'packageSize', recent.package_raw,
          'purchaseDate', recent.purchase_date,
          'dateBasis', recent.date_basis,
          'documentType', recent.document_type
        ) ORDER BY recent.purchase_date DESC, recent.created_at DESC, recent.observation_id DESC)
        FROM (
          SELECT * FROM purchases
          ORDER BY purchases.purchase_date DESC, purchases.created_at DESC, purchases.observation_id DESC
          LIMIT 50
        ) recent
      ), '[]'::jsonb)
    )
  ) INTO _result;
  RETURN _result;
END;
$$;
REVOKE ALL ON FUNCTION public.get_product_offer_context(uuid, uuid, uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.get_product_offer_context(uuid, uuid, uuid) TO authenticated;
COMMENT ON FUNCTION public.get_product_offer_context(uuid, uuid, uuid) IS
  'Phase 7F.1B owner/admin read model for one exact product: catalog facts and certifications, listings of vendors the organization uses, current offers and, in a separate section, posted purchases. No ranking, savings or recommendation.';

-- ---------------------------------------------------------------------------------------
-- Request intent
-- ---------------------------------------------------------------------------------------

ALTER TABLE public.supply_request_items
  ADD COLUMN substitution_policy text,
  ADD COLUMN catalog_product_id uuid,
  ADD COLUMN catalog_concept_id uuid,
  ADD COLUMN required_certification_codes text[],
  ADD CONSTRAINT supply_request_items_catalog_product_fk
    FOREIGN KEY (catalog_product_id) REFERENCES public.catalog_products(id) ON DELETE RESTRICT,
  ADD CONSTRAINT supply_request_items_catalog_concept_fk
    FOREIGN KEY (catalog_concept_id) REFERENCES public.catalog_concepts(id) ON DELETE RESTRICT,
  ADD CONSTRAINT supply_request_items_certification_codes_check CHECK (
    required_certification_codes IS NULL
    OR (
      pg_catalog.array_ndims(required_certification_codes) IS NOT DISTINCT FROM 1
      AND pg_catalog.cardinality(required_certification_codes) BETWEEN 1 AND 10
      AND pg_catalog.array_position(required_certification_codes, NULL) IS NULL
    )
  ),
  DROP CONSTRAINT supply_request_items_identity_check,
  -- Every branch is non-NULL for every row: a CHECK that evaluates to NULL would pass.
  ADD CONSTRAINT supply_request_items_identity_check CHECK (
    CASE
      WHEN substitution_policy IS NULL THEN
        catalog_product_id IS NULL
        AND catalog_concept_id IS NULL
        AND required_certification_codes IS NULL
        AND (
          (
            nullif(btrim(free_text_item), '') IS NOT NULL
            AND product_id IS NULL
            AND inventory_item_id IS NULL
            AND vendor_product_id IS NULL
            AND catalog_vendor_product_id IS NULL
          )
          OR
          (
            free_text_item IS NULL
            AND (
              product_id IS NOT NULL
              OR inventory_item_id IS NOT NULL
              OR vendor_product_id IS NOT NULL
              OR catalog_vendor_product_id IS NOT NULL
            )
          )
        )
      WHEN substitution_policy = 'exact' THEN
        free_text_item IS NULL
        AND catalog_concept_id IS NULL
        AND (catalog_product_id IS NOT NULL) <> (
          product_id IS NOT NULL
          OR inventory_item_id IS NOT NULL
          OR vendor_product_id IS NOT NULL
          OR catalog_vendor_product_id IS NOT NULL
        )
      WHEN substitution_policy IN ('vendor_may_vary', 'approved_alternatives') THEN
        free_text_item IS NULL
        AND vendor_product_id IS NULL
        AND catalog_vendor_product_id IS NULL
        AND (catalog_product_id IS NOT NULL) <> (product_id IS NOT NULL)
        AND (inventory_item_id IS NULL OR product_id IS NOT NULL)
        AND (catalog_concept_id IS NOT NULL) = (substitution_policy = 'approved_alternatives')
      WHEN substitution_policy = 'concept_only' THEN
        catalog_concept_id IS NOT NULL
        AND free_text_item IS NULL
        AND product_id IS NULL
        AND inventory_item_id IS NULL
        AND vendor_product_id IS NULL
        AND catalog_vendor_product_id IS NULL
        AND catalog_product_id IS NULL
      ELSE false
    END
  );

CREATE INDEX supply_request_items_catalog_product_idx
  ON public.supply_request_items (catalog_product_id) WHERE catalog_product_id IS NOT NULL;
CREATE INDEX supply_request_items_catalog_concept_idx
  ON public.supply_request_items (catalog_concept_id) WHERE catalog_concept_id IS NOT NULL;

COMMENT ON COLUMN public.supply_request_items.substitution_policy IS
  'Phase 7F.1B requester intent: exact | vendor_may_vary | approved_alternatives | concept_only. NULL on lines from clients without intent; read as exact. Never an automatic substitution.';
COMMENT ON COLUMN public.supply_request_items.catalog_product_id IS
  'Phase 7F.1B exact global product with the vendor deferred. Not a vendor listing (catalog_vendor_product_id) and not an adoption.';
COMMENT ON COLUMN public.supply_request_items.catalog_concept_id IS
  'Phase 7F.1B concept the requester accepts (concept_only), or that bounds alternatives (approved_alternatives). Never product identity; never read by invoice, price or inventory logic.';
COMMENT ON COLUMN public.supply_request_items.required_certification_codes IS
  'Phase 7F.1B certifications (catalog_certification_types codes, sorted and distinct) the requested product must have, all of them. They constrain the selected exact or preferred product whenever one is present (checked by replace_supply_request_items against catalog_product_certifications) and must also constrain the product eventually fulfilled. Certifies nothing itself.';

-- True when the organization can request this global product: an active listing of an
-- active catalog vendor the organization uses (the Phase 7F.1A listing rule).
CREATE FUNCTION public.organization_can_request_catalog_product(
  _organization_id uuid,
  _catalog_product_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.catalog_products catalog_product
    JOIN public.catalog_vendor_products listing
      ON listing.catalog_product_id = catalog_product.id
     AND listing.active = true
     AND listing.discontinued = false
    JOIN public.catalog_vendors catalog_vendor
      ON catalog_vendor.id = listing.catalog_vendor_id
     AND catalog_vendor.active = true
    JOIN public.vendors organization_vendor
      ON organization_vendor.catalog_vendor_id = catalog_vendor.id
     AND organization_vendor.organization_id = _organization_id
     AND organization_vendor.active = true
    WHERE catalog_product.id = _catalog_product_id
      AND catalog_product.active = true
  )
$$;
REVOKE ALL ON FUNCTION public.organization_can_request_catalog_product(uuid, uuid)
  FROM PUBLIC, anon, authenticated, service_role;

-- The Phase 7F.1A request-line writer with only the "Phase 7F.1B" additions. A payload
-- without the new keys behaves exactly as before.
CREATE OR REPLACE FUNCTION public.replace_supply_request_items(
  _organization_id uuid,
  _request_id uuid,
  _items jsonb
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _item jsonb;
  _inventory public.inventory_items%ROWTYPE;
  _vendor_product public.vendor_products%ROWTYPE;
  _product public.products%ROWTYPE;
  _catalog_vendor_product public.catalog_vendor_products%ROWTYPE;
  _inventory_item_id uuid;
  _vendor_product_id uuid;
  _product_id uuid;
  _catalog_vendor_product_id uuid;
  _free_text text;
  _quantity numeric;
  _unit text;
  _first_product_id uuid;
  _first_free_text text;
  _first_quantity integer;
  _line_count integer := 0;
  -- Phase 7F.1B: begin
  _policy text;
  _catalog_product_id uuid;
  _catalog_concept_id uuid;
  _certification_codes text[];
  _certified_product_ids uuid[];
  -- Phase 7F.1B: end
BEGIN
  IF _items IS NULL
     OR jsonb_typeof(_items) <> 'array'
     OR jsonb_array_length(_items) = 0 THEN
    RAISE EXCEPTION 'Add at least one item to the request';
  END IF;

  -- Phase 7F.1B: begin
  -- A client that does not know about intent must not erase it.
  IF EXISTS (
    SELECT 1 FROM public.supply_request_items line
    WHERE line.organization_id = _organization_id
      AND line.supply_request_id = _request_id
      AND line.substitution_policy IS NOT NULL
  ) AND EXISTS (
    SELECT 1 FROM jsonb_array_elements(_items) submitted
    WHERE jsonb_typeof(submitted.value) = 'object'
      AND NOT submitted.value ? 'substitutionPolicy'
  ) THEN
    RAISE EXCEPTION 'This request has flexible item choices that this version of the app cannot edit. Nothing was changed.'
      USING ERRCODE = '55000';
  END IF;
  -- Phase 7F.1B: end

  -- Request lines referenced by a commitment snapshot are protected by
  -- ON DELETE RESTRICT; callers only reach this point for uncommitted requests.
  DELETE FROM public.supply_request_items
  WHERE organization_id = _organization_id
    AND supply_request_id = _request_id;

  FOR _item IN SELECT value FROM jsonb_array_elements(_items)
  LOOP
    IF jsonb_typeof(_item) <> 'object' THEN
      RAISE EXCEPTION 'Each request line must be an object';
    END IF;

    _inventory_item_id := nullif(_item->>'inventoryItemId', '')::uuid;
    _vendor_product_id := nullif(_item->>'vendorProductId', '')::uuid;
    _product_id := nullif(_item->>'productId', '')::uuid;
    _catalog_vendor_product_id := nullif(_item->>'catalogVendorProductId', '')::uuid;
    _free_text := nullif(btrim(_item->>'freeTextItem'), '');
    _unit := NULL;
    -- Phase 7F.1B: begin
    _policy := nullif(_item->>'substitutionPolicy', '');
    _catalog_product_id := nullif(_item->>'catalogProductId', '')::uuid;
    _catalog_concept_id := nullif(_item->>'catalogConceptId', '')::uuid;
    _certification_codes := NULL;
    -- Phase 7F.1B: end

    BEGIN
      _quantity := (_item->>'quantity')::numeric;
    EXCEPTION WHEN OTHERS THEN
      RAISE EXCEPTION 'Each requested quantity must be a positive whole number';
    END;
    IF _quantity IS NULL OR _quantity <= 0 OR _quantity <> trunc(_quantity) THEN
      RAISE EXCEPTION 'Each requested quantity must be a positive whole number';
    END IF;

    IF _free_text IS NOT NULL AND (
      _inventory_item_id IS NOT NULL
      OR _vendor_product_id IS NOT NULL
      OR _product_id IS NOT NULL
      OR _catalog_vendor_product_id IS NOT NULL
    ) THEN
      RAISE EXCEPTION 'A custom request line cannot include structured identity IDs'
        USING ERRCODE = '22023';
    END IF;
    -- Phase 7F.1B: begin
    IF jsonb_typeof(COALESCE(_item->'requiredCertificationCodes', 'null'::jsonb)) <> 'null' THEN
      IF jsonb_typeof(_item->'requiredCertificationCodes') <> 'array' THEN
        RAISE EXCEPTION 'Certification requirements must be a list of codes' USING ERRCODE = '22023';
      END IF;
      SELECT array_agg(DISTINCT code.value ORDER BY code.value)
      INTO _certification_codes
      FROM jsonb_array_elements_text(_item->'requiredCertificationCodes') code;
      IF cardinality(_certification_codes) > 10 OR EXISTS (
        SELECT 1 FROM unnest(_certification_codes) required(code)
        WHERE NOT EXISTS (
          SELECT 1 FROM public.catalog_certification_types certification
          WHERE certification.code = required.code AND certification.active
        )
      ) THEN
        RAISE EXCEPTION 'A certification requirement is not available' USING ERRCODE = '22023';
      END IF;
    END IF;

    IF _policy IS NULL THEN
      IF _catalog_product_id IS NOT NULL OR _catalog_concept_id IS NOT NULL
         OR _certification_codes IS NOT NULL THEN
        RAISE EXCEPTION 'Catalog products, concepts and certification requirements need a substitution policy'
          USING ERRCODE = '22023';
      END IF;
    ELSIF _policy NOT IN ('exact', 'vendor_may_vary', 'approved_alternatives', 'concept_only') THEN
      RAISE EXCEPTION 'Unknown substitution policy' USING ERRCODE = '22023';
    ELSIF _free_text IS NOT NULL THEN
      RAISE EXCEPTION 'A custom request line cannot have a substitution policy' USING ERRCODE = '22023';
    ELSIF _policy IN ('exact', 'vendor_may_vary') AND _catalog_concept_id IS NOT NULL THEN
      RAISE EXCEPTION 'A request for one exact product cannot include a concept'
        USING ERRCODE = '22023';
    ELSIF _policy IN ('approved_alternatives', 'concept_only') AND _catalog_concept_id IS NULL THEN
      RAISE EXCEPTION 'A request that accepts different products needs a concept' USING ERRCODE = '22023';
    ELSIF _policy = 'concept_only' AND num_nonnulls(
      _inventory_item_id, _vendor_product_id, _product_id, _catalog_vendor_product_id, _catalog_product_id
    ) > 0 THEN
      RAISE EXCEPTION 'A concept-only request cannot name a product' USING ERRCODE = '22023';
    ELSIF _policy IN ('vendor_may_vary', 'approved_alternatives') AND (
      _vendor_product_id IS NOT NULL OR _catalog_vendor_product_id IS NOT NULL
    ) THEN
      RAISE EXCEPTION 'A vendor-specific listing can only be requested as an exact item'
        USING ERRCODE = '22023';
    ELSIF _policy <> 'concept_only' AND (_catalog_product_id IS NOT NULL) = (
      num_nonnulls(_inventory_item_id, _vendor_product_id, _product_id, _catalog_vendor_product_id) > 0
    ) THEN
      RAISE EXCEPTION 'This request needs exactly one product identity' USING ERRCODE = '22023';
    END IF;
    -- Phase 7F.1B: end
    IF _free_text IS NULL
       AND _policy IS NULL -- Phase 7F.1B: lines with a policy were checked above
       AND _inventory_item_id IS NULL
       AND _vendor_product_id IS NULL
       AND _product_id IS NULL
       AND _catalog_vendor_product_id IS NULL THEN
      RAISE EXCEPTION 'Each line must contain a structured identity or one custom item'
        USING ERRCODE = '22023';
    END IF;

    IF _inventory_item_id IS NOT NULL THEN
      SELECT *
      INTO _inventory
      FROM public.inventory_items
      WHERE id = _inventory_item_id
        AND organization_id = _organization_id
        AND active = true;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'A selected inventory item is unavailable for this organization'
          USING ERRCODE = 'P0002';
      END IF;

      IF _inventory.product_id IS NULL THEN
        IF _product_id IS NOT NULL OR _vendor_product_id IS NOT NULL
           OR _catalog_vendor_product_id IS NOT NULL THEN
          RAISE EXCEPTION 'The selected inventory item has no proven product identity chain'
            USING ERRCODE = '22023';
        END IF;
      ELSIF _product_id IS NOT NULL AND _product_id <> _inventory.product_id THEN
        RAISE EXCEPTION 'The selected inventory item does not belong to the supplied product'
          USING ERRCODE = '22023';
      ELSE
        _product_id := _inventory.product_id;
      END IF;
      _unit := _inventory.unit;
    END IF;

    IF _vendor_product_id IS NOT NULL THEN
      SELECT vendor_product.*
      INTO _vendor_product
      FROM public.vendor_products vendor_product
      JOIN public.vendors vendor
        ON vendor.id = vendor_product.vendor_id
       AND vendor.organization_id = vendor_product.organization_id
       AND vendor.active = true
      WHERE vendor_product.id = _vendor_product_id
        AND vendor_product.organization_id = _organization_id
        AND vendor_product.active = true;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'A selected vendor product is unavailable for this organization'
          USING ERRCODE = 'P0002';
      END IF;

      IF _product_id IS NOT NULL AND _product_id <> _vendor_product.product_id THEN
        RAISE EXCEPTION 'The selected vendor product does not belong to the supplied product'
          USING ERRCODE = '22023';
      END IF;
      _product_id := _vendor_product.product_id;

      IF _vendor_product.catalog_vendor_product_id IS NOT NULL THEN
        IF _catalog_vendor_product_id IS NOT NULL
           AND _catalog_vendor_product_id <> _vendor_product.catalog_vendor_product_id THEN
          RAISE EXCEPTION 'The selected vendor product does not link to the supplied global catalog identity'
            USING ERRCODE = '22023';
        END IF;
        _catalog_vendor_product_id := _vendor_product.catalog_vendor_product_id;
      ELSIF _catalog_vendor_product_id IS NOT NULL THEN
        RAISE EXCEPTION 'The selected vendor product has no proven global catalog link'
          USING ERRCODE = '22023';
      END IF;
    END IF;

    IF _product_id IS NOT NULL THEN
      SELECT *
      INTO _product
      FROM public.products
      WHERE id = _product_id
        AND organization_id = _organization_id
        AND active = true
        AND staff_requestable = true;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'A selected product is unavailable for this organization'
          USING ERRCODE = 'P0002';
      END IF;
      IF _unit IS NULL THEN
        _unit := _product.unit_of_measure;
      END IF;
    END IF;

    IF _catalog_vendor_product_id IS NOT NULL THEN
      SELECT catalog_vendor_product.*
      INTO _catalog_vendor_product
      FROM public.catalog_vendor_products catalog_vendor_product
      JOIN public.catalog_products catalog_product
        ON catalog_product.id = catalog_vendor_product.catalog_product_id
       AND catalog_product.active = true
      JOIN public.catalog_vendors catalog_vendor
        ON catalog_vendor.id = catalog_vendor_product.catalog_vendor_id
       AND catalog_vendor.active = true
      WHERE catalog_vendor_product.id = _catalog_vendor_product_id
        AND catalog_vendor_product.active = true
        AND catalog_vendor_product.discontinued = false
        -- Phase 7F.1A: only catalog vendors this organization uses.
        AND EXISTS (
          SELECT 1 FROM public.vendors organization_vendor
          WHERE organization_vendor.organization_id = _organization_id
            AND organization_vendor.active = true
            AND organization_vendor.catalog_vendor_id = catalog_vendor.id
        );
      IF NOT FOUND THEN
        RAISE EXCEPTION 'A selected global catalog product is unavailable'
          USING ERRCODE = 'P0002';
      END IF;

      IF _vendor_product_id IS NULL AND (
        _product_id IS NOT NULL OR _inventory_item_id IS NOT NULL
      ) THEN
        RAISE EXCEPTION 'A local product cannot claim an unproven global catalog identity'
          USING ERRCODE = '22023';
      END IF;
    END IF;

    -- Phase 7F.1B: begin
    IF _policy IN ('vendor_may_vary', 'approved_alternatives')
       AND _product_id IS NULL AND _catalog_product_id IS NULL THEN
      RAISE EXCEPTION 'The selected inventory item has no exact product' USING ERRCODE = '22023';
    END IF;
    IF _catalog_product_id IS NOT NULL
       AND NOT public.organization_can_request_catalog_product(_organization_id, _catalog_product_id) THEN
      RAISE EXCEPTION 'A selected global catalog product is unavailable' USING ERRCODE = 'P0002';
    END IF;
    IF _catalog_concept_id IS NOT NULL AND NOT EXISTS (
      SELECT 1
      FROM public.catalog_concepts concept
      JOIN public.catalog_product_concepts link ON link.concept_id = concept.id
      WHERE concept.id = _catalog_concept_id
        AND concept.active
        AND public.organization_can_request_catalog_product(_organization_id, link.catalog_product_id)
    ) THEN
      RAISE EXCEPTION 'A selected catalog concept is unavailable' USING ERRCODE = 'P0002';
    END IF;
    -- The preferred product must be linked to the concept: the catalog product itself, or
    -- the one the organization product is linked to. Never by name.
    IF _policy = 'approved_alternatives' AND NOT EXISTS (
      SELECT 1
      FROM public.catalog_product_concepts link
      WHERE link.concept_id = _catalog_concept_id
        AND link.catalog_product_id = COALESCE(_catalog_product_id, (
          SELECT product.catalog_product_id
          FROM public.products product
          WHERE product.id = _product_id AND product.organization_id = _organization_id
        ))
    ) THEN
      RAISE EXCEPTION 'The preferred product is not linked to the selected concept'
        USING ERRCODE = '22023';
    END IF;
    -- Required certifications constrain the selected exact or preferred product: every
    -- catalog product the line resolves to must hold every required certification, active
    -- and unexpired now. A line that resolves to no catalog product cannot prove one.
    IF _certification_codes IS NOT NULL
       AND _policy IN ('exact', 'vendor_may_vary', 'approved_alternatives') THEN
      SELECT array_remove(ARRAY[
        _catalog_product_id,
        (SELECT product.catalog_product_id FROM public.products product
         WHERE product.id = _product_id AND product.organization_id = _organization_id),
        (SELECT listing.catalog_product_id FROM public.catalog_vendor_products listing
         WHERE listing.id = _catalog_vendor_product_id)
      ], NULL)
      INTO _certified_product_ids;
      IF cardinality(_certified_product_ids) = 0 OR EXISTS (
        SELECT 1
        FROM unnest(_certified_product_ids) selected(catalog_product_id)
        CROSS JOIN unnest(_certification_codes) required(code)
        WHERE NOT EXISTS (
          SELECT 1 FROM public.catalog_product_certifications held
          WHERE held.catalog_product_id = selected.catalog_product_id
            AND held.certification_code = required.code
            AND held.active
            AND (held.expires_at IS NULL OR held.expires_at >= now())
        )
      ) THEN
        RAISE EXCEPTION 'The selected product does not meet the required certification requirements.'
          USING ERRCODE = '22023';
      END IF;
    END IF;
    -- Phase 7F.1B: end

    INSERT INTO public.supply_request_items (
      organization_id,
      supply_request_id,
      product_id,
      inventory_item_id,
      vendor_product_id,
      catalog_vendor_product_id,
      free_text_item,
      quantity,
      unit,
      -- Phase 7F.1B: begin
      substitution_policy,
      catalog_product_id,
      catalog_concept_id,
      required_certification_codes
      -- Phase 7F.1B: end
    ) VALUES (
      _organization_id,
      _request_id,
      _product_id,
      _inventory_item_id,
      _vendor_product_id,
      _catalog_vendor_product_id,
      _free_text,
      _quantity::integer,
      _unit,
      -- Phase 7F.1B: begin
      _policy,
      _catalog_product_id,
      _catalog_concept_id,
      _certification_codes
      -- Phase 7F.1B: end
    );
    _line_count := _line_count + 1;

    IF _first_quantity IS NULL THEN
      _first_product_id := _product_id;
      _first_free_text := _free_text;
      _first_quantity := _quantity::integer;
    END IF;
  END LOOP;

  -- Preserve the established first-line compatibility mirror. A global-only or
  -- unlinked-inventory first line intentionally leaves both legacy identity fields null.
  UPDATE public.supply_requests
  SET product_id = _first_product_id,
      free_text_item = _first_free_text,
      quantity = _first_quantity
  WHERE id = _request_id
    AND organization_id = _organization_id;

  RETURN _line_count;
END;
$$;

REVOKE ALL ON FUNCTION public.replace_supply_request_items(uuid, uuid, jsonb)
  FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION public.replace_supply_request_items(uuid, uuid, jsonb) IS
  'Phase 6C request-line writer shared by submit and requester edit. Phase 7F.1A: a global catalog listing must belong to a catalog vendor the organization uses. Phase 7F.1B: validates and stores requester intent (a selected exact or preferred product must hold every required certification), and refuses an edit that would drop it.';

COMMIT;
