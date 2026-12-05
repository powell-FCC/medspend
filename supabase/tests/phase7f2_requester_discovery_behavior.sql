-- Phase 7F.2 requester discovery: rollback-only behavior suite. Run on a disposable database
-- with every migration applied. Every failure is raised as "Check N failed: ...".
-- Users (fixture): 1 owner A, 2 admin A, 3 staff A, 4 staff B, 5 owner B, 6 removed admin of A,
-- 7 outsider. Organization C (added here) has one member (8) and no vendor at all.
BEGIN;
SET LOCAL client_min_messages = warning;
\ir support/phase7f1b_fixture.sql

INSERT INTO auth.users (id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
VALUES (public.t7f1b_id('8'), 'authenticated', 'authenticated', 'phase7f2-8@example.invalid', '',
  now(), '{}', '{}', now(), now());
INSERT INTO public.organizations (id, name, created_by)
VALUES (public.t7f1b_id('103'), 'Phase 7F.2 Org C', public.t7f1b_id('8'));
INSERT INTO public.organization_memberships (organization_id, user_id, role, active)
VALUES (public.t7f1b_id('103'), public.t7f1b_id('8'), 'staff', true);

-- Extra catalog facts:
--   302  NSF active, expiring tomorrow (valid now); 303 NSF expired an hour ago
--   311  Beta-only product holding the second program (B can request it, A cannot)
--   305/306  two different products with the same name on Alpha (must never merge)
--   305  an inactive NSF row (never reported); listing 431 packs differently from 401
--   Concept synonyms: 901 "creatine mono" and "loading powder" (found only by synonym); attributes on 301 include an unknown key and an
--   object value (both dropped); 301 and 402 carry a source price and an offer (never shown).
INSERT INTO public.catalog_product_certifications
  (catalog_product_id, certification_code, evidence_reference, verified_at, expires_at, active)
VALUES
  (public.t7f1b_id('302'), 'nsf_certified_for_sport', 'suite', now() - interval '2 days', now() + interval '1 day', true),
  (public.t7f1b_id('303'), 'nsf_certified_for_sport', 'suite', now() - interval '2 days', now() - interval '1 hour', true),
  (public.t7f1b_id('311'), 'phase7f1b_second', 'suite', now() - interval '2 days', NULL, true),
  (public.t7f1b_id('301'), 'phase7f1b_retired', 'suite', now() - interval '2 days', NULL, true);
INSERT INTO public.catalog_products (id, name, normalized_name, active, verification_status) VALUES
  (public.t7f1b_id('305'), 'Twin Creatine Powder', 'x', true, 'verified'),
  (public.t7f1b_id('306'), 'Twin Creatine Powder', 'x', true, 'verified');
INSERT INTO public.catalog_vendor_products (id, catalog_product_id, catalog_vendor_id, vendor_sku,
  normalized_vendor_sku, package_status, active, discontinued, verification_status) VALUES
  (public.t7f1b_id('405'), public.t7f1b_id('305'), public.t7f1b_id('201'), 'TW-1', 'x', 'unknown', true, false, 'verified'),
  (public.t7f1b_id('406'), public.t7f1b_id('306'), public.t7f1b_id('201'), 'TW-2', 'x', 'unknown', true, false, 'verified');
INSERT INTO public.catalog_product_certifications
  (catalog_product_id, certification_code, evidence_reference, verified_at, expires_at, active)
VALUES (public.t7f1b_id('305'), 'nsf_certified_for_sport', 'suite', now() - interval '2 days', NULL, false);
UPDATE public.catalog_vendor_products SET package_quantity = 12, package_unit = 'box', package_status = 'verified'
WHERE id = public.t7f1b_id('431');
INSERT INTO public.catalog_concept_synonyms (concept_id, synonym)
VALUES (public.t7f1b_id('901'), 'creatine mono'), (public.t7f1b_id('901'), 'loading powder');
UPDATE public.catalog_products
SET attributes = '{"size": "450 g", "flavor": "Unflavored", "material": "steel", "servings": 90, "model": {"nested": "x"}}'
WHERE id = public.t7f1b_id('301');
UPDATE public.catalog_vendor_products SET source_catalog_price = 99.95, currency_code = 'USD'
WHERE id IN (public.t7f1b_id('401'), public.t7f1b_id('402'));
SELECT public.record_vendor_offers(public.t7f1b_id('101'),
  '{"sourceType": "public_website", "sourceName": "Suite site", "sourceUrl": "https://alpha.example/suite", "observedAt": "2026-12-01T10:00:00Z"}'::jsonb,
  '[{"catalogVendorProductId": "7f1b0000-0000-4000-8000-000000000401", "offerType": "retail", "price": 12.34, "currency": "USD"}]'::jsonb,
  NULL);
-- Concept-membership edge cases (ids outside the 7f1b range, so Check 5's concept count holds):
--   906 "7F2 Expired Group": 301 (NSF valid) and 307 (NSF expired); with the NSF filter only 301 counts
--   907 "7F2 Limited Group": 302 only; limited when every 302 listing is reported unavailable
--   908 "7F2 Inactive Vendor Group": 313, listed only by an INACTIVE catalog vendor A links to
--   909 "7F2 Retired Listing Group": 304, whose only listing is inactive and discontinued
INSERT INTO public.catalog_vendors (id, name, normalized_name, active)
VALUES ('7f200000-0000-4000-8000-000000000205', '7F2 Epsilon', 'x', false);
INSERT INTO public.vendors (id, organization_id, name, active, catalog_vendor_id)
VALUES ('7f200000-0000-4000-8000-000000000506', public.t7f1b_id('101'), 'Epsilon Supply', true, '7f200000-0000-4000-8000-000000000205');
INSERT INTO public.catalog_products (id, name, normalized_name, active, verification_status) VALUES
  ('7f200000-0000-4000-8000-000000000307', 'Expired Creatine', 'x', true, 'verified'),
  ('7f200000-0000-4000-8000-000000000313', 'Epsilon Creatine', 'x', true, 'verified');
INSERT INTO public.catalog_vendor_products (id, catalog_product_id, catalog_vendor_id, vendor_sku,
  normalized_vendor_sku, package_status, active, discontinued, verification_status) VALUES
  ('7f200000-0000-4000-8000-000000000407', '7f200000-0000-4000-8000-000000000307', public.t7f1b_id('201'), 'EX-1', 'x', 'unknown', true, false, 'verified'),
  ('7f200000-0000-4000-8000-000000000413', '7f200000-0000-4000-8000-000000000313', '7f200000-0000-4000-8000-000000000205', 'EP-1', 'x', 'unknown', true, false, 'verified');
INSERT INTO public.catalog_product_certifications
  (catalog_product_id, certification_code, evidence_reference, verified_at, expires_at, active)
VALUES ('7f200000-0000-4000-8000-000000000307', 'nsf_certified_for_sport', 'suite', now() - interval '2 days', now() - interval '1 hour', true);
INSERT INTO public.catalog_concepts (id, name, active) VALUES
  ('7f200000-0000-4000-8000-000000000906', '7F2 Expired Group', true),
  ('7f200000-0000-4000-8000-000000000907', '7F2 Limited Group', true),
  ('7f200000-0000-4000-8000-000000000908', '7F2 Inactive Vendor Group', true),
  ('7f200000-0000-4000-8000-000000000909', '7F2 Retired Listing Group', true);
INSERT INTO public.catalog_product_concepts (catalog_product_id, concept_id, assignment_source) VALUES
  (public.t7f1b_id('301'), '7f200000-0000-4000-8000-000000000906', 'manual'),
  ('7f200000-0000-4000-8000-000000000307', '7f200000-0000-4000-8000-000000000906', 'manual'),
  (public.t7f1b_id('302'), '7f200000-0000-4000-8000-000000000907', 'manual'),
  ('7f200000-0000-4000-8000-000000000313', '7f200000-0000-4000-8000-000000000908', 'manual'),
  (public.t7f1b_id('304'), '7f200000-0000-4000-8000-000000000909', 'manual');
SELECT set_config('t7f2.fingerprint', public.t7f1b_fingerprint(), true);

-- Runs a requester read as the current user and returns its rows as one jsonb array, or the
-- refusal ("SQLSTATE message").
CREATE FUNCTION public.t7f2_read(_sql text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE _rows jsonb;
BEGIN
  EXECUTE format('SELECT coalesce(jsonb_agg(to_jsonb(r)), ''[]'') FROM (%s) r', _sql) INTO _rows;
  RETURN _rows;
EXCEPTION WHEN OTHERS THEN
  RETURN to_jsonb(SQLSTATE || ' ' || SQLERRM);
END $$;
CREATE FUNCTION public.t7f2_as(_user text) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claim.sub', CASE WHEN _user = '' THEN '' ELSE public.t7f1b_id(_user)::text END, true)
$$;
CREATE FUNCTION public.t7f2_search(_org text, _query text, _codes text[] DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT public.t7f2_read(format('SELECT * FROM public.search_requestable_products(%L, %L, %L)',
    public.t7f1b_id(_org), _query, _codes))
$$;
GRANT EXECUTE ON FUNCTION public.t7f2_read(text), public.t7f2_as(text), public.t7f2_search(text, text, text[]) TO authenticated, anon;

SET LOCAL ROLE authenticated;

-- Check 1: owners, admins and staff of the organization can read; staff of another
-- organization, a removed member, an outsider and an unauthenticated caller are refused.
DO $$
DECLARE _user text; _result jsonb; _call text;
BEGIN
  FOREACH _user IN ARRAY ARRAY['1', '2', '3'] LOOP
    PERFORM public.t7f2_as(_user);
    FOREACH _call IN ARRAY ARRAY[
      format('SELECT * FROM public.search_requestable_products(%L, ''creatine'')', public.t7f1b_id('101')),
      format('SELECT * FROM public.list_requestable_concept_products(%L, %L)', public.t7f1b_id('101'), public.t7f1b_id('901')),
      format('SELECT * FROM public.list_requestable_certification_types(%L)', public.t7f1b_id('101')),
      format('SELECT * FROM public.resolve_request_line_catalog_identities(%L, ARRAY[%L]::uuid[], ARRAY[%L]::uuid[])',
        public.t7f1b_id('101'), public.t7f1b_id('301'), public.t7f1b_id('901'))
    ] LOOP
      _result := public.t7f2_read(_call);
      IF jsonb_typeof(_result) <> 'array' OR jsonb_array_length(_result) = 0 THEN
        RAISE EXCEPTION 'Check 1 failed: user % could not read: % -> %', _user, _call, _result;
      END IF;
    END LOOP;
  END LOOP;
  FOREACH _user IN ARRAY ARRAY['4', '6', '7', ''] LOOP
    PERFORM public.t7f2_as(_user);
    FOREACH _call IN ARRAY ARRAY[
      format('SELECT * FROM public.search_requestable_products(%L, ''creatine'')', public.t7f1b_id('101')),
      format('SELECT * FROM public.list_requestable_concept_products(%L, %L)', public.t7f1b_id('101'), public.t7f1b_id('901')),
      format('SELECT * FROM public.list_requestable_certification_types(%L)', public.t7f1b_id('101')),
      format('SELECT * FROM public.resolve_request_line_catalog_identities(%L, ARRAY[%L]::uuid[])', public.t7f1b_id('101'), public.t7f1b_id('301'))
    ] LOOP
      _result := public.t7f2_read(_call);
      IF jsonb_typeof(_result) <> 'string' OR _result #>> '{}' NOT LIKE '42501 %' THEN
        RAISE EXCEPTION 'Check 1 failed: user "%" was not refused: % -> %', _user, _call, _result;
      END IF;
    END LOOP;
  END LOOP;
END $$;

-- Check 2: the anon role cannot execute the requester reads at all, and no client role can
-- execute the internal helpers.
RESET ROLE;
DO $$
DECLARE _fn text; _role text;
BEGIN
  FOREACH _fn IN ARRAY ARRAY['search_requestable_products(uuid,text,text[],integer)',
    'list_requestable_concept_products(uuid,uuid,text[],integer)',
    'list_requestable_certification_types(uuid)', 'resolve_request_line_catalog_identities(uuid,uuid[],uuid[])'] LOOP
    IF has_function_privilege('anon', 'public.' || _fn, 'EXECUTE') OR has_function_privilege('service_role', 'public.' || _fn, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.' || _fn, 'EXECUTE') THEN
      RAISE EXCEPTION 'Check 2 failed: wrong grants on %', _fn;
    END IF;
  END LOOP;
  FOR _fn IN SELECT oid::regprocedure::text FROM pg_proc WHERE pronamespace = 'public'::regnamespace
    AND (proname LIKE 'requester\_%' OR proname = 'supply_request_item_display_label') LOOP
    FOREACH _role IN ARRAY ARRAY['anon', 'authenticated', 'service_role'] LOOP
      IF has_function_privilege(_role, _fn, 'EXECUTE') THEN
        RAISE EXCEPTION 'Check 2 failed: % can execute %', _role, _fn;
      END IF;
    END LOOP;
  END LOOP;
END $$;
SET LOCAL ROLE authenticated;

-- Check 3: the same exact product sold by several vendors is one row, represented by the
-- organization's own product; no exact product appears twice; same-name products never merge.
DO $$
DECLARE _rows jsonb; _row jsonb;
BEGIN
  PERFORM public.t7f2_as('3');
  _rows := public.t7f2_search('101', 'creatine');
  IF (SELECT count(*) FROM jsonb_array_elements(_rows) r WHERE r->>'catalog_product_id' = public.t7f1b_id('301')::text) <> 1 THEN
    RAISE EXCEPTION 'Check 3 failed: Momentum Creatine is not exactly one row: %', _rows;
  END IF;
  SELECT r INTO _row FROM jsonb_array_elements(_rows) r WHERE r->>'catalog_product_id' = public.t7f1b_id('301')::text;
  IF _row->>'product_id' <> public.t7f1b_id('601')::text OR _row->>'result_type' <> 'organization_product'
     OR (_row->>'eligible_listing_count')::integer <> 2 OR _row->>'vendor_name' IS NOT NULL OR _row->>'reference_code' IS NOT NULL
     OR _row->>'package_display' IS DISTINCT FROM 'Packaging varies by vendor' THEN
    RAISE EXCEPTION 'Check 3 failed: grouped row is wrong: %', _row;
  END IF;
  IF EXISTS (SELECT r->>'group_key' FROM jsonb_array_elements(_rows) r GROUP BY 1 HAVING count(*) > 1)
     OR EXISTS (SELECT r->>'catalog_product_id' FROM jsonb_array_elements(_rows) r
                WHERE r->>'catalog_product_id' IS NOT NULL GROUP BY 1 HAVING count(*) > 1) THEN
    RAISE EXCEPTION 'Check 3 failed: duplicate exact-product rows: %', _rows;
  END IF;
  _rows := public.t7f2_search('101', 'twin creatine');
  IF (SELECT count(DISTINCT r->>'catalog_product_id') FROM jsonb_array_elements(_rows) r
      WHERE r->>'display_name' = 'Twin Creatine Powder') <> 2 THEN
    RAISE EXCEPTION 'Check 3 failed: same-name products were merged: %', _rows;
  END IF;
  IF (SELECT count(*) FROM jsonb_array_elements(_rows) r
      WHERE r->>'display_name' = 'Twin Creatine Powder' AND r->>'reference_code' IN ('TW-1', 'TW-2')) <> 2 THEN
    RAISE EXCEPTION 'Check 3 failed: twins cannot be told apart: %', _rows;
  END IF;
END $$;

-- Check 4: search keeps today's behaviour: exact SKU, typo, phrase and token matching find
-- the same products as the staff search, and Phase 7F.1A catalog scope holds.
DO $$
DECLARE _q text; _staff text[]; _requester text[]; _rows jsonb;
BEGIN
  PERFORM public.t7f2_as('3');
  FOREACH _q IN ARRAY ARRAY['A-2', 'a2', 'creatine', 'creatin', 'creatne', 'momentum creatine', 'house tape', 'tape', 'loose'] LOOP
    SELECT array_agg(k ORDER BY k) INTO _staff FROM (
      SELECT DISTINCT coalesce(l.catalog_product_id::text, p.catalog_product_id::text, 'p:' || s.product_id, 'i:' || s.inventory_item_id) AS k
      FROM public.search_supply_request_products_with_signals(public.t7f1b_id('101'), _q, 50) s
      LEFT JOIN public.catalog_vendor_products l ON l.id = s.catalog_vendor_product_id
      LEFT JOIN public.products p ON p.id = s.product_id) keys;
    SELECT array_agg(k ORDER BY k) INTO _requester FROM (
      SELECT DISTINCT coalesce(r->>'catalog_product_id', 'p:' || (r->>'product_id'), 'i:' || (r->>'inventory_item_id')) AS k
      FROM jsonb_array_elements(public.t7f2_search('101', _q)) r WHERE r->>'result_type' <> 'concept') keys;
    IF _staff IS DISTINCT FROM _requester THEN
      RAISE EXCEPTION 'Check 4 failed: % staff % requester %', _q, _staff, _requester;
    END IF;
  END LOOP;
  -- Scope: A never sees Beta (311) or inactive-vendor Gamma (312); B sees Beta, never Delta-only
  -- listings; C (no vendor) gains no catalog row at all.
  _rows := public.t7f2_search('101', 'creatine');
  IF _rows @> jsonb_build_array(jsonb_build_object('catalog_product_id', public.t7f1b_id('311')))
     OR _rows @> jsonb_build_array(jsonb_build_object('catalog_product_id', public.t7f1b_id('312'))) THEN
    RAISE EXCEPTION 'Check 4 failed: A sees another catalog: %', _rows;
  END IF;
  PERFORM public.t7f2_as('4');
  _rows := public.t7f2_search('102', 'creatine');
  IF NOT _rows @> jsonb_build_array(jsonb_build_object('catalog_product_id', public.t7f1b_id('311')))
     OR _rows @> jsonb_build_array(jsonb_build_object('catalog_product_id', public.t7f1b_id('312'))) THEN
    RAISE EXCEPTION 'Check 4 failed: B scope wrong: %', _rows;
  END IF;
  -- B reaches 301 only through Alpha: one listing, so the row keeps that listing.
  IF NOT _rows @> jsonb_build_array(jsonb_build_object('catalog_product_id', public.t7f1b_id('301'),
       'catalog_vendor_product_id', public.t7f1b_id('401'), 'eligible_listing_count', 1)) THEN
    RAISE EXCEPTION 'Check 4 failed: B single-listing row wrong: %', _rows;
  END IF;
  PERFORM public.t7f2_as('8');
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(public.t7f2_search('103', 'creatine')) r
             WHERE r->>'catalog_product_id' IS NOT NULL OR r->>'result_type' = 'concept')
     OR jsonb_array_length(public.t7f2_read(format('SELECT * FROM public.list_requestable_certification_types(%L)', public.t7f1b_id('103')))) <> 0 THEN
    RAISE EXCEPTION 'Check 4 failed: an organization without vendors gained catalog results';
  END IF;
END $$;

-- Check 5: concepts come only from catalog_product_concepts, appear only when the
-- organization can request a member, and are found by name, synonym and typo.
DO $$
DECLARE _rows jsonb; _concept jsonb; _q text;
BEGIN
  PERFORM public.t7f2_as('3');
  FOREACH _q IN ARRAY ARRAY['creatine', 'creatine monohydrate', 'creatine mono', 'monohydrte', 'loading powder'] LOOP
    _rows := public.t7f2_search('101', _q);
    SELECT r INTO _concept FROM jsonb_array_elements(_rows) r WHERE r->>'result_type' = 'concept'
      AND r->>'catalog_concept_id' = public.t7f1b_id('901')::text;
    IF _concept IS NULL OR (_concept->>'member_product_count')::integer <> 2 OR (_concept->>'rank')::integer >= 0 THEN
      RAISE EXCEPTION 'Check 5 failed: concept 901 for "%": %', _q, _rows;
    END IF;
  END LOOP;
  -- Inactive (903), empty (904) and Beta-only (902, not requestable by A) concepts never show.
  FOREACH _q IN ARRAY ARRAY['7f1b inactive', '7f1b empty', '7f1b beta only'] LOOP
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(public.t7f2_search('101', _q)) r WHERE r->>'result_type' = 'concept') THEN
      RAISE EXCEPTION 'Check 5 failed: "%" showed a concept to A', _q;
    END IF;
  END LOOP;
  -- A product named like a concept is not placed in it.
  _rows := public.t7f2_search('101', 'creatine colored tape');
  IF NOT _rows @> jsonb_build_array(jsonb_build_object('catalog_product_id', public.t7f1b_id('303'), 'concepts', '[]'::jsonb)) THEN
    RAISE EXCEPTION 'Check 5 failed: a concept was inferred from a name: %', _rows;
  END IF;
  -- Members: exactly the linked, requestable products; the organization product represents 301.
  _rows := public.t7f2_read(format('SELECT * FROM public.list_requestable_concept_products(%L, %L)', public.t7f1b_id('101'), public.t7f1b_id('901')));
  IF (SELECT array_agg(r->>'catalog_product_id' ORDER BY r->>'catalog_product_id') FROM jsonb_array_elements(_rows) r)
       <> ARRAY[public.t7f1b_id('301')::text, public.t7f1b_id('302')::text]
     OR NOT _rows @> jsonb_build_array(jsonb_build_object('catalog_product_id', public.t7f1b_id('301'), 'product_id', public.t7f1b_id('601'))) THEN
    RAISE EXCEPTION 'Check 5 failed: concept members: %', _rows;
  END IF;
  -- An unavailable concept is refused, not empty.
  IF public.t7f2_read(format('SELECT * FROM public.list_requestable_concept_products(%L, %L)', public.t7f1b_id('101'), public.t7f1b_id('902'))) #>> '{}' NOT LIKE 'P0002 %' THEN
    RAISE EXCEPTION 'Check 5 failed: a concept outside A''s catalogs was listed';
  END IF;
  -- Membership uses the writer's rule: an inactive catalog vendor or an inactive listing never
  -- makes a product (or its concept) requestable, and the filter ignores expired certifications.
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(public.t7f2_search('101', '7f2 inactive vendor group') || public.t7f2_search('101', '7f2 retired listing group')) r
             WHERE r->>'result_type' = 'concept') THEN
    RAISE EXCEPTION 'Check 5 failed: a concept without an eligible member was shown';
  END IF;
  SELECT r INTO _concept FROM jsonb_array_elements(public.t7f2_search('101', '7f2 expired group')) r WHERE r->>'result_type' = 'concept';
  IF (_concept->>'member_product_count')::integer IS DISTINCT FROM 2 THEN
    RAISE EXCEPTION 'Check 5 failed: expired group members: %', _concept;
  END IF;
  SELECT r INTO _concept FROM jsonb_array_elements(public.t7f2_search('101', '7f2 expired group', ARRAY['nsf_certified_for_sport'])) r WHERE r->>'result_type' = 'concept';
  IF (_concept->>'member_product_count')::integer IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'Check 5 failed: an expired certification counted in a concept: %', _concept;
  END IF;
  -- Nothing was created.
  IF (SELECT count(*) FROM public.catalog_concepts WHERE id::text LIKE '7f1b%') <> 4 THEN
    RAISE EXCEPTION 'Check 5 failed: a concept was created';
  END IF;
END $$;

-- Check 6: certifications use the writer's rule (active type, active row, unexpired), the
-- filter is conjunctive, bad filters are refused, and only held types are offered.
DO $$
DECLARE _rows jsonb;
BEGIN
  PERFORM public.t7f2_as('3');
  _rows := public.t7f2_search('101', 'creatine', ARRAY['nsf_certified_for_sport']);
  IF (SELECT array_agg(r->>'catalog_product_id' ORDER BY r->>'catalog_product_id') FROM jsonb_array_elements(_rows) r WHERE r->>'result_type' <> 'concept')
       <> ARRAY[public.t7f1b_id('301')::text, public.t7f1b_id('302')::text] THEN
    RAISE EXCEPTION 'Check 6 failed: NSF filter: %', _rows;
  END IF;
  IF (SELECT r->'certification_codes' FROM jsonb_array_elements(_rows) r
      WHERE r->>'catalog_product_id' = public.t7f1b_id('301')::text) IS DISTINCT FROM '["nsf_certified_for_sport"]'::jsonb THEN
    RAISE EXCEPTION 'Check 6 failed: a retired type was reported as held: %', _rows;
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(public.t7f2_search('101', 'twin creatine')) r
             WHERE r->>'catalog_product_id' = public.t7f1b_id('305')::text AND r->'certification_codes' <> '[]') THEN
    RAISE EXCEPTION 'Check 6 failed: an inactive certification row was reported';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(public.t7f2_search('101', 'creatine colored tape')) r
             WHERE r->>'catalog_product_id' = public.t7f1b_id('303')::text AND r->'certification_codes' <> '[]') THEN
    RAISE EXCEPTION 'Check 6 failed: an expired certification was reported';
  END IF;
  IF jsonb_array_length(public.t7f2_search('101', 'creatine', ARRAY['nsf_certified_for_sport', 'phase7f1b_second'])) <> 0 THEN
    RAISE EXCEPTION 'Check 6 failed: the filter is not conjunctive';
  END IF;
  IF public.t7f2_search('101', 'creatine', ARRAY['phase7f1b_retired']) #>> '{}' NOT LIKE '22023 %'
     OR public.t7f2_search('101', 'creatine', ARRAY['not_a_type']) #>> '{}' NOT LIKE '22023 %'
     OR public.t7f2_search('101', 'creatine', ARRAY[NULL]::text[]) #>> '{}' NOT LIKE '22023 %'
     OR public.t7f2_search('101', 'creatine', (SELECT array_agg('x' || n) FROM generate_series(1, 11) n)) #>> '{}' NOT LIKE '22023 %' THEN
    RAISE EXCEPTION 'Check 6 failed: a bad filter was accepted';
  END IF;
  IF public.t7f2_read(format('SELECT code FROM public.list_requestable_certification_types(%L)', public.t7f1b_id('101')))
       <> '[{"code": "nsf_certified_for_sport"}]' THEN
    RAISE EXCEPTION 'Check 6 failed: A certification types';
  END IF;
  PERFORM public.t7f2_as('4');
  IF NOT public.t7f2_read(format('SELECT code FROM public.list_requestable_certification_types(%L)', public.t7f1b_id('102')))
       @> '[{"code": "phase7f1b_second"}]' THEN
    RAISE EXCEPTION 'Check 6 failed: B certification types';
  END IF;
