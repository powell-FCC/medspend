-- Fixture for tests/phase7g4-count-review-integration.test.ts. Runs as postgres on a local
-- disposable database only, after every migration; this file commits its rows.
--
-- Organization 101: owner 001, admin 002, staff 003, removed staff 005 (inactive).
-- Organization 102: owner 004 (another organization).
-- Organization 103: owner 006, the only administrator, and staff 007.
-- 999 belongs to nothing. Each scenario shelf holds one item with 20 units.

INSERT INTO auth.users (id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
SELECT ('74471000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, 'authenticated', 'authenticated',
  'phase7g4-itest-' || n || '@example.invalid', '', now(), '{}', '{}', now(), now()
FROM generate_series(1, 7) n;

INSERT INTO public.organizations (id, name, created_by) VALUES
  ('74471000-0000-4000-8000-000000000101', 'Count Review Club', '74471000-0000-4000-8000-000000000001'),
  ('74471000-0000-4000-8000-000000000102', 'Other Club', '74471000-0000-4000-8000-000000000004'),
  ('74471000-0000-4000-8000-000000000103', 'Solo Admin Club', '74471000-0000-4000-8000-000000000006');

INSERT INTO public.organization_memberships (organization_id, user_id, role, active) VALUES
  ('74471000-0000-4000-8000-000000000101', '74471000-0000-4000-8000-000000000001', 'owner', true),
  ('74471000-0000-4000-8000-000000000101', '74471000-0000-4000-8000-000000000002', 'admin', true),
  ('74471000-0000-4000-8000-000000000101', '74471000-0000-4000-8000-000000000003', 'staff', true),
  ('74471000-0000-4000-8000-000000000101', '74471000-0000-4000-8000-000000000005', 'staff', false),
  ('74471000-0000-4000-8000-000000000102', '74471000-0000-4000-8000-000000000004', 'owner', true),
  ('74471000-0000-4000-8000-000000000103', '74471000-0000-4000-8000-000000000006', 'owner', true),
  ('74471000-0000-4000-8000-000000000103', '74471000-0000-4000-8000-000000000007', 'staff', true);

DO $shelves$
DECLARE
  _shelf record;
  _item uuid;
  _location uuid;
  _owner uuid;
BEGIN
  FOR _shelf IN SELECT * FROM (VALUES
      ('74471000-0000-4000-8000-000000000101'::uuid, 'Old App Shelf'),
      ('74471000-0000-4000-8000-000000000101'::uuid, 'Review Shelf'),
      ('74471000-0000-4000-8000-000000000101'::uuid, 'Reject Shelf'),
      ('74471000-0000-4000-8000-000000000101'::uuid, 'Admin Shelf'),
      ('74471000-0000-4000-8000-000000000101'::uuid, 'Preview Shelf'),
      ('74471000-0000-4000-8000-000000000102'::uuid, 'Other Shelf'),
      ('74471000-0000-4000-8000-000000000103'::uuid, 'Solo Shelf')) shelf(organization_id, name)
  LOOP
    SELECT user_id INTO _owner FROM public.organization_memberships
    WHERE organization_id = _shelf.organization_id AND role = 'owner';
    INSERT INTO public.inventory_items (organization_id, name, unit, quantity, active)
    VALUES (_shelf.organization_id, _shelf.name || ' Tape', 'roll', 20, true) RETURNING id INTO _item;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', _owner::text, true);
    _location := public.create_inventory_location(_shelf.organization_id, _shelf.name);
    PERFORM public.move_inventory_stock(_shelf.organization_id, _item,
      (SELECT id FROM public.inventory_locations WHERE organization_id = _shelf.organization_id AND kind = 'unassigned'),
      _location, 20, 'itest-' || _shelf.name);
  END LOOP;
END
$shelves$;
