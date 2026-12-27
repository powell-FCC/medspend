-- Phase 7G.1 rollback-only verification of stock reconciliation between places (spec §19, R-1 to
-- R-5): rule M, unsettled losses, stated numbers, extra stock matched to missing stock, and the
-- choice between "the same stock" and "new stock".
-- Run against a disposable database after every migration through
-- 20261214120000_phase7g1_staff_locations.sql. Everything is rolled back.
--
-- Every scenario has its own item and places A, B, C. pg_temp.at() gives 'A/B/C/Unassigned/total'
-- and, each time, rebuilds every balance and the total from the ledger.

BEGIN;

CREATE FUNCTION pg_temp.assert(_condition boolean, _message text)
RETURNS void LANGUAGE plpgsql AS $$ BEGIN IF _condition IS NOT TRUE THEN RAISE EXCEPTION 'Check failed: %', _message; END IF; END $$;
CREATE FUNCTION pg_temp.u(_n integer)
RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('71e20000-0000-4000-8000-' || lpad(_n::text, 12, '0'))::uuid $$;
CREATE FUNCTION pg_temp.as_user(_n integer)
RETURNS void LANGUAGE sql AS $$ SELECT pg_catalog.set_config('request.jwt.claim.sub', pg_temp.u(_n)::text, true) $$;
CREATE TEMP TABLE kept (name text PRIMARY KEY, id uuid, value jsonb) ON COMMIT DROP;
GRANT ALL ON kept TO authenticated;
CREATE FUNCTION pg_temp.id(_name text) RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM kept WHERE name = _name $$;
CREATE FUNCTION pg_temp.val(_name text) RETURNS jsonb LANGUAGE sql AS $$ SELECT value FROM kept WHERE name = _name $$;
CREATE FUNCTION pg_temp.keep(_name text, _id uuid, _value jsonb DEFAULT NULL) RETURNS void LANGUAGE sql AS $$
  INSERT INTO kept VALUES (_name, _id, _value) ON CONFLICT (name) DO UPDATE SET id = EXCLUDED.id, value = EXCLUDED.value $$;

-- 101: owner 1, admins 2 and 4, staff 3 and 5. 102: owner 6. 103: owner 7 is the only administrator, staff 8.
INSERT INTO auth.users (id, email) SELECT pg_temp.u(n), 'phase7g1-r' || n || '@example.test' FROM generate_series(1, 8) n;
INSERT INTO public.organizations (id, name, created_by) VALUES
  (pg_temp.u(101), 'Phase 7G.1 Reconcile A', pg_temp.u(1)), (pg_temp.u(102), 'Phase 7G.1 Reconcile B', pg_temp.u(6)),
  (pg_temp.u(103), 'Phase 7G.1 Reconcile C', pg_temp.u(7));
INSERT INTO public.organization_memberships (organization_id, user_id, role, active) VALUES
  (pg_temp.u(101), pg_temp.u(1), 'owner', true), (pg_temp.u(101), pg_temp.u(2), 'admin', true), (pg_temp.u(101), pg_temp.u(3), 'staff', true),
  (pg_temp.u(101), pg_temp.u(4), 'admin', true), (pg_temp.u(101), pg_temp.u(5), 'staff', true), (pg_temp.u(102), pg_temp.u(6), 'owner', true),
  (pg_temp.u(103), pg_temp.u(7), 'owner', true), (pg_temp.u(103), pg_temp.u(8), 'staff', true)
ON CONFLICT (organization_id, user_id) DO UPDATE SET role = EXCLUDED.role, active = true;
SELECT public.ensure_inventory_unassigned_location(pg_temp.u(n)) FROM generate_series(101, 103) n;

CREATE FUNCTION pg_temp.unassigned(_org integer) RETURNS uuid LANGUAGE sql SECURITY DEFINER AS $$
  SELECT id FROM public.inventory_locations WHERE organization_id = pg_temp.u(_org) AND kind = 'unassigned' $$;
CREATE FUNCTION pg_temp.place(_code text, _place text) RETURNS uuid LANGUAGE sql AS $$ SELECT pg_temp.id(_code || ' ' || _place) $$;
CREATE FUNCTION pg_temp.org(_code text) RETURNS integer LANGUAGE sql AS $$ SELECT (pg_temp.val(_code)->>'org')::integer $$;
CREATE FUNCTION pg_temp.admin(_org integer) RETURNS integer LANGUAGE sql AS $$ SELECT CASE _org WHEN 101 THEN 1 WHEN 102 THEN 6 ELSE 7 END $$;
CREATE FUNCTION pg_temp.staff(_org integer) RETURNS integer LANGUAGE sql AS $$ SELECT CASE _org WHEN 101 THEN 3 WHEN 102 THEN 6 ELSE 8 END $$;
CREATE FUNCTION pg_temp.qty(_code text, _location uuid) RETURNS numeric LANGUAGE sql SECURITY DEFINER AS $$
  SELECT coalesce((SELECT quantity FROM public.inventory_location_balances WHERE inventory_item_id = pg_temp.id(_code) AND inventory_location_id = _location), 0) $$;

-- Balances, after proving them: total = sum of balances = opening stock + ledger, and every balance
-- = its opening stock + its adjustments + its transfers in - out.
CREATE FUNCTION pg_temp.at(_code text) RETURNS text LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE _item uuid := pg_temp.id(_code); _un uuid := pg_temp.unassigned(pg_temp.org(_code)); _opening numeric := (pg_temp.val(_code)->>'opening')::numeric;
BEGIN
  PERFORM pg_temp.assert((SELECT item.quantity = (SELECT sum(quantity) FROM public.inventory_location_balances WHERE inventory_item_id = _item)
      AND item.quantity = _opening + coalesce((SELECT sum(adjustment_amount) FROM public.inventory_adjustments WHERE inventory_item_id = _item), 0)
    FROM public.inventory_items item WHERE item.id = _item), _code || ': the total matches balances and ledger');
  PERFORM pg_temp.assert(NOT EXISTS (SELECT 1 FROM public.inventory_location_balances balance WHERE balance.inventory_item_id = _item
      AND (balance.quantity < 0 OR balance.quantity <> CASE WHEN balance.inventory_location_id = _un THEN _opening ELSE 0 END
        + coalesce((SELECT sum(adjustment_amount) FROM public.inventory_adjustments a WHERE a.inventory_item_id = _item AND a.inventory_location_id = balance.inventory_location_id), 0)
        + coalesce((SELECT sum(quantity) FROM public.inventory_transfers t WHERE t.inventory_item_id = _item AND t.to_inventory_location_id = balance.inventory_location_id), 0)
        - coalesce((SELECT sum(quantity) FROM public.inventory_transfers t WHERE t.inventory_item_id = _item AND t.from_inventory_location_id = balance.inventory_location_id), 0))),
    _code || ': every balance is rebuilt from the ledger');
  RETURN concat_ws('/', trim_scale(pg_temp.qty(_code, pg_temp.place(_code, 'A'))), trim_scale(pg_temp.qty(_code, pg_temp.place(_code, 'B'))),
    trim_scale(pg_temp.qty(_code, pg_temp.place(_code, 'C'))), trim_scale(pg_temp.qty(_code, _un)), trim_scale((SELECT quantity FROM public.inventory_items WHERE id = _item)));
