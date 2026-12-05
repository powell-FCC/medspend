-- Phase 7F.1B request intent: rollback-only behavior suite. Run on a disposable database
-- with every migration applied. Every failure is raised as "Check N failed: ...".
BEGIN;
SET LOCAL client_min_messages = warning;
\ir support/phase7f1b_fixture.sql

-- Submits one line as the current user. Returns the request id, or the refusal.
CREATE FUNCTION public.t7f1b_submit(_line jsonb, _organization text DEFAULT '101') RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
  RETURN public.submit_supply_request(public.t7f1b_id(_organization), 'reorder',
    public.t7f1b_id(CASE _organization WHEN '101' THEN 'c01' ELSE 'c02' END),
    public.t7f1b_id(CASE _organization WHEN '101' THEN 'd01' ELSE 'd02' END), 'note',
    jsonb_build_array(public.t7f1b_expand(_line) || '{"quantity": 2}'));
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || ' ' || SQLERRM;
END $$;
CREATE FUNCTION public.t7f1b_edit(_request uuid, _items jsonb) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM public.update_submitted_supply_request(public.t7f1b_id('101'), _request, 'low_stock',
    public.t7f1b_id('c01'), public.t7f1b_id('d01'), 'edited', _items);
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || ' ' || SQLERRM;
END $$;
CREATE FUNCTION public.t7f1b_snapshot(_request uuid) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  SELECT concat((SELECT r::text FROM supply_requests r WHERE id = _request),
    (SELECT string_agg(i::text, '|' ORDER BY i.id) FROM supply_request_items i WHERE supply_request_id = _request),
    (SELECT count(*) FROM supply_request_updates u WHERE supply_request_id = _request)) $$;
-- Certification evidence for Checks 11 and 12 (the fixture gives 301 an active NSF row):
--   301  NSF and second program, active, no expiry; also an active row of the retired type
--   302  NSF active, expiring tomorrow; no second program
--   303  NSF expired an hour ago; second program on an inactive row
INSERT INTO public.catalog_product_certifications
  (catalog_product_id, certification_code, evidence_reference, verified_at, expires_at, active)
VALUES
  (public.t7f1b_id('301'), 'phase7f1b_second', 'suite', now() - interval '2 days', NULL, true),
  (public.t7f1b_id('301'), 'phase7f1b_retired', 'suite', now() - interval '2 days', NULL, true),
  (public.t7f1b_id('302'), 'nsf_certified_for_sport', 'suite', now() - interval '2 days', now() + interval '1 day', true),
  (public.t7f1b_id('303'), 'nsf_certified_for_sport', 'suite', now() - interval '2 days', now() - interval '1 hour', true),
  (public.t7f1b_id('303'), 'phase7f1b_second', 'suite', now() - interval '2 days', NULL, false);
SELECT set_config('t7f1b.fingerprint', public.t7f1b_fingerprint(), true);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', public.t7f1b_id('3')::text, true);

-- Check 1: legacy payloads (no new keys) store exactly the old shapes with no intent.
DO $$
DECLARE _line jsonb; _result text; _row public.supply_request_items%ROWTYPE;
BEGIN
  FOREACH _line IN ARRAY ARRAY[
    '{"freeTextItem": "Ice bags"}', '{"productId": "602"}', '{"inventoryItemId": "682"}',
    '{"inventoryItemId": "681"}', '{"vendorProductId": "651"}', '{"catalogVendorProductId": "402"}'
  ]::jsonb[] LOOP
    _result := public.t7f1b_submit(_line);
    IF _result !~ '^[0-9a-f-]{36}$' THEN RAISE EXCEPTION 'Check 1 failed: % refused: %', _line, _result; END IF;
    SELECT * INTO STRICT _row FROM public.supply_request_items WHERE supply_request_id = _result::uuid;
    IF num_nonnulls(_row.substitution_policy, _row.catalog_product_id, _row.catalog_concept_id) <> 0
       OR _row.required_certification_codes IS NOT NULL THEN
      RAISE EXCEPTION 'Check 1 failed: % received intent', _line;
    END IF;
  END LOOP;
END $$;

