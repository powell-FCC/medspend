-- Fixture for tests/admin-order-prep-integration.test.ts. Local disposable database only; this
-- file commits its rows. Run as postgres after the migrations before the listing guard.
--
-- Organization 101: 1 owner, 2 admin (not owner), 3 staff. Organization 102: 4 owner.
-- One Henry Schein organization listing (requestable product), two global Henry Schein listings
-- (one with a verified package and a public page, one with the gauze SKU for a later
-- adoption) and one inventory item that is only a label.
INSERT INTO auth.users (id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
SELECT ('a0a10000-0000-4000-8000-00000000000' || n)::uuid, 'authenticated', 'authenticated', 'itest-aop-' || n || '@example.invalid', '', now(), '{}',
  jsonb_build_object('full_name', 'Itest Order Prep ' || n), now(), now()
FROM generate_series(1, 4) n;
INSERT INTO public.organizations (id, name, created_by) VALUES
  ('a0a10000-0000-4000-8000-000000000101', 'Order Prep Athletics', 'a0a10000-0000-4000-8000-000000000001'),
  ('a0a10000-0000-4000-8000-000000000102', 'Order Prep West', 'a0a10000-0000-4000-8000-000000000004');
INSERT INTO public.teams (id, organization_id, name, active) VALUES
  ('a0a10000-0000-4000-8000-000000000201', 'a0a10000-0000-4000-8000-000000000101', 'First Team', true);
INSERT INTO public.locations (id, organization_id, name, active) VALUES
  ('a0a10000-0000-4000-8000-000000000211', 'a0a10000-0000-4000-8000-000000000101', 'Training Room', true);
INSERT INTO public.organization_memberships (organization_id, user_id, role, active, default_team_id, default_location_id) VALUES
  ('a0a10000-0000-4000-8000-000000000101', 'a0a10000-0000-4000-8000-000000000001', 'owner', true, NULL, NULL),
  ('a0a10000-0000-4000-8000-000000000101', 'a0a10000-0000-4000-8000-000000000002', 'admin', true, NULL, NULL),
  ('a0a10000-0000-4000-8000-000000000101', 'a0a10000-0000-4000-8000-000000000003', 'staff', true,
   'a0a10000-0000-4000-8000-000000000201', 'a0a10000-0000-4000-8000-000000000211'),
  ('a0a10000-0000-4000-8000-000000000102', 'a0a10000-0000-4000-8000-000000000004', 'owner', true, NULL, NULL);

INSERT INTO public.catalog_vendors (id, name, normalized_name, active)
VALUES ('a0a10000-0000-4000-8000-000000000301', 'Henry Schein', 'henry schein', true);
INSERT INTO public.catalog_products (id, name, normalized_name, manufacturer, active, verification_status) VALUES
  ('a0a10000-0000-4000-8000-000000000311', 'Gauze sponges 4x4', 'gauze sponges 4x4', 'Dukal', true, 'verified'),
  ('a0a10000-0000-4000-8000-000000000312', 'Elastic wrap 4 in', 'elastic wrap 4 in', 'Medline', true, 'verified');
INSERT INTO public.catalog_vendor_products (
  id, catalog_product_id, catalog_vendor_id, vendor_sku, normalized_vendor_sku,
  package_quantity, package_unit, package_status, active, discontinued, verification_status, listing_url
) VALUES
  ('a0a10000-0000-4000-8000-000000000321', 'a0a10000-0000-4000-8000-000000000312', 'a0a10000-0000-4000-8000-000000000301',
   '555-0001', '555-0001', 12, 'rolls', 'verified', true, false, 'verified', 'https://www.henryschein.com/us-en/medical/p/555-0001'),
  ('a0a10000-0000-4000-8000-000000000322', 'a0a10000-0000-4000-8000-000000000311', 'a0a10000-0000-4000-8000-000000000301',
   '1127149', '1127149', 200, 'each', 'verified', true, false, 'verified', 'https://www.henryschein.com/us-en/medical/p/1127149');

INSERT INTO public.vendors (id, organization_id, name, normalized_name, active, catalog_vendor_id)
VALUES ('a0a10000-0000-4000-8000-000000000401', 'a0a10000-0000-4000-8000-000000000101', 'Henry Schein', 'henry schein', true,
        'a0a10000-0000-4000-8000-000000000301');
INSERT INTO public.products (
  id, organization_id, name, normalized_name, unit, unit_of_measure, approved, active, staff_requestable, manufacturer, catalog_product_id
) VALUES ('a0a10000-0000-4000-8000-000000000411', 'a0a10000-0000-4000-8000-000000000101', 'Gauze sponges 4x4', 'gauze sponges 4x4',
          'pack', 'pack', true, true, true, 'Dukal', 'a0a10000-0000-4000-8000-000000000311');
INSERT INTO public.vendor_products (id, organization_id, vendor_id, product_id, vendor_sku, package_size, unit_of_measure, active)
VALUES ('a0a10000-0000-4000-8000-000000000421', 'a0a10000-0000-4000-8000-000000000101', 'a0a10000-0000-4000-8000-000000000401',
        'a0a10000-0000-4000-8000-000000000411', '1127149', '200/Pk', 'pack', true);
INSERT INTO public.inventory_items (id, organization_id, sku, name, quantity, unit, active, vendor_name)
VALUES ('a0a10000-0000-4000-8000-000000000431', 'a0a10000-0000-4000-8000-000000000101', 'ICE-77', 'Ice bags', 0, 'box', true, 'Henry Schein');