END $$;
CREATE FUNCTION pg_temp.is(_code text, _expected text, _message text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_temp.assert(pg_temp.at(_code) = _expected, format('%s: %s: expected %s, got %s', _code, _message, _expected, pg_temp.at(_code))); END $$;
-- Everything a refused call must leave alone.
CREATE FUNCTION pg_temp.world() RETURNS text LANGUAGE sql SECURITY DEFINER AS $$
  SELECT md5(concat_ws('|',
    (SELECT string_agg(t::text, ',' ORDER BY id) FROM public.inventory_items t), (SELECT string_agg(t::text, ',' ORDER BY id) FROM public.inventory_adjustments t),
    (SELECT string_agg(t::text, ',' ORDER BY id) FROM public.inventory_transfers t), (SELECT string_agg(t::text, ',' ORDER BY inventory_item_id, inventory_location_id) FROM public.inventory_location_balances t),
    (SELECT string_agg(t::text, ',' ORDER BY id) FROM public.inventory_count_line_evaluations t), (SELECT string_agg(t::text, ',' ORDER BY id) FROM public.inventory_count_line_decisions t),
    (SELECT string_agg(t::text, ',' ORDER BY id) FROM public.inventory_count_sessions t), (SELECT string_agg(t::text, ',' ORDER BY id) FROM public.inventory_count_relocations t))) $$;
CREATE FUNCTION pg_temp.refused(_statement text, _expected text, _state text DEFAULT '55000') RETURNS void LANGUAGE plpgsql AS $$
DECLARE _before text := pg_temp.world();
BEGIN
  BEGIN
    EXECUTE _statement;
  EXCEPTION WHEN OTHERS THEN
    IF position(_expected IN SQLERRM) = 0 OR SQLSTATE <> _state THEN
      RAISE EXCEPTION 'Expected % "%", got % "%": %', _state, _expected, SQLSTATE, SQLERRM, _statement;
    END IF;
    PERFORM pg_temp.assert(pg_temp.world() = _before, 'a refusal writes nothing: ' || _statement);
    RETURN;
  END;
  RAISE EXCEPTION 'Unexpectedly succeeded; expected "%": %', _expected, _statement;
END $$;

-- Count one item at a place. _counted NULL saves the number the form starts at without stating it.
CREATE FUNCTION pg_temp.count(_user integer, _code text, _place text, _counted numeric, _name text DEFAULT NULL, _old_app boolean DEFAULT false)
RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE _line uuid; _key text := 'count:' || _code || _place || gen_random_uuid(); _org uuid := pg_temp.u(pg_temp.org(_code));
BEGIN
  PERFORM pg_temp.as_user(_user);
  PERFORM public.submit_inventory_count(_org, pg_temp.place(_code, _place), (
    SELECT jsonb_agg(jsonb_build_object('inventoryItemId', i->>'inventoryItemId', 'observedVersion', (i->>'version')::bigint,
      'countedQuantity', coalesce(_counted::text, i->>'quantity'))
      || CASE WHEN _old_app THEN '{}'::jsonb ELSE jsonb_build_object('observedUnassignedLeftAt', i->'unassignedLeftAt') END
      || CASE WHEN _counted IS NULL OR _old_app THEN '{}'::jsonb ELSE '{"quantityConfirmed": true}' END)
    FROM jsonb_array_elements(public.get_inventory_count_location(_org, pg_temp.place(_code, _place))->'items') i), _key, '{}'::jsonb);
  _line := pg_temp.counted_line(_key);
  PERFORM pg_temp.keep(coalesce(_name, _code || ':' || _place), _line);
  RETURN _line;
END $$;
CREATE FUNCTION pg_temp.counted_line(_key text) RETURNS uuid LANGUAGE sql SECURITY DEFINER AS $$
  SELECT line.id FROM public.inventory_count_lines line JOIN public.inventory_count_sessions session ON session.id = line.count_session_id
  WHERE session.idempotency_key = _key $$;
CREATE FUNCTION pg_temp.ev(_line uuid) RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT to_jsonb(e) FROM public.inventory_count_line_evaluations e WHERE count_line_id = _line $$;
CREATE FUNCTION pg_temp.dec(_line uuid) RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT to_jsonb(d) FROM public.inventory_count_line_decisions d WHERE count_line_id = _line $$;
CREATE FUNCTION pg_temp.links(_key text) RETURNS text LANGUAGE sql SECURITY DEFINER AS $$
  SELECT string_agg(trim_scale(quantity)::text, ',' ORDER BY quantity DESC) FROM public.inventory_count_relocations WHERE request_key = 'relocated:' || _key $$;
CREATE FUNCTION pg_temp.needs(_code text, _place text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_temp.as_user(pg_temp.staff(pg_temp.org(_code)));
  RETURN (public.get_inventory_count_location(pg_temp.u(pg_temp.org(_code)), pg_temp.place(_code, _place))->'items'->0->>'needsEntry')::boolean; END $$;
CREATE FUNCTION pg_temp.checks(_line uuid, _org integer DEFAULT 101) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_temp.as_user(pg_temp.admin(_org)); RETURN (SELECT r FROM public.list_inventory_count_gain_checks(pg_temp.u(_org), ARRAY[_line]) r); END $$;
CREATE FUNCTION pg_temp.move(_code text, _from text, _to text, _quantity numeric) RETURNS void LANGUAGE plpgsql AS $$
DECLARE _org integer := pg_temp.org(_code);
BEGIN PERFORM pg_temp.as_user(pg_temp.admin(_org));
  PERFORM public.move_inventory_stock(pg_temp.u(_org), pg_temp.id(_code), CASE _from WHEN 'U' THEN pg_temp.unassigned(_org) ELSE pg_temp.place(_code, _from) END,
    CASE _to WHEN 'U' THEN pg_temp.unassigned(_org) ELSE pg_temp.place(_code, _to) END, _quantity, gen_random_uuid()::text); END $$;
CREATE FUNCTION pg_temp.put_away(_code text, _to text, _quantity numeric) RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_temp.as_user(pg_temp.staff(pg_temp.org(_code)));
  PERFORM public.put_away_inventory_stock(pg_temp.u(pg_temp.org(_code)), pg_temp.id(_code), pg_temp.place(_code, _to), _quantity, gen_random_uuid()::text); END $$;
-- A correction carries the start of its transaction, and here everything is one transaction.
CREATE FUNCTION pg_temp.stamp(_item uuid) RETURNS void LANGUAGE sql SECURITY DEFINER AS $$
  UPDATE public.inventory_adjustments SET created_at = clock_timestamp() WHERE inventory_item_id = _item AND source_type IS DISTINCT FROM 'physical_count' AND created_at = now() $$;
CREATE FUNCTION pg_temp.list_at(_code text, _place text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_temp.as_user(pg_temp.staff(pg_temp.org(_code)));
  PERFORM public.assign_inventory_location_items(pg_temp.u(pg_temp.org(_code)), pg_temp.place(_code, _place), ARRAY[pg_temp.id(_code)]); END $$;
CREATE FUNCTION pg_temp.correct(_code text, _place text, _delta numeric) RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_temp.as_user(pg_temp.admin(pg_temp.org(_code)));
  PERFORM public.adjust_inventory_location_quantity(pg_temp.u(pg_temp.org(_code)), pg_temp.id(_code),
    CASE _place WHEN 'U' THEN pg_temp.unassigned(pg_temp.org(_code)) ELSE pg_temp.place(_code, _place) END, _delta, 'Correction');
  PERFORM pg_temp.stamp(pg_temp.id(_code)); END $$;
CREATE FUNCTION pg_temp.versions(_lines uuid[]) RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT coalesce(jsonb_object_agg(line.id, balance.version), '{}') FROM public.inventory_count_lines line
  JOIN public.inventory_location_balances balance ON balance.inventory_item_id = line.inventory_item_id AND balance.inventory_location_id = line.inventory_location_id
  WHERE line.id = ANY (_lines) $$;
CREATE FUNCTION pg_temp.approve(_user integer, _lines uuid[], _key text DEFAULT gen_random_uuid()::text, _org integer DEFAULT 101, _exceptional boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_temp.as_user(_user);
  RETURN public.decide_inventory_count_lines(pg_temp.u(_org), _lines, 'approve', CASE WHEN _exceptional THEN 'Only administrator here' END, _exceptional, _key, pg_temp.versions(_lines)); END $$;
CREATE FUNCTION pg_temp.reject(_user integer, _lines uuid[], _org integer DEFAULT 101)
RETURNS jsonb LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_temp.as_user(_user);
  RETURN public.decide_inventory_count_lines(pg_temp.u(_org), _lines, 'reject', 'Please count again', false, gen_random_uuid()::text, NULL); END $$;
CREATE FUNCTION pg_temp.new_stock(_user integer, _lines uuid[], _reason text DEFAULT 'Bought locally, receipt kept', _org integer DEFAULT 101, _exceptional boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_temp.as_user(_user);
  RETURN public.approve_inventory_count_lines_as_additional(pg_temp.u(_org), _lines, _reason, _exceptional, gen_random_uuid()::text, pg_temp.versions(_lines)); END $$;
CREATE FUNCTION pg_temp.settle(_user integer, _gains uuid[], _losses uuid[], _key text DEFAULT gen_random_uuid()::text,
  _versions jsonb DEFAULT NULL, _org integer DEFAULT 101, _exceptional boolean DEFAULT false, _reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_temp.as_user(_user);
  RETURN public.reconcile_inventory_count_lines(pg_temp.u(_org), _gains, _losses, _reason, _exceptional, _key, coalesce(_versions, pg_temp.versions(_gains || _losses))); END $$;
CREATE FUNCTION pg_temp.codes(_line uuid) RETURNS text LANGUAGE sql AS $$
  SELECT (pg_temp.ev(_line)->>'outcome') || ' ' || coalesce((SELECT string_agg(value, ',') FROM jsonb_array_elements_text(pg_temp.ev(_line)->'rule_codes')), '') $$;

-- New item <code> with stock at A, B, C and Unassigned. Settled: A and B have been counted since.
CREATE FUNCTION pg_temp.setup(_code text, _a numeric, _b numeric, _unassigned numeric DEFAULT 0, _org integer DEFAULT 101, _settled boolean DEFAULT true)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE _item uuid := gen_random_uuid(); _place text;
BEGIN
  PERFORM pg_temp.keep(_code, _item, jsonb_build_object('org', _org, 'opening', _a + _b + _unassigned));
  INSERT INTO public.inventory_items (id, organization_id, name, unit, quantity, active) VALUES (_item, pg_temp.u(_org), _code, 'each', _a + _b + _unassigned, true);
  FOREACH _place IN ARRAY ARRAY['A', 'B', 'C'] LOOP
    PERFORM pg_temp.keep(_code || ' ' || _place, gen_random_uuid());
    INSERT INTO public.inventory_locations (id, organization_id, name, kind, active) VALUES (pg_temp.place(_code, _place), pg_temp.u(_org), _code || ' ' || _place, 'storage', true);
  END LOOP;
  IF _a > 0 THEN PERFORM pg_temp.move(_code, 'U', 'A', _a); END IF;
  IF _b > 0 THEN PERFORM pg_temp.move(_code, 'U', 'B', _b); END IF;
  IF _settled AND _a > 0 THEN PERFORM pg_temp.count(pg_temp.staff(_org), _code, 'A', _a); END IF;
  IF _settled AND _b > 0 THEN PERFORM pg_temp.count(pg_temp.staff(_org), _code, 'B', _b); END IF;
END $$;
-- A real posted invoice, delivered to Unassigned.
CREATE FUNCTION pg_temp.receive(_code text, _name text, _quantity numeric) RETURNS void LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE _product uuid; _source uuid := gen_random_uuid(); _invoice uuid := gen_random_uuid(); _vendor uuid;
BEGIN
  SELECT product_id INTO _product FROM public.inventory_items WHERE id = pg_temp.id(_code);
  IF _product IS NULL THEN
    INSERT INTO public.products (organization_id, name, normalized_name, unit_of_measure, approved, active, staff_requestable)
      VALUES (pg_temp.u(101), _code, lower(_code), 'each', true, true, true) RETURNING id INTO _product;
    UPDATE public.inventory_items SET product_id = _product WHERE id = pg_temp.id(_code);
  END IF;
  SELECT id INTO _vendor FROM public.vendors WHERE organization_id = pg_temp.u(101);
  IF _vendor IS NULL THEN
    INSERT INTO public.vendors (organization_id, name, normalized_name, active) VALUES (pg_temp.u(101), 'Vendor', 'vendor', true) RETURNING id INTO _vendor;
  END IF;
  PERFORM pg_temp.keep(_name, _source);
  INSERT INTO public.vendor_invoices (id, organization_id, uploaded_by, storage_path, original_filename, file_size, mime_type)
    VALUES (_source, pg_temp.u(101), pg_temp.u(1), pg_temp.u(101) || '/' || _source || '.pdf', _source || '.pdf', 1, 'application/pdf');
  INSERT INTO public.invoices (id, organization_id, source_file_id, vendor_id, vendor_name, invoice_number, processing_status, invoice_date)
    VALUES (_invoice, pg_temp.u(101), _source, _vendor, 'Vendor', _source::text, 'review_required', '2026-12-01');
  INSERT INTO public.invoice_items (invoice_id, organization_id, line_number, sku, description, quantity, unit_of_measure, unit_price, total_price, product_id)
    VALUES (_invoice, pg_temp.u(101), 1, _code, _code, _quantity, 'each', 1, _quantity, _product);
  PERFORM pg_temp.as_user(1); PERFORM public.post_reviewed_invoice(pg_temp.u(101), _source); PERFORM pg_temp.stamp(pg_temp.id(_code));
END $$;
SET LOCAL ROLE authenticated;

-- ---------------------------------------------------------------------------------------
-- 1. A gains 10, B loses 10, both waiting. 15 exist.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.setup('PAIR', 5, 10);
SELECT pg_temp.count(3, 'PAIR', 'A', 15); SELECT pg_temp.count(3, 'PAIR', 'B', 0);
SELECT pg_temp.is('PAIR', '5/10/0/0/15', 'both wait');
-- One side alone: neither a plain approval nor "new stock".
SELECT pg_temp.refused($$SELECT pg_temp.approve(2, ARRAY[pg_temp.id('PAIR:A')])$$, 'PAIR was counted short at PAIR B, and that is not settled');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('PAIR:A')])$$, 'Settle both together, or count PAIR B again first');
-- A plain batch does not say that they are the same stock.
SELECT pg_temp.refused($$SELECT pg_temp.approve(2, ARRAY[pg_temp.id('PAIR:A'), pg_temp.id('PAIR:B')])$$, 'PAIR is also recorded at PAIR B. Say whether');
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('PAIR:A')) @> jsonb_build_object('recountPlaces', NULL,
  'openLosses', jsonb_build_array(jsonb_build_object('path', 'PAIR B', 'state', 'waiting', 'missing', '10', 'countLineId', pg_temp.id('PAIR:B'))),
  'matchableLosses', jsonb_build_array(jsonb_build_object('countLineId', pg_temp.id('PAIR:B'), 'missing', '10', 'applied', false))), 'the review screen shows both sides');
SELECT pg_temp.keep('pair', NULL, pg_temp.settle(2, ARRAY[pg_temp.id('PAIR:A')], ARRAY[pg_temp.id('PAIR:B')], 'pair', _reason => 'Same box, moved'));
SELECT pg_temp.is('PAIR', '15/0/0/0/15', 'settled together');
SELECT pg_temp.assert(pg_temp.links('pair') = '10' AND pg_temp.dec(pg_temp.id('PAIR:A')) @> '{"decision": "approved", "applied_delta": 10, "additional_stock_acknowledged": false, "reason": "Same box, moved"}'
  AND pg_temp.dec(pg_temp.id('PAIR:B')) @> '{"decision": "approved", "applied_delta": -10}'
  AND pg_temp.dec(pg_temp.id('PAIR:A'))->>'decided_by' = pg_temp.u(2)::text, 'both decisions, the reviewer and the link are kept');
-- The loss was applied first, so the total never passed 15.
SELECT pg_temp.assert(pg_temp.val('pair')->'lines'->0->>'countLineId' = pg_temp.id('PAIR:B')::text, 'the loss goes first');
-- The same request again writes nothing; the same key for something else is refused.
SELECT pg_temp.keep('world', NULL, to_jsonb(pg_temp.world()));
SELECT pg_temp.assert(pg_temp.settle(2, ARRAY[pg_temp.id('PAIR:A')], ARRAY[pg_temp.id('PAIR:B')], 'pair', _reason => 'Same box, moved')->>'replayed' = 'true'
  AND to_jsonb(pg_temp.world()) = pg_temp.val('world'), 'a retry replays');
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('PAIR:A')], ARRAY[pg_temp.id('PAIR:B')], 'pair', _reason => 'Another reason')$$, 'already used for a different decision', '23505');
-- Administrators read the match; Staff and other organizations do not.
SELECT pg_temp.as_user(4);
SELECT pg_temp.assert((SELECT count(*) = 1 AND bool_and(r @> '{"fromPath": "PAIR B", "toPath": "PAIR A", "quantity": "10", "reason": "Same box, moved"}')
  FROM public.list_inventory_count_relocations(pg_temp.u(101)) r), 'the match is listed');