-- Check 2: every allowed shape is stored as given.
DO $$
DECLARE _line jsonb; _result text; _row public.supply_request_items%ROWTYPE; _expected jsonb;
BEGIN
  FOREACH _line IN ARRAY ARRAY[
    '{"substitutionPolicy": "exact", "catalogProductId": "301"}',
    '{"substitutionPolicy": "exact", "catalogVendorProductId": "402"}',
    '{"substitutionPolicy": "exact", "vendorProductId": "651"}',
    '{"substitutionPolicy": "exact", "productId": "602"}',
    '{"substitutionPolicy": "exact", "inventoryItemId": "682"}',
    '{"substitutionPolicy": "vendor_may_vary", "catalogProductId": "301"}',
    '{"substitutionPolicy": "vendor_may_vary", "productId": "602"}',
    '{"substitutionPolicy": "vendor_may_vary", "inventoryItemId": "681"}',
    '{"substitutionPolicy": "approved_alternatives", "catalogProductId": "301", "catalogConceptId": "901"}',
    '{"substitutionPolicy": "approved_alternatives", "productId": "601", "catalogConceptId": "901"}',
    '{"substitutionPolicy": "approved_alternatives", "catalogProductId": "302", "catalogConceptId": "901", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "901"}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "901", "requiredCertificationCodes": ["phase7f1b_second", "nsf_certified_for_sport", "phase7f1b_second"]}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "901", "requiredCertificationCodes": []}'
  ]::jsonb[] LOOP
    _result := public.t7f1b_submit(_line);
    IF _result !~ '^[0-9a-f-]{36}$' THEN RAISE EXCEPTION 'Check 2 failed: % refused: %', _line, _result; END IF;
    SELECT * INTO STRICT _row FROM public.supply_request_items WHERE supply_request_id = _result::uuid;
    _expected := public.t7f1b_expand(_line);
    IF _row.substitution_policy IS DISTINCT FROM _expected->>'substitutionPolicy'
       OR _row.catalog_product_id IS DISTINCT FROM (_expected->>'catalogProductId')::uuid
       OR _row.catalog_concept_id IS DISTINCT FROM (_expected->>'catalogConceptId')::uuid
       OR _row.organization_id <> public.t7f1b_id('101') THEN
      RAISE EXCEPTION 'Check 2 failed: % stored as %', _line, _row;
    END IF;
    IF _row.substitution_policy IN ('concept_only', 'vendor_may_vary', 'approved_alternatives')
       AND num_nonnulls(_row.vendor_product_id, _row.catalog_vendor_product_id) <> 0 THEN
      RAISE EXCEPTION 'Check 2 failed: % was resolved to a vendor', _line;
    END IF;
    IF _row.substitution_policy = 'concept_only'
       AND num_nonnulls(_row.product_id, _row.catalog_product_id, _row.inventory_item_id) <> 0 THEN
      RAISE EXCEPTION 'Check 2 failed: the concept was resolved to a product';
    END IF;
    IF _line ? 'requiredCertificationCodes' AND _row.required_certification_codes IS DISTINCT FROM
       (CASE jsonb_array_length(_line->'requiredCertificationCodes')
         WHEN 1 THEN ARRAY['nsf_certified_for_sport']
         WHEN 3 THEN ARRAY['nsf_certified_for_sport', 'phase7f1b_second'] END) THEN
      RAISE EXCEPTION 'Check 2 failed: requirements stored as %', _row.required_certification_codes;
    END IF;
  END LOOP;
END $$;

-- Check 3: contradictory combinations are refused with a clear 22023, never stored.
DO $$
DECLARE _line jsonb; _result text;
BEGIN
  FOREACH _line IN ARRAY ARRAY[
    '{"substitutionPolicy": "concept_only"}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "901", "catalogProductId": "301"}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "901", "productId": "601"}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "901", "catalogVendorProductId": "401"}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "901", "inventoryItemId": "681"}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "901", "freeTextItem": "Creatine"}',
    '{"substitutionPolicy": "vendor_may_vary"}',
    '{"substitutionPolicy": "vendor_may_vary", "catalogConceptId": "901"}',
    '{"substitutionPolicy": "vendor_may_vary", "catalogProductId": "301", "catalogConceptId": "901"}',
    '{"substitutionPolicy": "vendor_may_vary", "catalogVendorProductId": "401"}',
    '{"substitutionPolicy": "vendor_may_vary", "vendorProductId": "651"}',
    '{"substitutionPolicy": "vendor_may_vary", "catalogProductId": "301", "productId": "601"}',
    '{"substitutionPolicy": "vendor_may_vary", "inventoryItemId": "682"}',
    '{"substitutionPolicy": "approved_alternatives", "catalogProductId": "301"}',
    '{"substitutionPolicy": "approved_alternatives", "catalogConceptId": "901"}',
    '{"substitutionPolicy": "approved_alternatives", "catalogConceptId": "901", "catalogVendorProductId": "401"}',
    '{"substitutionPolicy": "exact"}',
    '{"substitutionPolicy": "exact", "freeTextItem": "Tape"}',
    '{"substitutionPolicy": "exact", "catalogProductId": "301", "catalogVendorProductId": "401"}',
    '{"substitutionPolicy": "exact", "catalogProductId": "301", "catalogConceptId": "901"}',
    '{"substitutionPolicy": "anything", "productId": "601"}',
    '{"catalogProductId": "301"}', '{"catalogConceptId": "901"}',
    '{"productId": "601", "catalogConceptId": "901"}',
    '{"freeTextItem": "Creatine", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "901", "requiredCertificationCodes": "nsf_certified_for_sport"}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "901", "requiredCertificationCodes": [null]}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "901", "requiredCertificationCodes": ["invented"]}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "901", "requiredCertificationCodes": ["phase7f1b_retired"]}'
  ]::jsonb[] LOOP
    _result := public.t7f1b_submit(_line);
    IF _result !~ '^22023 ' THEN RAISE EXCEPTION 'Check 3 failed: % gave %', _line, _result; END IF;
  END LOOP;
