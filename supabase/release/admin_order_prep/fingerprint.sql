-- Admin Order Prep listing guard: release fingerprint. One read-only SELECT, safe to paste into
-- the Supabase SQL Editor or run with psql. precheck.sql and postcheck.sql end with this exact
-- statement (tests/admin-order-prep-release-files.test.ts keeps the copies identical). Every row
-- is (section, key, value), so outputs diff line by line. It runs before the migration too:
-- objects that do not exist yet read as 'absent'.

SELECT section, key, value FROM (
  -- The functions the migration adds or replaces, and the ones the guard works alongside.
  SELECT 1 AS ord, 'function' AS section, fn.signature AS key,
    coalesce((
      SELECT md5(pg_get_functiondef(p.oid)) || ' secdef=' || p.prosecdef
        || ' authenticated=' || has_function_privilege('authenticated', p.oid, 'EXECUTE')
        || ' anon=' || has_function_privilege('anon', p.oid, 'EXECUTE')
        || ' service_role=' || has_function_privilege('service_role', p.oid, 'EXECUTE')
        || ' public=' || EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) acl
                                 WHERE acl.grantee = 0 AND acl.privilege_type = 'EXECUTE')
      FROM pg_proc p WHERE p.oid = to_regprocedure(fn.signature)), 'absent') AS value
  FROM (VALUES
    ('public.get_supply_request_inventory_identities(uuid, uuid[])'),
    ('public.tg_guard_requested_vendor_listing()'),
    ('public.tg_guard_requested_catalog_listing()'),
    ('public.tg_lock_requested_listing()'),
    ('public.validate_vendor_product_catalog_link()'),
    ('public.validate_catalog_parent_link_change()'),
    ('public.adopt_catalog_vendor_product(uuid, uuid)'),
    ('public.post_reviewed_invoice(uuid, uuid)'),
    ('public.confirm_invoice_item_product(uuid, uuid, uuid, uuid, boolean)'),
    ('public.unlink_invoice_item_product(uuid, uuid, uuid, boolean)'),
    ('public.is_org_admin(uuid, uuid)'),
    ('public.has_org_role(uuid, uuid, public.org_role[])')
  ) AS fn(signature)

  -- Every user trigger on the three tables the migration touches.
  UNION ALL
  SELECT 2, 'trigger', t.tgrelid::regclass::text || '.' || t.tgname,
    md5(pg_get_triggerdef(t.oid)) || ' enabled=' || t.tgenabled::text
  FROM pg_trigger t
  WHERE NOT t.tgisinternal
    AND t.tgrelid IN ('public.vendor_products'::regclass, 'public.catalog_vendor_products'::regclass,
                      'public.supply_request_items'::regclass)

  -- Table privileges of the API roles and every policy on the four tables (unchanged).
  UNION ALL
  SELECT 3, 'grants', c.relname,
    coalesce((SELECT string_agg(g, ';' ORDER BY g) FROM (
      SELECT r.rolname || '=' || string_agg(a.privilege_type, ',' ORDER BY a.privilege_type) AS g
      FROM aclexplode(c.relacl) a JOIN pg_roles r ON r.oid = a.grantee
      WHERE r.rolname IN ('anon', 'authenticated', 'service_role') GROUP BY r.rolname) s), '')
      || ' rls=' || c.relrowsecurity
  FROM pg_class c
  WHERE c.oid IN ('public.vendor_products'::regclass, 'public.catalog_vendor_products'::regclass,
                  'public.supply_request_items'::regclass, 'public.inventory_items'::regclass)
  UNION ALL
  SELECT 4, 'policies', p.tablename,
    string_agg(p.policyname || ':' || p.cmd || ':' || array_to_string(p.roles, '+') || ':'
               || md5(coalesce(p.qual, '') || '|' || coalesce(p.with_check, '')), ',' ORDER BY p.policyname)
  FROM pg_policies p
  WHERE p.schemaname = 'public'
    AND p.tablename IN ('vendor_products', 'catalog_vendor_products', 'supply_request_items', 'inventory_items')
  GROUP BY p.tablename

  -- What the guard protects and what the archived-identity read serves. Reported, not asserted:
  -- they change with real use between runs.
  UNION ALL
  SELECT 5, 'integrity', x.key, x.value::text FROM (VALUES
    ('request lines', (SELECT count(*) FROM public.supply_request_items)),
    ('request lines on an organization listing', (SELECT count(*) FROM public.supply_request_items WHERE vendor_product_id IS NOT NULL)),
    ('request lines on a catalog listing', (SELECT count(*) FROM public.supply_request_items WHERE catalog_vendor_product_id IS NOT NULL)),
    ('organization listings requested', (SELECT count(DISTINCT vendor_product_id) FROM public.supply_request_items)),
    ('organization listings requested, inactive', (
      SELECT count(*) FROM public.vendor_products v
      WHERE NOT v.active AND EXISTS (SELECT 1 FROM public.supply_request_items l WHERE l.vendor_product_id = v.id))),
    ('catalog listings requested directly', (SELECT count(DISTINCT catalog_vendor_product_id) FROM public.supply_request_items)),
    ('catalog listings requested through an adoption', (
      SELECT count(DISTINCT v.catalog_vendor_product_id) FROM public.vendor_products v
      JOIN public.supply_request_items l ON l.vendor_product_id = v.id AND l.organization_id = v.organization_id)),
    ('requested catalog listings with a verified package', (
      SELECT count(*) FROM public.catalog_vendor_products c
      WHERE c.package_status = 'verified'
        AND (EXISTS (SELECT 1 FROM public.supply_request_items l WHERE l.catalog_vendor_product_id = c.id)
             OR EXISTS (SELECT 1 FROM public.vendor_products v
                        JOIN public.supply_request_items l ON l.vendor_product_id = v.id AND l.organization_id = v.organization_id
                        WHERE v.catalog_vendor_product_id = c.id)))),
    ('request lines on an archived inventory item', (
      SELECT count(*) FROM public.supply_request_items l
      JOIN public.inventory_items i ON i.id = l.inventory_item_id AND i.organization_id = l.organization_id
      WHERE NOT i.active)),
    ('request lines whose listing is in another organization (must be 0)', (
      SELECT count(*) FROM public.supply_request_items l
      JOIN public.vendor_products v ON v.id = l.vendor_product_id
      WHERE v.organization_id <> l.organization_id)),
    ('active admin memberships', (
      SELECT count(*) FROM public.organization_memberships WHERE active AND role = 'admin'))
  ) AS x(key, value)

  -- Row hashes of the four tables: equal before and after the migration (it writes no row).
  UNION ALL
  SELECT 6, 'rows', 'vendor_products',
    count(*) || ' ' || coalesce(md5(string_agg(t::text, E'\n' ORDER BY t.id)), '') FROM public.vendor_products t
  UNION ALL
  SELECT 6, 'rows', 'catalog_vendor_products',
    count(*) || ' ' || coalesce(md5(string_agg(t::text, E'\n' ORDER BY t.id)), '') FROM public.catalog_vendor_products t
  UNION ALL
  SELECT 6, 'rows', 'supply_request_items',
    count(*) || ' ' || coalesce(md5(string_agg(t::text, E'\n' ORDER BY t.id)), '') FROM public.supply_request_items t
  UNION ALL
  SELECT 6, 'rows', 'inventory_items',
    count(*) || ' ' || coalesce(md5(string_agg(t::text, E'\n' ORDER BY t.id)), '') FROM public.inventory_items t
) fingerprint
ORDER BY ord, section, key;