END $$;

-- Check 7: availability is conservative and reflects listings, never stock numbers.
RESET ROLE;
UPDATE public.catalog_vendor_products SET availability_status = 'out_of_stock', availability_observed_at = now() WHERE id = public.t7f1b_id('402');
UPDATE public.catalog_vendor_products SET availability_status = 'backorder', availability_observed_at = now() WHERE id = public.t7f1b_id('401');
SET LOCAL ROLE authenticated;
DO $$
DECLARE _rows jsonb;
BEGIN
  PERFORM public.t7f2_as('3');
  _rows := public.t7f2_search('101', 'creatine');
  IF NOT _rows @> jsonb_build_array(jsonb_build_object('catalog_product_id', public.t7f1b_id('302'), 'availability', 'limited'))
     OR NOT _rows @> jsonb_build_array(jsonb_build_object('catalog_product_id', public.t7f1b_id('301'), 'availability', 'requestable')) THEN
    RAISE EXCEPTION 'Check 7 failed: availability: %', _rows;
  END IF;
  -- A concept whose only member is reported unavailable everywhere is limited, not requestable.
  IF NOT public.t7f2_search('101', '7f2 limited group') @> jsonb_build_array(jsonb_build_object('result_type', 'concept', 'availability', 'limited')) THEN
    RAISE EXCEPTION 'Check 7 failed: concept availability: %', public.t7f2_search('101', '7f2 limited group');
  END IF;