SELECT pg_temp.as_user(3);
SELECT pg_temp.refused($$SELECT public.list_inventory_count_relocations(pg_temp.u(101))$$, 'Forbidden', '42501');

-- ---------------------------------------------------------------------------------------
-- 2. A is counted first; nobody has counted B yet.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.setup('FIRST', 5, 10); SELECT pg_temp.count(3, 'FIRST', 'A', 15);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.id('FIRST:A')) = 'held G,CG', 'stock at B is no evidence by itself');
SELECT pg_temp.refused($$SELECT pg_temp.approve(2, ARRAY[pg_temp.id('FIRST:A')])$$, 'FIRST is also recorded at FIRST B. Say whether this is the same stock or new stock');
-- Not known: it simply keeps waiting.
SELECT pg_temp.is('FIRST', '5/10/0/0/15', 'unknown origin stays waiting');
SELECT pg_temp.assert(pg_temp.dec(pg_temp.id('FIRST:A')) IS NULL AND pg_temp.checks(pg_temp.id('FIRST:A'))->'recordedElsewhere'
  = jsonb_build_array(jsonb_build_object('locationId', pg_temp.place('FIRST', 'B'), 'path', 'FIRST B', 'quantity', '10', 'recentlyMissing', '0')), 'and the screen says where else it is recorded');
SELECT pg_temp.count(3, 'FIRST', 'B', 0); SELECT pg_temp.settle(4, ARRAY[pg_temp.id('FIRST:A')], ARRAY[pg_temp.id('FIRST:B')]);
SELECT pg_temp.is('FIRST', '15/0/0/0/15', 'B counted later, then settled');

-- ---------------------------------------------------------------------------------------
-- 3. Genuinely new stock: allowed, with a reason, the places and the reviewer on record.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.setup('NEW', 5, 10); SELECT pg_temp.count(3, 'NEW', 'A', 9);
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('NEW:A')], 'new')$$, 'Explain in 10 to 500 characters', '22023');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(5, ARRAY[pg_temp.id('NEW:A')])$$, 'Forbidden', '42501');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(6, ARRAY[pg_temp.id('NEW:A')])$$, 'Forbidden', '42501');
SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('NEW:A')]);
SELECT pg_temp.is('NEW', '9/10/0/0/19', 'new stock raises the total');
SELECT pg_temp.assert(pg_temp.dec(pg_temp.id('NEW:A')) @> jsonb_build_object('additional_stock_acknowledged', true, 'applied_delta', 4, 'decided_by', pg_temp.u(2),
  'recorded_elsewhere', jsonb_build_array(jsonb_build_object('path', 'NEW B', 'quantity', '10'))), 'classification, quantity, places and reviewer are kept');
-- Nobody approves their own count as new stock.
SELECT pg_temp.setup('OWN', 5, 10); SELECT pg_temp.count(2, 'OWN', 'A', 9);
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('OWN:A')])$$, 'Another administrator must approve your own count', '42501');
-- Recorded nowhere else: a plain approval, as before.
SELECT pg_temp.setup('ALONE', 5, 0); SELECT pg_temp.count(3, 'ALONE', 'A', 9); SELECT pg_temp.approve(2, ARRAY[pg_temp.id('ALONE:A')]);
SELECT pg_temp.is('ALONE', '9/0/0/0/9', 'no other place: a plain approval');

-- ---------------------------------------------------------------------------------------
-- 4. Small gains. Held with evidence of the item missing or unchecked elsewhere, applied without.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.setup('SMALL', 5, 10);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'SMALL', 'A', 7)) = 'auto_applied ', 'stock at B alone never holds a small gain');
SELECT pg_temp.is('SMALL', '7/10/0/0/17', 'applied');
SELECT pg_temp.setup('M1', 5, 10); SELECT pg_temp.count(3, 'M1', 'B', 5);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'M1', 'A', 6)) = 'held M', '+1 while B has a waiting loss');
SELECT pg_temp.is('M1', '5/10/0/0/15', 'held');
SELECT pg_temp.settle(2, ARRAY[pg_temp.id('M1:A')], ARRAY[pg_temp.id('M1:B')], 'm1');
SELECT pg_temp.is('M1', '6/5/0/0/11', '1 moved, 4 really missing'); SELECT pg_temp.assert(pg_temp.links('m1') = '1', 'only 1 is matched');
SELECT pg_temp.setup('M2', 5, 10); SELECT pg_temp.count(3, 'M2', 'B', 5); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('M2:B')]);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'M2', 'A', 7)) = 'held M', '+2 while B''s loss was sent back');
-- 10 were put away on B on paper; 2 of them are really on A.
SELECT pg_temp.setup('M3', 5, 0, 10); SELECT pg_temp.put_away('M3', 'B', 10);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'M3', 'A', 7)) = 'held M', '+2 while B has an unchecked delivery');
SELECT pg_temp.assert(pg_temp.needs('M3', 'B'), 'B is asked to state its number');
-- Staff finish this without an administrator: count B, then A again.
SELECT pg_temp.count(3, 'M3', 'B', 8); SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'M3', 'A', 7)) = 'auto_applied ', 'B is settled, so A applies');
SELECT pg_temp.is('M3', '7/8/0/0/15', '15 exist');
-- Or an administrator matches the waiting gain to B's small loss, which was applied at once.
SELECT pg_temp.setup('M4', 5, 0, 10); SELECT pg_temp.put_away('M4', 'B', 10); SELECT pg_temp.count(3, 'M4', 'A', 7); SELECT pg_temp.count(3, 'M4', 'B', 8);
SELECT pg_temp.is('M4', '5/8/0/0/13', 'B''s loss of 2 applied');
SELECT pg_temp.settle(2, ARRAY[pg_temp.id('M4:A')], ARRAY[pg_temp.id('M4:B')]); SELECT pg_temp.is('M4', '7/8/0/0/15', 'matched to an applied loss');
-- Another item, or stock moving between two other places that were checked, holds nothing.
SELECT pg_temp.setup('M5', 5, 10); SELECT pg_temp.move('M5', 'B', 'C', 4);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'M5', 'A', 6)) = 'auto_applied ', 'an unrelated move from B to C holds nothing at A');
SELECT pg_temp.is('M5', '6/6/4/0/16', 'applied');
-- A loss is never held by rule M: it cannot raise the total.
SELECT pg_temp.setup('M6', 10, 10); SELECT pg_temp.count(3, 'M6', 'B', 5);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'M6', 'A', 9)) = 'auto_applied ', 'a small loss at A applies while B has one waiting');
-- The cumulative rule is unchanged.
SELECT pg_temp.setup('CUM', 5, 0); SELECT pg_temp.count(3, 'CUM', 'A', 6); SELECT pg_temp.count(3, 'CUM', 'A', 7);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'CUM', 'A', 8)) = 'held CG', 'three small gains still add up');

