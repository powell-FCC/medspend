-- Phase 7F.1B fixture, included by both behavior suites inside their rolled-back transaction.
-- Users: 1 owner A, 2 admin A, 3 staff A, 4 staff B, 5 owner B, 6 removed admin of A, 7 outsider.
INSERT INTO auth.users (id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
SELECT ('7f1b0000-0000-4000-8000-00000000000' || n)::uuid, 'authenticated', 'authenticated',
  'phase7f1b-' || n || '@example.invalid', '', now(), '{}', '{}', now(), now()
FROM generate_series(1, 7) n;
INSERT INTO public.organizations (id, name, created_by) VALUES
  ('7f1b0000-0000-4000-8000-000000000101', 'Phase 7F.1B Org A', '7f1b0000-0000-4000-8000-000000000001'),
  ('7f1b0000-0000-4000-8000-000000000102', 'Phase 7F.1B Org B', '7f1b0000-0000-4000-8000-000000000005');
INSERT INTO public.organization_memberships (organization_id, user_id, role, active) VALUES
  ('7f1b0000-0000-4000-8000-000000000101', '7f1b0000-0000-4000-8000-000000000001', 'owner', true),
  ('7f1b0000-0000-4000-8000-000000000101', '7f1b0000-0000-4000-8000-000000000002', 'admin', true),
  ('7f1b0000-0000-4000-8000-000000000101', '7f1b0000-0000-4000-8000-000000000003', 'staff', true),
  ('7f1b0000-0000-4000-8000-000000000102', '7f1b0000-0000-4000-8000-000000000004', 'staff', true),
  ('7f1b0000-0000-4000-8000-000000000102', '7f1b0000-0000-4000-8000-000000000005', 'owner', true),
  ('7f1b0000-0000-4000-8000-000000000101', '7f1b0000-0000-4000-8000-000000000006', 'admin', false);
INSERT INTO public.teams (id, organization_id, name, active) VALUES
  ('7f1b0000-0000-4000-8000-000000000c01', '7f1b0000-0000-4000-8000-000000000101', 'Team A', true),
  ('7f1b0000-0000-4000-8000-000000000c02', '7f1b0000-0000-4000-8000-000000000102', 'Team B', true);
INSERT INTO public.locations (id, organization_id, name, active) VALUES
  ('7f1b0000-0000-4000-8000-000000000d01', '7f1b0000-0000-4000-8000-000000000101', 'Room A', true),
  ('7f1b0000-0000-4000-8000-000000000d02', '7f1b0000-0000-4000-8000-000000000102', 'Room B', true);

-- Catalogs: A uses Alpha and Delta; B uses Alpha and Beta; A's Gamma vendor is inactive.
INSERT INTO public.catalog_vendors (id, name, normalized_name, active) VALUES
  ('7f1b0000-0000-4000-8000-000000000201', '7F1B Alpha', 'x', true),
  ('7f1b0000-0000-4000-8000-000000000202', '7F1B Beta', 'x', true),
  ('7f1b0000-0000-4000-8000-000000000203', '7F1B Gamma', 'x', true),
  ('7f1b0000-0000-4000-8000-000000000204', '7F1B Delta', 'x', true);
INSERT INTO public.catalog_products (id, name, normalized_name, active, verification_status) VALUES
  ('7f1b0000-0000-4000-8000-000000000301', 'Momentum Creatine 450 g', 'x', true, 'verified'),
  ('7f1b0000-0000-4000-8000-000000000302', 'Other Creatine 500 g', 'x', true, 'verified'),
  ('7f1b0000-0000-4000-8000-000000000303', 'Creatine Colored Tape', 'x', true, 'verified'),
  ('7f1b0000-0000-4000-8000-000000000304', 'Retired Creatine', 'x', true, 'verified'),
  ('7f1b0000-0000-4000-8000-000000000311', 'Beta Creatine', 'x', true, 'verified'),
  ('7f1b0000-0000-4000-8000-000000000312', 'Gamma Creatine', 'x', true, 'verified');
INSERT INTO public.catalog_vendor_products (id, catalog_product_id, catalog_vendor_id, vendor_sku,
  normalized_vendor_sku, package_status, active, discontinued, verification_status) VALUES
  ('7f1b0000-0000-4000-8000-000000000401', '7f1b0000-0000-4000-8000-000000000301', '7f1b0000-0000-4000-8000-000000000201', 'A-1', 'x', 'unknown', true, false, 'verified'),
  ('7f1b0000-0000-4000-8000-000000000402', '7f1b0000-0000-4000-8000-000000000302', '7f1b0000-0000-4000-8000-000000000201', 'A-2', 'x', 'unknown', true, false, 'verified'),
  ('7f1b0000-0000-4000-8000-000000000403', '7f1b0000-0000-4000-8000-000000000303', '7f1b0000-0000-4000-8000-000000000201', 'A-3', 'x', 'unknown', true, false, 'verified'),
  ('7f1b0000-0000-4000-8000-000000000404', '7f1b0000-0000-4000-8000-000000000304', '7f1b0000-0000-4000-8000-000000000201', 'A-4', 'x', 'unknown', false, true, 'verified'),
  ('7f1b0000-0000-4000-8000-000000000411', '7f1b0000-0000-4000-8000-000000000311', '7f1b0000-0000-4000-8000-000000000202', 'B-1', 'x', 'unknown', true, false, 'verified'),
  ('7f1b0000-0000-4000-8000-000000000412', '7f1b0000-0000-4000-8000-000000000312', '7f1b0000-0000-4000-8000-000000000203', 'G-1', 'x', 'unknown', true, false, 'verified'),
  ('7f1b0000-0000-4000-8000-000000000431', '7f1b0000-0000-4000-8000-000000000301', '7f1b0000-0000-4000-8000-000000000204', 'D-1', 'x', 'unknown', true, false, 'verified');
INSERT INTO public.vendors (id, organization_id, name, active, catalog_vendor_id) VALUES
  ('7f1b0000-0000-4000-8000-000000000501', '7f1b0000-0000-4000-8000-000000000101', 'Alpha Supply', true, '7f1b0000-0000-4000-8000-000000000201'),
  ('7f1b0000-0000-4000-8000-000000000502', '7f1b0000-0000-4000-8000-000000000102', 'Alpha for B', true, '7f1b0000-0000-4000-8000-000000000201'),
  ('7f1b0000-0000-4000-8000-000000000503', '7f1b0000-0000-4000-8000-000000000101', 'Gamma Supply', false, '7f1b0000-0000-4000-8000-000000000203'),
  ('7f1b0000-0000-4000-8000-000000000504', '7f1b0000-0000-4000-8000-000000000101', 'Delta Supply', true, '7f1b0000-0000-4000-8000-000000000204'),
  ('7f1b0000-0000-4000-8000-000000000505', '7f1b0000-0000-4000-8000-000000000102', 'Beta for B', true, '7f1b0000-0000-4000-8000-000000000202');

-- Concepts: 901 creatine, 902 Beta only, 903 inactive, 904 without products.
INSERT INTO public.catalog_concepts (id, name, active) VALUES
  ('7f1b0000-0000-4000-8000-000000000901', '7F1B Creatine Monohydrate', true),
  ('7f1b0000-0000-4000-8000-000000000902', '7F1B Beta Only', true),
  ('7f1b0000-0000-4000-8000-000000000903', '7F1B Inactive', false),
  ('7f1b0000-0000-4000-8000-000000000904', '7F1B Empty', true);
INSERT INTO public.catalog_product_concepts (catalog_product_id, concept_id, assignment_source)
SELECT ('7f1b0000-0000-4000-8000-000000000' || product)::uuid,
  ('7f1b0000-0000-4000-8000-000000000' || concept)::uuid, 'manual'
FROM (VALUES ('301', '901'), ('302', '901'), ('311', '901'), ('311', '902'), ('301', '903')) v(product, concept);
INSERT INTO public.catalog_certification_types (code, name, active) VALUES
  ('phase7f1b_second', 'Second program', true), ('phase7f1b_retired', 'Retired program', false);
INSERT INTO public.catalog_product_certifications (catalog_product_id, certification_code, evidence_reference, verified_at)
VALUES ('7f1b0000-0000-4000-8000-000000000301', 'nsf_certified_for_sport', 'fixture listing', now() - interval '1 day');

-- Organization A: 601 linked to listing 401 (SKU 651); 602 local with the unlinked SKU 652.
INSERT INTO public.products (id, organization_id, name, approved, active, staff_requestable) VALUES
  ('7f1b0000-0000-4000-8000-000000000601', '7f1b0000-0000-4000-8000-000000000101', 'Momentum Creatine 450 g', true, true, true),
  ('7f1b0000-0000-4000-8000-000000000602', '7f1b0000-0000-4000-8000-000000000101', 'House Tape', true, true, true),
  ('7f1b0000-0000-4000-8000-000000000603', '7f1b0000-0000-4000-8000-000000000102', 'Org B Product', true, true, true);
UPDATE public.products SET catalog_product_id = '7f1b0000-0000-4000-8000-000000000301'
WHERE id = '7f1b0000-0000-4000-8000-000000000601';
INSERT INTO public.vendor_products (id, organization_id, vendor_id, product_id, vendor_sku, active, catalog_vendor_product_id) VALUES
  ('7f1b0000-0000-4000-8000-000000000651', '7f1b0000-0000-4000-8000-000000000101', '7f1b0000-0000-4000-8000-000000000501', '7f1b0000-0000-4000-8000-000000000601', 'A-1', true, '7f1b0000-0000-4000-8000-000000000401'),
  ('7f1b0000-0000-4000-8000-000000000652', '7f1b0000-0000-4000-8000-000000000101', '7f1b0000-0000-4000-8000-000000000501', '7f1b0000-0000-4000-8000-000000000602', 'HOUSE-1', true, NULL),
  ('7f1b0000-0000-4000-8000-000000000653', '7f1b0000-0000-4000-8000-000000000102', '7f1b0000-0000-4000-8000-000000000502', '7f1b0000-0000-4000-8000-000000000603', 'BORG-1', true, NULL);
INSERT INTO public.inventory_items (id, organization_id, name, unit, product_id, active) VALUES
  ('7f1b0000-0000-4000-8000-000000000681', '7f1b0000-0000-4000-8000-000000000101', 'House Tape', 'roll', '7f1b0000-0000-4000-8000-000000000602', true),
  ('7f1b0000-0000-4000-8000-000000000682', '7f1b0000-0000-4000-8000-000000000101', 'Loose Item', 'each', NULL, true);

-- One posted purchase of 601 at 40.00 from Alpha.
SELECT set_config('sportspend.financial_context', 'post', true);
INSERT INTO public.invoices (id, organization_id, invoice_number, invoice_date, posted_at, processing_status, document_type, vendor_id)
VALUES ('7f1b0000-0000-4000-8000-000000000a01', '7f1b0000-0000-4000-8000-000000000101', '7F1B-1', current_date - 10, now(), 'completed', 'INVOICE', '7f1b0000-0000-4000-8000-000000000501');
INSERT INTO public.invoice_items (id, invoice_id, organization_id, description, sku, quantity, unit_price, total_price, unit_of_measure, product_id, vendor_product_id)
VALUES ('7f1b0000-0000-4000-8000-000000000b01', '7f1b0000-0000-4000-8000-000000000a01', '7f1b0000-0000-4000-8000-000000000101', 'Creatine', 'A-1', 2, 40, 80, 'EA', '7f1b0000-0000-4000-8000-000000000601', '7f1b0000-0000-4000-8000-000000000651');
INSERT INTO public.inventory_price_history (organization_id, product_id, vendor_id, vendor_product_id, invoice_id, invoice_item_id, purchase_date, unit_price, quantity, extended_price, unit_of_measure)
VALUES ('7f1b0000-0000-4000-8000-000000000101', '7f1b0000-0000-4000-8000-000000000601', '7f1b0000-0000-4000-8000-000000000501', '7f1b0000-0000-4000-8000-000000000651', '7f1b0000-0000-4000-8000-000000000a01', '7f1b0000-0000-4000-8000-000000000b01', current_date - 10, 40, 2, 80, 'EA');
SELECT set_config('sportspend.financial_context', '', true);

-- Test helpers (rolled back with everything else). id('301') is the fixture id ending 301.
CREATE FUNCTION public.t7f1b_id(_suffix text) RETURNS uuid LANGUAGE sql IMMUTABLE STRICT AS
$$ SELECT ('7f1b0000-0000-4000-8000-' || lpad(_suffix, 12, '0'))::uuid $$;
-- Expands {"catalogProductId": "301"} style short ids, so tests stay readable.
CREATE FUNCTION public.t7f1b_expand(_value jsonb) RETURNS jsonb LANGUAGE sql IMMUTABLE AS
$$ SELECT jsonb_object_agg(key, CASE
     WHEN key LIKE '%Id' AND jsonb_typeof(value) = 'string' THEN to_jsonb(public.t7f1b_id(value #>> '{}')) ELSE value END)
   FROM jsonb_each(_value) $$;
CREATE FUNCTION public.t7f1b_fingerprint() RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  SELECT md5(concat(
    (SELECT string_agg(t::text, '|' ORDER BY t::text) FROM inventory_price_history t),
    (SELECT string_agg(t::text, '|' ORDER BY t::text) FROM invoices t),
    (SELECT string_agg(t::text, '|' ORDER BY t::text) FROM invoice_items t),
    (SELECT string_agg(t::text, '|' ORDER BY t::text) FROM products t),
    (SELECT string_agg(t::text, '|' ORDER BY t::text) FROM vendor_products t),
    (SELECT string_agg(t::text, '|' ORDER BY t::text) FROM inventory_items t),
    (SELECT string_agg(t::text, '|' ORDER BY t::text) FROM catalog_products t),
    (SELECT string_agg(t::text, '|' ORDER BY t::text) FROM catalog_vendor_products t),
    (SELECT string_agg(t::text, '|' ORDER BY t::text) FROM catalog_import_batches t),
    (SELECT string_agg(t::text, '|' ORDER BY t::text) FROM catalog_source_records t),
    (SELECT string_agg(t::text, '|' ORDER BY t::text) FROM catalog_product_concepts t),
    (SELECT string_agg(t::text, '|' ORDER BY t::text) FROM catalog_product_certifications t)
  )) $$;