END $$;
RESET ROLE;
UPDATE public.catalog_vendor_products SET availability_status = NULL, availability_observed_at = NULL WHERE id IN (public.t7f1b_id('401'), public.t7f1b_id('402'));
SELECT set_config('t7f2.fingerprint', public.t7f1b_fingerprint(), true);
SET LOCAL ROLE authenticated;

-- Check 8: no requester read returns a price, offer, account, quote, discount, shipping or
-- purchase amount, or a non-V1 attribute; staff still cannot reach offers.
DO $$
DECLARE _user text; _rows jsonb; _leak text;
BEGIN
  FOREACH _user IN ARRAY ARRAY['1', '3'] LOOP
    PERFORM public.t7f2_as(_user);
    _rows := public.t7f2_search('101', 'creatine')
      || public.t7f2_search('101', 'A-1')
      || public.t7f2_read(format('SELECT * FROM public.list_requestable_concept_products(%L, %L)', public.t7f1b_id('101'), public.t7f1b_id('901')))
      || public.t7f2_read(format('SELECT * FROM public.list_requestable_certification_types(%L)', public.t7f1b_id('101')))
      || public.t7f2_read(format('SELECT * FROM public.resolve_request_line_catalog_identities(%L, ARRAY[%L, %L]::uuid[], ARRAY[%L]::uuid[])',
           public.t7f1b_id('101'), public.t7f1b_id('301'), public.t7f1b_id('302'), public.t7f1b_id('901')));
    SELECT string_agg(DISTINCT key, ', ') INTO _leak
    FROM jsonb_array_elements(_rows) r, jsonb_object_keys(r) key
    WHERE key ~* '(price|cost|offer|discount|shipping|quote|account|amount|msrp|spend|total)';
    IF _leak IS NOT NULL THEN RAISE EXCEPTION 'Check 8 failed: price-like column %', _leak; END IF;
    IF _rows::text ~ '(99\.95|12\.34)' THEN RAISE EXCEPTION 'Check 8 failed: a price value leaked'; END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(_rows) r WHERE r ? 'attributes'
               AND (r->'attributes' ?| ARRAY['material', 'model'])) THEN
      RAISE EXCEPTION 'Check 8 failed: a non-V1 or object attribute was returned';
    END IF;
  END LOOP;
  PERFORM public.t7f2_as('3');
  IF NOT _rows @> jsonb_build_array(jsonb_build_object('attributes', '{"size": "450 g", "flavor": "Unflavored", "servings": 90}'::jsonb)) THEN
    RAISE EXCEPTION 'Check 8 failed: V1 attributes missing';
  END IF;
  IF public.t7f2_read(format('SELECT * FROM public.list_vendor_offers(%L, %L)', public.t7f1b_id('101'), public.t7f1b_id('601'))) #>> '{}' NOT LIKE '42501 %'
     OR public.t7f2_read(format('SELECT public.get_product_offer_context(%L, %L)', public.t7f1b_id('101'), public.t7f1b_id('601'))) #>> '{}' NOT LIKE '42501 %'
     OR public.t7f2_read('SELECT * FROM public.vendor_offers') #>> '{}' NOT LIKE '42501 %'
     OR public.t7f2_read('SELECT * FROM public.vendor_offer_sources') #>> '{}' NOT LIKE '42501 %' THEN
    RAISE EXCEPTION 'Check 8 failed: staff reached offer data';
  END IF;