-- ---------------------------------------------------------------------------------------
-- 5. A rejected loss is not settled, and saving B unchanged does not settle it either.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.setup('REJ', 5, 10); SELECT pg_temp.count(3, 'REJ', 'A', 15); SELECT pg_temp.count(3, 'REJ', 'B', 0); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('REJ:B')]);
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('REJ:A'))->'openLosses'->0->>'state' = 'recount' AND pg_temp.checks(pg_temp.id('REJ:A'))->'matchableLosses' = '[]', 'only a recount of B can tell');
SELECT pg_temp.refused($$SELECT pg_temp.approve(2, ARRAY[pg_temp.id('REJ:A')])$$, 'counted short at REJ B');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('REJ:A')])$$, 'counted short at REJ B');
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('REJ:A')], ARRAY[pg_temp.id('REJ:B')])$$, 'it was rejected, replaced or already matched');
SELECT pg_temp.assert(pg_temp.needs('REJ', 'B') AND pg_temp.needs('REJ', 'A'), 'both places are asked to state their number');
SELECT pg_temp.keep('rej-old', NULL, pg_temp.ev(pg_temp.id('REJ:B')));
SELECT pg_temp.count(3, 'REJ', 'B', NULL, 'REJ:B2');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.id('REJ:B2')) @> '{"quantity_confirmed": false, "delta": 0, "outcome": "auto_applied"}' AND pg_temp.needs('REJ', 'B'), 'not stated, and still asked');
SELECT pg_temp.count(5, 'REJ', 'B', NULL, 'REJ:B3', true);
SELECT pg_temp.assert((pg_temp.ev(pg_temp.id('REJ:B3'))->>'quantity_confirmed')::boolean IS FALSE, 'an app from before this phase cannot state it');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('REJ:A')])$$, 'counted short at REJ B');
SELECT pg_temp.count(5, 'REJ', 'B', 10, 'REJ:B4');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.id('REJ:B4')) @> '{"quantity_confirmed": true, "delta": 0}' AND NOT pg_temp.needs('REJ', 'B')
  AND pg_temp.ev(pg_temp.id('REJ:B')) = pg_temp.val('rej-old'), 'stated: settled, and the earlier count is untouched');
SELECT pg_temp.refused($$SELECT pg_temp.approve(2, ARRAY[pg_temp.id('REJ:A')])$$, 'also recorded at REJ B');
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('REJ:A'))->'recordedElsewhere' @> '[{"path": "REJ B", "quantity": "10", "shortCount": {"counted": "0"}}]', 'whoever decides sees that B was counted at 0 before');
SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('REJ:A')]); SELECT pg_temp.is('REJ', '15/10/0/0/25', 'B has its 10, so these are new');
SELECT pg_temp.assert(pg_temp.dec(pg_temp.id('REJ:A'))->'recorded_elsewhere' @> '[{"path": "REJ B", "shortCount": {"counted": "0"}}]', 'and the decision keeps it');
-- A waiting loss replaced by an unchanged save stays unsettled.
SELECT pg_temp.setup('REP', 5, 10); SELECT pg_temp.count(3, 'REP', 'B', 0); SELECT pg_temp.count(3, 'REP', 'B', NULL, 'REP:B2'); SELECT pg_temp.count(3, 'REP', 'A', 15);
SELECT pg_temp.assert(pg_temp.dec(pg_temp.id('REP:B'))->>'decision' = 'superseded', 'REP: replaced');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('REP:A')])$$, 'counted short at REP B');
SELECT pg_temp.count(3, 'REP', 'B', 0, 'REP:B3'); SELECT pg_temp.settle(2, ARRAY[pg_temp.id('REP:A')], ARRAY[pg_temp.id('REP:B3')]);
SELECT pg_temp.is('REP', '15/0/0/0/15', 'counted again, settled');
-- Counted higher than the rejected loss, but still short: that later loss was applied, so it is settled.
SELECT pg_temp.setup('PART', 5, 10); SELECT pg_temp.count(3, 'PART', 'B', 0); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('PART:B')]); SELECT pg_temp.count(3, 'PART', 'B', 9, 'PART:B2');
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'PART', 'A', 6)) = 'auto_applied ', 'PART: settled by a stated count'); SELECT pg_temp.is('PART', '6/9/0/0/15', '1 moved');
-- A higher count at B that is refused itself settles nothing either.
SELECT pg_temp.setup('HIGH', 5, 10); SELECT pg_temp.count(3, 'HIGH', 'A', 15); SELECT pg_temp.count(3, 'HIGH', 'B', 0); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('HIGH:B')]);
SELECT pg_temp.count(3, 'HIGH', 'B', 13, 'HIGH:B2'); SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('HIGH:A'))->'openLosses'->0->>'state' = 'review' AND pg_temp.checks(pg_temp.id('HIGH:A'))->'doubtHere' = 'null', 'B''s newer count waits');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('HIGH:A')])$$, 'HIGH was counted short at HIGH B, and a newer count there is waiting. Decide that count first');
SELECT pg_temp.reject(2, ARRAY[pg_temp.id('HIGH:B2')]);
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('HIGH:A'))->'openLosses'->0->>'path' = 'HIGH B' AND pg_temp.needs('HIGH', 'B'), 'refused: B is in doubt again');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('HIGH:A')])$$, 'counted short at HIGH B');
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'HIGH', 'A', 7, 'HIGH:A2')) = 'held M', 'and a small gain is held'); SELECT pg_temp.is('HIGH', '5/10/0/0/15', 'nothing applied');
-- While it waits, a small gain elsewhere is held too: it may still be refused.
SELECT pg_temp.setup('WAIT', 5, 10); SELECT pg_temp.count(3, 'WAIT', 'B', 0); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('WAIT:B')]); SELECT pg_temp.count(3, 'WAIT', 'B', 13, 'WAIT:B2');
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'WAIT', 'A', 7)) = 'held M', 'held while B''s answer waits');
-- A small higher count at B does not settle B's own loss by itself: an administrator decides it.
SELECT pg_temp.setup('OWNUP', 5, 10); SELECT pg_temp.count(3, 'OWNUP', 'B', 0); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('OWNUP:B')]);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'OWNUP', 'B', 11, 'OWNUP:B2')) = 'held M', 'the higher count waits'); SELECT pg_temp.is('OWNUP', '5/10/0/0/15', 'not applied');
SELECT pg_temp.count(3, 'OWNUP', 'A', 15); SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('OWNUP:A')])$$, 'a newer count there is waiting');
SELECT pg_temp.count(3, 'OWNUP', 'B', 0, 'OWNUP:B3'); SELECT pg_temp.settle(2, ARRAY[pg_temp.id('OWNUP:A')], ARRAY[pg_temp.id('OWNUP:B3')]); SELECT pg_temp.is('OWNUP', '15/0/0/0/15', '15 exist');

-- Two places that were both counted short and are both higher now (the reviewer's scenario). 15
-- exist, all on A. No reason and no order of deciding approves either one.
SELECT pg_temp.setup('BOTH', 5, 10); SELECT pg_temp.count(3, 'BOTH', 'A', 2); SELECT pg_temp.count(3, 'BOTH', 'B', 0);
SELECT pg_temp.reject(2, ARRAY[pg_temp.id('BOTH:A'), pg_temp.id('BOTH:B')]); SELECT pg_temp.count(3, 'BOTH', 'B', 13, 'BOTH:B2'); SELECT pg_temp.count(3, 'BOTH', 'A', 15, 'BOTH:A2');
SELECT pg_temp.keep('both-before', NULL, jsonb_build_array(pg_temp.ev(pg_temp.id('BOTH:A')), pg_temp.ev(pg_temp.id('BOTH:B')), pg_temp.ev(pg_temp.id('BOTH:A2')), pg_temp.ev(pg_temp.id('BOTH:B2')),
  pg_temp.dec(pg_temp.id('BOTH:A')), pg_temp.dec(pg_temp.id('BOTH:B'))));
CREATE FUNCTION pg_temp.both_refused() RETURNS void LANGUAGE plpgsql AS $$ DECLARE _by integer; _why text := 'Stock of BOTH is in doubt at BOTH A and BOTH B: less was counted there, or where it came from, and that is not settled. Check these places and count each again';
BEGIN
  FOREACH _by IN ARRAY ARRAY[1, 2, 4] LOOP
    PERFORM pg_temp.refused(format($q$SELECT pg_temp.new_stock(%s, ARRAY[pg_temp.id('BOTH:A2')], 'Bought locally, I am sure')$q$, _by), _why);
    PERFORM pg_temp.refused(format($q$SELECT pg_temp.new_stock(%s, ARRAY[pg_temp.id('BOTH:B2')], 'Bought locally, I am sure')$q$, _by), _why);
    PERFORM pg_temp.refused(format($q$SELECT pg_temp.new_stock(%s, ARRAY[pg_temp.id('BOTH:A2'), pg_temp.id('BOTH:B2')])$q$, _by), _why);
    PERFORM pg_temp.refused(format($q$SELECT pg_temp.approve(%s, ARRAY[pg_temp.id('BOTH:A2')])$q$, _by), _why);
  END LOOP;
END $$;
SELECT pg_temp.both_refused(); SELECT pg_temp.is('BOTH', '5/10/0/0/15', 'the total stays 15');
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('BOTH:A2')) @> '{"doubtHere": {"counted": "2"}, "openLosses": [{"path": "BOTH B", "state": "review", "unassigned": false}]}'
  AND pg_temp.checks(pg_temp.id('BOTH:B2')) @> '{"doubtHere": {"counted": "0"}, "openLosses": [{"path": "BOTH A", "state": "review", "unassigned": false}]}', 'the reviewer is told about both places');
