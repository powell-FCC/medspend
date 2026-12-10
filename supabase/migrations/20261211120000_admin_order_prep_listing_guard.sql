-- Admin Order Prep: the SKU a request line was made with stays the SKU it shows, and
-- administrators can read the archived inventory items their organization's requests name.
--
-- A request line stores references, not SKU text (supply_request_items.vendor_product_id and
-- catalog_vendor_product_id). Order Prep shows the SKU of the listing the line references.
-- Foreign keys already stop a referenced listing from being deleted, and request lines are
-- read-only to clients. But an organization owner or admin could still UPDATE
-- vendor_products.vendor_sku through the API, and every approved, ordered or received request
-- that referenced the listing then showed the new SKU as verified.
--
-- 1. Guard (tg_guard_requested_vendor_listing, BEFORE UPDATE on vendor_products):
--    once a request line references an organization listing, its vendor_sku and vendor_id
--    never change, and its catalog link may only be added (NULL to a catalog listing with the
--    same SKU, as adopt_catalog_vendor_product does). product_id, package_size,
--    unit_of_measure and active may still change: invoice posting and confirmation update them,
--    the line keeps its own product_id, and none of them is the requested SKU. organization_id
--    cannot move (the composite request-line foreign key already refuses it). A listing no line
--    references can still be corrected freely. To correct a referenced listing, deactivate it
--    and create a new one.
-- 2. Guard (tg_guard_requested_catalog_listing, BEFORE UPDATE on catalog_vendor_products):
--    once a request line references a global listing, directly or through an organization
--    listing adopted from it, its vendor_sku, catalog vendor and catalog product never
--    change, and a verified package never changes. listing_url, availability, price and an
--    unverified package may still change. Clients cannot write this table at all; this covers
--    service-role and operator writes. The Henry Schein importer only inserts.
--    Both guards apply to every role, service_role and postgres included.
-- 3. Lock (tg_lock_requested_listing, BEFORE INSERT OR UPDATE OF the listing references on
--    supply_request_items): a line takes a shared transaction advisory lock on the listing it
--    references (and on the global listing an organization listing was adopted from). A guarded
--    change takes the exclusive one before it looks for lines, so it waits for a line still
--    being written and then sees it; a line waits for a guarded change still being written and
--    then references the committed listing. Advisory locks, not row locks: invoice posting and
--    every other listing update that changes no guarded column never wait for a request. Guarded
--    columns change only in READ COMMITTED transactions (PostgREST's and the SQL Editor's), whose
--    checks see lines committed while they waited; other isolation levels are refused.
-- 4. get_supply_request_inventory_identities: an organization admin (not only the owner)
--    also gets archived inventory items, but only items a request line of that organization
--    references. Staff still get active items only; no other organization's items, and the
--    staff request flow still offers active items only.
--
-- No new column, no snapshot, no row written. Every existing request line, listing and
-- inventory item is unchanged (checked before COMMIT). Safe to run again.
-- Release: supabase/release/admin_order_prep/README.md.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.supply_request_items') IS NULL
     OR to_regclass('public.vendor_products') IS NULL
     OR to_regclass('public.catalog_vendor_products') IS NULL
     OR to_regprocedure('public.get_supply_request_inventory_identities(uuid, uuid[])') IS NULL THEN
    RAISE EXCEPTION 'Admin Order Prep guard: a required table or function is missing';
  END IF;
END
$preflight$;

-- What this migration must not change: every row of the tables it guards or reads.
DO $capture$
BEGIN
  PERFORM set_config('admin_order_prep.rows', (
    SELECT md5(concat_ws('|',
      (SELECT coalesce(md5(string_agg(t::text, E'\n' ORDER BY t.id)), '') FROM public.vendor_products t),
      (SELECT coalesce(md5(string_agg(t::text, E'\n' ORDER BY t.id)), '') FROM public.catalog_vendor_products t),
      (SELECT coalesce(md5(string_agg(t::text, E'\n' ORDER BY t.id)), '') FROM public.supply_request_items t),
      (SELECT coalesce(md5(string_agg(t::text, E'\n' ORDER BY t.id)), '') FROM public.inventory_items t)))
  ), true);
END
$capture$;