END $$;

-- Check 9: resolve_request_line_catalog_identities only names identities the organization can
-- request (or already has on a request), never another organization's catalog.
DO $$
DECLARE _rows jsonb;
BEGIN
  PERFORM public.t7f2_as('3');
  _rows := public.t7f2_read(format('SELECT identity_type, id FROM public.resolve_request_line_catalog_identities(%L, ARRAY[%L, %L, %L]::uuid[], ARRAY[%L, %L]::uuid[])',
    public.t7f1b_id('101'), public.t7f1b_id('301'), public.t7f1b_id('311'), public.t7f1b_id('312'), public.t7f1b_id('901'), public.t7f1b_id('902')));
  IF (SELECT array_agg(r->>'id' ORDER BY r->>'id') FROM jsonb_array_elements(_rows) r)
       <> ARRAY[public.t7f1b_id('301')::text, public.t7f1b_id('901')::text] THEN
    RAISE EXCEPTION 'Check 9 failed: resolved %', _rows;
  END IF;
  IF public.t7f2_read(format('SELECT * FROM public.resolve_request_line_catalog_identities(%L, (SELECT array_agg(gen_random_uuid()) FROM generate_series(1, 101)))', public.t7f1b_id('101'))) #>> '{}' NOT LIKE '22023 %' THEN
    RAISE EXCEPTION 'Check 9 failed: an unbounded identity list was accepted';
  END IF;