-- The rejected losses cannot be matched, and B saved unchanged, with or without the old app, clears nothing.
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('BOTH:A2')], ARRAY[pg_temp.id('BOTH:B')])$$, 'it was rejected, replaced or already matched');
SELECT pg_temp.count(3, 'BOTH', 'B', NULL, 'BOTH:B3'); SELECT pg_temp.count(5, 'BOTH', 'B', NULL, 'BOTH:B4', true);
SELECT pg_temp.assert(pg_temp.needs('BOTH', 'A') AND pg_temp.needs('BOTH', 'B'), 'both are still asked for a number');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('BOTH:A2')])$$, 'BOTH was counted short at BOTH B, and that is not settled');
-- Sending A back does not help either.
SELECT pg_temp.reject(4, ARRAY[pg_temp.id('BOTH:A2')]); SELECT pg_temp.count(3, 'BOTH', 'A', 15, 'BOTH:A3'); SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('BOTH:A3')])$$, 'counted short at BOTH B');
-- B is counted again, and it is empty: both places are settled together.
SELECT pg_temp.count(3, 'BOTH', 'B', 0, 'BOTH:B5'); SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('BOTH:A3')])$$, 'counted short at BOTH B');
SELECT pg_temp.settle(2, ARRAY[pg_temp.id('BOTH:A3')], ARRAY[pg_temp.id('BOTH:B5')]); SELECT pg_temp.is('BOTH', '15/0/0/0/15', '15 exist');
SELECT pg_temp.assert(NOT pg_temp.needs('BOTH', 'A') AND NOT pg_temp.needs('BOTH', 'B'), 'nothing is open any more');
SELECT pg_temp.assert(pg_temp.val('both-before') = jsonb_build_array(pg_temp.ev(pg_temp.id('BOTH:A')), pg_temp.ev(pg_temp.id('BOTH:B')), pg_temp.ev(pg_temp.id('BOTH:A2')), pg_temp.ev(pg_temp.id('BOTH:B2')),
  pg_temp.dec(pg_temp.id('BOTH:A')), pg_temp.dec(pg_temp.id('BOTH:B'))) AND pg_temp.dec(pg_temp.id('BOTH:B2'))->>'decision' = 'superseded' AND pg_temp.dec(pg_temp.id('BOTH:A2'))->>'decision' = 'rejected', 'every count and decision is still there, unchanged');
-- Or one place turns out right: its typed number settles it, and the other is decided on its own.
SELECT pg_temp.setup('ONEOK', 10, 10); SELECT pg_temp.count(3, 'ONEOK', 'A', 5); SELECT pg_temp.count(3, 'ONEOK', 'B', 5); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('ONEOK:A'), pg_temp.id('ONEOK:B')]);
SELECT pg_temp.count(3, 'ONEOK', 'A', 13, 'ONEOK:A2'); SELECT pg_temp.count(3, 'ONEOK', 'B', 14, 'ONEOK:B2'); SELECT pg_temp.count(3, 'ONEOK', 'A', NULL, 'ONEOK:A3');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('ONEOK:B2')])$$, 'counted short at ONEOK A'); SELECT pg_temp.count(3, 'ONEOK', 'A', 10, 'ONEOK:A4');
SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('ONEOK:B2')]); SELECT pg_temp.is('ONEOK', '10/14/0/0/24', 'A has its 10; B is decided');
-- Both really hold more, however often they are counted. Not a dead end: the owner's correction, which
-- existed before this phase, then a count of that place. A correction alone settles nothing, and only the owner has it.
SELECT pg_temp.setup('MORE', 10, 10); SELECT pg_temp.count(3, 'MORE', 'A', 5); SELECT pg_temp.count(3, 'MORE', 'B', 5); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('MORE:A'), pg_temp.id('MORE:B')]);
SELECT pg_temp.count(3, 'MORE', 'A', 13); SELECT pg_temp.count(3, 'MORE', 'B', 14); SELECT pg_temp.count(5, 'MORE', 'A', 13, 'MORE:A2'); SELECT pg_temp.count(5, 'MORE', 'B', 14, 'MORE:B2');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('MORE:A2')])$$, 'is in doubt at MORE A and MORE B'); SELECT pg_temp.refused($$SELECT pg_temp.new_stock(4, ARRAY[pg_temp.id('MORE:B2')])$$, 'the owner corrects one place first');
SELECT pg_temp.refused($$SELECT pg_temp.as_user(2), public.adjust_inventory_location_quantity(pg_temp.u(101), pg_temp.id('MORE'), pg_temp.place('MORE', 'A'), 3, 'Correction')$$, 'Forbidden', '42501');
SELECT pg_temp.correct('MORE', 'A', 3); SELECT pg_temp.refused($$SELECT pg_temp.new_stock(4, ARRAY[pg_temp.id('MORE:B2')])$$, 'in doubt at MORE A');
SELECT pg_temp.count(3, 'MORE', 'A', 13, 'MORE:A3'); SELECT pg_temp.new_stock(4, ARRAY[pg_temp.id('MORE:B2')]); SELECT pg_temp.is('MORE', '13/14/0/0/27', '27 exist');
-- Three places in doubt: each of the others has to be settled.
SELECT pg_temp.setup('TRIO', 5, 10); SELECT pg_temp.move('TRIO', 'B', 'C', 5); SELECT pg_temp.count(3, 'TRIO', 'A', 1); SELECT pg_temp.count(3, 'TRIO', 'B', 0); SELECT pg_temp.count(3, 'TRIO', 'C', 0);
SELECT pg_temp.reject(2, ARRAY[pg_temp.id('TRIO:A'), pg_temp.id('TRIO:B'), pg_temp.id('TRIO:C')]); SELECT pg_temp.count(3, 'TRIO', 'B', 9, 'TRIO:B2'); SELECT pg_temp.count(3, 'TRIO', 'C', 9, 'TRIO:C2'); SELECT pg_temp.count(3, 'TRIO', 'A', 15, 'TRIO:A2');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('TRIO:A2')])$$, 'TRIO A and TRIO B and TRIO C'); SELECT pg_temp.count(3, 'TRIO', 'B', 0, 'TRIO:B3'); SELECT pg_temp.count(3, 'TRIO', 'C', 0, 'TRIO:C3');
SELECT pg_temp.settle(2, ARRAY[pg_temp.id('TRIO:A2')], ARRAY[pg_temp.id('TRIO:B3'), pg_temp.id('TRIO:C3')]); SELECT pg_temp.is('TRIO', '15/0/0/0/15', '15 exist');
-- Or B's newer count is approved: then A is decided on its own.
SELECT pg_temp.setup('NEXT', 5, 10); SELECT pg_temp.count(3, 'NEXT', 'A', 15); SELECT pg_temp.count(3, 'NEXT', 'B', 0); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('NEXT:B')]); SELECT pg_temp.count(3, 'NEXT', 'B', 13, 'NEXT:B2');
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('NEXT:B2'))->'doubtHere'->>'counted' = '0', 'the reviewer is told that this settles the count of 0');
SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('NEXT:B2')]); SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('NEXT:A')]); SELECT pg_temp.is('NEXT', '15/13/0/0/28', 'both are new');

