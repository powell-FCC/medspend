-- Phase 7F.1B vendor offers: rollback-only behavior suite. Run on a disposable database
-- with every migration applied. Every failure is raised as "Check N failed: ...".
BEGIN;
SET LOCAL client_min_messages = warning;
\ir support/phase7f1b_fixture.sql
SELECT set_config('t7f1b.fingerprint', public.t7f1b_fingerprint(), true);

-- Runs an import with the given source and offers (short ids); returns JSON or the refusal.
CREATE FUNCTION public.t7f1b_record(_organization text, _source jsonb, _offers jsonb, _by uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  RETURN public.record_vendor_offers(public.t7f1b_id(_organization), public.t7f1b_expand(_source),
    COALESCE((SELECT jsonb_agg(public.t7f1b_expand(value) ORDER BY ordinality)
              FROM jsonb_array_elements(_offers) WITH ORDINALITY), '[]'), _by);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('refused', SQLSTATE || ' ' || SQLERRM);
END $$;
-- Reads an RPC as a user; returns JSON or the refusal.
CREATE FUNCTION public.t7f1b_list(_organization text, _catalog_product text, _history boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  RETURN public.list_vendor_offers(public.t7f1b_id(_organization), NULL,
    public.t7f1b_id(_catalog_product), NULL, _history);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('refused', SQLSTATE || ' ' || SQLERRM);
END $$;
-- A sorted, comma-separated list of the prices in a list result.
CREATE FUNCTION public.t7f1b_prices(_result jsonb, _type text) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg((value->>'price')::numeric::text, ',' ORDER BY (value->>'price')::numeric)
  FROM jsonb_array_elements(_result->'offers') WHERE value->>'offerType' = _type $$;

-- Check 1: source creation, provenance and all-or-nothing imports as service_role.
SET LOCAL ROLE service_role;
DO $$
DECLARE _result jsonb; _again jsonb;
BEGIN
  _result := public.t7f1b_record('101',
    jsonb_build_object('vendorId', '501', 'sourceType', 'account_price_list', 'sourceName', 'Alpha 2026 price list',
      'fileName', 'alpha.xlsx', 'sha256', repeat('A', 64), 'observedAt', '2026-11-01T10:00:00Z',
      'terms', '{"free_shipping_threshold": {"amount": 500, "currency": "USD"}, "order_volume_tiers": [{"minimum": 1000, "percent": 5}], "geographic_restrictions": "US only"}'::jsonb),
    '[{"catalogVendorProductId": "401", "offerType": "account", "price": 49.50, "currency": "USD", "unitBasis": " EA ", "packageText": "450 g / tub", "minimumOrderQuantity": 1, "availabilityStatus": "in_stock"},
      {"vendorProductId": "652", "offerType": "account", "price": 5, "currency": "USD"}]',
    public.t7f1b_id('2'));
  IF (_result->>'sourceCreated')::boolean IS NOT TRUE OR (_result->>'offersInserted')::int IS DISTINCT FROM 2 THEN
    RAISE EXCEPTION 'Check 1 failed: %', _result;
  END IF;
  PERFORM set_config('t7f1b.source', _result->>'sourceId', true);

  -- Check 2: re-running the same file later, renamed and with other number formats, adds
  -- nothing and keeps the first observation time.
  _again := public.t7f1b_record('101',
    jsonb_build_object('vendorId', '501', 'sourceType', 'account_price_list', 'sourceName', 'Renamed',
      'fileName', 'copy.xlsx', 'sha256', repeat('a', 64), 'observedAt', '2026-11-20T10:00:00+02:00',
      'terms', '{"order_volume_tiers": [{"percent": 5, "minimum": 1000}], "geographic_restrictions": "US only", "free_shipping_threshold": {"currency": "USD", "amount": 500}}'::jsonb),
    '[{"catalogVendorProductId": "401", "offerType": "account", "price": "49.5", "currency": "USD", "unitBasis": " EA ", "packageText": "450 g / tub", "minimumOrderQuantity": 1.0, "availabilityStatus": "in_stock"},
      {"vendorProductId": "651", "offerType": "account", "price": 49.500, "currency": "USD", "unitBasis": " EA ", "packageText": "450 g / tub", "minimumOrderQuantity": 1, "availabilityStatus": "in_stock"},
      {"vendorProductId": "652", "offerType": "account", "price": 5.00, "currency": "USD"}]');
  IF _again->>'sourceId' IS DISTINCT FROM _result->>'sourceId'
     OR (_again->>'sourceCreated')::boolean
     OR (_again->>'offersInserted')::int <> 0 OR (_again->>'offersExisting')::int <> 3
     OR (_again->>'observedAt')::timestamptz <> '2026-11-01T10:00:00Z' THEN
    RAISE EXCEPTION 'Check 2 failed: %', _again;
  END IF;
END $$;
RESET ROLE;

DO $$
DECLARE _offer public.vendor_offers%ROWTYPE; _source public.vendor_offer_sources%ROWTYPE;
BEGIN
  SELECT * INTO STRICT _source FROM public.vendor_offer_sources WHERE id = current_setting('t7f1b.source')::uuid;
  SELECT * INTO STRICT _offer FROM public.vendor_offers WHERE catalog_vendor_product_id = public.t7f1b_id('401');
  IF _source.imported_by <> public.t7f1b_id('2') OR _source.sha256 <> repeat('a', 64)
     OR _source.source_name <> 'Alpha 2026 price list' OR _source.terms->>'geographic_restrictions' <> 'US only'
     OR _offer.unit_basis <> ' EA ' OR _offer.package_text <> '450 g / tub'
     OR _offer.price <> 49.5 OR _offer.vendor_product_id IS NOT NULL
     OR _offer.vendor_id <> public.t7f1b_id('501') OR _offer.observed_at <> _source.observed_at THEN
    RAISE EXCEPTION 'Check 1 failed: stored % / %', _source, _offer;
  END IF;
END $$;

-- Check 3: a changed price, a new crawl and conflicting prices are new rows. Nothing is
-- overwritten, not even by the table owner.
SET LOCAL ROLE service_role;
DO $$
DECLARE _result jsonb; _offers jsonb := '[{"catalogVendorProductId": "401", "offerType": "retail", "price": 60, "currency": "USD"},
                                          {"catalogVendorProductId": "401", "offerType": "retail", "price": 61, "currency": "USD"}]';