END $$;

-- Check 9b: another organization's request line never makes a product nameable; a product on
-- this organization's own line stays nameable after it stops being requestable, but only with
-- the concepts this organization can still request a member of.
RESET ROLE;
INSERT INTO public.catalog_concepts (id, name, active) VALUES (public.t7f1b_id('905'), '7F2 Shared Group', true);
INSERT INTO public.catalog_product_concepts (catalog_product_id, concept_id, assignment_source)
VALUES (public.t7f1b_id('302'), public.t7f1b_id('905'), 'manual'), (public.t7f1b_id('311'), public.t7f1b_id('905'), 'manual');
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  PERFORM public.t7f2_as('4');
  PERFORM public.submit_supply_request(public.t7f1b_id('102'), 'reorder', public.t7f1b_id('c02'), public.t7f1b_id('d02'), NULL,
    jsonb_build_array(jsonb_build_object('substitutionPolicy', 'exact', 'catalogProductId', public.t7f1b_id('311'), 'quantity', 1)));
  PERFORM public.t7f2_as('3');
  PERFORM public.submit_supply_request(public.t7f1b_id('101'), 'reorder', public.t7f1b_id('c01'), public.t7f1b_id('d01'), NULL,
    jsonb_build_array(jsonb_build_object('substitutionPolicy', 'exact', 'catalogProductId', public.t7f1b_id('302'), 'quantity', 1)));