END $$;

-- Check 4: alternatives need a recorded concept link to the preferred product. A shared
-- name is not one, and neither is a local product without a catalog link.
DO $$
DECLARE _line jsonb; _result text;
BEGIN
  FOREACH _line IN ARRAY ARRAY[
    '{"substitutionPolicy": "approved_alternatives", "catalogProductId": "303", "catalogConceptId": "901"}',
    '{"substitutionPolicy": "approved_alternatives", "productId": "602", "catalogConceptId": "901"}'
  ]::jsonb[] LOOP
    _result := public.t7f1b_submit(_line);
    IF _result <> '22023 The preferred product is not linked to the selected concept' THEN
      RAISE EXCEPTION 'Check 4 failed: % gave %', _line, _result;
    END IF;
  END LOOP;
END $$;

-- Check 5: catalog scope. Unlinked (Beta), inactive-vendor (Gamma) and discontinued catalog
-- identities are unavailable in every new shape, and 7F.1A's listing scope is unchanged.
DO $$
DECLARE _line jsonb; _result text;
BEGIN
  FOREACH _line IN ARRAY ARRAY[
    '{"catalogVendorProductId": "411"}',
    '{"catalogVendorProductId": "412"}',
    '{"substitutionPolicy": "exact", "catalogVendorProductId": "411"}',
    '{"substitutionPolicy": "exact", "catalogProductId": "311"}',
    '{"substitutionPolicy": "vendor_may_vary", "catalogProductId": "311"}',
    '{"substitutionPolicy": "vendor_may_vary", "catalogProductId": "312"}',
    '{"substitutionPolicy": "vendor_may_vary", "catalogProductId": "304"}',
    '{"substitutionPolicy": "vendor_may_vary", "catalogProductId": "999"}',
    '{"substitutionPolicy": "approved_alternatives", "catalogProductId": "311", "catalogConceptId": "901"}'
  ]::jsonb[] LOOP
    _result := public.t7f1b_submit(_line);
    IF _result <> 'P0002 A selected global catalog product is unavailable' THEN
      RAISE EXCEPTION 'Check 5 failed: % gave %', _line, _result;
    END IF;
  END LOOP;
  FOREACH _line IN ARRAY ARRAY[
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "902"}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "903"}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "904"}',
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "999"}'
  ]::jsonb[] LOOP
    _result := public.t7f1b_submit(_line);
    IF _result <> 'P0002 A selected catalog concept is unavailable' THEN
      RAISE EXCEPTION 'Check 5 failed: % gave %', _line, _result;
    END IF;
  END LOOP;
  -- Another organization's product.
  _result := public.t7f1b_submit('{"substitutionPolicy": "vendor_may_vary", "productId": "603"}');
  IF _result <> 'P0002 A selected product is unavailable for this organization' THEN
    RAISE EXCEPTION 'Check 5 failed: cross-organization product gave %', _result;
  END IF;
END $$;