BEGIN
  _result := public.t7f1b_record('101', '{"sourceType": "public_website", "sourceName": "Alpha site", "sourceUrl": "https://alpha.example/p1", "observedAt": "2026-11-05T10:00:00Z"}',
    '[{"catalogVendorProductId": "401", "offerType": "retail", "price": 59, "currency": "USD"}]');
  IF (_result->>'offersInserted')::int IS DISTINCT FROM 1 THEN RAISE EXCEPTION 'Check 3 failed: %', _result; END IF;
  _result := public.t7f1b_record('101', '{"sourceType": "public_website", "sourceName": "Alpha site", "sourceUrl": "https://alpha.example/p1", "observedAt": "2026-11-06T10:00:00Z"}', _offers);
  IF (_result->>'offersInserted')::int IS DISTINCT FROM 2 THEN RAISE EXCEPTION 'Check 3 failed: %', _result; END IF;
  -- The same crawl, its time written in another zone, is the same source.
  _result := public.t7f1b_record('101', '{"sourceType": "public_website", "sourceName": "Alpha site", "sourceUrl": "https://alpha.example/p1", "observedAt": "2026-11-06T05:00:00-05:00"}', _offers);
  IF (_result->>'offersExisting')::int IS DISTINCT FROM 2 OR (_result->>'sourceCreated')::boolean THEN
    RAISE EXCEPTION 'Check 3 failed: crawl re-run gave %', _result;
  END IF;
END $$;
RESET ROLE;
DO $$
DECLARE _statement text;
BEGIN
  IF (SELECT count(*) FROM public.vendor_offers WHERE offer_type = 'retail' AND organization_id = public.t7f1b_id('101')) <> 3 THEN
    RAISE EXCEPTION 'Check 3 failed: observations were overwritten';
  END IF;
  FOREACH _statement IN ARRAY ARRAY[
    'UPDATE public.vendor_offers SET price = price + 1',
    'UPDATE public.vendor_offers SET active = false, withdrawn_at = now(), withdrawn_reason = ''x'', price = 1',
    'UPDATE public.vendor_offer_sources SET terms = ''{}''',
    'UPDATE public.vendor_offer_sources SET imported_by = ''7f1b0000-0000-4000-8000-000000000001'''
  ] LOOP
    BEGIN
      EXECUTE _statement;
      RAISE EXCEPTION 'Check 3 failed: allowed %', _statement;
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
  END LOOP;
END $$;

-- Check 4: an offer recorded under an unlinked SKU stays the same offer after the SKU is linked.
DO $$
DECLARE _result jsonb; _source jsonb := '{"vendorId": "501", "sourceType": "manual", "sourceName": "Phone call", "observedAt": "2026-11-07T10:00:00Z"}';
BEGIN
  _result := public.t7f1b_record('101', _source, '[{"vendorProductId": "652", "offerType": "wholesale", "price": 4, "currency": "USD"}]');
  IF (_result->>'offersInserted')::int IS DISTINCT FROM 1 THEN RAISE EXCEPTION 'Check 4 failed: %', _result; END IF;
  UPDATE public.products SET catalog_product_id = public.t7f1b_id('303') WHERE id = public.t7f1b_id('602');
  UPDATE public.vendor_products SET catalog_vendor_product_id = public.t7f1b_id('403') WHERE id = public.t7f1b_id('652');
  _result := public.t7f1b_record('101', _source,
    '[{"vendorProductId": "652", "offerType": "wholesale", "price": 4, "currency": "USD"},
      {"catalogVendorProductId": "403", "offerType": "wholesale", "price": 4, "currency": "USD"}]');
  IF (_result->>'offersExisting')::int IS DISTINCT FROM 2 THEN RAISE EXCEPTION 'Check 4 failed: after linking %', _result; END IF;
  PERFORM set_config('request.jwt.claim.sub', public.t7f1b_id('1')::text, true);
  _result := public.t7f1b_list('101', '303');
  IF public.t7f1b_prices(_result, 'wholesale') IS DISTINCT FROM '4' THEN RAISE EXCEPTION 'Check 4 failed: read %', _result; END IF;
  -- Restore the fixture links for the data comparison below.
  UPDATE public.vendor_products SET catalog_vendor_product_id = NULL WHERE id = public.t7f1b_id('652');
  UPDATE public.products SET catalog_product_id = NULL WHERE id = public.t7f1b_id('602');