END $$;
RESET ROLE;
UPDATE public.catalog_vendor_products SET active = false WHERE id = public.t7f1b_id('402');
SET LOCAL ROLE authenticated;
DO $$
DECLARE _rows jsonb;
BEGIN
  PERFORM public.t7f2_as('3');
  _rows := public.t7f2_read(format('SELECT * FROM public.resolve_request_line_catalog_identities(%L, ARRAY[%L, %L]::uuid[])',
    public.t7f1b_id('101'), public.t7f1b_id('302'), public.t7f1b_id('311')));
  IF jsonb_typeof(_rows) <> 'array'
     OR (SELECT array_agg(r->>'id') FROM jsonb_array_elements(_rows) r) <> ARRAY[public.t7f1b_id('302')::text]
     OR _rows->0->>'availability' <> 'unavailable'
     OR (SELECT array_agg(c->>'id') FROM jsonb_array_elements(_rows->0->'concepts') c) IS DISTINCT FROM ARRAY[public.t7f1b_id('901')::text] THEN
    RAISE EXCEPTION 'Check 9b failed: resolved %', _rows;
  END IF;
END $$;
RESET ROLE;
UPDATE public.catalog_vendor_products SET active = true WHERE id = public.t7f1b_id('402');
SELECT set_config('t7f2.fingerprint', public.t7f1b_fingerprint(), true);
SET LOCAL ROLE authenticated;