CREATE OR REPLACE FUNCTION public.tg_guard_requested_vendor_listing()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  _catalog_sku text;
BEGIN
  IF NEW.vendor_sku IS NOT DISTINCT FROM OLD.vendor_sku
     AND NEW.vendor_id IS NOT DISTINCT FROM OLD.vendor_id
     AND NEW.catalog_vendor_product_id IS NOT DISTINCT FROM OLD.catalog_vendor_product_id THEN
    RETURN NEW;
  END IF;
  -- The check below must see request lines committed while this update waited for their lock;
  -- an older REPEATABLE READ or SERIALIZABLE snapshot would not.
  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'Change a vendor listing''s SKU, vendor or catalog link in a READ COMMITTED transaction'
      USING ERRCODE = '55000';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('public.vendor_products'), hashtext(OLD.id::text));
  IF NOT EXISTS (
    SELECT 1 FROM public.supply_request_items line
    WHERE line.vendor_product_id = OLD.id AND line.organization_id = OLD.organization_id
  ) THEN
    RETURN NEW;
  END IF;
  IF NEW.vendor_sku IS DISTINCT FROM OLD.vendor_sku THEN
    RAISE EXCEPTION 'Vendor listing % is on a supply request; its SKU cannot change', OLD.id
      USING ERRCODE = '55000',
        HINT = 'Deactivate this listing and create a new one with the corrected SKU.';
  END IF;
  IF NEW.vendor_id IS DISTINCT FROM OLD.vendor_id THEN
    RAISE EXCEPTION 'Vendor listing % is on a supply request; its vendor cannot change', OLD.id
      USING ERRCODE = '55000',
        HINT = 'Deactivate this listing and create a new one for the other vendor.';
  END IF;
  -- Only adoption: no catalog link yet, and the global listing carries the same SKU.
  IF OLD.catalog_vendor_product_id IS NOT NULL OR NEW.catalog_vendor_product_id IS NULL THEN
    RAISE EXCEPTION 'Vendor listing % is on a supply request; its catalog link cannot change', OLD.id
      USING ERRCODE = '55000';
  END IF;
  SELECT vendor_sku INTO _catalog_sku
  FROM public.catalog_vendor_products WHERE id = NEW.catalog_vendor_product_id;
  IF _catalog_sku IS NULL OR lower(btrim(_catalog_sku)) <> lower(btrim(OLD.vendor_sku)) THEN
    RAISE EXCEPTION 'Vendor listing % is on a supply request; it can only link to a catalog listing with the same SKU', OLD.id
      USING ERRCODE = '55000';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.tg_guard_requested_catalog_listing()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
BEGIN
  IF NEW.vendor_sku IS NOT DISTINCT FROM OLD.vendor_sku
     AND NEW.normalized_vendor_sku IS NOT DISTINCT FROM OLD.normalized_vendor_sku
     AND NEW.catalog_vendor_id IS NOT DISTINCT FROM OLD.catalog_vendor_id
     AND NEW.catalog_product_id IS NOT DISTINCT FROM OLD.catalog_product_id
     AND (OLD.package_status <> 'verified' OR (
       NEW.package_status IS NOT DISTINCT FROM OLD.package_status
       AND NEW.package_quantity IS NOT DISTINCT FROM OLD.package_quantity
       AND NEW.package_unit IS NOT DISTINCT FROM OLD.package_unit
       AND NEW.package_description IS NOT DISTINCT FROM OLD.package_description)) THEN
    RETURN NEW;
  END IF;
  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'Change a catalog listing''s SKU, parents or verified package in a READ COMMITTED transaction'
      USING ERRCODE = '55000';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('public.catalog_vendor_products'), hashtext(OLD.id::text));
  IF NOT EXISTS (
       SELECT 1 FROM public.supply_request_items line
       WHERE line.catalog_vendor_product_id = OLD.id)
     AND NOT EXISTS (
       SELECT 1
       FROM public.vendor_products listing
       JOIN public.supply_request_items line
         ON line.vendor_product_id = listing.id AND line.organization_id = listing.organization_id
       WHERE listing.catalog_vendor_product_id = OLD.id) THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'Catalog listing % is on a supply request; its SKU, vendor, product and verified package cannot change', OLD.id
    USING ERRCODE = '55000',
      HINT = 'Add a new catalog listing instead of changing this one.';
END;
$function$;

CREATE OR REPLACE FUNCTION public.tg_lock_requested_listing()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
BEGIN
  IF NEW.vendor_product_id IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock_shared(hashtext('public.vendor_products'), hashtext(NEW.vendor_product_id::text));
    PERFORM pg_advisory_xact_lock_shared(hashtext('public.catalog_vendor_products'), hashtext(listing.catalog_vendor_product_id::text))
    FROM public.vendor_products listing
    WHERE listing.id = NEW.vendor_product_id AND listing.organization_id = NEW.organization_id
      AND listing.catalog_vendor_product_id IS NOT NULL;
  END IF;
  IF NEW.catalog_vendor_product_id IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock_shared(hashtext('public.catalog_vendor_products'), hashtext(NEW.catalog_vendor_product_id::text));
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.tg_guard_requested_vendor_listing() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.tg_guard_requested_catalog_listing() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.tg_lock_requested_listing() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS vendor_products_guard_requested_listing ON public.vendor_products;
CREATE TRIGGER vendor_products_guard_requested_listing
  BEFORE UPDATE OF vendor_sku, vendor_id, catalog_vendor_product_id ON public.vendor_products
  FOR EACH ROW EXECUTE FUNCTION public.tg_guard_requested_vendor_listing();