END $$;

-- Check 5: refusals. Every import is all or nothing: the source is not kept either.
SET LOCAL ROLE service_role;
DO $$
DECLARE
  _case record; _result jsonb;
  _source jsonb := '{"sourceType": "other", "sourceName": "Refused source", "observedAt": "2026-11-08T10:00:00Z"}';
  _good jsonb := '{"catalogVendorProductId": "401", "offerType": "retail", "price": 10, "currency": "USD"}';
BEGIN
  FOR _case IN
    SELECT * FROM (VALUES
      ('unlinked catalog', '{}'::jsonb, '{"catalogVendorProductId": "411"}'::jsonb, 'P0002'),
      ('inactive vendor', '{}', '{"catalogVendorProductId": "412"}', 'P0002'),
      ('unknown listing', '{}', '{"catalogVendorProductId": "999"}', 'P0002'),
      ('another organization''s SKU', '{}', '{"catalogVendorProductId": null, "vendorProductId": "653"}', 'P0002'),
      ('another organization''s vendor', '{"vendorId": "502"}', '{}', 'P0002'),
      ('inactive source vendor', '{"vendorId": "503"}', '{}', 'P0002'),
      ('source of another vendor', '{"vendorId": "504"}', '{}', '22023'),
      ('two listings', '{}', '{"vendorProductId": "651"}', '22023'),
      ('no listing', '{}', '{"catalogVendorProductId": null}', '22023'),
      ('misspelled expiry', '{}', '{"effectiveUntil": "2026-12-31"}', '22023'),
      ('unknown source field', '{"effectiveUntil": "2026-12-31"}', '{}', '22023'),
      ('infinite date', '{}', '{"effectiveTo": "infinity"}', '22023'),
      ('reversed dates', '{}', '{"effectiveFrom": "2026-12-31", "effectiveTo": "2026-12-01"}', '23514'),
      ('zero price', '{}', '{"price": 0}', '23514'),
      ('NaN price', '{}', '{"price": "NaN"}', '23514'),
      ('infinite price', '{}', '{"price": "Infinity"}', '23514'),
      ('missing price', '{}', '{"price": null}', '23502'),
      ('lowercase currency', '{}', '{"currency": "usd"}', '23514'),
      ('missing currency', '{}', '{"currency": null}', '23502'),
      ('unknown type', '{}', '{"offerType": "best"}', '23514'),
      ('quote without a reference', '{}', '{"offerType": "quote"}', '23514'),
      ('reference without a quote', '{}', '{"quoteReference": "Q-1"}', '23514'),
      ('unknown availability', '{}', '{"availabilityStatus": "maybe"}', '23514'),
      ('zero minimum', '{}', '{"minimumOrderQuantity": 0}', '23514'),
      ('website without a URL', '{"sourceType": "public_website"}', '{}', '23514'),
      ('unknown source type', '{"sourceType": "rumor"}', '{}', '23514'),
      ('malformed hash', '{"sha256": "abc", "fileName": "x"}', '{}', '23514'),
      ('terms list', '{"terms": []}', '{}', '23514'),
      ('future observation', '{"observedAt": "2999-01-01T00:00:00Z"}', '{}', '22023'),
      ('time without a zone', '{"observedAt": "2026-11-08T10:00:00"}', '{}', '22023')
    ) v(name, source_patch, offer_patch, expected)
  LOOP
    -- A valid offer first, so a kept partial import would be visible.
    _result := public.t7f1b_record('101', _source || _case.source_patch,
      jsonb_build_array(_good || '{"packageText": "first"}', _good || _case.offer_patch));
    IF COALESCE(_result->>'refused', '') !~ ('^' || _case.expected || ' ') THEN
      RAISE EXCEPTION 'Check 5 failed: % gave %', _case.name, _result;
    END IF;
  END LOOP;
  _result := public.t7f1b_record('101', _source, '[]', public.t7f1b_id('3'));
  IF COALESCE(_result->>'refused', '') !~ '^42501 ' THEN RAISE EXCEPTION 'Check 5 failed: staff importer %', _result; END IF;
  _result := public.t7f1b_record('101', _source, '[]', public.t7f1b_id('6'));
  IF COALESCE(_result->>'refused', '') !~ '^42501 ' THEN RAISE EXCEPTION 'Check 5 failed: removed importer %', _result; END IF;