-- Check 10: flexible requests built from requester rows round-trip through submit, edit and a
-- re-read without losing policy, catalog product, concept or certifications; an edit without
-- the policy key is refused; a concept-only line is never stored as free text.
DO $$
DECLARE _request uuid; _items jsonb; _before text; _after text; _result text;
BEGIN
  PERFORM public.t7f2_as('3');
  _items := jsonb_build_array(
    jsonb_build_object('substitutionPolicy', 'exact', 'catalogProductId', public.t7f1b_id('302'), 'quantity', 1,
      'requiredCertificationCodes', jsonb_build_array('nsf_certified_for_sport')),
    jsonb_build_object('substitutionPolicy', 'vendor_may_vary', 'productId', public.t7f1b_id('601'), 'quantity', 2),
    jsonb_build_object('substitutionPolicy', 'approved_alternatives', 'productId', public.t7f1b_id('601'),
      'catalogConceptId', public.t7f1b_id('901'), 'quantity', 3),
    jsonb_build_object('substitutionPolicy', 'concept_only', 'catalogConceptId', public.t7f1b_id('901'), 'quantity', 4,
      'requiredCertificationCodes', jsonb_build_array('nsf_certified_for_sport')),
    jsonb_build_object('substitutionPolicy', NULL, 'catalogVendorProductId', public.t7f1b_id('402'), 'quantity', 5),
    jsonb_build_object('substitutionPolicy', NULL, 'freeTextItem', 'Ice bags', 'quantity', 6));
  _request := public.submit_supply_request(public.t7f1b_id('101'), 'reorder', public.t7f1b_id('c01'), public.t7f1b_id('d01'), NULL, _items);
  SELECT string_agg(concat_ws('/', substitution_policy, catalog_product_id, catalog_concept_id, required_certification_codes, product_id,
    catalog_vendor_product_id, free_text_item, quantity), '|' ORDER BY quantity) INTO _before
  FROM public.supply_request_items WHERE supply_request_id = _request;
  -- Re-read the stored lines exactly as the app does and send them back unchanged.
  SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('productId', product_id, 'inventoryItemId', inventory_item_id,
      'vendorProductId', vendor_product_id, 'catalogVendorProductId', catalog_vendor_product_id, 'freeTextItem', free_text_item,
      'catalogProductId', catalog_product_id, 'catalogConceptId', catalog_concept_id,
      'requiredCertificationCodes', to_jsonb(required_certification_codes), 'quantity', quantity))
    || jsonb_build_object('substitutionPolicy', substitution_policy) ORDER BY quantity)
  INTO _items FROM public.supply_request_items WHERE supply_request_id = _request;
  PERFORM public.update_submitted_supply_request(public.t7f1b_id('101'), _request, 'reorder', public.t7f1b_id('c01'), public.t7f1b_id('d01'), NULL, _items);
  SELECT string_agg(concat_ws('/', substitution_policy, catalog_product_id, catalog_concept_id, required_certification_codes, product_id,
    catalog_vendor_product_id, free_text_item, quantity), '|' ORDER BY quantity) INTO _after
  FROM public.supply_request_items WHERE supply_request_id = _request;
  IF _before IS DISTINCT FROM _after THEN RAISE EXCEPTION 'Check 10 failed: edit changed intent: % -> %', _before, _after; END IF;
  IF (SELECT free_text_item FROM public.supply_request_items WHERE supply_request_id = _request AND quantity = 4) IS NOT NULL THEN
    RAISE EXCEPTION 'Check 10 failed: the concept line became free text';
  END IF;
  BEGIN
    PERFORM public.update_submitted_supply_request(public.t7f1b_id('101'), _request, 'reorder', public.t7f1b_id('c01'), public.t7f1b_id('d01'), NULL,
      (SELECT jsonb_agg(item - 'substitutionPolicy') FROM jsonb_array_elements(_items) item));
    RAISE EXCEPTION 'Check 10 failed: an edit without the policy key was accepted';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  -- Certifications on an exact product it does not hold are refused (no silent broadening).
  BEGIN
    PERFORM public.submit_supply_request(public.t7f1b_id('101'), 'reorder', public.t7f1b_id('c01'), public.t7f1b_id('d01'), NULL,
      jsonb_build_array(jsonb_build_object('substitutionPolicy', 'exact', 'catalogProductId', public.t7f1b_id('303'), 'quantity', 1,
        'requiredCertificationCodes', jsonb_build_array('nsf_certified_for_sport'))));
    RAISE EXCEPTION 'Check 10 failed: an uncertified exact product was accepted';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE 'Check 10 failed%' THEN RAISE; END IF;
  END;
  PERFORM set_config('t7f2.request', _request::text, true);