-- Check 6: edits replace intent; a refused edit changes nothing; a client that does not
-- send substitutionPolicy cannot erase intent; cancellation keeps the lines.
DO $$
DECLARE _request uuid; _before text; _result text; _legacy uuid;
BEGIN
  _request := public.t7f1b_submit('{"substitutionPolicy": "concept_only", "catalogConceptId": "901", "requiredCertificationCodes": ["nsf_certified_for_sport"]}')::uuid;
  _before := public.t7f1b_snapshot(_request);
  -- What the deployed app sends when it edits this line: free text.
  _result := public.t7f1b_edit(_request, '[{"freeTextItem": "Requested item", "quantity": 5}]');
  IF _result !~ '^55000 ' THEN RAISE EXCEPTION 'Check 6 failed: an old client erased intent: %', _result; END IF;
  _result := public.t7f1b_edit(_request, jsonb_build_array(
    jsonb_build_object('substitutionPolicy', 'concept_only', 'catalogConceptId', public.t7f1b_id('901'), 'quantity', 1),
    jsonb_build_object('freeTextItem', 'Added by an old client', 'quantity', 1)));
  IF _result !~ '^55000 ' THEN RAISE EXCEPTION 'Check 6 failed: a mixed payload was accepted: %', _result; END IF;
  -- The second line is refused after the first was written: everything must roll back.
  _result := public.t7f1b_edit(_request, jsonb_build_array(
    jsonb_build_object('substitutionPolicy', 'exact', 'productId', public.t7f1b_id('602'), 'quantity', 1),
    jsonb_build_object('substitutionPolicy', 'exact', 'catalogProductId', public.t7f1b_id('311'), 'quantity', 1)));
  IF _result !~ '^P0002 ' THEN RAISE EXCEPTION 'Check 6 failed: an unlinked product edit gave %', _result; END IF;
  _result := public.t7f1b_edit(_request, '[{"substitutionPolicy": "concept_only", "quantity": 1}]');
  IF _result !~ '^22023 ' THEN RAISE EXCEPTION 'Check 6 failed: a contradictory edit gave %', _result; END IF;
  IF public.t7f1b_snapshot(_request) IS DISTINCT FROM _before THEN
    RAISE EXCEPTION 'Check 6 failed: a refused edit changed the request';
  END IF;

  -- An intent-aware edit works, including back to a line without intent (explicit null).
  _result := public.t7f1b_edit(_request, jsonb_build_array(
    jsonb_build_object('substitutionPolicy', 'vendor_may_vary', 'catalogProductId', public.t7f1b_id('301'), 'quantity', 3),
    jsonb_build_object('substitutionPolicy', NULL, 'freeTextItem', 'Ice', 'quantity', 1)));
  IF _result <> 'ok' OR (
    SELECT count(*) FROM public.supply_request_items WHERE supply_request_id = _request
      AND ((substitution_policy = 'vendor_may_vary' AND catalog_product_id = public.t7f1b_id('301')
            AND catalog_concept_id IS NULL AND required_certification_codes IS NULL AND quantity = 3)
        OR (substitution_policy IS NULL AND free_text_item = 'Ice'))
  ) <> 2 THEN RAISE EXCEPTION 'Check 6 failed: an intent-aware edit gave %', _result; END IF;

  _before := (SELECT string_agg(i::text, '|' ORDER BY i.id) FROM public.supply_request_items i WHERE supply_request_id = _request);
  PERFORM public.cancel_submitted_supply_request(public.t7f1b_id('101'), _request);
  IF (SELECT status FROM public.supply_requests WHERE id = _request) <> 'cancelled'
     OR _before IS DISTINCT FROM (SELECT string_agg(i::text, '|' ORDER BY i.id) FROM public.supply_request_items i WHERE supply_request_id = _request) THEN
    RAISE EXCEPTION 'Check 6 failed: cancellation changed the request lines';
  END IF;
  _result := public.t7f1b_edit(_request, '[{"substitutionPolicy": null, "freeTextItem": "Late", "quantity": 1}]');
  IF _result !~ '^55000 This request has been cancelled' THEN RAISE EXCEPTION 'Check 6 failed: cancelled edit gave %', _result; END IF;

  -- Requests without intent are edited by the deployed app exactly as before.
  _legacy := public.t7f1b_submit('{"productId": "602"}')::uuid;
  _result := public.t7f1b_edit(_legacy, '[{"freeTextItem": "Plain", "quantity": 1}]');
  IF _result <> 'ok' THEN RAISE EXCEPTION 'Check 6 failed: a legacy edit gave %', _result; END IF;
END $$;