END $$;
RESET ROLE;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.vendor_offer_sources WHERE source_name = 'Refused source')
     OR EXISTS (SELECT 1 FROM public.vendor_offers WHERE package_text = 'first') THEN
    RAISE EXCEPTION 'Check 5 failed: a refused import left rows behind';
  END IF;
END $$;

-- Check 6: security. B records its own offers on the listing A also has.
DO $$
DECLARE _result jsonb;
BEGIN
  _result := public.t7f1b_record('102', '{"vendorId": "502", "sourceType": "account_price_list", "sourceName": "B list", "observedAt": "2026-11-10T10:00:00Z"}',
    '[{"catalogVendorProductId": "401", "offerType": "account", "price": 33, "currency": "USD"},
      {"catalogVendorProductId": "401", "offerType": "retail", "price": 34, "currency": "USD"}]');
  IF (_result->>'offersInserted')::int IS DISTINCT FROM 2 THEN RAISE EXCEPTION 'Check 6 failed: %', _result; END IF;
END $$;
DO $$
DECLARE _role text; _object text;
BEGIN
  FOREACH _role IN ARRAY ARRAY['anon', 'authenticated', 'service_role'] LOOP
    FOREACH _object IN ARRAY ARRAY['public.vendor_offers', 'public.vendor_offer_sources'] LOOP
      IF has_table_privilege(_role, _object, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')
         OR has_any_column_privilege(_role, _object, 'SELECT, INSERT, UPDATE') THEN
        RAISE EXCEPTION 'Check 6 failed: % has privileges on %', _role, _object;
      END IF;
    END LOOP;
  END LOOP;
  FOREACH _object IN ARRAY ARRAY[
    'public.list_vendor_offers(uuid, uuid, uuid, uuid, boolean, integer, integer)',
    'public.get_product_offer_context(uuid, uuid, uuid)',
    'public.record_vendor_offers(uuid, jsonb, jsonb, uuid)',
    'public.withdraw_vendor_offers(uuid, uuid[], text)'
  ] LOOP
    IF has_function_privilege('anon', _object, 'EXECUTE') THEN
      RAISE EXCEPTION 'Check 6 failed: anon can execute %', _object;
    END IF;
  END LOOP;
  FOREACH _object IN ARRAY ARRAY[
    'public.record_vendor_offers(uuid, jsonb, jsonb, uuid)',
    'public.withdraw_vendor_offers(uuid, uuid[], text)',
    'public.vendor_offer_rows(uuid, uuid[], uuid[], date)',
    'public.vendor_offer_target(uuid, uuid, uuid)',
    'public.tg_guard_vendor_offer_evidence()'
  ] LOOP
    IF has_function_privilege('authenticated', _object, 'EXECUTE') THEN
      RAISE EXCEPTION 'Check 6 failed: signed-in users can execute %', _object;
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_class WHERE oid IN ('public.vendor_offers'::regclass, 'public.vendor_offer_sources'::regclass) AND NOT relrowsecurity)
     OR EXISTS (SELECT 1 FROM pg_policies WHERE tablename IN ('vendor_offers', 'vendor_offer_sources')) THEN
    RAISE EXCEPTION 'Check 6 failed: RLS is off or a policy exists';
  END IF;