-- ---------------------------------------------------------------------------------------
-- 6. The loss is approved first, alone.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.setup('LOSS', 5, 10); SELECT pg_temp.count(3, 'LOSS', 'B', 0); SELECT pg_temp.approve(2, ARRAY[pg_temp.id('LOSS:B')]);
SELECT pg_temp.is('LOSS', '5/0/0/0/5', 'the loss alone'); SELECT pg_temp.count(3, 'LOSS', 'A', 15);
SELECT pg_temp.refused($$SELECT pg_temp.approve(2, ARRAY[pg_temp.id('LOSS:A')])$$, 'also recorded at LOSS B');
-- An approved loss is settled for good, also when stock arrives there later.
SELECT pg_temp.setup('DONE', 5, 10); SELECT pg_temp.count(3, 'DONE', 'B', 0); SELECT pg_temp.approve(2, ARRAY[pg_temp.id('DONE:B')]); SELECT pg_temp.move('DONE', 'A', 'B', 2);
SELECT pg_temp.count(3, 'DONE', 'A', 7);
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('DONE:A'))->'openLosses' = '[]', 'an approved loss is not open');
-- The gain is sent back once; the evidence is still there for the next count.
SELECT pg_temp.reject(2, ARRAY[pg_temp.id('LOSS:A')]); SELECT pg_temp.is('LOSS', '5/0/0/0/5', 'rejecting changes no stock');
SELECT pg_temp.count(3, 'LOSS', 'A', 15, 'LOSS:A2');
SELECT pg_temp.settle(4, ARRAY[pg_temp.id('LOSS:A2')], ARRAY[pg_temp.id('LOSS:B')]); SELECT pg_temp.is('LOSS', '15/0/0/0/15', 'matched to the approved loss');
-- The same missing 10 cannot explain a second gain.
SELECT pg_temp.count(3, 'LOSS', 'A', 25, 'LOSS:A3');
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('LOSS:A3'))->'matchableLosses' = '[]', 'nothing left to match');
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('LOSS:A3')], ARRAY[pg_temp.id('LOSS:B')])$$, 'already matched');
-- Nor one that was found again where it went missing.
SELECT pg_temp.setup('BACK', 5, 10); SELECT pg_temp.count(3, 'BACK', 'B', 0); SELECT pg_temp.approve(2, ARRAY[pg_temp.id('BACK:B')]); SELECT pg_temp.count(3, 'BACK', 'B', 10, 'BACK:B2');
SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('BACK:B2')], 'Found again behind the door'); SELECT pg_temp.is('BACK', '5/10/0/0/15', 'found again at B');
SELECT pg_temp.count(3, 'BACK', 'A', 15);
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('BACK:A')], ARRAY[pg_temp.id('BACK:B')])$$, 'can no longer be matched');
-- Nor one that a correction put back.
SELECT pg_temp.setup('PUT', 5, 10); SELECT pg_temp.count(3, 'PUT', 'B', 0); SELECT pg_temp.approve(2, ARRAY[pg_temp.id('PUT:B')]); SELECT pg_temp.correct('PUT', 'B', 10); SELECT pg_temp.count(3, 'PUT', 'A', 15);
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('PUT:A')], ARRAY[pg_temp.id('PUT:B')])$$, 'can no longer be matched');
-- Nor a gain when another one, called new stock, may already have been that stock. 17 exist, all at A.
SELECT pg_temp.setup('ONCE', 5, 10); SELECT pg_temp.list_at('ONCE', 'C'); SELECT pg_temp.count(3, 'ONCE', 'A', 17); SELECT pg_temp.count(3, 'ONCE', 'B', 0);
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('ONCE:A')], ARRAY[pg_temp.id('ONCE:B')])$$, 'approve the missing stock on its own and then this count as new stock');
SELECT pg_temp.approve(2, ARRAY[pg_temp.id('ONCE:B')]); SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('ONCE:A')], '10 came from B, 2 are new');
SELECT pg_temp.is('ONCE', '17/0/0/0/17', '17 exist'); SELECT pg_temp.count(3, 'ONCE', 'C', 10);
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('ONCE:C'))->'matchableLosses' = '[]', 'B''s loss is used up');
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('ONCE:C')], ARRAY[pg_temp.id('ONCE:B')])$$, 'can no longer be matched');
-- The same with small gains, which are applied at once. A matched gain uses up only its own loss.
SELECT pg_temp.setup('BITS', 5, 10); SELECT pg_temp.list_at('BITS', 'C'); SELECT pg_temp.count(3, 'BITS', 'B', 8); SELECT pg_temp.count(3, 'BITS', 'A', 7); SELECT pg_temp.count(3, 'BITS', 'C', 2);
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('BITS:C')], ARRAY[pg_temp.id('BITS:B')])$$, 'can no longer be matched');
SELECT pg_temp.is('BITS', '7/8/0/0/15', 'no more than before the loss');
SELECT pg_temp.setup('EACH', 5, 20); SELECT pg_temp.move('EACH', 'B', 'C', 10); SELECT pg_temp.count(3, 'EACH', 'B', 4); SELECT pg_temp.count(3, 'EACH', 'C', 4);
SELECT pg_temp.approve(2, ARRAY[pg_temp.id('EACH:B'), pg_temp.id('EACH:C')]); SELECT pg_temp.count(3, 'EACH', 'A', 11);
SELECT pg_temp.settle(2, ARRAY[pg_temp.id('EACH:A')], ARRAY[pg_temp.id('EACH:B')]); SELECT pg_temp.count(3, 'EACH', 'A', 17, 'EACH:A2');
SELECT pg_temp.settle(2, ARRAY[pg_temp.id('EACH:A2')], ARRAY[pg_temp.id('EACH:C')]); SELECT pg_temp.is('EACH', '17/4/4/0/25', 'each loss once');

-- ---------------------------------------------------------------------------------------
-- 7. A matching count at A or B does not hide where stock went (8 exist).
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.setup('HIDE', 5, 0, 3); SELECT pg_temp.count(3, 'HIDE', 'A', 8); SELECT pg_temp.put_away('HIDE', 'B', 3);
SELECT pg_temp.count(3, 'HIDE', 'A', NULL, 'HIDE:A2'); SELECT pg_temp.count(3, 'HIDE', 'A', 8, 'HIDE:A3');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('HIDE:A3')])$$, 'Recount HIDE B first');
SELECT pg_temp.count(3, 'HIDE', 'A', 5, 'HIDE:A4'); SELECT pg_temp.count(3, 'HIDE', 'A', 8, 'HIDE:A5');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('HIDE:A5')])$$, 'Recount HIDE B first');
SELECT pg_temp.count(3, 'HIDE', 'B', NULL);
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('HIDE:A5')])$$, 'Recount HIDE B first');
SELECT pg_temp.count(3, 'HIDE', 'B', 0); SELECT pg_temp.settle(2, ARRAY[pg_temp.id('HIDE:A5')], ARRAY[pg_temp.id('HIDE:B')]);
SELECT pg_temp.is('HIDE', '8/0/0/0/8', 'counted for real: 8');
-- The save was refused, the page reloaded and A counted again: B's delivery holds it.
SELECT pg_temp.setup('LOAD', 5, 0, 3); SELECT pg_temp.put_away('LOAD', 'B', 3); SELECT pg_temp.count(3, 'LOAD', 'A', 8);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.id('LOAD:A')) = 'held G,CG,M', 'LOAD: held, and says why');
SELECT pg_temp.refused($$SELECT pg_temp.approve(2, ARRAY[pg_temp.id('LOAD:A')])$$, 'also recorded at LOAD B');
-- Unassigned -> B -> A.
SELECT pg_temp.setup('VIA', 5, 0, 3); SELECT pg_temp.count(3, 'VIA', 'A', 8); SELECT pg_temp.put_away('VIA', 'B', 3); SELECT pg_temp.move('VIA', 'B', 'A', 3);
SELECT pg_temp.refused($$SELECT pg_temp.approve(2, ARRAY[pg_temp.id('VIA:A')])$$, 'Recount VIA A; the new count replaces this one');
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('VIA:A')])$$, 'Recount VIA A');
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'VIA', 'A', 8)) = 'auto_applied ', 'VIA: agrees'); SELECT pg_temp.is('VIA', '8/0/0/0/8', '8 exist');

