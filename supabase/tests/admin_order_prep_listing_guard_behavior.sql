-- Admin Order Prep listing guard: rollback-only behavioral verification.
-- Run after 20261211120000_admin_order_prep_listing_guard.sql. Every fixture and change in this
-- file is rolled back. Against a schema without the guard it fails at the first check
-- (an administrator rewrites a requested listing's SKU).

BEGIN;

DO $fixture_guard$
BEGIN
  IF EXISTS (SELECT 1 FROM auth.users WHERE id::text LIKE 'a09f0000-%')
     OR EXISTS (SELECT 1 FROM public.organizations WHERE id::text LIKE 'a09f0000-%') THEN
    RAISE EXCEPTION 'Admin Order Prep rollback-test fixture IDs already exist';
  END IF;
END
$fixture_guard$;

CREATE TEMP TABLE aop_checks (name text PRIMARY KEY);
GRANT SELECT, INSERT ON aop_checks TO authenticated, service_role;

INSERT INTO auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
VALUES
  ('a09f0000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'aop-owner@example.invalid', '', now(), '{}', '{}', now(), now()),
  ('a09f0000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'aop-admin@example.invalid', '', now(), '{}', '{}', now(), now()),
  ('a09f0000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'aop-staff@example.invalid', '', now(), '{}', '{}', now(), now()),
  ('a09f0000-0000-4000-8000-000000000004', 'authenticated', 'authenticated', 'aop-other-owner@example.invalid', '', now(), '{}', '{}', now(), now());

INSERT INTO public.organizations (id, name, created_by)
VALUES
  ('a09f0000-0000-4000-8000-000000000101', 'AOP Organization', 'a09f0000-0000-4000-8000-000000000001'),
  ('a09f0000-0000-4000-8000-000000000102', 'AOP Other Organization', 'a09f0000-0000-4000-8000-000000000004');
INSERT INTO public.teams (id, organization_id, name, active)
VALUES ('a09f0000-0000-4000-8000-000000000111', 'a09f0000-0000-4000-8000-000000000101', 'AOP Team', true);
INSERT INTO public.locations (id, organization_id, name, active)
VALUES ('a09f0000-0000-4000-8000-000000000121', 'a09f0000-0000-4000-8000-000000000101', 'AOP Location', true);
INSERT INTO public.organization_memberships (id, organization_id, user_id, role, active)
VALUES
  ('a09f0000-0000-4000-8000-000000000131', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000001', 'owner', true),
  ('a09f0000-0000-4000-8000-000000000132', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000002', 'admin', true),
  ('a09f0000-0000-4000-8000-000000000133', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000003', 'staff', true),
  ('a09f0000-0000-4000-8000-000000000134', 'a09f0000-0000-4000-8000-000000000102', 'a09f0000-0000-4000-8000-000000000004', 'owner', true);

-- Global catalog: CL1 requested directly (verified package), CL2 unreferenced, CL3 adopted by a
-- requested organization listing, CL4 requested directly with an unverified package.
INSERT INTO public.catalog_vendors (id, name, normalized_name, active)
VALUES ('a09f0000-0000-4000-8000-000000000201', 'AOP Global Vendor', 'aop global vendor', true);
INSERT INTO public.catalog_products (id, name, normalized_name, manufacturer, active, verification_status)
VALUES
  ('a09f0000-0000-4000-8000-000000000301', 'AOP Tape', 'aop tape', 'Maker', true, 'verified'),
  ('a09f0000-0000-4000-8000-000000000302', 'AOP Gauze', 'aop gauze', 'Maker', true, 'verified');
INSERT INTO public.catalog_vendor_products (
  id, catalog_product_id, catalog_vendor_id, vendor_sku, normalized_vendor_sku,
  package_quantity, package_unit, package_status, active, discontinued, verification_status
)
VALUES
  ('a09f0000-0000-4000-8000-000000000401', 'a09f0000-0000-4000-8000-000000000301', 'a09f0000-0000-4000-8000-000000000201', 'AOP-CAT-1', 'AOP-CAT-1', 12, 'rolls', 'verified', true, false, 'verified'),
  ('a09f0000-0000-4000-8000-000000000402', 'a09f0000-0000-4000-8000-000000000301', 'a09f0000-0000-4000-8000-000000000201', 'AOP-CAT-2', 'AOP-CAT-2', NULL, NULL, 'unknown', true, false, 'verified'),
  ('a09f0000-0000-4000-8000-000000000403', 'a09f0000-0000-4000-8000-000000000302', 'a09f0000-0000-4000-8000-000000000201', 'AOP-CAT-3', 'AOP-CAT-3', 10, 'packs', 'verified', true, false, 'verified'),
  ('a09f0000-0000-4000-8000-000000000404', 'a09f0000-0000-4000-8000-000000000301', 'a09f0000-0000-4000-8000-000000000201', 'AOP-CAT-4', 'AOP-CAT-4', NULL, NULL, 'unknown', true, false, 'verified'),
  ('a09f0000-0000-4000-8000-000000000405', 'a09f0000-0000-4000-8000-000000000301', 'a09f0000-0000-4000-8000-000000000201', 'AOP-5', 'AOP-5', NULL, NULL, 'unknown', true, false, 'verified');

INSERT INTO public.vendors (id, organization_id, name, normalized_name, active, catalog_vendor_id)
VALUES
  ('a09f0000-0000-4000-8000-000000000501', 'a09f0000-0000-4000-8000-000000000101', 'AOP Vendor', 'aop vendor', true, 'a09f0000-0000-4000-8000-000000000201'),
  ('a09f0000-0000-4000-8000-000000000502', 'a09f0000-0000-4000-8000-000000000101', 'AOP Second Vendor', 'aop second vendor', true, NULL);
INSERT INTO public.products (
  id, organization_id, name, normalized_name, unit, unit_of_measure, approved, active, staff_requestable, catalog_product_id
)
VALUES
  ('a09f0000-0000-4000-8000-000000000601', 'a09f0000-0000-4000-8000-000000000101', 'AOP Tape', 'aop tape', 'roll', 'roll', true, true, true, 'a09f0000-0000-4000-8000-000000000301'),
  ('a09f0000-0000-4000-8000-000000000602', 'a09f0000-0000-4000-8000-000000000101', 'AOP Gauze', 'aop gauze', 'pack', 'pack', true, true, true, 'a09f0000-0000-4000-8000-000000000302'),
  ('a09f0000-0000-4000-8000-000000000603', 'a09f0000-0000-4000-8000-000000000101', 'AOP Wrap', 'aop wrap', 'each', 'each', true, true, true, NULL);
-- VP1 requested, no catalog link. VP2 unreferenced. VP3 requested, adoptable by CL4's twin
-- (same SKU). VP4 requested and adopted from CL3. VP5 requested, SKU matches CL5.
INSERT INTO public.vendor_products (
  id, organization_id, vendor_id, product_id, vendor_sku, package_size, unit_of_measure, active, catalog_vendor_product_id
)
VALUES
  ('a09f0000-0000-4000-8000-000000000701', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000501', 'a09f0000-0000-4000-8000-000000000603', 'AOP-1', '10/pk', 'pack', true, NULL),
  ('a09f0000-0000-4000-8000-000000000702', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000501', 'a09f0000-0000-4000-8000-000000000603', 'AOP-2', NULL, NULL, true, NULL),
  ('a09f0000-0000-4000-8000-000000000704', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000501', 'a09f0000-0000-4000-8000-000000000602', 'AOP-CAT-3', NULL, NULL, true, 'a09f0000-0000-4000-8000-000000000403'),
  ('a09f0000-0000-4000-8000-000000000705', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000501', 'a09f0000-0000-4000-8000-000000000601', 'aop-5 ', NULL, NULL, true, NULL);

-- INV1 archived and requested; INV2 archived, never requested; INV3 active; INV4 the other
-- organization's archived item.
INSERT INTO public.inventory_items (id, organization_id, sku, name, quantity, unit, active)
VALUES
  ('a09f0000-0000-4000-8000-000000000801', 'a09f0000-0000-4000-8000-000000000101', 'ICE-1', 'AOP Ice bags', 0, 'bag', false),
  ('a09f0000-0000-4000-8000-000000000802', 'a09f0000-0000-4000-8000-000000000101', 'OLD-2', 'AOP Retired item', 0, 'each', false),
  ('a09f0000-0000-4000-8000-000000000803', 'a09f0000-0000-4000-8000-000000000101', 'ACT-3', 'AOP Active item', 0, 'each', true),
  ('a09f0000-0000-4000-8000-000000000804', 'a09f0000-0000-4000-8000-000000000102', 'OTH-4', 'AOP Other org item', 0, 'each', false);

INSERT INTO public.supply_requests (
  id, organization_id, requested_by, team_id, location_id, request_type, quantity, notes, status
)
VALUES ('a09f0000-0000-4000-8000-000000000901', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000003',
  'a09f0000-0000-4000-8000-000000000111', 'a09f0000-0000-4000-8000-000000000121', 'reorder', 1, 'AOP fixture', 'submitted');
INSERT INTO public.supply_request_items (
  id, organization_id, supply_request_id, product_id, inventory_item_id, vendor_product_id, catalog_vendor_product_id, quantity, unit
)
VALUES
  ('a09f0000-0000-4000-8000-000000000911', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000901', 'a09f0000-0000-4000-8000-000000000603', NULL, 'a09f0000-0000-4000-8000-000000000701', NULL, 2, 'pack'),
  ('a09f0000-0000-4000-8000-000000000912', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000901', NULL, NULL, NULL, 'a09f0000-0000-4000-8000-000000000401', 6, NULL),
  ('a09f0000-0000-4000-8000-000000000913', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000901', NULL, 'a09f0000-0000-4000-8000-000000000801', NULL, NULL, 3, 'bag'),
  ('a09f0000-0000-4000-8000-000000000914', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000901', 'a09f0000-0000-4000-8000-000000000602', NULL, 'a09f0000-0000-4000-8000-000000000704', NULL, 1, 'pack'),
  ('a09f0000-0000-4000-8000-000000000915', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000901', NULL, NULL, NULL, 'a09f0000-0000-4000-8000-000000000404', 1, NULL),
  ('a09f0000-0000-4000-8000-000000000916', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000901', 'a09f0000-0000-4000-8000-000000000601', NULL, 'a09f0000-0000-4000-8000-000000000705', NULL, 1, 'roll');

-- The SKU each line shows, as loadRequestItems resolves it (listing first, then catalog).
CREATE TEMP VIEW aop_line_skus AS
SELECT line.id, coalesce(listing.vendor_sku, catalog_listing.vendor_sku) AS sku
FROM public.supply_request_items line
LEFT JOIN public.vendor_products listing ON listing.id = line.vendor_product_id
LEFT JOIN public.catalog_vendor_products catalog_listing ON catalog_listing.id = line.catalog_vendor_product_id
WHERE line.supply_request_id = 'a09f0000-0000-4000-8000-000000000901';
CREATE TEMP TABLE aop_before AS SELECT * FROM aop_line_skus;
GRANT SELECT ON aop_line_skus, aop_before TO authenticated, service_role;

-- Administrator and owner: a requested listing's SKU, vendor and catalog link are refused.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'a09f0000-0000-4000-8000-000000000002', true);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"a09f0000-0000-4000-8000-000000000002","role":"authenticated"}', true);
DO $admin_refused$
BEGIN
  BEGIN
    UPDATE public.vendor_products SET vendor_sku = '9999999' WHERE id = 'a09f0000-0000-4000-8000-000000000701';
    RAISE EXCEPTION 'admin rewrote a requested listing SKU';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    UPDATE public.vendor_products SET vendor_sku = 'aop-1' WHERE id = 'a09f0000-0000-4000-8000-000000000701';
    RAISE EXCEPTION 'admin changed the case of a requested listing SKU';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    UPDATE public.vendor_products SET vendor_id = 'a09f0000-0000-4000-8000-000000000502' WHERE id = 'a09f0000-0000-4000-8000-000000000701';
    RAISE EXCEPTION 'admin moved a requested listing to another vendor';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    UPDATE public.vendor_products SET catalog_vendor_product_id = NULL WHERE id = 'a09f0000-0000-4000-8000-000000000704';
    RAISE EXCEPTION 'admin removed a requested listing catalog link';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    UPDATE public.vendor_products SET catalog_vendor_product_id = 'a09f0000-0000-4000-8000-000000000402' WHERE id = 'a09f0000-0000-4000-8000-000000000701';
    RAISE EXCEPTION 'admin linked a requested listing to a catalog listing with another SKU';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    DELETE FROM public.vendor_products WHERE id = 'a09f0000-0000-4000-8000-000000000701';
    RAISE EXCEPTION 'admin deleted a requested listing';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;
END
$admin_refused$;
INSERT INTO aop_checks VALUES ('admin: requested listing SKU, case, vendor, catalog link and delete refused');

-- Allowed for an administrator: correcting an unrequested listing; deactivating, repackaging
-- or remapping the product of a requested one; adopting the same-SKU catalog listing.
DO $admin_allowed$
DECLARE _rows int;
BEGIN
  UPDATE public.vendor_products SET vendor_sku = 'AOP-2B' WHERE id = 'a09f0000-0000-4000-8000-000000000702';
  GET DIAGNOSTICS _rows = ROW_COUNT;
  IF _rows <> 1 THEN RAISE EXCEPTION 'unrequested listing correction refused'; END IF;
  UPDATE public.vendor_products SET active = false, package_size = '12/pk', unit_of_measure = 'box',
    product_id = 'a09f0000-0000-4000-8000-000000000601'
  WHERE id = 'a09f0000-0000-4000-8000-000000000701';
  GET DIAGNOSTICS _rows = ROW_COUNT;
  IF _rows <> 1 THEN RAISE EXCEPTION 'requested listing deactivate/package/product update refused'; END IF;
  UPDATE public.vendor_products SET catalog_vendor_product_id = 'a09f0000-0000-4000-8000-000000000405'
  WHERE id = 'a09f0000-0000-4000-8000-000000000705';
  GET DIAGNOSTICS _rows = ROW_COUNT;
  IF _rows <> 1 THEN RAISE EXCEPTION 'same-SKU adoption of a requested listing refused'; END IF;
  -- Setting a column to its current value is not a change.
  UPDATE public.vendor_products SET vendor_sku = vendor_sku, vendor_id = vendor_id
  WHERE id = 'a09f0000-0000-4000-8000-000000000701';
END
$admin_allowed$;
INSERT INTO aop_checks VALUES ('admin: unrequested correction, deactivate, package, product remap and same-SKU adoption allowed');

SELECT pg_catalog.set_config('request.jwt.claim.sub', 'a09f0000-0000-4000-8000-000000000001', true);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"a09f0000-0000-4000-8000-000000000001","role":"authenticated"}', true);
DO $owner_refused$
BEGIN
  BEGIN
    UPDATE public.vendor_products SET vendor_sku = 'OWNER-1' WHERE id = 'a09f0000-0000-4000-8000-000000000704';
    RAISE EXCEPTION 'owner rewrote a requested listing SKU';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
END
$owner_refused$;
INSERT INTO aop_checks VALUES ('owner: requested listing SKU refused');

-- Staff and another organization's owner match no row at all (RLS), as before.
DO $no_rows$
DECLARE _rows int;
BEGIN
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', 'a09f0000-0000-4000-8000-000000000003', true);
  PERFORM pg_catalog.set_config('request.jwt.claims', '{"sub":"a09f0000-0000-4000-8000-000000000003","role":"authenticated"}', true);
  UPDATE public.vendor_products SET vendor_sku = 'STAFF' WHERE id = 'a09f0000-0000-4000-8000-000000000701';
  GET DIAGNOSTICS _rows = ROW_COUNT;
  IF _rows <> 0 THEN RAISE EXCEPTION 'staff updated a listing'; END IF;
  BEGIN
    UPDATE public.catalog_vendor_products SET vendor_sku = 'STAFF' WHERE id = 'a09f0000-0000-4000-8000-000000000402';
    RAISE EXCEPTION 'staff could update catalog listings';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', 'a09f0000-0000-4000-8000-000000000004', true);
  PERFORM pg_catalog.set_config('request.jwt.claims', '{"sub":"a09f0000-0000-4000-8000-000000000004","role":"authenticated"}', true);
  UPDATE public.vendor_products SET vendor_sku = 'OTHER' WHERE id IN ('a09f0000-0000-4000-8000-000000000701', 'a09f0000-0000-4000-8000-000000000702');
  GET DIAGNOSTICS _rows = ROW_COUNT;
  IF _rows <> 0 THEN RAISE EXCEPTION 'another organization updated a listing'; END IF;
  IF (SELECT vendor_sku FROM public.vendor_products WHERE id = 'a09f0000-0000-4000-8000-000000000702') IS NULL THEN
    NULL; -- not visible to this caller, as expected
  ELSE
    RAISE EXCEPTION 'another organization can read the listing';
  END IF;
END
$no_rows$;
INSERT INTO aop_checks VALUES ('staff and another organization change no listing');

-- Service role (the importer and server tooling): organization and catalog listings guarded.
RESET ROLE;
SET LOCAL ROLE service_role;
DO $service_role$
DECLARE _rows int;
BEGIN
  BEGIN
    UPDATE public.vendor_products SET vendor_sku = 'SR-1' WHERE id = 'a09f0000-0000-4000-8000-000000000701';
    RAISE EXCEPTION 'service role rewrote a requested listing SKU';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    UPDATE public.catalog_vendor_products SET vendor_sku = 'AOP-CAT-1X' WHERE id = 'a09f0000-0000-4000-8000-000000000401';
    RAISE EXCEPTION 'service role rewrote a requested catalog SKU';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    UPDATE public.catalog_vendor_products SET package_quantity = 24 WHERE id = 'a09f0000-0000-4000-8000-000000000401';
    RAISE EXCEPTION 'service role changed a requested verified package';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    UPDATE public.catalog_vendor_products SET package_status = 'unknown', package_quantity = NULL, package_unit = NULL
    WHERE id = 'a09f0000-0000-4000-8000-000000000401';
    RAISE EXCEPTION 'service role unverified a requested verified package';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    UPDATE public.catalog_vendor_products SET vendor_sku = 'AOP-CAT-3X' WHERE id = 'a09f0000-0000-4000-8000-000000000403';
    RAISE EXCEPTION 'service role rewrote the SKU of a catalog listing a requested listing adopted';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    UPDATE public.catalog_vendor_products SET catalog_product_id = 'a09f0000-0000-4000-8000-000000000302'
    WHERE id = 'a09f0000-0000-4000-8000-000000000404';
    RAISE EXCEPTION 'service role moved a requested catalog listing to another product';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    DELETE FROM public.catalog_vendor_products WHERE id = 'a09f0000-0000-4000-8000-000000000401';
    RAISE EXCEPTION 'service role deleted a requested catalog listing';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;
  -- Allowed: an unrequested catalog listing; a requested one's URL, availability, and the
  -- first verification of an unverified package.
  UPDATE public.catalog_vendor_products SET vendor_sku = 'AOP-CAT-2B' WHERE id = 'a09f0000-0000-4000-8000-000000000402';
  GET DIAGNOSTICS _rows = ROW_COUNT;
  IF _rows <> 1 THEN RAISE EXCEPTION 'unrequested catalog correction refused'; END IF;
  UPDATE public.catalog_vendor_products SET listing_url = 'https://example.invalid/p/1',
    availability_status = 'in_stock', availability_observed_at = now()
  WHERE id = 'a09f0000-0000-4000-8000-000000000401';
  GET DIAGNOSTICS _rows = ROW_COUNT;
  IF _rows <> 1 THEN RAISE EXCEPTION 'requested catalog URL update refused'; END IF;
  UPDATE public.catalog_vendor_products SET package_status = 'verified', package_quantity = 100, package_unit = 'each'
  WHERE id = 'a09f0000-0000-4000-8000-000000000404';
  GET DIAGNOSTICS _rows = ROW_COUNT;
  IF _rows <> 1 THEN RAISE EXCEPTION 'first verification of a requested unverified package refused'; END IF;
END
$service_role$;
INSERT INTO aop_checks VALUES ('service role: requested SKU, verified package, parents and delete refused; URL and first verification allowed');

-- The table owner too: the guard is a trigger, not a privilege.
RESET ROLE;
DO $owner_role$
BEGIN
  BEGIN
    UPDATE public.vendor_products SET vendor_sku = 'PG-1' WHERE id = 'a09f0000-0000-4000-8000-000000000701';
    RAISE EXCEPTION 'postgres rewrote a requested listing SKU';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  -- A new request line on the unrequested listing makes it guarded from then on.
  INSERT INTO public.supply_request_items (id, organization_id, supply_request_id, product_id, vendor_product_id, quantity, unit)
  VALUES ('a09f0000-0000-4000-8000-000000000917', 'a09f0000-0000-4000-8000-000000000101', 'a09f0000-0000-4000-8000-000000000901',
    'a09f0000-0000-4000-8000-000000000603', 'a09f0000-0000-4000-8000-000000000702', 1, 'each');
  BEGIN
    UPDATE public.vendor_products SET vendor_sku = 'AOP-2C' WHERE id = 'a09f0000-0000-4000-8000-000000000702';
    RAISE EXCEPTION 'a newly requested listing SKU changed';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
END
$owner_role$;
INSERT INTO aop_checks VALUES ('postgres refused; a listing becomes guarded once a line references it');

DO $history$
BEGIN
  IF EXISTS (
    SELECT 1 FROM aop_before b JOIN aop_line_skus a USING (id) WHERE a.sku IS DISTINCT FROM b.sku
  ) THEN
    RAISE EXCEPTION 'a request line now shows a different SKU';
  END IF;
  IF (SELECT sku FROM aop_line_skus WHERE id = 'a09f0000-0000-4000-8000-000000000911') <> 'AOP-1'
     OR (SELECT sku FROM aop_line_skus WHERE id = 'a09f0000-0000-4000-8000-000000000912') <> 'AOP-CAT-1'
     OR (SELECT package_quantity FROM public.catalog_vendor_products WHERE id = 'a09f0000-0000-4000-8000-000000000401') <> 12 THEN
    RAISE EXCEPTION 'the requested SKU or verified package changed';
  END IF;
END
$history$;
INSERT INTO aop_checks VALUES ('every request line still shows its original SKU and verified package');

-- Archived inventory identities: owner every archived item of the organization; admin only the
-- ones a request line references; staff active only; never another organization's items.
CREATE TEMP TABLE aop_identities (who text, id uuid);
GRANT INSERT ON aop_identities TO authenticated;
SET LOCAL ROLE authenticated;
DO $identities$
DECLARE
  _ids uuid[] := ARRAY['a09f0000-0000-4000-8000-000000000801', 'a09f0000-0000-4000-8000-000000000802',
                       'a09f0000-0000-4000-8000-000000000803', 'a09f0000-0000-4000-8000-000000000804']::uuid[];
  _who text;
  _user text;
BEGIN
  FOR _who, _user IN VALUES ('owner', 'a09f0000-0000-4000-8000-000000000001'),
                            ('admin', 'a09f0000-0000-4000-8000-000000000002'),
                            ('staff', 'a09f0000-0000-4000-8000-000000000003') LOOP
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', _user, true);
    PERFORM pg_catalog.set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', _user), true);
    INSERT INTO aop_identities
    SELECT _who, r.id FROM public.get_supply_request_inventory_identities('a09f0000-0000-4000-8000-000000000101', _ids) r;
  END LOOP;
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', 'a09f0000-0000-4000-8000-000000000004', true);
  PERFORM pg_catalog.set_config('request.jwt.claims', '{"sub":"a09f0000-0000-4000-8000-000000000004","role":"authenticated"}', true);
  BEGIN
    PERFORM public.get_supply_request_inventory_identities('a09f0000-0000-4000-8000-000000000101', _ids);
    RAISE EXCEPTION 'another organization read inventory identities';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  -- Their own organization: the other organization's archived item only for its owner.
  INSERT INTO aop_identities
  SELECT 'other_owner', r.id FROM public.get_supply_request_inventory_identities('a09f0000-0000-4000-8000-000000000102', _ids) r;
END
$identities$;
RESET ROLE;
DO $identities_check$
DECLARE _got text;
BEGIN
  SELECT string_agg(who || ':' || right(id::text, 3), ' ' ORDER BY who, id) INTO _got FROM aop_identities;
  IF _got <> 'admin:801 admin:803 other_owner:804 owner:801 owner:802 owner:803 staff:803' THEN
    RAISE EXCEPTION 'unexpected inventory identities: %', _got;
  END IF;
END
$identities_check$;
INSERT INTO aop_checks VALUES ('archived identity: owner all, admin requested only, staff active only, no other organization');

-- The guard functions are not callable by client roles; the triggers are enabled.
DO $grants$
BEGIN
  IF has_function_privilege('authenticated', 'public.tg_guard_requested_vendor_listing()', 'EXECUTE')
     OR has_function_privilege('anon', 'public.tg_guard_requested_catalog_listing()', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.tg_lock_requested_listing()', 'EXECUTE') THEN
    RAISE EXCEPTION 'a client role can execute a guard function';
  END IF;
  IF NOT has_function_privilege('authenticated', 'public.get_supply_request_inventory_identities(uuid, uuid[])', 'EXECUTE')
     OR has_function_privilege('anon', 'public.get_supply_request_inventory_identities(uuid, uuid[])', 'EXECUTE') THEN
    RAISE EXCEPTION 'inventory identity grants changed';
  END IF;
END
$grants$;
INSERT INTO aop_checks VALUES ('guard functions not client-callable; identity grants unchanged');

SELECT count(*) AS checks_passed, 0 AS checks_failed FROM aop_checks;
SELECT name AS passed_check FROM aop_checks ORDER BY name;

ROLLBACK;