END $$;
SET LOCAL ROLE authenticated;
DO $$
DECLARE _case record; _result jsonb; _statement text;
BEGIN
  FOR _case IN
    SELECT * FROM (VALUES
      ('1', '101', '49.5', '60,61'), ('2', '101', '49.5', '60,61'), ('5', '102', '33', '34'),
      ('3', '101', NULL, NULL), ('4', '101', NULL, NULL), ('5', '101', NULL, NULL),
      ('6', '101', NULL, NULL), ('7', '101', NULL, NULL), ('1', '102', NULL, NULL),
      ('2', '102', NULL, NULL), ('3', '102', NULL, NULL), ('4', '102', NULL, NULL), ('', '101', NULL, NULL)
    ) v(who, organization, account_prices, retail_prices)
  LOOP
    PERFORM set_config('request.jwt.claim.sub',
      (CASE WHEN _case.who = '' THEN '' ELSE public.t7f1b_id(_case.who)::text END), true);
    _result := public.t7f1b_list(_case.organization, '301');
    IF _case.account_prices IS NULL THEN
      IF COALESCE(_result->>'refused', '') !~ '^42501 ' THEN
        RAISE EXCEPTION 'Check 6 failed: user % read %: %', _case.who, _case.organization, _result;
      END IF;
      BEGIN
        _result := public.get_product_offer_context(public.t7f1b_id(_case.organization), NULL, public.t7f1b_id('301'));
        RAISE EXCEPTION 'Check 6 failed: user % read the context of %', _case.who, _case.organization;
      EXCEPTION WHEN insufficient_privilege THEN NULL;
      END;
    ELSIF public.t7f1b_prices(_result, 'account') IS DISTINCT FROM _case.account_prices
       OR public.t7f1b_prices(_result, 'retail') IS DISTINCT FROM _case.retail_prices THEN
      RAISE EXCEPTION 'Check 6 failed: user % in % read %', _case.who, _case.organization, _result;
    END IF;
  END LOOP;
  PERFORM set_config('request.jwt.claim.sub', public.t7f1b_id('1')::text, true);
  -- Another organization's product id is not found.
  BEGIN
    PERFORM public.list_vendor_offers(public.t7f1b_id('101'), public.t7f1b_id('603'));
    RAISE EXCEPTION 'Check 6 failed: a cross-organization product was accepted';
  EXCEPTION WHEN no_data_found THEN NULL;
  END;
  -- Even the owner has no table access and cannot write.
  FOREACH _statement IN ARRAY ARRAY[
    'SELECT 1 FROM public.vendor_offers', 'SELECT 1 FROM public.vendor_offer_sources',
    'DELETE FROM public.vendor_offers', 'UPDATE public.vendor_offers SET price = 1',
    'SELECT public.record_vendor_offers(public.t7f1b_id(''101''), ''{}'', ''[]'')',
    'SELECT public.withdraw_vendor_offers(public.t7f1b_id(''101''), ARRAY[gen_random_uuid()], ''x'')',
    'SELECT * FROM public.vendor_offer_rows(public.t7f1b_id(''101''), ARRAY[public.t7f1b_id(''401'')], ''{}'', current_date)',
    'SELECT * FROM public.vendor_offer_target(public.t7f1b_id(''101''), NULL, public.t7f1b_id(''301''))'
  ] LOOP
    BEGIN
      EXECUTE _statement;
      RAISE EXCEPTION 'Check 6 failed: the owner could run %', _statement;
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
  END LOOP;
END $$;
RESET ROLE;
-- Check 7: validity uses only stated dates; a future price list never hides the present one;
-- a newer source replaces an older one in the default list, including when it has expired.
DO $$
DECLARE
  _today date := (now() AT TIME ZONE 'UTC')::date; _result jsonb; _pair record; _type text;