-- ---------------------------------------------------------------------------------------
-- 8. Doubt follows stock that is moved out of a place counted short.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.setup('TRAIL', 5, 10); SELECT pg_temp.count(3, 'TRAIL', 'B', 0); SELECT pg_temp.move('TRAIL', 'B', 'C', 10);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'TRAIL', 'A', 6)) = 'held M' AND pg_temp.checks(pg_temp.id('TRAIL:A'))->'openLosses' @> '[{"path": "TRAIL C", "state": "moved", "countLineId": null}]', 'the doubt is at C now');
SELECT pg_temp.count(3, 'TRAIL', 'A', 15);
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('TRAIL:A')])$$, 'Stock of TRAIL now at TRAIL C came from a place that was counted short');
SELECT pg_temp.assert(pg_temp.needs('TRAIL', 'C'), 'C is asked to state its number');
SELECT pg_temp.count(3, 'TRAIL', 'C', 0); SELECT pg_temp.settle(2, ARRAY[pg_temp.id('TRAIL:A')], ARRAY[pg_temp.id('TRAIL:C')]); SELECT pg_temp.is('TRAIL', '15/0/0/0/15', 'settled at C');
-- An administrator records the real move instead: that resolves it.
SELECT pg_temp.setup('REAL', 5, 10); SELECT pg_temp.count(3, 'REAL', 'B', 0); SELECT pg_temp.move('REAL', 'B', 'A', 10);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'REAL', 'A', 16)) = 'held M' AND pg_temp.checks(pg_temp.id('REAL:A')) @> '{"openLosses": [], "doubtHere": {"counted": null}}', 'REAL: nothing is left in doubt at B; the stock moved here is confirmed by an administrator');
SELECT pg_temp.approve(2, ARRAY[pg_temp.id('REAL:A')]); SELECT pg_temp.is('REAL', '16/0/0/0/16', 'one small gain');
-- Moved to C: a higher count there does not settle it by itself either, and the preview says so.
SELECT pg_temp.setup('MOVEUP', 5, 10); SELECT pg_temp.count(3, 'MOVEUP', 'B', 0); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('MOVEUP:B')]); SELECT pg_temp.move('MOVEUP', 'B', 'C', 10); SELECT pg_temp.count(3, 'MOVEUP', 'C', 15);
SELECT pg_temp.as_user(3); SELECT pg_temp.assert((SELECT public.preview_inventory_count(pg_temp.u(101), pg_temp.place('MOVEUP', 'C'), (SELECT jsonb_agg(jsonb_build_object('inventoryItemId', i->>'inventoryItemId', 'observedVersion', (i->>'version')::bigint, 'countedQuantity', '11'))
  FROM jsonb_array_elements(public.get_inventory_count_location(pg_temp.u(101), pg_temp.place('MOVEUP', 'C'))->'items') i))->'items'->0->>'predictedOutcome') = 'held', 'the preview agrees');
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'MOVEUP', 'C', 11, 'MOVEUP:C2')) = 'held M', 'held'); SELECT pg_temp.is('MOVEUP', '5/0/10/0/15', 'not applied');
-- Moving the doubtful stock to Unassigned, or archiving its place, does not hide it: 15 exist, all on A.
SELECT pg_temp.setup('PARK', 5, 10); SELECT pg_temp.count(3, 'PARK', 'B', 0); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('PARK:B')]); SELECT pg_temp.count(3, 'PARK', 'A', 15); SELECT pg_temp.move('PARK', 'B', 'U', 10);
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('PARK:A')) @> '{"openLosses": [{"unassigned": true, "state": "moved"}]}', 'the reviewer is told about Unassigned');
SELECT pg_temp.refused(format('SELECT pg_temp.new_stock(%s, ARRAY[pg_temp.id(''PARK:A'')])', by), 'from a place that was counted short went into Unassigned') FROM unnest(ARRAY[1, 2, 4]) by;
SELECT pg_temp.refused($$SELECT pg_temp.approve(2, ARRAY[pg_temp.id('PARK:A')])$$, 'from a place that was counted short went into Unassigned'); SELECT pg_temp.is('PARK', '5/0/0/10/15', 'the total stays 15');
SELECT pg_temp.put_away('PARK', 'B', 10); SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('PARK:A')])$$, 'Recount PARK A and PARK B');
SELECT pg_temp.count(3, 'PARK', 'B', 0, 'PARK:B2'); SELECT pg_temp.count(3, 'PARK', 'A', 15, 'PARK:A2'); SELECT pg_temp.settle(2, ARRAY[pg_temp.id('PARK:A2')], ARRAY[pg_temp.id('PARK:B2')]); SELECT pg_temp.is('PARK', '15/0/0/0/15', 'put away, counted, settled together');
SELECT pg_temp.setup('SHUT', 5, 10); SELECT pg_temp.count(3, 'SHUT', 'B', 0); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('SHUT:B')]); SELECT pg_temp.as_user(2);
SELECT public.archive_inventory_location(pg_temp.u(101), pg_temp.place('SHUT', 'B'), pg_temp.unassigned(101), 'shut-b'); SELECT pg_temp.count(3, 'SHUT', 'A', 15);
SELECT pg_temp.refused($$SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('SHUT:A')])$$, 'from a place that was counted short went into Unassigned'); SELECT pg_temp.is('SHUT', '5/0/0/10/15', 'the total stays 15');
-- Or the owner corrects Unassigned away.
SELECT pg_temp.correct('SHUT', 'U', -10); SELECT pg_temp.count(3, 'SHUT', 'A', 15, 'SHUT:A2'); SELECT pg_temp.approve(2, ARRAY[pg_temp.id('SHUT:A2')]); SELECT pg_temp.is('SHUT', '15/0/0/0/15', '15 exist');
-- Removing an invoice takes its receipt out of the ledger. The doubt in Unassigned stays, also when
-- the removed delivery had been put away, with and without older stock there. 5 at A and 10 at B are
-- on record, 15 are at A. All other numbers are real, and every count is honest.
CREATE FUNCTION pg_temp.remove_invoice(_name text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_temp.as_user(1); PERFORM public.remove_posted_financial_document(organization_id, source_file_id, posted_at, invoice_number, 'Posted by mistake')
  FROM public.invoices WHERE source_file_id = pg_temp.id(_name); END $$;
CREATE FUNCTION pg_temp.removed_receipt(_code text, _older numeric) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.setup(_code, 5, 10, _older); PERFORM pg_temp.receive(_code, _code || ':1', 5);
  IF _older = 0 THEN PERFORM pg_temp.put_away(_code, 'C', 5); END IF;
  PERFORM pg_temp.count(3, _code, 'B', 0); PERFORM pg_temp.reject(2, ARRAY[pg_temp.id(_code || ':B')]);
  PERFORM pg_temp.move(_code, 'B', 'U', 10); PERFORM pg_temp.put_away(_code, 'C', CASE _older WHEN 0 THEN 6 ELSE _older + 10 END);
  PERFORM pg_temp.receive(_code, _code || ':2', 7);
  PERFORM pg_temp.remove_invoice(_code || ':1'); PERFORM pg_temp.receive(_code, _code || ':3', 5);
  PERFORM pg_temp.count(3, _code, 'C', _older + 5); PERFORM pg_temp.approve(2, ARRAY[pg_temp.id(_code || ':C')]);
  PERFORM pg_temp.count(3, _code, 'A', 15);
  PERFORM pg_temp.assert(pg_temp.checks(pg_temp.id(_code || ':A')) @> '{"openLosses": [{"unassigned": true}]}', _code || ': still in doubt after the removal');
  PERFORM pg_temp.refused(format('SELECT pg_temp.new_stock(2, ARRAY[%L::uuid])', pg_temp.id(_code || ':A')), 'went into Unassigned');
  PERFORM pg_temp.assert((SELECT count(*) = 1 FROM public.list_inventory_location_events(pg_temp.u(101), pg_temp.unassigned(101), 50) event
    WHERE event->>'inventoryItemId' = pg_temp.id(_code)::text AND event->>'eventType' = 'receipt_removed' AND event->'details'->>'quantity' = '5' AND event->>'actorRole' = 'owner'), _code || ': the removal is in the history');
END $$;
SELECT pg_temp.removed_receipt('INVA', 0); SELECT pg_temp.is('INVA', '5/0/5/11/21', 'nothing added');
SELECT pg_temp.removed_receipt('INVB', 3); SELECT pg_temp.is('INVB', '5/0/8/12/25', 'nothing added');
-- The way out: everything is put away and counted.
SELECT pg_temp.put_away('INVB', 'B', 12); SELECT pg_temp.count(3, 'INVB', 'B', 7, 'INVB:B2'); SELECT pg_temp.approve(2, ARRAY[pg_temp.id('INVB:B2')]);
SELECT pg_temp.count(3, 'INVB', 'A', 15, 'INVB:A2'); SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('INVB:A2'))->'openLosses' = '[]', 'INVB: settled');
-- What the reviewer is told about earlier short counts: the lowest one still below the record.
SELECT pg_temp.setup('LOW', 5, 10); SELECT pg_temp.count(3, 'LOW', 'B', 0); SELECT pg_temp.count(3, 'LOW', 'B', 7, 'LOW:B2'); SELECT pg_temp.count(3, 'LOW', 'B', 10, 'LOW:B3'); SELECT pg_temp.count(3, 'LOW', 'A', 15);
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('LOW:A'))->'recordedElsewhere' @> '[{"path": "LOW B", "shortCount": {"counted": "0"}}]', 'LOW: 0, not 7');
SELECT pg_temp.setup('DOWN', 5, 10); SELECT pg_temp.count(3, 'DOWN', 'B', 6); SELECT pg_temp.count(3, 'DOWN', 'B', 3, 'DOWN:B2'); SELECT pg_temp.approve(2, ARRAY[pg_temp.id('DOWN:B2')]); SELECT pg_temp.count(3, 'DOWN', 'A', 15);
SELECT pg_temp.assert(NOT pg_temp.checks(pg_temp.id('DOWN:A'))->'recordedElsewhere'->0 ? 'shortCount', 'DOWN: B now has less on record than that count');
-- Or corrects B to what was counted.
SELECT pg_temp.setup('CORR', 5, 10); SELECT pg_temp.count(3, 'CORR', 'B', 4); SELECT pg_temp.correct('CORR', 'B', -6);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.count(3, 'CORR', 'A', 6)) = 'auto_applied ', 'CORR: B holds what was counted');
-- For good: a later delivery there is ordinary stock.
SELECT pg_temp.setup('AFTER', 5, 10); SELECT pg_temp.count(3, 'AFTER', 'B', 4); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('AFTER:B')]); SELECT pg_temp.move('AFTER', 'B', 'C', 6); SELECT pg_temp.count(3, 'AFTER', 'C', 6);
SELECT pg_temp.assert(NOT pg_temp.needs('AFTER', 'B') AND NOT pg_temp.needs('AFTER', 'C'), 'AFTER: B went down to what was counted, C was counted');
SELECT pg_temp.correct('AFTER', 'U', 6); SELECT pg_temp.put_away('AFTER', 'B', 6); SELECT pg_temp.count(3, 'AFTER', 'A', 9);
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('AFTER:A'))->'openLosses' = '[]' AND NOT pg_temp.needs('AFTER', 'C'), 'AFTER: the old loss does not come back');
-- A doubt at A itself that ended stays ended while A's own gain is approved: the refusal and the
-- review screen always agree.
SELECT pg_temp.setup('SELFEND', 10, 10); SELECT pg_temp.count(3, 'SELFEND', 'A', 4); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('SELFEND:A')]); SELECT pg_temp.correct('SELFEND', 'A', -6);
SELECT pg_temp.correct('SELFEND', 'U', 5); SELECT pg_temp.put_away('SELFEND', 'A', 5); SELECT pg_temp.move('SELFEND', 'A', 'B', 5); SELECT pg_temp.count(3, 'SELFEND', 'B', NULL);
SELECT pg_temp.count(3, 'SELFEND', 'A', 14, 'SELFEND:A2'); SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('SELFEND:A2')) @> '{"openLosses": [], "recountPlaces": null}', 'nothing in doubt');
SELECT pg_temp.new_stock(2, ARRAY[pg_temp.id('SELFEND:A2')]); SELECT pg_temp.is('SELFEND', '14/15/0/0/29', 'approved');
-- Through Unassigned: in doubt while that stock can still be there, not once it was emptied.
SELECT pg_temp.setup('THRU', 5, 10); SELECT pg_temp.count(3, 'THRU', 'B', 0); SELECT pg_temp.reject(2, ARRAY[pg_temp.id('THRU:B')]); SELECT pg_temp.move('THRU', 'B', 'U', 10);
SELECT pg_temp.put_away('THRU', 'C', 4); SELECT pg_temp.assert(pg_temp.needs('THRU', 'C'), 'THRU: C got stock that was in doubt');
SELECT pg_temp.count(3, 'THRU', 'C', 4); SELECT pg_temp.put_away('THRU', 'C', 2); SELECT pg_temp.assert(pg_temp.needs('THRU', 'C'), 'THRU: and again');
SELECT pg_temp.count(3, 'THRU', 'C', 6); SELECT pg_temp.move('THRU', 'U', 'A', 4); SELECT pg_temp.count(3, 'THRU', 'A', 9);
SELECT pg_temp.correct('THRU', 'U', 12); SELECT pg_temp.put_away('THRU', 'C', 12);
SELECT pg_temp.assert(NOT pg_temp.needs('THRU', 'C'), 'THRU: a new delivery is ordinary stock'); SELECT pg_temp.is('THRU', '9/0/18/0/27', 'THRU');