END $$;

-- Check 11: labels. Lines without an organization product or free text are named after their
-- catalog product, listing's catalog product or concept; named lines keep their names.
RESET ROLE;
DO $$
DECLARE _labels jsonb; _request uuid := current_setting('t7f2.request')::uuid;
BEGIN
  _labels := public.notification_request_items(public.t7f1b_id('101'), _request, 10)->'items';
  IF (SELECT array_agg(item->>'label' ORDER BY (item->>'quantity')::integer) FROM jsonb_array_elements(_labels) item)
       <> ARRAY['Other Creatine 500 g', 'Momentum Creatine 450 g', 'Momentum Creatine 450 g',
                '7F1B Creatine Monohydrate (any approved product)', 'Other Creatine 500 g', 'Ice bags'] THEN
    RAISE EXCEPTION 'Check 11 failed: labels %', _labels;
  END IF;
  IF EXISTS (SELECT 1 FROM public.supply_request_items item
             WHERE item.supply_request_id = _request AND public.supply_request_item_display_label(item) IS NULL
               AND item.free_text_item IS NULL AND item.product_id IS NULL) THEN
    RAISE EXCEPTION 'Check 11 failed: a structured line has no label';
  END IF;
END $$;

-- Check 12: discovery never wrote catalog, identity, invoice, price or inventory data.
DO $$
BEGIN
  IF public.t7f1b_fingerprint() <> current_setting('t7f2.fingerprint') THEN
    RAISE EXCEPTION 'Check 12 failed: discovery changed other data';
  END IF;
END $$;

SELECT 'phase7f2 requester discovery: 12 checks passed';
ROLLBACK;