BEGIN
  -- The source's effective date is the offer's start when the offer states none.
  FOR _pair IN SELECT * FROM (VALUES
      ('old', '2026-10-01T00:00:00Z', NULL::date, NULL::date, 100),
      ('present', '2026-10-02T00:00:00Z', _today - 30, NULL, 101),
      ('future', '2026-10-03T00:00:00Z', _today + 30, NULL, 102)
    ) v(name, observed, source_effective, effective_to, price)
  LOOP
    _result := public.t7f1b_record('101', jsonb_strip_nulls(jsonb_build_object(
        'vendorId', '504', 'sourceType', 'wholesale_price_list', 'sourceName', _pair.name,
        'observedAt', _pair.observed, 'effectiveDate', _pair.source_effective)),
      jsonb_build_array(jsonb_build_object('catalogVendorProductId', '431', 'offerType', 'wholesale',
        'price', _pair.price, 'currency', 'USD')));
    IF (_result->>'offersInserted')::int IS DISTINCT FROM 1 THEN RAISE EXCEPTION 'Check 7 failed: %', _result; END IF;
  END LOOP;
  _result := public.t7f1b_record('101', jsonb_build_object('vendorId', '504', 'sourceType', 'other',
      'sourceName', 'validity', 'observedAt', '2026-10-04T00:00:00Z'),
    jsonb_build_array(
      jsonb_build_object('catalogVendorProductId', '431', 'offerType', 'promotional', 'price', 1, 'currency', 'USD', 'effectiveTo', _today - 1),
      jsonb_build_object('catalogVendorProductId', '431', 'offerType', 'subscription', 'price', 2, 'currency', 'USD', 'effectiveFrom', _today, 'effectiveTo', _today),
      jsonb_build_object('catalogVendorProductId', '431', 'offerType', 'retail', 'price', 3, 'currency', 'CAD'),
      jsonb_build_object('catalogVendorProductId', '431', 'offerType', 'quote', 'price', 4, 'currency', 'USD',
        'quoteReference', 'Q-77', 'effectiveFrom', _today - 1, 'effectiveTo', _today + 29)));
  IF (_result->>'offersInserted')::int IS DISTINCT FROM 4 THEN RAISE EXCEPTION 'Check 7 failed: %', _result; END IF;
  _result := public.t7f1b_record('101', jsonb_build_object('vendorId', '504', 'sourceType', 'other',
      'sourceName', 'older promo', 'observedAt', '2026-10-03T12:00:00Z'),
    '[{"catalogVendorProductId": "431", "offerType": "promotional", "price": 9, "currency": "USD"}]');

  PERFORM set_config('request.jwt.claim.sub', public.t7f1b_id('1')::text, true);
  _result := public.t7f1b_list('101', '301');
  IF public.t7f1b_prices(_result, 'wholesale') IS DISTINCT FROM '101,102'
     OR public.t7f1b_prices(_result, 'promotional') IS DISTINCT FROM '1' THEN
    RAISE EXCEPTION 'Check 7 failed: latest %', _result;
  END IF;
  FOR _pair IN SELECT * FROM (VALUES (101, 'open_ended'), (102, 'not_yet_effective'), (1, 'expired'),
      (2, 'within_stated_dates'), (3, 'undated'), (4, 'within_stated_dates')) v(price, validity)
  LOOP
    IF (SELECT value->>'validity' FROM jsonb_array_elements(_result->'offers')
        WHERE value->>'vendorId' = public.t7f1b_id('504')::text AND (value->>'price')::numeric = _pair.price)
       IS DISTINCT FROM _pair.validity THEN
      RAISE EXCEPTION 'Check 7 failed: offer % is not % in %', _pair.price, _pair.validity, _result;
    END IF;
  END LOOP;
  IF NOT EXISTS (
    SELECT 1 FROM jsonb_array_elements(_result->'offers')
    WHERE value->>'offerType' = 'quote' AND value->>'quoteReference' = 'Q-77'
      AND value#>>'{source,sourceName}' = 'validity' AND (value->>'observedAt')::timestamptz = '2026-10-04T00:00:00Z'
      AND (value->>'observedAgeDays')::int = _today - DATE '2026-10-04'
      AND value->>'currency' = 'USD' AND value->>'vendorName' = 'Delta Supply'
  ) OR NOT EXISTS (
    SELECT 1 FROM jsonb_array_elements(_result->'offers')
    WHERE value#>>'{source,terms,geographic_restrictions}' = 'US only'
      AND value#>>'{source,sha256}' = repeat('a', 64) AND value->>'availabilityStatus' = 'in_stock'
  ) THEN
    RAISE EXCEPTION 'Check 7 failed: provenance %', _result;
  END IF;
  IF public.t7f1b_prices(public.t7f1b_list('101', '301', true), 'wholesale') IS DISTINCT FROM '100,101,102' THEN
    RAISE EXCEPTION 'Check 7 failed: history is incomplete';
  END IF;
  -- Paging and the vendor filter.
  _result := public.list_vendor_offers(public.t7f1b_id('101'), NULL, public.t7f1b_id('301'), public.t7f1b_id('504'), false, 2, 2);
  IF (_result->>'totalCount')::int <> 6 OR jsonb_array_length(_result->'offers') <> 2
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(_result->'offers') WHERE value->>'vendorId' <> public.t7f1b_id('504')::text) THEN
    RAISE EXCEPTION 'Check 7 failed: paging %', _result;
  END IF;
END $$;

-- Check 8: withdrawal is one-way, scoped and idempotent. It neither promotes older evidence
-- nor is undone by importing the same source again.
SET LOCAL ROLE service_role;
DO $$
DECLARE _offer uuid; _result jsonb; _source jsonb := jsonb_build_object('vendorId', '504', 'sourceType', 'wholesale_price_list',
  'sourceName', 'present', 'observedAt', '2026-10-02T00:00:00Z', 'effectiveDate', (now() AT TIME ZONE 'UTC')::date - 30);
BEGIN
  RESET ROLE;
  SELECT id INTO STRICT _offer FROM public.vendor_offers WHERE price = 101;
  PERFORM set_config('t7f1b.offer', _offer::text, true);
  SET LOCAL ROLE service_role;
  BEGIN
    PERFORM public.withdraw_vendor_offers(public.t7f1b_id('102'), ARRAY[_offer], 'wrong organization');
    RAISE EXCEPTION 'Check 8 failed: another organization withdrew an offer';
  EXCEPTION WHEN no_data_found THEN NULL;
  END;
  BEGIN
    PERFORM public.withdraw_vendor_offers(public.t7f1b_id('101'), ARRAY[_offer], ' ');
    RAISE EXCEPTION 'Check 8 failed: a withdrawal without a reason was accepted';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
  IF public.withdraw_vendor_offers(public.t7f1b_id('101'), ARRAY[_offer], 'Vendor retracted it') <> 1
     OR public.withdraw_vendor_offers(public.t7f1b_id('101'), ARRAY[_offer], 'again') <> 0 THEN
    RAISE EXCEPTION 'Check 8 failed: withdrawal is not idempotent';
  END IF;
  _result := public.t7f1b_record('101', _source, '[{"catalogVendorProductId": "431", "offerType": "wholesale", "price": 101, "currency": "USD"}]');
  IF (_result->>'offersExisting')::int IS DISTINCT FROM 1 THEN RAISE EXCEPTION 'Check 8 failed: re-import %', _result; END IF;