-- ---------------------------------------------------------------------------------------
-- 9. What a match refuses. Nothing is written by any of these.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.setup('BAD', 5, 10); SELECT pg_temp.count(3, 'BAD', 'A', 15); SELECT pg_temp.count(3, 'BAD', 'B', 4);
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('BAD:A')], ARRAY[pg_temp.id('BAD:B')])$$, '10 extra of BAD is more than the 6 missing');
SELECT pg_temp.refused($$SELECT pg_temp.settle(3, ARRAY[pg_temp.id('BAD:A')], ARRAY[pg_temp.id('BAD:B')])$$, 'Forbidden', '42501');
SELECT pg_temp.refused($$SELECT pg_temp.settle(6, ARRAY[pg_temp.id('BAD:A')], ARRAY[pg_temp.id('BAD:B')])$$, 'Forbidden', '42501');
SELECT pg_temp.refused($$SELECT pg_temp.settle(6, ARRAY[pg_temp.id('BAD:A')], ARRAY[pg_temp.id('BAD:B')], _org => 102)$$, 'cannot be matched', 'P0002');
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('BAD:B')], ARRAY[pg_temp.id('BAD:A')])$$, 'cannot be matched', 'P0002');
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[]::uuid[], ARRAY[pg_temp.id('BAD:B')])$$, 'Choose the extra stock', '22023');
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('BAD:A')], ARRAY[pg_temp.id('FIRST:B')])$$, 'one item at a time', '22023');
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('BAD:A')], ARRAY[pg_temp.id('BAD:B')], '')$$, 'request key is required', '22023');
SELECT pg_temp.setup('VER', 5, 10); SELECT pg_temp.count(3, 'VER', 'A', 8); SELECT pg_temp.count(3, 'VER', 'B', 7);
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('VER:A')], ARRAY[pg_temp.id('VER:B')], _versions => '{}')$$, 'Reload the review list', '22023');
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('VER:A')], ARRAY[pg_temp.id('VER:B')],
  _versions => pg_temp.versions(ARRAY[pg_temp.id('VER:A')]) || jsonb_build_object(pg_temp.id('VER:B'), 1))$$, 'changed since you opened the review');
-- B changed after it was counted: its loss may already be explained by that.
SELECT pg_temp.move('VER', 'B', 'C', 3);
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('VER:A')], ARRAY[pg_temp.id('VER:B')])$$, 'stock of VER at VER B changed after it was counted');
-- Unassigned (rule U) and a stale gain are never waived by a match.
SELECT pg_temp.setup('UN', 5, 10); SELECT pg_temp.count(3, 'UN', 'A', 8); SELECT pg_temp.count(3, 'UN', 'B', 7); SELECT pg_temp.correct('UN', 'U', 2);
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('UN:A')], ARRAY[pg_temp.id('UN:B')])$$, 'still in Unassigned');
SELECT pg_temp.setup('OLD', 5, 10); SELECT pg_temp.count(3, 'OLD', 'A', 8); SELECT pg_temp.count(3, 'OLD', 'B', 7); SELECT pg_temp.correct('OLD', 'A', 1);
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('OLD:A')], ARRAY[pg_temp.id('OLD:B')])$$, 'Recount OLD A');
-- A loss at the same place is not stock found at another place.
SELECT pg_temp.setup('SAME', 10, 5); SELECT pg_temp.count(3, 'SAME', 'A', 8, 'SAME:A1'); SELECT pg_temp.count(3, 'SAME', 'A', 12);
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('SAME:A'))->'matchableLosses' = '[]', 'not offered');
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('SAME:A')], ARRAY[pg_temp.id('SAME:A1')])$$, 'is at the same place');
-- The same key with another loss already applied is another decision.
SELECT pg_temp.setup('KEY', 5, 20); SELECT pg_temp.move('KEY', 'B', 'C', 10); SELECT pg_temp.count(3, 'KEY', 'B', 5); SELECT pg_temp.count(3, 'KEY', 'C', 5);
SELECT pg_temp.approve(2, ARRAY[pg_temp.id('KEY:B'), pg_temp.id('KEY:C')]); SELECT pg_temp.count(3, 'KEY', 'A', 10);
SELECT pg_temp.settle(2, ARRAY[pg_temp.id('KEY:A')], ARRAY[pg_temp.id('KEY:B')], 'key');
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('KEY:A')], ARRAY[pg_temp.id('KEY:C')], 'key')$$, 'already used for a different decision', '23505');
SELECT pg_temp.is('KEY', '10/5/5/0/20', 'settled once');
-- Only the losses that are needed.
SELECT pg_temp.setup('MANY', 5, 10); SELECT pg_temp.move('MANY', 'B', 'C', 5); SELECT pg_temp.count(3, 'MANY', 'B', 1); SELECT pg_temp.count(3, 'MANY', 'C', 0); SELECT pg_temp.count(3, 'MANY', 'A', 9);
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('MANY:A')], ARRAY[pg_temp.id('MANY:B'), pg_temp.id('MANY:C')])$$, 'only the missing stock that is needed', '22023');
SELECT pg_temp.settle(2, ARRAY[pg_temp.id('MANY:A')], ARRAY[pg_temp.id('MANY:B')]); SELECT pg_temp.is('MANY', '9/1/5/0/15', 'one of two losses');
-- One gain explained by two losses.
SELECT pg_temp.setup('TWO', 5, 10); SELECT pg_temp.move('TWO', 'B', 'C', 5); SELECT pg_temp.count(3, 'TWO', 'B', 1); SELECT pg_temp.count(3, 'TWO', 'C', 0); SELECT pg_temp.count(3, 'TWO', 'A', 13);
SELECT pg_temp.settle(2, ARRAY[pg_temp.id('TWO:A')], ARRAY[pg_temp.id('TWO:B'), pg_temp.id('TWO:C')], 'two');
SELECT pg_temp.is('TWO', '13/1/0/0/14', '8 matched, 1 missing'); SELECT pg_temp.assert(pg_temp.links('two') = '4,4', 'TWO: split over both losses');

-- ---------------------------------------------------------------------------------------
-- 10. Self-approval rules are those of 7G.4.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.setup('SELF', 5, 10); SELECT pg_temp.count(3, 'SELF', 'A', 15); SELECT pg_temp.count(2, 'SELF', 'B', 0);
SELECT pg_temp.refused($$SELECT pg_temp.settle(2, ARRAY[pg_temp.id('SELF:A')], ARRAY[pg_temp.id('SELF:B')])$$, 'Another administrator must approve your own count', '42501');
SELECT pg_temp.settle(4, ARRAY[pg_temp.id('SELF:A')], ARRAY[pg_temp.id('SELF:B')]); SELECT pg_temp.is('SELF', '15/0/0/0/15', 'another administrator');
-- The only administrator counted B. One step for their own count, then the match.
SELECT pg_temp.setup('ONLY', 5, 10, 0, 103); SELECT pg_temp.count(8, 'ONLY', 'A', 15); SELECT pg_temp.count(7, 'ONLY', 'B', 0);
SELECT pg_temp.refused($$SELECT pg_temp.settle(7, ARRAY[pg_temp.id('ONLY:A')], ARRAY[pg_temp.id('ONLY:B')], _org => 103)$$, 'Another administrator must approve your own count', '42501');
SELECT pg_temp.approve(7, ARRAY[pg_temp.id('ONLY:B')], _org => 103, _exceptional => true);
SELECT pg_temp.settle(7, ARRAY[pg_temp.id('ONLY:A')], ARRAY[pg_temp.id('ONLY:B')], _org => 103); SELECT pg_temp.is('ONLY', '15/0/0/0/15', 'the only administrator, in two steps');

-- ---------------------------------------------------------------------------------------
-- 11. Which lines are asked for a stated number: only those with an open question.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.setup('ASK', 5, 10); SELECT pg_temp.assert(NOT pg_temp.needs('ASK', 'A') AND NOT pg_temp.needs('ASK', 'B'), 'an ordinary count asks nothing');
SELECT pg_temp.count(3, 'ASK', 'B', NULL, 'ASK:B0'); SELECT pg_temp.assert(pg_temp.ev(pg_temp.id('ASK:B0'))->'quantity_confirmed' = 'null', 'an ordinary unchanged line records nothing extra');
SELECT pg_temp.count(3, 'ASK', 'A', 9); SELECT pg_temp.assert(pg_temp.needs('ASK', 'A') AND NOT pg_temp.needs('ASK', 'B'), 'A''s own waiting gain is asked again; B received nothing');
SELECT pg_temp.assert((pg_temp.ev(pg_temp.id('ASK:A'))->>'quantity_confirmed')::boolean, 'a changed number is a stated number');
SELECT pg_temp.count(3, 'ASK', 'A', 5, 'ASK:A2'); SELECT pg_temp.assert(NOT pg_temp.needs('ASK', 'A'), 'answered');

-- ---------------------------------------------------------------------------------------
-- 12. Records and privileges.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.refused($$SELECT count(*) FROM public.inventory_count_relocations$$, 'permission denied', '42501');
SELECT pg_temp.refused($$SELECT * FROM public.inventory_open_loss_places(pg_temp.u(101), pg_temp.id('PAIR'), NULL, 'infinity')$$, 'permission denied', '42501');
RESET ROLE;
SELECT pg_temp.refused($$UPDATE public.inventory_count_relocations SET quantity = 1$$, 'append-only', '42501');
SELECT pg_temp.refused($$DELETE FROM public.inventory_count_relocations$$, 'append-only', '42501');
SELECT pg_temp.assert(NOT has_function_privilege('anon', 'public.reconcile_inventory_count_lines(uuid, uuid[], uuid[], text, boolean, text, jsonb)', 'EXECUTE')
  AND NOT has_table_privilege('service_role', 'public.inventory_count_relocations', 'TRUNCATE'), 'no anonymous call; the service role only reads');
SELECT pg_temp.assert((SELECT array_agg(p.proname::text ORDER BY p.proname::text) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND position('medspend.count_relocation' IN p.prosrc) > 0)
  = ARRAY['reconcile_inventory_count_lines', 'tg_guard_inventory_count_gain'], 'exactly two functions know the match setting');
SELECT pg_temp.assert((SELECT sum(matched.quantity) FROM public.inventory_count_relocations matched) <= (SELECT sum(-applied_delta) FROM public.inventory_count_line_decisions WHERE applied_delta < 0)
  + (SELECT sum(-delta) FROM public.inventory_count_line_evaluations WHERE outcome = 'auto_applied' AND delta < 0), 'never more matched than was missing');
SELECT pg_temp.refused($$INSERT INTO public.inventory_count_line_evaluations SELECT (jsonb_populate_record(e, '{"quantity_confirmed": null}')).* FROM public.inventory_count_line_evaluations e WHERE count_line_id = pg_temp.id('PAIR:A')$$,
  'confirmed_check', '23514');
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
SELECT 'Phase 7G.1 count reconciliation behavior: PASS';