DROP TRIGGER IF EXISTS catalog_vendor_products_guard_requested_listing ON public.catalog_vendor_products;
CREATE TRIGGER catalog_vendor_products_guard_requested_listing
  BEFORE UPDATE ON public.catalog_vendor_products
  FOR EACH ROW EXECUTE FUNCTION public.tg_guard_requested_catalog_listing();

DROP TRIGGER IF EXISTS supply_request_items_lock_requested_listing ON public.supply_request_items;
CREATE TRIGGER supply_request_items_lock_requested_listing
  BEFORE INSERT OR UPDATE OF vendor_product_id, catalog_vendor_product_id, organization_id
  ON public.supply_request_items
  FOR EACH ROW EXECUTE FUNCTION public.tg_lock_requested_listing();

-- Same signature, result columns and grants as before. Only the archived-item rule widens:
-- owners keep every archived item of their organization; admins get an archived item only
-- when one of their organization's request lines references it.
CREATE OR REPLACE FUNCTION public.get_supply_request_inventory_identities(_organization_id uuid, _inventory_item_ids uuid[])
 RETURNS TABLE(id uuid, name text, unit text, manufacturer text, vendor_name text, sku text, active boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_member(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: organization membership required' USING ERRCODE = '42501';
  END IF;
  IF cardinality(_inventory_item_ids) > 500 THEN
    RAISE EXCEPTION 'Too many inventory items requested' USING ERRCODE = '22023';
  END IF;
  RETURN QUERY
  SELECT item.id, item.name, item.unit, item.manufacturer, item.vendor_name, item.sku, item.active
  FROM public.inventory_items item
  WHERE item.organization_id = _organization_id
    AND item.id = ANY (coalesce(_inventory_item_ids, '{}'))
    AND (
      item.active
      OR public.has_org_role(_organization_id, auth.uid(), ARRAY['owner']::public.org_role[])
      OR (
        public.is_org_admin(_organization_id, auth.uid())
        AND EXISTS (
          SELECT 1 FROM public.supply_request_items line
          WHERE line.organization_id = _organization_id AND line.inventory_item_id = item.id
        )
      )
    )
  ORDER BY item.id;
END;
$function$;

DO $postcheck$
BEGIN
  IF (SELECT count(*) FROM pg_trigger
      WHERE NOT tgisinternal AND tgenabled = 'O'
        AND (tgrelid, tgname, tgfoid) IN (
          ('public.vendor_products'::regclass, 'vendor_products_guard_requested_listing',
           'public.tg_guard_requested_vendor_listing()'::regprocedure),
          ('public.catalog_vendor_products'::regclass, 'catalog_vendor_products_guard_requested_listing',
           'public.tg_guard_requested_catalog_listing()'::regprocedure),
          ('public.supply_request_items'::regclass, 'supply_request_items_lock_requested_listing',
           'public.tg_lock_requested_listing()'::regprocedure))) <> 3 THEN
    RAISE EXCEPTION 'Admin Order Prep guard: a trigger is missing or disabled';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    WHERE p.oid IN ('public.tg_guard_requested_vendor_listing()'::regprocedure,
                    'public.tg_guard_requested_catalog_listing()'::regprocedure,
                    'public.tg_lock_requested_listing()'::regprocedure)
      AND a.grantee IN (0, 'anon'::regrole, 'authenticated'::regrole)) THEN
    RAISE EXCEPTION 'Admin Order Prep guard: a client role can execute a trigger function';
  END IF;
  IF (SELECT md5(concat_ws('|',
        (SELECT coalesce(md5(string_agg(t::text, E'\n' ORDER BY t.id)), '') FROM public.vendor_products t),
        (SELECT coalesce(md5(string_agg(t::text, E'\n' ORDER BY t.id)), '') FROM public.catalog_vendor_products t),
        (SELECT coalesce(md5(string_agg(t::text, E'\n' ORDER BY t.id)), '') FROM public.supply_request_items t),
        (SELECT coalesce(md5(string_agg(t::text, E'\n' ORDER BY t.id)), '') FROM public.inventory_items t))))
     IS DISTINCT FROM current_setting('admin_order_prep.rows') THEN
    RAISE EXCEPTION 'Admin Order Prep guard: a row changed';
  END IF;
END
$postcheck$;

COMMIT;