END $$;
RESET ROLE;
DO $$
DECLARE _result jsonb;
BEGIN
  IF (SELECT withdrawn_reason FROM public.vendor_offers WHERE id = current_setting('t7f1b.offer')::uuid AND NOT active)
     IS DISTINCT FROM 'Vendor retracted it' THEN
    RAISE EXCEPTION 'Check 8 failed: the withdrawal was not kept';
  END IF;
  _result := public.t7f1b_list('101', '301');
  IF public.t7f1b_prices(_result, 'wholesale') IS DISTINCT FROM '102' THEN
    RAISE EXCEPTION 'Check 8 failed: after withdrawal %', _result;
  END IF;
  IF public.t7f1b_prices(public.t7f1b_list('101', '301', true), 'wholesale') IS DISTINCT FROM '100,101,102' THEN
    RAISE EXCEPTION 'Check 8 failed: withdrawn history was lost';
  END IF;
  BEGIN
    UPDATE public.vendor_offers SET active = true, withdrawn_at = NULL, withdrawn_reason = NULL
    WHERE id = current_setting('t7f1b.offer')::uuid;
    RAISE EXCEPTION 'Check 8 failed: a withdrawn offer was revived';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
END $$;

-- Check 9: the read model keeps catalog facts, offers and purchases in separate sections.
SET LOCAL ROLE authenticated;
DO $$
DECLARE _context jsonb; _by_product jsonb; _offers text; _purchases text;
BEGIN
  _context := public.get_product_offer_context(public.t7f1b_id('101'), NULL, public.t7f1b_id('301'));
  _by_product := public.get_product_offer_context(public.t7f1b_id('101'), public.t7f1b_id('601'), NULL);
  IF _context->'currentOffers' IS DISTINCT FROM _by_product->'currentOffers'
     OR _context->'historicalPurchases' IS DISTINCT FROM _by_product->'historicalPurchases' THEN
    RAISE EXCEPTION 'Check 9 failed: the linked product reads differently';
  END IF;
  _offers := (_context->'currentOffers')::text;
  _purchases := (_context->'historicalPurchases')::text;
  IF _context#>>'{currentOffers,evidenceKind}' <> 'vendor_offer'
     OR _context#>>'{historicalPurchases,evidenceKind}' <> 'posted_purchase'
     OR (_context#>>'{historicalPurchases,totalCount}')::int <> 1
     OR (_context#>>'{historicalPurchases,observations,0,paidUnitPrice}')::numeric <> 40
     OR _offers ~ '(paidUnitPrice|purchaseDate|posted_purchase)'
     OR _purchases ~ '(offerId|offerType|49\.5)' THEN
    RAISE EXCEPTION 'Check 9 failed: evidence is mixed: %', _context;
  END IF;
  IF _context#>>'{catalogProducts,0,certifications,0,code}' IS DISTINCT FROM 'nsf_certified_for_sport'
     OR (SELECT string_agg(value->>'vendorSku', ',' ORDER BY value->>'vendorSku')
         FROM jsonb_array_elements(_context->'listings')) IS DISTINCT FROM 'A-1,D-1' THEN
    RAISE EXCEPTION 'Check 9 failed: catalog facts %', _context;
  END IF;
  IF _context::text ~* '(savings|cheapest|lowest|recommend|best)' THEN
    RAISE EXCEPTION 'Check 9 failed: the read model ranks vendors';
  END IF;
  -- A local product reads only its own SKUs.
  _by_product := public.list_vendor_offers(public.t7f1b_id('101'), public.t7f1b_id('602'));
  IF public.t7f1b_prices(_by_product, 'account') IS DISTINCT FROM '5' THEN
    RAISE EXCEPTION 'Check 9 failed: local product %', _by_product;
  END IF;
  -- Exactly one product must be chosen.
  BEGIN
    PERFORM public.list_vendor_offers(public.t7f1b_id('101'));
    RAISE EXCEPTION 'Check 9 failed: an unfiltered list was allowed';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
END $$;

-- Check 10: offers never price a commitment; purchases and Price Intelligence are unchanged.
SELECT set_config('request.jwt.claim.sub', public.t7f1b_id('1')::text, true);
DO $$
DECLARE _request uuid; _prices text;
BEGIN
  _request := public.submit_supply_request(public.t7f1b_id('101'), 'reorder', public.t7f1b_id('c01'), public.t7f1b_id('d01'), NULL,
    jsonb_build_array(
      jsonb_build_object('substitutionPolicy', 'vendor_may_vary', 'catalogProductId', public.t7f1b_id('301'), 'quantity', 1),
      jsonb_build_object('catalogVendorProductId', public.t7f1b_id('401'), 'quantity', 1),
      jsonb_build_object('productId', public.t7f1b_id('601'), 'quantity', 1)));
  PERFORM public.decide_supply_request(public.t7f1b_id('101'), _request, 'approved', NULL, NULL,
    (SELECT updated_at FROM public.supply_requests WHERE id = _request));
  SELECT string_agg(concat_ws('=', price_source, unit_cost_snapshot), ',' ORDER BY price_source) INTO _prices
  FROM public.supply_request_commitment_items item
  JOIN public.supply_request_items line ON line.id = item.supply_request_item_id
  WHERE line.supply_request_id = _request;
  IF _prices IS DISTINCT FROM 'product_purchase_history=40,unpriced,unpriced' THEN
    RAISE EXCEPTION 'Check 10 failed: commitments priced as %', _prices;
  END IF;
END $$;
RESET ROLE;
DO $$
DECLARE _others text; _object text;
BEGIN
  IF (SELECT count(*) FROM public.inventory_price_history WHERE organization_id = public.t7f1b_id('101')) <> 1
     OR public.t7f1b_fingerprint() <> current_setting('t7f1b.fingerprint') THEN
    RAISE EXCEPTION 'Check 10 failed: offers changed purchase, catalog, invoice or inventory data';
  END IF;
  SELECT string_agg(proname, ', ') INTO _others FROM pg_proc
  WHERE pronamespace = 'public'::regnamespace AND prosrc ~ '\mvendor_offer' AND proname NOT LIKE 't7f1b%'
    AND proname NOT IN ('record_vendor_offers', 'withdraw_vendor_offers', 'vendor_offer_rows',
                        'list_vendor_offers', 'get_product_offer_context', 'tg_guard_vendor_offer_evidence');
  IF _others IS NOT NULL THEN RAISE EXCEPTION 'Check 10 failed: offers are also used by %', _others; END IF;
END $$;

-- Check 11: global product attributes cannot hold prices, and ordinary ones still work.
DO $$
DECLARE _key text;
BEGIN
  FOREACH _key IN ARRAY ARRAY['price', 'account_price', 'wholesale_price', 'quote_price', 'discount'] LOOP
    BEGIN
      UPDATE public.catalog_products SET attributes = jsonb_build_object('size', '450 g', _key, 49.5)
      WHERE id = public.t7f1b_id('301');
      RAISE EXCEPTION 'Check 11 failed: attribute % accepted', _key;
    EXCEPTION WHEN check_violation THEN NULL;
    END;
  END LOOP;
  UPDATE public.catalog_products SET attributes = '{"size": "450 g", "servings": 90}' WHERE id = public.t7f1b_id('301');
END $$;

-- Check 12: removing an organization or an importer's account is not blocked by evidence.
DO $$
BEGIN
  DELETE FROM auth.users WHERE id = public.t7f1b_id('2');
  IF EXISTS (SELECT 1 FROM public.vendor_offer_sources WHERE id = current_setting('t7f1b.source')::uuid AND imported_by IS NOT NULL) THEN
    RAISE EXCEPTION 'Check 12 failed: the deleted importer is still referenced';
  END IF;
  -- A new organization whose only data is a vendor, its SKU and offers on it.
  INSERT INTO public.organizations (id, name, created_by) VALUES (public.t7f1b_id('103'), 'Phase 7F.1B Org C', public.t7f1b_id('7'));
  INSERT INTO public.vendors (id, organization_id, name, active) VALUES (public.t7f1b_id('506'), public.t7f1b_id('103'), 'C Vendor', true);
  INSERT INTO public.products (id, organization_id, name) VALUES (public.t7f1b_id('604'), public.t7f1b_id('103'), 'C Product');
  INSERT INTO public.vendor_products (id, organization_id, vendor_id, product_id, vendor_sku)
  VALUES (public.t7f1b_id('654'), public.t7f1b_id('103'), public.t7f1b_id('506'), public.t7f1b_id('604'), 'C-1');
  IF (public.t7f1b_record('103', '{"vendorId": "506", "sourceType": "manual", "sourceName": "C", "observedAt": "2026-11-01T00:00:00Z"}',
      '[{"vendorProductId": "654", "offerType": "account", "price": 1, "currency": "USD"}]')->>'offersInserted')::int IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'Check 12 failed: organization C offer was not recorded';
  END IF;
  BEGIN
    DELETE FROM public.vendors WHERE id = public.t7f1b_id('506');
    RAISE EXCEPTION 'Check 12 failed: a vendor with offers was deleted';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;
  BEGIN
    DELETE FROM public.organizations WHERE id = public.t7f1b_id('103');
  EXCEPTION WHEN foreign_key_violation THEN
    RAISE EXCEPTION 'Check 12 failed: offers block organization deletion: %', SQLERRM;
  END;
  IF EXISTS (SELECT 1 FROM public.vendor_offers WHERE organization_id = public.t7f1b_id('103'))
     OR EXISTS (SELECT 1 FROM public.vendor_offer_sources WHERE organization_id = public.t7f1b_id('103')) THEN
    RAISE EXCEPTION 'Check 12 failed: offers outlived their organization';
  END IF;
END $$;

SELECT 'phase7f1b vendor offers: 12 checks passed';
ROLLBACK;
