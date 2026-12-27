-- Fixture for tests/phase7g1-locations-integration.test.ts. Runs as postgres on a local
-- disposable database only, after every migration; this file commits its rows.
--
-- Organization 101: owner 001, admin 002, staff 003, removed staff 005 (inactive).
-- Organization 102: owner 004 (another organization). 999 belongs to nothing.
-- Items 201-212 belong to 101 (all delivered to Unassigned first), 299 to 102.

INSERT INTO auth.users (id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
SELECT ('77771000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, 'authenticated', 'authenticated',
  'phase7g1-itest-' || n || '@example.invalid', '', now(), '{}', '{}', now(), now()
FROM generate_series(1, 5) n;

INSERT INTO public.organizations (id, name, created_by) VALUES
  ('77771000-0000-4000-8000-000000000101', 'Cabinet Test Club', '77771000-0000-4000-8000-000000000001'),
  ('77771000-0000-4000-8000-000000000102', 'Other Club', '77771000-0000-4000-8000-000000000004');

INSERT INTO public.organization_memberships (organization_id, user_id, role, active) VALUES
  ('77771000-0000-4000-8000-000000000101', '77771000-0000-4000-8000-000000000001', 'owner', true),
  ('77771000-0000-4000-8000-000000000101', '77771000-0000-4000-8000-000000000002', 'admin', true),
  ('77771000-0000-4000-8000-000000000101', '77771000-0000-4000-8000-000000000003', 'staff', true),
  ('77771000-0000-4000-8000-000000000101', '77771000-0000-4000-8000-000000000005', 'staff', false),
  ('77771000-0000-4000-8000-000000000102', '77771000-0000-4000-8000-000000000004', 'owner', true);

INSERT INTO public.inventory_items (id, organization_id, name, sku, manufacturer, vendor_name, unit, quantity, active)
SELECT ('77771000-0000-4000-8000-' || lpad(item.n::text, 12, '0'))::uuid,
  CASE WHEN item.n = 299 THEN '77771000-0000-4000-8000-000000000102'
    ELSE '77771000-0000-4000-8000-000000000101' END::uuid,
  item.name, item.sku, item.manufacturer, 'Hidden Vendor', item.unit, item.quantity, true
FROM (VALUES
  (201, 'Athletic Tape 1.5 in White', 'TP-1500', 'Example Medical', 'roll', 48),
  (202, 'Elastic Wrap 4 in', 'EW-400', 'Example Medical', 'roll', 24),
  (203, 'Gauze Pads 4x4 Sterile', 'GZ-44', NULL, 'box', 10),
  (204, 'Nitrile Gloves Medium', 'NG-M', NULL, 'box', 12),
  (205, 'Instant Cold Pack', 'CP-1', NULL, 'EA', 60),
  (206, 'Pre-Wrap Foam Underwrap', 'PW-275', 'Example Medical', 'roll', 36),
  (207, 'Adhesive Bandages Assorted Extra Large Family Pack', 'AB-XL', NULL, 'box', 8),
  (208, 'Alcohol Prep Pads', 'AP-200', NULL, 'box', 5),
  (209, 'Saline Wound Wash', 'SW-7', NULL, 'can', 6),
  (210, 'Trauma Shears', 'TS-7', NULL, 'EA', 4),
  (211, 'Finger Splints', 'FS-MX', NULL, 'EA', 0),
  (212, 'Thermometer Covers', 'TC-100', NULL, 'box', 0),
  (299, 'Other Club Tape', 'OC-1', NULL, 'roll', 5)
) item(n, name, sku, manufacturer, unit, quantity);