-- Check 11: required certifications constrain the selected exact or preferred product. All
-- are required (never any one); a row counts only if it is active, unexpired and on that
-- exact catalog product; the certification type must be active. Concept-only lines name no
-- product and are unchanged. Lines without requirements behave as before.
DO $$
DECLARE _line jsonb; _result text; _row public.supply_request_items%ROWTYPE;
BEGIN
  FOREACH _line IN ARRAY ARRAY[
    -- exact: the catalog product, a listing of it, an organization SKU or product linked to it
    '{"substitutionPolicy": "exact", "catalogProductId": "301", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    '{"substitutionPolicy": "exact", "catalogVendorProductId": "401", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    '{"substitutionPolicy": "exact", "vendorProductId": "651", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    '{"substitutionPolicy": "exact", "productId": "601", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    -- an expiry in the future still counts
    '{"substitutionPolicy": "exact", "catalogProductId": "302", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    -- multiple requirements, all held
    '{"substitutionPolicy": "exact", "catalogProductId": "301", "requiredCertificationCodes": ["phase7f1b_second", "nsf_certified_for_sport"]}',
    '{"substitutionPolicy": "vendor_may_vary", "catalogProductId": "301", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    '{"substitutionPolicy": "vendor_may_vary", "productId": "601", "requiredCertificationCodes": ["nsf_certified_for_sport", "phase7f1b_second"]}',
    '{"substitutionPolicy": "approved_alternatives", "catalogProductId": "301", "catalogConceptId": "901", "requiredCertificationCodes": ["nsf_certified_for_sport", "phase7f1b_second"]}',
    '{"substitutionPolicy": "approved_alternatives", "productId": "601", "catalogConceptId": "901", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    '{"substitutionPolicy": "approved_alternatives", "catalogProductId": "302", "catalogConceptId": "901", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    -- concept_only: no product to check, even when no concept member holds the second program
    '{"substitutionPolicy": "concept_only", "catalogConceptId": "901", "requiredCertificationCodes": ["nsf_certified_for_sport", "phase7f1b_second"]}',
    -- no requirement: unchanged, including products without certifications
    '{"substitutionPolicy": "exact", "catalogProductId": "303"}',
    '{"substitutionPolicy": "vendor_may_vary", "catalogProductId": "302"}',
    '{"substitutionPolicy": "exact", "productId": "602"}'
  ]::jsonb[] LOOP
    _result := public.t7f1b_submit(_line);
    IF _result !~ '^[0-9a-f-]{36}$' THEN RAISE EXCEPTION 'Check 11 failed: % refused: %', _line, _result; END IF;
    SELECT * INTO STRICT _row FROM public.supply_request_items WHERE supply_request_id = _result::uuid;
    IF _row.required_certification_codes IS DISTINCT FROM (
      SELECT array_agg(DISTINCT code ORDER BY code)
      FROM jsonb_array_elements_text(COALESCE(_line->'requiredCertificationCodes', '[]')) code
    ) THEN
      RAISE EXCEPTION 'Check 11 failed: % stored requirements %', _line, _row.required_certification_codes;
    END IF;
  END LOOP;

  FOREACH _line IN ARRAY ARRAY[
    -- exact: uncertified, expired, inactive product row, one of two missing
    '{"substitutionPolicy": "exact", "catalogProductId": "302", "requiredCertificationCodes": ["phase7f1b_second"]}',
    '{"substitutionPolicy": "exact", "catalogVendorProductId": "402", "requiredCertificationCodes": ["phase7f1b_second"]}',
    '{"substitutionPolicy": "exact", "catalogProductId": "303", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    '{"substitutionPolicy": "exact", "catalogProductId": "303", "requiredCertificationCodes": ["phase7f1b_second"]}',
    '{"substitutionPolicy": "exact", "catalogProductId": "302", "requiredCertificationCodes": ["nsf_certified_for_sport", "phase7f1b_second"]}',
    -- exact identities with no catalog product cannot prove a certification
    '{"substitutionPolicy": "exact", "productId": "602", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    '{"substitutionPolicy": "exact", "vendorProductId": "652", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    '{"substitutionPolicy": "exact", "inventoryItemId": "682", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    -- vendor_may_vary: the exact product itself must qualify
    '{"substitutionPolicy": "vendor_may_vary", "catalogProductId": "302", "requiredCertificationCodes": ["phase7f1b_second"]}',
    '{"substitutionPolicy": "vendor_may_vary", "catalogProductId": "303", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    '{"substitutionPolicy": "vendor_may_vary", "productId": "602", "requiredCertificationCodes": ["nsf_certified_for_sport"]}',
    -- approved_alternatives: linked to the concept, but the preferred product lacks one;
    -- a certified concept member (301) does not make the preference acceptable
    '{"substitutionPolicy": "approved_alternatives", "catalogProductId": "302", "catalogConceptId": "901", "requiredCertificationCodes": ["phase7f1b_second"]}',
    '{"substitutionPolicy": "approved_alternatives", "catalogProductId": "302", "catalogConceptId": "901", "requiredCertificationCodes": ["nsf_certified_for_sport", "phase7f1b_second"]}'
  ]::jsonb[] LOOP
    _result := public.t7f1b_submit(_line);
    IF _result IS DISTINCT FROM '22023 The selected product does not meet the required certification requirements.' THEN
      RAISE EXCEPTION 'Check 11 failed: % gave %', _line, _result;
    END IF;
  END LOOP;

  -- An inactive certification type is refused even though 301 has an active row of it.
  FOREACH _line IN ARRAY ARRAY[
    '{"substitutionPolicy": "exact", "catalogProductId": "301", "requiredCertificationCodes": ["phase7f1b_retired"]}',
    '{"substitutionPolicy": "vendor_may_vary", "catalogProductId": "301", "requiredCertificationCodes": ["nsf_certified_for_sport", "phase7f1b_retired"]}'
  ]::jsonb[] LOOP
    _result := public.t7f1b_submit(_line);
    IF _result IS DISTINCT FROM '22023 A certification requirement is not available' THEN
      RAISE EXCEPTION 'Check 11 failed: % gave %', _line, _result;
    END IF;
  END LOOP;
END $$;

-- Check 12: an edit with one line whose product does not meet its requirements is refused
-- as a whole, wherever that line is, and leaves the request byte-for-byte unchanged.
DO $$
DECLARE _request uuid; _before text; _result text; _valid jsonb; _invalid jsonb;
BEGIN
  _request := public.submit_supply_request(public.t7f1b_id('101'), 'reorder', public.t7f1b_id('c01'),
    public.t7f1b_id('d01'), 'note', jsonb_build_array(
      public.t7f1b_expand('{"substitutionPolicy": "approved_alternatives", "catalogProductId": "301", "catalogConceptId": "901", "requiredCertificationCodes": ["nsf_certified_for_sport"]}') || '{"quantity": 2}',
      public.t7f1b_expand('{"substitutionPolicy": "exact", "catalogProductId": "302"}') || '{"quantity": 1}'));
  _before := public.t7f1b_snapshot(_request);
  _valid := public.t7f1b_expand('{"substitutionPolicy": "vendor_may_vary", "catalogProductId": "301", "requiredCertificationCodes": ["phase7f1b_second", "nsf_certified_for_sport"]}') || '{"quantity": 4}';
  _invalid := public.t7f1b_expand('{"substitutionPolicy": "approved_alternatives", "catalogProductId": "302", "catalogConceptId": "901", "requiredCertificationCodes": ["nsf_certified_for_sport", "phase7f1b_second"]}') || '{"quantity": 3}';
  FOREACH _result IN ARRAY ARRAY[
    public.t7f1b_edit(_request, jsonb_build_array(_valid, _invalid)),
    public.t7f1b_edit(_request, jsonb_build_array(_invalid, _valid)),
    public.t7f1b_edit(_request, jsonb_build_array(_valid,
      public.t7f1b_expand('{"substitutionPolicy": "exact", "catalogProductId": "303", "requiredCertificationCodes": ["nsf_certified_for_sport"]}') || '{"quantity": 1}'))
  ] LOOP
    IF _result IS DISTINCT FROM '22023 The selected product does not meet the required certification requirements.' THEN
      RAISE EXCEPTION 'Check 12 failed: a certified-preference edit gave %', _result;
    END IF;
    IF public.t7f1b_snapshot(_request) IS DISTINCT FROM _before THEN
      RAISE EXCEPTION 'Check 12 failed: a refused edit changed the request';
    END IF;
  END LOOP;

  _result := public.t7f1b_edit(_request, jsonb_build_array(_valid,
    public.t7f1b_expand('{"substitutionPolicy": "exact", "catalogProductId": "302", "requiredCertificationCodes": ["nsf_certified_for_sport"]}') || '{"quantity": 1}'));
  IF _result <> 'ok' OR (
    SELECT count(*) FROM public.supply_request_items WHERE supply_request_id = _request
      AND ((substitution_policy = 'vendor_may_vary' AND catalog_product_id = public.t7f1b_id('301') AND quantity = 4
            AND required_certification_codes = ARRAY['nsf_certified_for_sport', 'phase7f1b_second'])
        OR (substitution_policy = 'exact' AND catalog_product_id = public.t7f1b_id('302') AND quantity = 1
            AND required_certification_codes = ARRAY['nsf_certified_for_sport']))
  ) <> 2 THEN RAISE EXCEPTION 'Check 12 failed: a valid certified edit gave %', _result; END IF;
END $$;

-- Check 7: who can request and read. The line is visible to its requester and A's admins.
DO $$
DECLARE _request uuid; _result text; _user text; _count integer;
BEGIN
  _request := public.t7f1b_submit('{"substitutionPolicy": "concept_only", "catalogConceptId": "901"}')::uuid;
  PERFORM set_config('t7f1b.request', _request::text, true);
  FOREACH _user IN ARRAY ARRAY['1', '2', '3', '4', '5', '6', '7'] LOOP
    PERFORM set_config('request.jwt.claim.sub', public.t7f1b_id(_user)::text, true);
    SELECT count(*) INTO _count FROM public.supply_request_items WHERE supply_request_id = _request;
    IF _count <> (CASE WHEN _user IN ('1', '2', '3') THEN 1 ELSE 0 END) THEN
      RAISE EXCEPTION 'Check 7 failed: user % sees % lines', _user, _count;
    END IF;
    _result := public.t7f1b_submit('{"substitutionPolicy": "concept_only", "catalogConceptId": "901"}');
    IF (_result ~ '^[0-9a-f-]{36}$') <> (_user IN ('1', '2', '3')) THEN
      RAISE EXCEPTION 'Check 7 failed: user % submitted to A: %', _user, _result;
    END IF;
  END LOOP;
  -- B uses Beta, so the same Beta identities are available there. Scope is per organization.
  PERFORM set_config('request.jwt.claim.sub', public.t7f1b_id('4')::text, true);
  _result := public.t7f1b_submit('{"substitutionPolicy": "concept_only", "catalogConceptId": "902"}', '102');
  IF _result !~ '^[0-9a-f-]{36}$' THEN RAISE EXCEPTION 'Check 7 failed: B could not use its own catalog: %', _result; END IF;
END $$;

-- No direct writes, and the writer and its helper are not callable by clients.
DO $$
BEGIN
  BEGIN
    INSERT INTO public.supply_request_items (organization_id, supply_request_id, quantity, substitution_policy, catalog_concept_id)
    VALUES (public.t7f1b_id('101'), current_setting('t7f1b.request')::uuid, 1, 'concept_only', public.t7f1b_id('902'));
    RAISE EXCEPTION 'Check 7 failed: a direct line insert was accepted';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  IF has_function_privilege('authenticated', 'public.replace_supply_request_items(uuid, uuid, jsonb)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.organization_can_request_catalog_product(uuid, uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Check 7 failed: an internal request function is callable';
  END IF;
END $$;
RESET ROLE;

-- Check 8: the CHECK constraint alone (bypassing the writer) enforces the matrix.
DO $$
DECLARE _shape record;
BEGIN
  FOR _shape IN
    SELECT * FROM (VALUES
      ('concept_only', NULL, NULL, NULL, NULL, NULL, NULL, NULL::text[]),
      ('concept_only', NULL, NULL, NULL, NULL, '301', '901', NULL),
      ('concept_only', '602', NULL, NULL, NULL, NULL, '901', NULL),
      ('vendor_may_vary', NULL, NULL, NULL, NULL, NULL, NULL, NULL),
      ('vendor_may_vary', NULL, NULL, NULL, '401', NULL, NULL, NULL),
      ('vendor_may_vary', '601', NULL, '651', NULL, NULL, NULL, NULL),
      ('vendor_may_vary', NULL, '682', NULL, NULL, NULL, NULL, NULL),
      ('vendor_may_vary', '601', NULL, NULL, NULL, '301', NULL, NULL),
      ('vendor_may_vary', NULL, NULL, NULL, NULL, '301', '901', NULL),
      ('approved_alternatives', NULL, NULL, NULL, NULL, '301', NULL, NULL),
      ('approved_alternatives', NULL, NULL, NULL, NULL, NULL, '901', NULL),
      ('exact', NULL, NULL, NULL, NULL, NULL, NULL, NULL),
      ('exact', NULL, NULL, NULL, '401', '301', NULL, NULL),
      ('exact', '602', NULL, NULL, NULL, NULL, '901', NULL),
      ('other', '602', NULL, NULL, NULL, NULL, NULL, NULL),
      (NULL, NULL, NULL, NULL, NULL, '301', NULL, NULL),
      (NULL, NULL, NULL, NULL, NULL, NULL, '901', NULL),
      (NULL, '602', NULL, NULL, NULL, NULL, '901', NULL),
      (NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL),
      (NULL, '602', NULL, NULL, NULL, NULL, NULL, ARRAY['nsf_certified_for_sport']),
      ('concept_only', NULL, NULL, NULL, NULL, NULL, '901', ARRAY[]::text[]),
      ('concept_only', NULL, NULL, NULL, NULL, NULL, '901', ARRAY[NULL]::text[])
    ) v(policy, product, inventory, sku, listing, catalog_product, concept, codes)
  LOOP
    BEGIN
      INSERT INTO public.supply_request_items (organization_id, supply_request_id, quantity,
        substitution_policy, product_id, inventory_item_id, vendor_product_id,
        catalog_vendor_product_id, catalog_product_id, catalog_concept_id, required_certification_codes)
      VALUES (public.t7f1b_id('101'), current_setting('t7f1b.request')::uuid, 1, _shape.policy,
        public.t7f1b_id(_shape.product), public.t7f1b_id(_shape.inventory), public.t7f1b_id(_shape.sku),
        public.t7f1b_id(_shape.listing), public.t7f1b_id(_shape.catalog_product),
        public.t7f1b_id(_shape.concept), _shape.codes);
      RAISE EXCEPTION 'Check 8 failed: the constraint accepted %', _shape;
    EXCEPTION WHEN check_violation THEN NULL;
    END;
  END LOOP;
  -- The CHECK validates shape only: certification requirements on an exact product are a
  -- valid shape. Whether the product holds them is the writer's check (Check 11).
  BEGIN
    INSERT INTO public.supply_request_items (organization_id, supply_request_id, quantity,
      substitution_policy, product_id, required_certification_codes)
    VALUES (public.t7f1b_id('101'), current_setting('t7f1b.request')::uuid, 1, 'exact',
      public.t7f1b_id('602'), ARRAY['nsf_certified_for_sport']);
    RAISE EXCEPTION 't7f1b undo';
  EXCEPTION
    WHEN check_violation THEN RAISE EXCEPTION 'Check 8 failed: a certified exact shape was refused';
    WHEN raise_exception THEN NULL;
  END;
END $$;

-- Check 9: approving a flexible line commits it as unpriced, and the owner/admin request
-- price context reports it as unresolved. Discovery and search still work.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', public.t7f1b_id('1')::text, true);
DO $$
DECLARE _request uuid := current_setting('t7f1b.request')::uuid; _context jsonb;
BEGIN
  _context := public.get_supply_request_price_context(public.t7f1b_id('101'), _request);
  IF _context #>> '{items,0,status}' <> 'unresolved' THEN
    RAISE EXCEPTION 'Check 9 failed: price context %', _context;
  END IF;
  PERFORM public.decide_supply_request(public.t7f1b_id('101'), _request, 'approved', NULL, NULL,
    (SELECT updated_at FROM public.supply_requests WHERE id = _request));
  IF (SELECT price_source FROM public.supply_request_commitment_items item
      JOIN public.supply_request_items line ON line.id = item.supply_request_item_id
      WHERE line.supply_request_id = _request) <> 'unpriced' THEN
    RAISE EXCEPTION 'Check 9 failed: a concept-only line was priced';
  END IF;
  PERFORM count(*) FROM public.get_staff_product_discovery(public.t7f1b_id('101'), 6);
  IF NOT EXISTS (SELECT 1 FROM public.search_supply_request_products_with_signals(public.t7f1b_id('101'), 'creatine', 20)) THEN
    RAISE EXCEPTION 'Check 9 failed: search returned nothing';
  END IF;
END $$;
RESET ROLE;

-- Check 10: requests never changed identity, catalog, price, invoice or inventory data,
-- and only the request-line writer uses concept intent.
DO $$
DECLARE _readers text;
BEGIN
  IF public.t7f1b_fingerprint() <> current_setting('t7f1b.fingerprint') THEN
    RAISE EXCEPTION 'Check 10 failed: request intent changed other data';
  END IF;
  SELECT string_agg(proname, ', ') INTO _readers FROM pg_proc
  WHERE pronamespace = 'public'::regnamespace AND proname NOT LIKE 't7f1b%'
    AND prosrc ~ '(catalog_concept_id|substitution_policy|required_certification_codes)'
    AND proname <> 'replace_supply_request_items'
    -- Phase 7F.2 read-only label and requester-identity readers (they never write or resolve
    -- a concept to a product; phase7f2_requester_discovery_behavior.sql covers them).
    AND proname NOT IN ('resolve_request_line_catalog_identities', 'supply_request_item_display_label');
  IF _readers IS NOT NULL THEN RAISE EXCEPTION 'Check 10 failed: intent is also used by %', _readers; END IF;
END $$;

SELECT 'phase7f1b request intent: 12 checks passed';
ROLLBACK;
