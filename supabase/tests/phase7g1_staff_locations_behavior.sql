-- Phase 7G.1 rollback-only behavioral verification: Staff locations, product assignment,
-- put-away, archive resolution, labels, rules, the phantom-stock guard (G1-D9),
-- count-review-v2 (G1-D10) and Staff item requests (G1-D11).
-- Run against a disposable database after every migration through
-- 20261214120000_phase7g1_staff_locations.sql. Every fixture and mutation is rolled back;
-- SET CONSTRAINTS ALL IMMEDIATE before the rollback evaluates the deferred quantity invariant.
--
-- Sections: 1 hierarchy, 2 create idempotency and rate limit, 3 the I1 invariant,
-- 4 assignment, 5 the expected count set, 6 put-away, 7 archive resolution, 8 labels,
-- 9 rules, 10 count interplay, 11 phantom-stock guard (automatic gains), 12 held approvals
-- and additional stock, 13 stale gains: stock moved after the count (D9-3), 14 batches, 15 R3.1 windows,
-- 16 ledger backstop, 17 rule version, 18 events, 19 item requests, 20 reads,
-- 21 grants and isolation.

BEGIN;

DO $phase7g1_fixture_guard$
BEGIN
  IF EXISTS (SELECT 1 FROM auth.users
             WHERE id BETWEEN '71e10000-0000-4000-8000-000000000001'::uuid AND '71e10000-0000-4000-8000-000000000099'::uuid)
     OR EXISTS (SELECT 1 FROM public.organizations
             WHERE id BETWEEN '71e10000-0000-4000-8000-000000000101'::uuid AND '71e10000-0000-4000-8000-000000000199'::uuid) THEN
    RAISE EXCEPTION 'Phase 7G.1 rollback-test fixture IDs already exist';
  END IF;
END
$phase7g1_fixture_guard$;

-- ---------------------------------------------------------------------------------------
-- Helpers.
-- ---------------------------------------------------------------------------------------
CREATE FUNCTION pg_temp.expect_error(_statement text, _expected text, _state text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE _statement;
  EXCEPTION WHEN OTHERS THEN
    IF position(_expected IN SQLERRM) = 0 OR (_state IS NOT NULL AND SQLSTATE <> _state) THEN
      RAISE EXCEPTION 'Expected error containing "%" (%), got "%" (%)', _expected, coalesce(_state, 'any'), SQLERRM, SQLSTATE;
    END IF;
    RETURN;
  END;
  RAISE EXCEPTION 'Statement unexpectedly succeeded; expected "%": %', _expected, _statement;
END;
$$;

CREATE FUNCTION pg_temp.assert(_condition boolean, _message text)
RETURNS void LANGUAGE plpgsql AS $$ BEGIN IF _condition IS NOT TRUE THEN RAISE EXCEPTION 'Check failed: %', _message; END IF; END; $$;

CREATE FUNCTION pg_temp.u(_n integer)
RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('71e10000-0000-4000-8000-' || lpad(_n::text, 12, '0'))::uuid $$;

CREATE FUNCTION pg_temp.as_user(_n integer)
RETURNS void LANGUAGE sql AS $$ SELECT pg_catalog.set_config('request.jwt.claim.sub', pg_temp.u(_n)::text, true) $$;

CREATE TEMP TABLE phase7g1_values (name text PRIMARY KEY, value jsonb) ON COMMIT DROP;
GRANT ALL ON phase7g1_values TO authenticated, anon;

CREATE FUNCTION pg_temp.val(_name text)
RETURNS jsonb LANGUAGE sql AS $$ SELECT value FROM phase7g1_values WHERE name = _name $$;
CREATE FUNCTION pg_temp.put(_name text, _value jsonb)
RETURNS jsonb LANGUAGE sql AS $$
  INSERT INTO phase7g1_values VALUES (_name, _value) ON CONFLICT (name) DO UPDATE SET value = EXCLUDED.value RETURNING value $$;
CREATE FUNCTION pg_temp.id(_name text)
RETURNS uuid LANGUAGE sql AS $$ SELECT (value #>> '{}')::uuid FROM phase7g1_values WHERE name = _name $$;

CREATE FUNCTION pg_temp.unassigned(_organization uuid)
RETURNS uuid LANGUAGE sql SECURITY DEFINER AS $$
  SELECT id FROM public.inventory_locations WHERE organization_id = _organization AND kind = 'unassigned' $$;

-- Create a location as user _user through the 7G.1 call; remember its id as loc:<name>.
CREATE FUNCTION pg_temp.mk(_user integer, _name text, _parent text DEFAULT NULL, _type text DEFAULT 'cabinet', _org integer DEFAULT 101)
RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE _result jsonb;
BEGIN
  PERFORM pg_temp.as_user(_user);
  _result := public.create_inventory_location(pg_temp.u(_org), _name, NULL,
    CASE WHEN _parent IS NULL THEN NULL ELSE pg_temp.id('loc:' || _parent) END, _type, 'mk:' || _org || ':' || md5(_name));
  PERFORM pg_temp.put('loc:' || _name, to_jsonb((_result->>'locationId')::uuid));
  RETURN (_result->>'locationId')::uuid;
END $$;
CREATE FUNCTION pg_temp.loc(_name text) RETURNS uuid LANGUAGE sql AS $$ SELECT pg_temp.id('loc:' || _name) $$;
-- Locations as a set-returning definer view (the raw table is owner-read only).
CREATE FUNCTION pg_temp.locations()
RETURNS SETOF public.inventory_locations LANGUAGE sql SECURITY DEFINER AS $$ SELECT * FROM public.inventory_locations $$;
CREATE FUNCTION pg_temp.path(_location uuid)
RETURNS text LANGUAGE sql SECURITY DEFINER AS $$
  SELECT public.inventory_location_path(organization_id, id) FROM public.inventory_locations WHERE id = _location $$;

-- Create an item holding _quantity, all of it in Unassigned (the 7A.1 seed); remember item:<code>.
CREATE FUNCTION pg_temp.mkitem(_code text, _quantity numeric, _org integer DEFAULT 101, _active boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE _item uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.inventory_items (id, organization_id, name, unit, quantity, active)
  VALUES (_item, pg_temp.u(_org), 'P7G1 ' || _code, 'each', _quantity, _active);
  PERFORM pg_temp.put('item:' || _code, to_jsonb(_item));
  RETURN _item;
END $$;
CREATE FUNCTION pg_temp.item(_code text) RETURNS uuid LANGUAGE sql AS $$ SELECT pg_temp.id('item:' || _code) $$;

CREATE FUNCTION pg_temp.qty(_item uuid, _location uuid)
RETURNS numeric LANGUAGE sql SECURITY DEFINER AS $$
  SELECT quantity FROM public.inventory_location_balances WHERE inventory_item_id = _item AND inventory_location_id = _location $$;
CREATE FUNCTION pg_temp.ver(_item uuid, _location uuid)
RETURNS bigint LANGUAGE sql SECURITY DEFINER AS $$
  SELECT version FROM public.inventory_location_balances WHERE inventory_item_id = _item AND inventory_location_id = _location $$;
CREATE FUNCTION pg_temp.total(_item uuid)
RETURNS numeric LANGUAGE sql SECURITY DEFINER AS $$ SELECT quantity FROM public.inventory_items WHERE id = _item $$;
CREATE FUNCTION pg_temp.assigned(_item uuid, _location uuid)
RETURNS boolean LANGUAGE sql SECURITY DEFINER AS $$
  SELECT coalesce((SELECT active FROM public.inventory_location_items
                   WHERE inventory_item_id = _item AND inventory_location_id = _location), false) $$;
CREATE FUNCTION pg_temp.assignment(_item uuid, _location uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT to_jsonb(a) FROM public.inventory_location_items a WHERE inventory_item_id = _item AND inventory_location_id = _location $$;
CREATE FUNCTION pg_temp.rules()
RETURNS SETOF public.inventory_replenishment_rules LANGUAGE sql SECURITY DEFINER AS $$ SELECT * FROM public.inventory_replenishment_rules $$;
CREATE FUNCTION pg_temp.transfers()
RETURNS SETOF public.inventory_transfers LANGUAGE sql SECURITY DEFINER AS $$ SELECT * FROM public.inventory_transfers $$;
CREATE FUNCTION pg_temp.events(_location uuid, _type text)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$
  SELECT count(*)::integer FROM public.inventory_location_events WHERE inventory_location_id = _location AND event_type = _type $$;

-- Ledger snapshot for the I1 invariant: items, adjustments and transfers hashed; balances by pair.
CREATE FUNCTION pg_temp.ledger()
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT jsonb_build_object(
    'items', (SELECT md5(coalesce(string_agg(id::text || ':' || quantity::text || ':' || active::text, ',' ORDER BY id), '')) FROM public.inventory_items),
    'adjustments', (SELECT md5(coalesce(string_agg(to_jsonb(a)::text, ',' ORDER BY id), '')) FROM public.inventory_adjustments a),
    'transfers', (SELECT md5(coalesce(string_agg(to_jsonb(t)::text, ',' ORDER BY id), '')) FROM public.inventory_transfers t),
    'balances', (SELECT coalesce(jsonb_object_agg(inventory_item_id::text || ':' || inventory_location_id::text,
                   trim_scale(quantity)::text || ':' || version::text), '{}') FROM public.inventory_location_balances)) $$;
-- I1: nothing changed except new zero, version-1 balance rows.
CREATE FUNCTION pg_temp.i1(_before jsonb, _label text)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE _after jsonb := pg_temp.ledger();
BEGIN
  PERFORM pg_temp.assert(_after->'items' = _before->'items', _label || ': items unchanged');
  PERFORM pg_temp.assert(_after->'adjustments' = _before->'adjustments', _label || ': no adjustment');
  PERFORM pg_temp.assert(_after->'transfers' = _before->'transfers', _label || ': no transfer');
  PERFORM pg_temp.assert((_after->'balances') @> (_before->'balances'), _label || ': existing balances unchanged');
  PERFORM pg_temp.assert(NOT EXISTS (SELECT 1 FROM jsonb_each_text(_after->'balances') b
    WHERE NOT (_before->'balances' ? b.key) AND b.value <> '0:1'), _label || ': new balance rows are zero, version 1');
END $$;

-- Count lines a member would send for a location now. The chosen items are entered (and so
-- confirmed); every other line keeps the expected number the form starts at.
CREATE FUNCTION pg_temp.lines(_org integer, _location uuid, _counts jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_agg(jsonb_build_object('inventoryItemId', page_item->>'inventoryItemId',
      'observedVersion', (page_item->>'version')::bigint, 'observedUnassignedLeftAt', page_item->'unassignedLeftAt',
      'countedQuantity', coalesce(_counts->>(page_item->>'inventoryItemId'), page_item->>'quantity'))
      || CASE WHEN _counts ? (page_item->>'inventoryItemId') THEN '{"quantityConfirmed": true}'::jsonb ELSE '{}'::jsonb END)
  FROM jsonb_array_elements(public.get_inventory_count_location(pg_temp.u(_org), _location)->'items') page_item $$;
-- Count a location as _user, setting the given items (by code) to the given quantities.
CREATE FUNCTION pg_temp.count(_user integer, _location text, _counts jsonb, _key text, _org integer DEFAULT 101)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE _by_id jsonb;
BEGIN
  PERFORM pg_temp.as_user(_user);
  SELECT coalesce(jsonb_object_agg(pg_temp.item(key)::text, value), '{}') INTO _by_id FROM jsonb_each(_counts);
  RETURN pg_temp.put('count:' || _key, public.submit_inventory_count(pg_temp.u(_org), pg_temp.loc(_location),
    pg_temp.lines(_org, pg_temp.loc(_location), _by_id), _key, '{}'::jsonb));
END $$;
CREATE FUNCTION pg_temp.line(_key text, _code text)
RETURNS uuid LANGUAGE sql SECURITY DEFINER AS $$
  SELECT id FROM public.inventory_count_lines WHERE count_session_id = (pg_temp.val('count:' || _key)->>'sessionId')::uuid
    AND inventory_item_id = pg_temp.item(_code) $$;
CREATE FUNCTION pg_temp.ev(_line uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT to_jsonb(evaluation) FROM public.inventory_count_line_evaluations evaluation WHERE count_line_id = _line $$;
CREATE FUNCTION pg_temp.dec(_line uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT to_jsonb(decided) FROM public.inventory_count_line_decisions decided WHERE count_line_id = _line $$;
CREATE FUNCTION pg_temp.codes(_line uuid)
RETURNS text[] LANGUAGE sql SECURITY DEFINER AS $$
  SELECT rule_codes FROM public.inventory_count_line_evaluations WHERE count_line_id = _line $$;
CREATE FUNCTION pg_temp.line_adjustments(_line uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$
  SELECT count(*)::integer FROM public.inventory_adjustments WHERE source_type = 'physical_count' AND inventory_count_line_id = _line $$;

-- Put away as _user from Unassigned.
CREATE FUNCTION pg_temp.put_away(_user integer, _code text, _to text, _quantity numeric, _key text, _org integer DEFAULT 101)
RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.as_user(_user);
  RETURN public.put_away_inventory_stock(pg_temp.u(_org), pg_temp.item(_code), pg_temp.loc(_to), _quantity, _key);
END $$;
-- Admin move (owner 1 by default).
CREATE FUNCTION pg_temp.move(_code text, _from uuid, _to uuid, _quantity numeric, _key text, _user integer DEFAULT 1, _org integer DEFAULT 101)
RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.as_user(_user);
  RETURN public.move_inventory_stock(pg_temp.u(_org), pg_temp.item(_code), _from, _to, _quantity, _key);
END $$;
CREATE FUNCTION pg_temp.decide(_user integer, _lines uuid[], _decision text, _key text, _reason text DEFAULT NULL,
  _exceptional boolean DEFAULT false, _org integer DEFAULT 101)
RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.as_user(_user);
  RETURN public.decide_inventory_count_lines(pg_temp.u(_org), _lines, _decision, _reason, _exceptional, _key, NULL);
END $$;
CREATE FUNCTION pg_temp.additional(_user integer, _lines uuid[], _reason text, _key text, _exceptional boolean DEFAULT false,
  _org integer DEFAULT 101)
RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.as_user(_user);
  RETURN public.approve_inventory_count_lines_as_additional(pg_temp.u(_org), _lines, _reason, _exceptional, _key);
END $$;

-- A shelf <code> holding <on_shelf> of a new item <code>, with <in_unassigned> left in Unassigned.
-- Match gains to losses of the same stock (R-5), with the versions the reviewer sees.
CREATE FUNCTION pg_temp.versions(_lines uuid[], _org integer DEFAULT 101)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT coalesce(jsonb_object_agg(line.id, balance.version), '{}') FROM public.inventory_count_lines line
  JOIN public.inventory_location_balances balance ON balance.inventory_item_id = line.inventory_item_id AND balance.inventory_location_id = line.inventory_location_id
  WHERE line.id = ANY (_lines) AND line.organization_id = pg_temp.u(_org) $$;
CREATE FUNCTION pg_temp.settle(_user integer, _gains uuid[], _losses uuid[], _key text, _reason text DEFAULT NULL,
  _exceptional boolean DEFAULT false, _versions jsonb DEFAULT NULL, _org integer DEFAULT 101)
RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.as_user(_user);
  RETURN public.reconcile_inventory_count_lines(pg_temp.u(_org), _gains, _losses, _reason, _exceptional, _key,
    coalesce(_versions, pg_temp.versions(_gains || _losses, _org)));
END $$;
CREATE FUNCTION pg_temp.links(_gain uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT jsonb_agg(jsonb_build_object('loss', loss_count_line_id, 'quantity', trim_scale(quantity), 'by', reconciled_by) ORDER BY quantity DESC)
  FROM public.inventory_count_relocations WHERE gain_count_line_id = _gain $$;
-- Counted per scenario, so one scenario's recount never supersedes another's held line.
CREATE FUNCTION pg_temp.shelf(_code text, _on_shelf numeric, _in_unassigned numeric, _org integer DEFAULT 101)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE _owner integer := CASE _org WHEN 101 THEN 1 WHEN 102 THEN 5 ELSE 8 END;
BEGIN
  PERFORM pg_temp.mkitem(_code, _on_shelf + _in_unassigned, _org);
  -- Another admin adds the OPEN shelves: one person may add 50 locations an hour.
  PERFORM pg_temp.mk(CASE WHEN _code LIKE 'OPEN%' THEN 2 ELSE _owner END, _code, NULL, 'shelf', _org);
  IF _on_shelf > 0 THEN
    PERFORM pg_temp.move(_code, pg_temp.unassigned(pg_temp.u(_org)), pg_temp.loc(_code), _on_shelf, 'shelf-in-' || _code, _owner, _org);
  END IF;
END $$;
-- Count one scenario shelf's own item.
CREATE FUNCTION pg_temp.c(_user integer, _code text, _counted text, _key text, _org integer DEFAULT 101)
RETURNS uuid LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.count(_user, _code, jsonb_build_object(_code, _counted), _key, _org);
  RETURN pg_temp.line(_key, _code);
END $$;
CREATE FUNCTION pg_temp.here(_code text) RETURNS numeric LANGUAGE sql AS $$ SELECT pg_temp.qty(pg_temp.item(_code), pg_temp.loc(_code)) $$;
-- Owner correction at Unassigned.
CREATE FUNCTION pg_temp.fix_unassigned(_code text, _delta numeric)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.as_user(1);
  PERFORM public.adjust_inventory_location_quantity(pg_temp.u(101), pg_temp.item(_code), pg_temp.unassigned(pg_temp.u(101)), _delta, 'Correction');
END $$;
CREATE FUNCTION pg_temp.decisions() RETURNS bigint LANGUAGE sql SECURITY DEFINER AS $$ SELECT count(*) FROM public.inventory_count_line_decisions $$;
CREATE FUNCTION pg_temp.requests()
RETURNS SETOF public.inventory_item_requests LANGUAGE sql SECURITY DEFINER AS $$ SELECT * FROM public.inventory_item_requests $$;
-- No key anywhere in a payload names money, a vendor or an invoice.
CREATE FUNCTION pg_temp.no_money(_payload jsonb) RETURNS boolean LANGUAGE sql AS $$
  SELECT _payload::text !~* '"[^"]*(price|cost|vendor|invoice|budget|amount|spend)[^"]*": ' $$;

-- ---------------------------------------------------------------------------------------
-- Fixtures. A (101): owner 1, admin 2, staff 3, staff 4, admin 7. B (102): owner 5.
-- C (103): owner 8 (the only administrator), staff 9. 6 belongs to nothing.
-- ---------------------------------------------------------------------------------------
INSERT INTO auth.users (id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
SELECT pg_temp.u(n), 'authenticated', 'authenticated', 'phase7g1-' || n || '@example.invalid', '', now(), '{}',
  jsonb_build_object('full_name', 'P7G1 User ' || n), now(), now()
FROM generate_series(1, 9) n;

INSERT INTO public.organizations (id, name, created_by) VALUES
  (pg_temp.u(101), 'Phase 7G.1 Organization', pg_temp.u(1)),
  (pg_temp.u(102), 'Phase 7G.1 Other Organization', pg_temp.u(5)),
  (pg_temp.u(103), 'Phase 7G.1 Single Admin Organization', pg_temp.u(8));

INSERT INTO public.organization_memberships (organization_id, user_id, role, active) VALUES
  (pg_temp.u(101), pg_temp.u(1), 'owner', true),
  (pg_temp.u(101), pg_temp.u(2), 'admin', true),
  (pg_temp.u(101), pg_temp.u(3), 'staff', true),
  (pg_temp.u(101), pg_temp.u(4), 'staff', true),
  (pg_temp.u(101), pg_temp.u(7), 'admin', true),
  (pg_temp.u(102), pg_temp.u(5), 'owner', true),
  (pg_temp.u(103), pg_temp.u(8), 'owner', true),
  (pg_temp.u(103), pg_temp.u(9), 'staff', true);

SELECT public.ensure_inventory_unassigned_location(pg_temp.u(n)) FROM unnest(ARRAY[101, 102, 103]) n;

SET LOCAL ROLE authenticated;

-- ---------------------------------------------------------------------------------------
-- 1. Hierarchy.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.mk(3, 'Training Room', NULL, 'room');
SELECT pg_temp.mk(3, 'Cabinet A', 'Training Room');
SELECT pg_temp.mk(2, 'Shelf 1', 'Cabinet A', 'shelf');
SELECT pg_temp.mk(3, 'Away Cart', NULL, 'cart');
SELECT pg_temp.mk(3, 'Field Bag', NULL, 'bag');
SELECT pg_temp.as_user(3);
SELECT pg_temp.assert(pg_temp.path(pg_temp.loc('Shelf 1')) = 'Training Room › Cabinet A › Shelf 1',
  'path joins names from the top');
SELECT pg_temp.assert((SELECT location_type = 'shelf' AND created_by = pg_temp.u(2) AND parent_id = pg_temp.loc('Cabinet A')
  FROM pg_temp.locations() WHERE id = pg_temp.loc('Shelf 1')), 'type, creator and parent recorded');
-- Sibling names are unique across case and spaces; the same name may sit under another parent.
SELECT pg_temp.expect_error(format($$SELECT public.create_inventory_location(%L, '  cabinet a ', NULL, %L, 'cabinet', 'dup-1')$$,
  pg_temp.u(101), pg_temp.loc('Training Room')), 'A location called cabinet a already exists here', '23505');
SELECT pg_temp.mk(3, 'Cabinet A ', 'Away Cart');
SELECT pg_temp.assert(pg_temp.loc('Cabinet A ') <> pg_temp.loc('Cabinet A'), 'same name under another parent is allowed');
SELECT pg_temp.expect_error($$SELECT public.create_inventory_location(pg_temp.u(101), 'TRAINING ROOM', NULL, NULL, 'room', 'dup-2')$$,
  'already exists here', '23505');
-- The deployed 3-argument create still works for members and lands at the top level.
SELECT pg_temp.put('loc:Legacy Closet', to_jsonb(public.create_inventory_location(pg_temp.u(101), 'Legacy Closet')));
SELECT pg_temp.assert((SELECT parent_id IS NULL AND location_type = 'other' FROM pg_temp.locations() WHERE id = pg_temp.loc('Legacy Closet')),
  'the 3-argument create makes a top-level location');
SELECT pg_temp.expect_error($$SELECT public.create_inventory_location(pg_temp.u(101), 'legacy closet')$$,
  'An inventory location with that name already exists', '23505');
-- Archived siblings still hold their name.
SELECT pg_temp.mk(3, 'Old Kit', NULL, 'kit');
SELECT public.set_inventory_location_active(pg_temp.u(101), pg_temp.loc('Old Kit'), false);
SELECT pg_temp.expect_error($$SELECT public.create_inventory_location(pg_temp.u(101), 'Old Kit', NULL, NULL, 'kit', 'dup-3')$$,
  'already exists here', '23505');
SELECT pg_temp.assert((SELECT archived_at IS NOT NULL AND archived_by = pg_temp.u(3) FROM pg_temp.locations()
  WHERE id = pg_temp.loc('Old Kit')), 'archive stamps who and when');
-- Validation.
SELECT pg_temp.expect_error($$SELECT public.create_inventory_location(pg_temp.u(101), '  ', NULL, NULL, 'cabinet', 'bad-1')$$,
  'Enter a location name', '22023');
SELECT pg_temp.expect_error($$SELECT public.create_inventory_location(pg_temp.u(101), 'X', NULL, NULL, 'warehouse', 'bad-2')$$,
  'Choose a location type', '22023');
SELECT pg_temp.expect_error($$SELECT public.create_inventory_location(pg_temp.u(101), 'X', NULL, NULL, 'cabinet', ' ')$$,
  'A request key is required', '22023');
SELECT pg_temp.expect_error($$SELECT public.create_inventory_location(pg_temp.u(101), 'X', NULL, gen_random_uuid(), 'cabinet', 'bad-3')$$,
  'The parent location was not found', 'P0002');
-- Depth: six levels are allowed, a seventh is refused.
SELECT pg_temp.mk(3, 'L1', NULL, 'facility');
SELECT pg_temp.mk(3, 'L2', 'L1', 'room');
SELECT pg_temp.mk(3, 'L3', 'L2', 'cabinet');
SELECT pg_temp.mk(3, 'L4', 'L3', 'shelf');
SELECT pg_temp.mk(3, 'L5', 'L4', 'bin');
SELECT pg_temp.mk(3, 'L6', 'L5', 'bin');
SELECT pg_temp.expect_error(format($$SELECT public.create_inventory_location(%L, 'L7', NULL, %L, 'bin', 'deep-7')$$,
  pg_temp.u(101), pg_temp.loc('L6')), '6 levels');
-- Moving a subtree of height 3 under a location at depth 4 would need 7 levels.
SELECT pg_temp.mk(3, 'T1', NULL, 'cart');
SELECT pg_temp.mk(3, 'T2', 'T1', 'bin');
SELECT pg_temp.mk(3, 'T3', 'T2', 'bin');
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_location_parent(%L, %L, %L)$$,
  pg_temp.u(101), pg_temp.loc('T1'), pg_temp.loc('L4')), '6 levels');
SELECT pg_temp.assert((public.set_inventory_location_parent(pg_temp.u(101), pg_temp.loc('T1'), pg_temp.loc('L3'))->>'changed')::boolean,
  'a subtree of height 3 fits under depth 3');
SELECT pg_temp.assert(pg_temp.path(pg_temp.loc('T3')) = 'L1 › L2 › L3 › T1 › T2 › T3',
  'the subtree moved with its parent');
SELECT pg_temp.assert(pg_temp.events(pg_temp.loc('T1'), 'moved') = 1, 'a move is recorded');
SELECT pg_temp.assert(NOT (public.set_inventory_location_parent(pg_temp.u(101), pg_temp.loc('T1'), pg_temp.loc('L3'))->>'changed')::boolean,
  'moving to the same parent is a no-op');
-- Cycles.
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_location_parent(%L, %L, %L)$$,
  pg_temp.u(101), pg_temp.loc('T1'), pg_temp.loc('T1')), 'inside itself');
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_location_parent(%L, %L, %L)$$,
  pg_temp.u(101), pg_temp.loc('T1'), pg_temp.loc('T2')), 'inside itself');
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_location_parent(%L, %L, %L)$$,
  pg_temp.u(101), pg_temp.loc('L1'), pg_temp.loc('T3')), 'inside itself');
-- Unassigned is never a parent or a child.
SELECT pg_temp.expect_error(format($$SELECT public.create_inventory_location(%L, 'Under Unassigned', NULL, %L, 'bin', 'un-1')$$,
  pg_temp.u(101), pg_temp.unassigned(pg_temp.u(101))), 'Nothing can be placed inside Unassigned');
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_location_parent(%L, %L, %L)$$,
  pg_temp.u(101), pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('L1')), 'protected');
SELECT pg_temp.expect_error(format($$SELECT public.update_inventory_location_details(%L, %L, 'Renamed', NULL, 'other')$$,
  pg_temp.u(101), pg_temp.unassigned(pg_temp.u(101))), 'protected');
-- Archive and restore across the tree.
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_location_active(%L, %L, false)$$,
  pg_temp.u(101), pg_temp.loc('Training Room')), 'inside');
SELECT public.set_inventory_location_active(pg_temp.u(101), pg_temp.loc('T3'), false);
SELECT public.set_inventory_location_active(pg_temp.u(101), pg_temp.loc('T2'), false);
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_location_active(%L, %L, true)$$,
  pg_temp.u(101), pg_temp.loc('T3')), 'archived');
SELECT pg_temp.expect_error(format($$SELECT public.create_inventory_location(%L, 'Under archived', NULL, %L, 'bin', 'arch-1')$$,
  pg_temp.u(101), pg_temp.loc('T2')), 'archived');
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_location_parent(%L, %L, %L)$$,
  pg_temp.u(101), pg_temp.loc('Field Bag'), pg_temp.loc('T2')), 'archived');
SELECT public.set_inventory_location_active(pg_temp.u(101), pg_temp.loc('T2'), true);
SELECT public.set_inventory_location_active(pg_temp.u(101), pg_temp.loc('T3'), true);
SELECT pg_temp.assert((SELECT archived_at IS NULL AND archived_by IS NULL FROM pg_temp.locations() WHERE id = pg_temp.loc('T3')),
  'restore clears the archive stamp');
SELECT pg_temp.assert(pg_temp.events(pg_temp.loc('T3'), 'archived') = 1 AND pg_temp.events(pg_temp.loc('T3'), 'restored') = 1,
  'archive and restore are recorded');
-- Rename and type changes.
SELECT public.update_inventory_location_details(pg_temp.u(101), pg_temp.loc('Field Bag'), 'Match Bag', 'Away games', 'bag');
SELECT public.update_inventory_location_details(pg_temp.u(101), pg_temp.loc('Field Bag'), 'Match Bag', 'Away games', 'kit');
SELECT pg_temp.assert(pg_temp.events(pg_temp.loc('Field Bag'), 'renamed') = 1 AND pg_temp.events(pg_temp.loc('Field Bag'), 'type_changed') = 1,
  'rename and type change are separate events');
SELECT pg_temp.assert(NOT (public.update_inventory_location_details(pg_temp.u(101), pg_temp.loc('Field Bag'), 'Match Bag', 'Away games', 'kit')->>'changed')::boolean,
  'an unchanged edit writes nothing');
-- Other organizations and non-members.
SELECT pg_temp.as_user(5);
SELECT pg_temp.expect_error($$SELECT public.create_inventory_location(pg_temp.u(101), 'Foreign', NULL, NULL, 'cabinet', 'f-1')$$,
  'Forbidden: organization membership required', '42501');
SELECT pg_temp.expect_error(format($$SELECT public.create_inventory_location(%L, 'Foreign child', NULL, %L, 'cabinet', 'f-2')$$,
  pg_temp.u(102), pg_temp.loc('Training Room')), 'The parent location was not found', 'P0002');
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_location_parent(%L, %L, NULL)$$,
  pg_temp.u(102), pg_temp.loc('Cabinet A')), 'Inventory location not found', 'P0002');
SELECT pg_temp.as_user(6);
SELECT pg_temp.expect_error(format($$SELECT public.update_inventory_location_details(%L, %L, 'X', NULL, 'other')$$,
  pg_temp.u(101), pg_temp.loc('Cabinet A')), 'Forbidden: organization membership required', '42501');
-- Direct writes still fail.
SELECT pg_temp.expect_error($$UPDATE public.inventory_locations SET parent_id = NULL$$, 'permission denied');
RESET ROLE;
-- The tree trigger also holds for privileged writers.
SELECT pg_temp.expect_error(format($$UPDATE public.inventory_locations SET parent_id = %L WHERE id = %L$$,
  pg_temp.loc('T3'), pg_temp.loc('L1')), 'inside itself');
SELECT pg_temp.expect_error(format($$UPDATE public.inventory_locations SET parent_id = %L WHERE id = %L$$,
  pg_temp.loc('Cabinet A'), pg_temp.unassigned(pg_temp.u(101))), 'Unassigned');

SET LOCAL ROLE authenticated;

-- ---------------------------------------------------------------------------------------
-- 2. Create: idempotent by key; 50 per member per hour.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.as_user(3);
SELECT pg_temp.put('replay1', public.create_inventory_location(pg_temp.u(101), 'Replay Bin', 'Blue', pg_temp.loc('Shelf 1'), 'bin', 'rk-1'));
SELECT pg_temp.put('replay2', public.create_inventory_location(pg_temp.u(101), 'Replay Bin', 'Blue', pg_temp.loc('Shelf 1'), 'bin', 'rk-1'));
SELECT pg_temp.assert(pg_temp.val('replay1')->>'locationId' = pg_temp.val('replay2')->>'locationId'
  AND NOT (pg_temp.val('replay1')->>'replayed')::boolean AND (pg_temp.val('replay2')->>'replayed')::boolean
  AND pg_temp.val('replay2')->>'path' = 'Training Room › Cabinet A › Shelf 1 › Replay Bin', 'same key and payload replays');
SELECT pg_temp.expect_error(format($$SELECT public.create_inventory_location(%L, 'Replay Bin', 'Red', %L, 'bin', 'rk-1')$$,
  pg_temp.u(101), pg_temp.loc('Shelf 1')), 'already used for a different location', '23505');
SELECT pg_temp.assert((SELECT count(*) FROM pg_temp.locations() WHERE name = 'Replay Bin') = 1, 'one location for the key');
SELECT pg_temp.mk(3, 'Rate Room', NULL, 'room');
SELECT pg_temp.as_user(4);
SELECT public.create_inventory_location(pg_temp.u(101), 'Rate ' || n, NULL, pg_temp.loc('Rate Room'), 'bin', 'rate-' || n)
FROM generate_series(1, 50) n;
SELECT pg_temp.expect_error(format($$SELECT public.create_inventory_location(%L, 'Rate 51', NULL, %L, 'bin', 'rate-51')$$,
  pg_temp.u(101), pg_temp.loc('Rate Room')), 'You have added 50 locations in the last hour', '55000');
SELECT pg_temp.assert((public.create_inventory_location(pg_temp.u(101), 'Rate 1', NULL, pg_temp.loc('Rate Room'), 'bin', 'rate-1')->>'replayed')::boolean,
  'a retry still replays at the limit');
SELECT pg_temp.as_user(3);
SELECT pg_temp.assert((public.create_inventory_location(pg_temp.u(101), 'Rate 51', NULL, pg_temp.loc('Rate Room'), 'bin', 'rate-51b')->>'locationId') IS NOT NULL,
  'the limit is per member');

-- ---------------------------------------------------------------------------------------
-- 3. I1: setup changes no quantity, balance, version, adjustment or transfer.
-- ---------------------------------------------------------------------------------------
RESET ROLE;
SELECT pg_temp.mkitem('I1', 10);
SELECT pg_temp.mkitem('I1B', 0);
SET LOCAL ROLE authenticated;
SELECT pg_temp.move('I1', pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('Cabinet A'), 4, 'i1-in');
SELECT pg_temp.put('i1', pg_temp.ledger());
SELECT pg_temp.as_user(3);
SELECT pg_temp.mk(3, 'I1 Bin', 'Cabinet A', 'bin');
SELECT pg_temp.i1(pg_temp.val('i1'), 'create');
SELECT public.update_inventory_location_details(pg_temp.u(101), pg_temp.loc('I1 Bin'), 'I1 Bin Renamed', NULL, 'bin');
SELECT pg_temp.i1(pg_temp.val('i1'), 'rename');
SELECT public.update_inventory_location_details(pg_temp.u(101), pg_temp.loc('I1 Bin'), 'I1 Bin Renamed', NULL, 'fridge');
SELECT pg_temp.i1(pg_temp.val('i1'), 'type');
SELECT public.set_inventory_location_parent(pg_temp.u(101), pg_temp.loc('I1 Bin'), pg_temp.loc('Away Cart'));
SELECT pg_temp.i1(pg_temp.val('i1'), 're-parent');
SELECT public.set_inventory_location_active(pg_temp.u(101), pg_temp.loc('I1 Bin'), false);
SELECT pg_temp.i1(pg_temp.val('i1'), 'archive empty');
SELECT public.set_inventory_location_active(pg_temp.u(101), pg_temp.loc('I1 Bin'), true);
SELECT pg_temp.i1(pg_temp.val('i1'), 'restore');
SELECT public.assign_inventory_location_items(pg_temp.u(101), pg_temp.loc('I1 Bin'), ARRAY[pg_temp.item('I1'), pg_temp.item('I1B')]);
SELECT pg_temp.i1(pg_temp.val('i1'), 'assign');
SELECT pg_temp.assert(pg_temp.qty(pg_temp.item('I1'), pg_temp.loc('I1 Bin')) = 0 AND pg_temp.ver(pg_temp.item('I1'), pg_temp.loc('I1 Bin')) = 1,
  'assignment created a zero, version-1 row');
SELECT public.unassign_inventory_location_item(pg_temp.u(101), pg_temp.loc('I1 Bin'), pg_temp.item('I1B'), false);
SELECT pg_temp.i1(pg_temp.val('i1'), 'unassign');
SELECT public.set_inventory_replenishment_rule(pg_temp.u(101), pg_temp.item('I1B'), pg_temp.loc('Field Bag'), 1, 3);
SELECT pg_temp.i1(pg_temp.val('i1'), 'rule set');
SELECT pg_temp.put('i1label', public.issue_inventory_location_label(pg_temp.u(101), pg_temp.loc('I1 Bin')));
SELECT pg_temp.i1(pg_temp.val('i1'), 'label issue');
SELECT pg_temp.as_user(2);
SELECT public.replace_inventory_location_labels(pg_temp.u(101), pg_temp.loc('I1 Bin'));
SELECT pg_temp.i1(pg_temp.val('i1'), 'label replace');
SELECT public.revoke_inventory_location_labels(pg_temp.u(101), pg_temp.loc('I1 Bin'));
SELECT pg_temp.i1(pg_temp.val('i1'), 'label revoke');

-- ---------------------------------------------------------------------------------------
-- 4. Assignment.
-- ---------------------------------------------------------------------------------------
RESET ROLE;
SELECT pg_temp.mkitem('AS1', 5);
SELECT pg_temp.mkitem('AS2', 0);
SELECT pg_temp.mkitem('AS_OFF', 0, 101, false);
SELECT pg_temp.mkitem('AS_B', 0, 102);
SET LOCAL ROLE authenticated;
-- Stock arriving assigns its product; the row then outlives the stock.
SELECT pg_temp.move('AS1', pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('Shelf 1'), 2, 'as1-in');
SELECT pg_temp.assert(pg_temp.assigned(pg_temp.item('AS1'), pg_temp.loc('Shelf 1')), 'arriving stock assigns its product');
SELECT pg_temp.assert(pg_temp.assignment(pg_temp.item('AS1'), pg_temp.loc('Shelf 1'))->>'source' = 'stock_arrived'
  AND pg_temp.assignment(pg_temp.item('AS1'), pg_temp.loc('Shelf 1'))->>'assigned_by' = pg_temp.u(1)::text, 'source and actor recorded');
SELECT pg_temp.move('AS1', pg_temp.loc('Shelf 1'), pg_temp.unassigned(pg_temp.u(101)), 2, 'as1-out');
SELECT pg_temp.assert(pg_temp.assigned(pg_temp.item('AS1'), pg_temp.loc('Shelf 1')), 'the assignment outlives the stock');
-- Unassign, then assign again: the row reactivates and the zero balance row is kept as it is.
SELECT pg_temp.as_user(3);
SELECT pg_temp.put('as1ver', to_jsonb(pg_temp.ver(pg_temp.item('AS1'), pg_temp.loc('Shelf 1'))));
SELECT pg_temp.assert((public.unassign_inventory_location_item(pg_temp.u(101), pg_temp.loc('Shelf 1'), pg_temp.item('AS1'), false)->>'changed')::boolean,
  'staff remove an empty product');
SELECT pg_temp.assert(NOT pg_temp.assigned(pg_temp.item('AS1'), pg_temp.loc('Shelf 1')), 'removed');
SELECT pg_temp.assert(NOT (public.unassign_inventory_location_item(pg_temp.u(101), pg_temp.loc('Shelf 1'), pg_temp.item('AS1'), false)->>'changed')::boolean,
  'removing again is a no-op');
SELECT pg_temp.put('assign1', public.assign_inventory_location_items(pg_temp.u(101), pg_temp.loc('Shelf 1'),
  ARRAY[pg_temp.item('AS1'), pg_temp.item('AS2'), pg_temp.item('AS2')]));
SELECT pg_temp.assert(jsonb_array_length(pg_temp.val('assign1')->'assigned') = 2 AND pg_temp.val('assign1')->'alreadyAssigned' = '[]',
  'duplicates in one call count once');
SELECT pg_temp.assert(pg_temp.ver(pg_temp.item('AS1'), pg_temp.loc('Shelf 1')) = (pg_temp.val('as1ver') #>> '{}')::bigint
  AND pg_temp.qty(pg_temp.item('AS1'), pg_temp.loc('Shelf 1')) = 0, 'reassigning keeps the existing row and version');
SELECT pg_temp.assert(pg_temp.assignment(pg_temp.item('AS1'), pg_temp.loc('Shelf 1'))->>'source' = 'manual', 'reactivated as manual');
SELECT pg_temp.assert(pg_temp.val('assign1')->'alreadyAssigned' = '[]'
  AND public.assign_inventory_location_items(pg_temp.u(101), pg_temp.loc('Shelf 1'), ARRAY[pg_temp.item('AS2')])->'alreadyAssigned'
      = jsonb_build_array(pg_temp.item('AS2')), 'assigning again reports it as already assigned');
SELECT pg_temp.assert(pg_temp.events(pg_temp.loc('Shelf 1'), 'product_assigned') = 3 AND pg_temp.events(pg_temp.loc('Shelf 1'), 'product_unassigned') = 1,
  'assignment events: arrival, reassign, AS2');
-- Validation.
SELECT pg_temp.expect_error(format($$SELECT public.assign_inventory_location_items(%L, %L, '{}')$$, pg_temp.u(101), pg_temp.loc('Shelf 1')),
  'Choose between 1 and 100 products', '22023');
SELECT pg_temp.expect_error(format($$SELECT public.assign_inventory_location_items(%L, %L, (SELECT array_agg(gen_random_uuid()) FROM generate_series(1, 101)))$$,
  pg_temp.u(101), pg_temp.loc('Shelf 1')), 'Choose between 1 and 100 products', '22023');
SELECT pg_temp.expect_error(format($$SELECT public.assign_inventory_location_items(%L, %L, ARRAY[%L::uuid])$$,
  pg_temp.u(101), pg_temp.loc('Shelf 1'), pg_temp.item('AS_OFF')), 'not in your inventory', 'P0002');
SELECT pg_temp.expect_error(format($$SELECT public.assign_inventory_location_items(%L, %L, ARRAY[%L::uuid])$$,
  pg_temp.u(101), pg_temp.loc('Shelf 1'), pg_temp.item('AS_B')), 'not in your inventory', 'P0002');
SELECT pg_temp.expect_error(format($$SELECT public.assign_inventory_location_items(%L, %L, ARRAY[%L::uuid])$$,
  pg_temp.u(101), pg_temp.unassigned(pg_temp.u(101)), pg_temp.item('AS2')), 'storage locations only', '22023');
SELECT pg_temp.expect_error(format($$SELECT public.assign_inventory_location_items(%L, %L, ARRAY[%L::uuid])$$,
  pg_temp.u(101), pg_temp.loc('Old Kit'), pg_temp.item('AS2')), 'archived', '55000');
SELECT pg_temp.as_user(5);
SELECT pg_temp.expect_error(format($$SELECT public.assign_inventory_location_items(%L, %L, ARRAY[%L::uuid])$$,
  pg_temp.u(102), pg_temp.loc('Shelf 1'), pg_temp.item('AS_B')), 'Inventory location not found', 'P0002');
-- Removal is refused while stock is there, and Staff cannot remove a product that has an enabled rule.
SELECT pg_temp.move('AS1', pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('Shelf 1'), 1, 'as1-in-2');
SELECT pg_temp.as_user(3);
SELECT pg_temp.expect_error(format($$SELECT public.unassign_inventory_location_item(%L, %L, %L, false)$$,
  pg_temp.u(101), pg_temp.loc('Shelf 1'), pg_temp.item('AS1')), 'Shelf 1 still has 1 each of P7G1 AS1', '55000');
SELECT public.set_inventory_replenishment_rule(pg_temp.u(101), pg_temp.item('AS2'), pg_temp.loc('Shelf 1'), 1, 2);
SELECT pg_temp.expect_error(format($$SELECT public.unassign_inventory_location_item(%L, %L, %L, true)$$,
  pg_temp.u(101), pg_temp.loc('Shelf 1'), pg_temp.item('AS2')), 'Ask an admin to remove it', '42501');
SELECT pg_temp.as_user(2);
SELECT pg_temp.expect_error(format($$SELECT public.unassign_inventory_location_item(%L, %L, %L, false)$$,
  pg_temp.u(101), pg_temp.loc('Shelf 1'), pg_temp.item('AS2')), 'Turn it off to remove the product', '55000');
SELECT pg_temp.assert((public.unassign_inventory_location_item(pg_temp.u(101), pg_temp.loc('Shelf 1'), pg_temp.item('AS2'), true)->>'changed')::boolean,
  'an admin removes the product and turns its rule off in one step');
SELECT pg_temp.assert(NOT (SELECT enabled FROM pg_temp.rules() WHERE inventory_item_id = pg_temp.item('AS2') AND inventory_location_id = pg_temp.loc('Shelf 1')),
  'the rule is off');
SELECT pg_temp.assert(pg_temp.events(pg_temp.loc('Shelf 1'), 'rule_disabled') = 1, 'rule removal is recorded');


-- ---------------------------------------------------------------------------------------
-- 5. What a count expects: assigned active items (even at zero) and anything with stock.
--    (Backfill equality for pre-existing data is the migration's own postcheck.)
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.mk(1, 'Expect Shelf', NULL, 'shelf');
RESET ROLE;
SELECT pg_temp.mkitem('E_ZERO', 0);
SELECT pg_temp.mkitem('E_ARCH', 3);
SELECT pg_temp.mkitem('E_GONE', 2);
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(3);
SELECT public.assign_inventory_location_items(pg_temp.u(101), pg_temp.loc('Expect Shelf'), ARRAY[pg_temp.item('E_ZERO')]);
SELECT pg_temp.move('E_ARCH', pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('Expect Shelf'), 3, 'e-arch-in');
SELECT pg_temp.move('E_GONE', pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('Expect Shelf'), 2, 'e-gone-in');
SELECT pg_temp.move('E_GONE', pg_temp.loc('Expect Shelf'), pg_temp.unassigned(pg_temp.u(101)), 2, 'e-gone-out');
SELECT pg_temp.as_user(3);
SELECT public.unassign_inventory_location_item(pg_temp.u(101), pg_temp.loc('Expect Shelf'), pg_temp.item('E_GONE'), false);
RESET ROLE;
UPDATE public.inventory_items SET active = false WHERE id = pg_temp.item('E_ARCH');
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(3);
SELECT pg_temp.assert((SELECT array_agg(item->>'name' ORDER BY item->>'name')
  FROM jsonb_array_elements(public.get_inventory_count_location(pg_temp.u(101), pg_temp.loc('Expect Shelf'))->'items') item)
  = ARRAY['P7G1 E_ARCH', 'P7G1 E_ZERO'], 'assigned zero item and archived item with stock are counted; the removed empty one is not');
SELECT pg_temp.assert(pg_temp.qty(pg_temp.item('E_GONE'), pg_temp.loc('Expect Shelf')) = 0, 'its zero row stays, uncounted');

-- ---------------------------------------------------------------------------------------
-- 6. Put-away: Unassigned to storage only; idempotent; assigns; no adjustment.
-- ---------------------------------------------------------------------------------------
RESET ROLE;
SELECT pg_temp.mkitem('P1', 10);
SELECT pg_temp.mkitem('P_B', 4, 102);
SET LOCAL ROLE authenticated;
SELECT pg_temp.put('pa_before', pg_temp.ledger());
SELECT pg_temp.put('pa1', pg_temp.put_away(3, 'P1', 'Away Cart', 3, 'pa-1'));
SELECT pg_temp.assert(NOT (pg_temp.val('pa1')->>'replayed')::boolean AND pg_temp.val('pa1')->>'unassignedQuantity' = '7'
  AND pg_temp.val('pa1')->>'locationQuantity' = '3' AND pg_temp.val('pa1')->>'unit' = 'each'
  AND pg_temp.val('pa1')->>'locationPath' = 'Away Cart', 'put-away result');
SELECT pg_temp.assert(pg_temp.total(pg_temp.item('P1')) = 10, 'organization total unchanged');
SELECT pg_temp.assert(pg_temp.ledger()->'adjustments' = pg_temp.val('pa_before')->'adjustments', 'no adjustment row');
SELECT pg_temp.assert((SELECT source = 'put_away' AND created_by = pg_temp.u(3) AND quantity = 3
  FROM pg_temp.transfers() WHERE id = (pg_temp.val('pa1')->>'transferId')::uuid), 'one put_away transfer by the staff member');
SELECT pg_temp.assert(pg_temp.assigned(pg_temp.item('P1'), pg_temp.loc('Away Cart'))
  AND pg_temp.assignment(pg_temp.item('P1'), pg_temp.loc('Away Cart'))->>'source' = 'stock_arrived', 'the destination is assigned');
SELECT pg_temp.assert(pg_temp.events(pg_temp.loc('Away Cart'), 'stock_put_away') = 1, 'put-away is recorded');
SELECT pg_temp.put('pa1r', pg_temp.put_away(3, 'P1', 'Away Cart', 3, 'pa-1'));
SELECT pg_temp.assert((pg_temp.val('pa1r')->>'replayed')::boolean AND pg_temp.val('pa1r')->>'transferId' = pg_temp.val('pa1')->>'transferId'
  AND pg_temp.qty(pg_temp.item('P1'), pg_temp.loc('Away Cart')) = 3 AND pg_temp.events(pg_temp.loc('Away Cart'), 'stock_put_away') = 1,
  'a retry replays without moving or recording again');
SELECT pg_temp.expect_error($$SELECT pg_temp.put_away(3, 'P1', 'Away Cart', 2, 'pa-1')$$, 'already used for a different move', '23505');
SELECT pg_temp.expect_error($$SELECT pg_temp.put_away(3, 'P1', 'Shelf 1', 3, 'pa-1')$$, 'already used for a different move', '23505');
SELECT pg_temp.expect_error(format($$SELECT public.put_away_inventory_stock(%L, %L, %L, 1, 'pa-2')$$,
  pg_temp.u(101), pg_temp.item('P1'), pg_temp.unassigned(pg_temp.u(101))), 'Choose a cabinet, shelf or other storage location', '22023');
SELECT pg_temp.expect_error($$SELECT pg_temp.put_away(3, 'P1', 'Old Kit', 1, 'pa-3')$$, 'Old Kit is archived', '55000');
SELECT pg_temp.expect_error($$SELECT pg_temp.put_away(3, 'P1', 'Away Cart', 8, 'pa-4')$$, 'Unassigned has only 7 each of P7G1 P1', '23514');
SELECT pg_temp.expect_error($$SELECT pg_temp.put_away(3, 'P1', 'Away Cart', 0, 'pa-5')$$, 'greater than zero', '22023');
SELECT pg_temp.expect_error($$SELECT pg_temp.put_away(3, 'P1', 'Away Cart', -1, 'pa-6')$$, 'greater than zero', '22023');
SELECT pg_temp.expect_error($$SELECT pg_temp.put_away(3, 'P1', 'Away Cart', 0.0000001, 'pa-7')$$, 'six decimal places', '22023');
SELECT pg_temp.assert(pg_temp.put_away(4, 'P1', 'Away Cart', 0.000001, 'pa-8')->>'locationQuantity' = '3.000001', 'six decimal places move');
SELECT pg_temp.expect_error($$SELECT pg_temp.put_away(3, 'P_B', 'Away Cart', 1, 'pa-9')$$, 'Inventory item not found', 'P0002');
SELECT pg_temp.as_user(5);
SELECT pg_temp.expect_error(format($$SELECT public.put_away_inventory_stock(%L, %L, %L, 1, 'pa-10')$$,
  pg_temp.u(101), pg_temp.item('P1'), pg_temp.loc('Away Cart')), 'Forbidden: organization membership required', '42501');
SELECT pg_temp.expect_error(format($$SELECT public.put_away_inventory_stock(%L, %L, %L, 1, 'pa-11')$$,
  pg_temp.u(102), pg_temp.item('P_B'), pg_temp.loc('Away Cart')), 'Location not found', 'P0002');
-- Staff move only through put-away.
SELECT pg_temp.expect_error($$SELECT pg_temp.move('P1', pg_temp.loc('Away Cart'), pg_temp.loc('Shelf 1'), 1, 'staff-move', 3)$$,
  'Forbidden: owner or admin access required', '42501');
SELECT pg_temp.as_user(2);
SELECT pg_temp.expect_error(format($$SELECT public.move_inventory_stock(%L, %L, %L, %L, 1, 'admin-bad-source', 'put_away')$$,
  pg_temp.u(101), pg_temp.item('P1'), pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('Shelf 1')), 'Unknown move source', '22023');

-- ---------------------------------------------------------------------------------------
-- 7. Archive with stock: everything moves to one place and the location archives, or nothing.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.mk(3, 'Archive Me', NULL, 'cabinet');
RESET ROLE;
SELECT pg_temp.mkitem('AR1', 3);
SELECT pg_temp.mkitem('AR2', 2.5);
SET LOCAL ROLE authenticated;
SELECT pg_temp.move('AR1', pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('Archive Me'), 3, 'ar1-in');
SELECT pg_temp.move('AR2', pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('Archive Me'), 2.5, 'ar2-in');
SELECT pg_temp.as_user(3);
SELECT pg_temp.expect_error(format($$SELECT public.archive_inventory_location(%L, %L, NULL, 'arch-1')$$,
  pg_temp.u(101), pg_temp.loc('Archive Me')), 'Archive Me still holds stock. Choose where it goes.', '22023');
SELECT pg_temp.expect_error(format($$SELECT public.archive_inventory_location(%L, %L, %L, 'arch-1')$$,
  pg_temp.u(101), pg_temp.loc('Archive Me'), pg_temp.unassigned(pg_temp.u(101))), 'Choose a cabinet, shelf or other storage location', '42501');
SELECT pg_temp.expect_error(format($$SELECT public.archive_inventory_location(%L, %L, %L, 'arch-1')$$,
  pg_temp.u(101), pg_temp.loc('Archive Me'), pg_temp.loc('Archive Me')), 'Choose a different location', '22023');
SELECT pg_temp.expect_error(format($$SELECT public.archive_inventory_location(%L, %L, %L, 'arch-1')$$,
  pg_temp.u(101), pg_temp.loc('Archive Me'), pg_temp.loc('Old Kit')), 'Old Kit is archived', '55000');
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_location_active(%L, %L, false)$$,
  pg_temp.u(101), pg_temp.loc('Archive Me')), 'stock');
-- A failure part-way through undoes every move.
RESET ROLE;
CREATE FUNCTION pg_temp.fail_ar2() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.inventory_item_id = pg_temp.item('AR2') THEN RAISE EXCEPTION 'induced failure on the second item'; END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER phase7g1_fail_ar2 BEFORE INSERT ON public.inventory_transfers FOR EACH ROW EXECUTE FUNCTION pg_temp.fail_ar2();
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(3);
SELECT pg_temp.put('arch_before', pg_temp.ledger());
SELECT pg_temp.expect_error(format($$SELECT public.archive_inventory_location(%L, %L, %L, 'arch-1')$$,
  pg_temp.u(101), pg_temp.loc('Archive Me'), pg_temp.loc('Away Cart')), 'induced failure on the second item');
SELECT pg_temp.assert(pg_temp.ledger() = pg_temp.val('arch_before'), 'nothing moved');
SELECT pg_temp.assert((SELECT active FROM pg_temp.locations() WHERE id = pg_temp.loc('Archive Me')), 'still active');
RESET ROLE;
DROP TRIGGER phase7g1_fail_ar2 ON public.inventory_transfers;
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(3);
SELECT pg_temp.put('arch1', public.archive_inventory_location(pg_temp.u(101), pg_temp.loc('Archive Me'), pg_temp.loc('Away Cart'), 'arch-1'));
SELECT pg_temp.assert((pg_temp.val('arch1')->>'archived')::boolean AND NOT (pg_temp.val('arch1')->>'replayed')::boolean
  AND jsonb_array_length(pg_temp.val('arch1')->'moved') = 2, 'two products moved and the location archived');
SELECT pg_temp.assert((SELECT NOT active AND archived_by = pg_temp.u(3) AND archived_at IS NOT NULL FROM pg_temp.locations()
  WHERE id = pg_temp.loc('Archive Me')), 'archived by the staff member');
SELECT pg_temp.assert(pg_temp.qty(pg_temp.item('AR1'), pg_temp.loc('Archive Me')) = 0 AND pg_temp.qty(pg_temp.item('AR2'), pg_temp.loc('Archive Me')) = 0
  AND pg_temp.qty(pg_temp.item('AR1'), pg_temp.loc('Away Cart')) = 3 AND pg_temp.qty(pg_temp.item('AR2'), pg_temp.loc('Away Cart')) = 2.5,
  'stock moved to Away Cart');
SELECT pg_temp.assert(pg_temp.total(pg_temp.item('AR1')) = 3 AND pg_temp.total(pg_temp.item('AR2')) = 2.5, 'totals unchanged');
SELECT pg_temp.assert(pg_temp.ledger()->'adjustments' = pg_temp.val('arch_before')->'adjustments', 'no adjustment');
SELECT pg_temp.assert((SELECT count(*) = 2 AND bool_and(source = 'archive_resolution') AND bool_and(idempotency_key LIKE 'arch-1:%')
  FROM pg_temp.transfers() WHERE from_inventory_location_id = pg_temp.loc('Archive Me') AND source = 'archive_resolution'),
  'one archive_resolution transfer per product');
SELECT pg_temp.assert(pg_temp.assigned(pg_temp.item('AR1'), pg_temp.loc('Away Cart')), 'destination assigned');
SELECT pg_temp.assert(pg_temp.events(pg_temp.loc('Archive Me'), 'archive_resolution') = 2 AND pg_temp.events(pg_temp.loc('Away Cart'), 'archive_resolution') = 2
  AND pg_temp.events(pg_temp.loc('Archive Me'), 'archived') = 1, 'both sides record the resolution');
SELECT pg_temp.put('arch1r', public.archive_inventory_location(pg_temp.u(101), pg_temp.loc('Archive Me'), pg_temp.loc('Away Cart'), 'arch-1'));
SELECT pg_temp.assert((pg_temp.val('arch1r')->>'replayed')::boolean AND pg_temp.val('arch1r')->'moved' = pg_temp.val('arch1')->'moved',
  'a retry reports the same outcome');
-- Admins may send the stock to Unassigned.
SELECT pg_temp.mk(3, 'Archive Admin', NULL, 'cart');
SELECT pg_temp.move('AR1', pg_temp.loc('Away Cart'), pg_temp.loc('Archive Admin'), 1, 'ar1-admin');
SELECT pg_temp.as_user(2);
SELECT pg_temp.assert((public.archive_inventory_location(pg_temp.u(101), pg_temp.loc('Archive Admin'), pg_temp.unassigned(pg_temp.u(101)), 'arch-2')->>'archived')::boolean
  AND pg_temp.qty(pg_temp.item('AR1'), pg_temp.unassigned(pg_temp.u(101))) = 1, 'admin archives to Unassigned');
-- An empty location archives with no destination.
SELECT pg_temp.mk(3, 'Archive Empty', NULL, 'bin');
SELECT pg_temp.as_user(3);
SELECT pg_temp.assert(public.archive_inventory_location(pg_temp.u(101), pg_temp.loc('Archive Empty'), NULL, 'arch-3')->'moved' = '[]',
  'empty location archives');

-- ---------------------------------------------------------------------------------------
-- 8. Labels: members issue (10 working labels at most); admins revoke and replace.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.mk(3, 'Label Loc', 'Training Room', 'fridge');
SELECT pg_temp.as_user(3);
SELECT pg_temp.put('lab' || n, public.issue_inventory_location_label(pg_temp.u(101), pg_temp.loc('Label Loc'))) FROM generate_series(1, 10) n;
SELECT pg_temp.assert(pg_temp.val('lab1')->>'locationPath' = 'Training Room › Label Loc'
  AND pg_temp.val('lab1')->>'token' ~ '^[A-Za-z0-9_-]{43}$', 'issue returns the token and path');
SELECT pg_temp.expect_error(format($$SELECT public.issue_inventory_location_label(%L, %L)$$, pg_temp.u(101), pg_temp.loc('Label Loc')),
  'Label Loc has 10 working labels', '55000');
SELECT pg_temp.assert(pg_temp.events(pg_temp.loc('Label Loc'), 'label_issued') = 10, 'every issue is recorded');
SELECT pg_temp.expect_error(format($$SELECT public.revoke_inventory_location_labels(%L, %L)$$, pg_temp.u(101), pg_temp.loc('Label Loc')),
  'Forbidden: owner or admin access required', '42501');
SELECT pg_temp.expect_error(format($$SELECT public.replace_inventory_location_labels(%L, %L)$$, pg_temp.u(101), pg_temp.loc('Label Loc')),
  'Forbidden: owner or admin access required', '42501');
SELECT pg_temp.expect_error(format($$SELECT * FROM public.list_inventory_location_count_status(%L)$$, pg_temp.u(101)),
  'Forbidden: owner or admin access required', '42501');
-- The resolver: path for members, nothing for others.
SELECT pg_temp.assert(public.resolve_inventory_count_label(pg_temp.val('lab1')->>'token') = jsonb_build_object('status', 'available',
  'organizationId', pg_temp.u(101), 'locationId', pg_temp.loc('Label Loc'), 'locationName', 'Label Loc',
  'locationPath', 'Training Room › Label Loc'), 'members resolve with the path');
SELECT pg_temp.as_user(5);
SELECT pg_temp.assert(public.resolve_inventory_count_label(pg_temp.val('lab1')->>'token') = '{"status": "unavailable"}', 'others learn nothing');
SELECT pg_temp.as_user(2);
SELECT pg_temp.put('labr', public.replace_inventory_location_labels(pg_temp.u(101), pg_temp.loc('Label Loc')));
SELECT pg_temp.assert((pg_temp.val('labr')->>'revokedCount')::int = 10 AND pg_temp.events(pg_temp.loc('Label Loc'), 'labels_replaced') = 1,
  'admin replaces all ten');
SELECT pg_temp.assert(public.resolve_inventory_count_label(pg_temp.val('lab1')->>'token') = '{"status": "replaced"}', 'old label replaced');
SELECT pg_temp.assert(public.revoke_inventory_location_labels(pg_temp.u(101), pg_temp.loc('Label Loc')) = 1
  AND pg_temp.events(pg_temp.loc('Label Loc'), 'labels_revoked') = 1, 'admin revokes');
SELECT pg_temp.assert(public.revoke_inventory_location_labels(pg_temp.u(101), pg_temp.loc('Label Loc')) = 0
  AND pg_temp.events(pg_temp.loc('Label Loc'), 'labels_revoked') = 1, 'nothing to revoke records nothing');
-- An archived location's label tells members which location it was.
SELECT pg_temp.as_user(3);
SELECT pg_temp.put('labarch', public.issue_inventory_location_label(pg_temp.u(101), pg_temp.loc('Label Loc')));
SELECT public.set_inventory_location_active(pg_temp.u(101), pg_temp.loc('Label Loc'), false);
SELECT pg_temp.assert(public.resolve_inventory_count_label(pg_temp.val('labarch')->>'token') = jsonb_build_object('status', 'location_unavailable',
  'archived', true, 'organizationId', pg_temp.u(101), 'locationId', pg_temp.loc('Label Loc'), 'locationName', 'Label Loc',
  'parentActive', true), 'archived location: members see which one');
SELECT pg_temp.as_user(5);
SELECT pg_temp.assert(public.resolve_inventory_count_label(pg_temp.val('labarch')->>'token') = '{"status": "unavailable"}',
  'archived location stays opaque to others');
SELECT pg_temp.as_user(3);
SELECT pg_temp.expect_error(format($$SELECT public.issue_inventory_location_label(%L, %L)$$, pg_temp.u(101), pg_temp.loc('Label Loc')),
  'Restore Label Loc', '55000');
SELECT public.set_inventory_location_active(pg_temp.u(101), pg_temp.loc('Label Loc'), true);

-- ---------------------------------------------------------------------------------------
-- 9. Rules: any member sets them; a rule assigns its product; stale writes are refused.
-- ---------------------------------------------------------------------------------------
RESET ROLE;
SELECT pg_temp.mkitem('R1', 0);
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(3);
SELECT pg_temp.put('rule1', public.set_inventory_replenishment_rule(pg_temp.u(101), pg_temp.item('R1'), pg_temp.loc('Label Loc'), 2, 6));
SELECT pg_temp.assert((pg_temp.val('rule1')->>'created')::boolean AND pg_temp.assigned(pg_temp.item('R1'), pg_temp.loc('Label Loc'))
  AND pg_temp.assignment(pg_temp.item('R1'), pg_temp.loc('Label Loc'))->>'source' = 'rule', 'a staff rule assigns its product');
SELECT pg_temp.assert(pg_temp.events(pg_temp.loc('Label Loc'), 'rule_set') = 1, 'the rule is recorded');
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_replenishment_rule(%L, %L, %L, 1, 2)$$,
  pg_temp.u(101), pg_temp.item('R1'), pg_temp.loc('Label Loc')), 'already has a replenishment rule', '23505');
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_replenishment_rule(%L, %L, %L, 1, 2, %L)$$,
  pg_temp.u(101), pg_temp.item('R1'), pg_temp.loc('Label Loc'), '2000-01-01'), 'changed since you opened it', '55000');
SELECT pg_temp.assert(public.set_inventory_replenishment_rule(pg_temp.u(101), pg_temp.item('R1'), pg_temp.loc('Label Loc'), 1, 4,
  (pg_temp.val('rule1')->>'updatedAt')::timestamptz)->>'targetQuantity' = '4', 'staff edit the rule');
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_replenishment_rule_enabled(%L, %L, false, %L)$$,
  pg_temp.u(101), pg_temp.val('rule1')->>'ruleId', '2000-01-01'), 'changed since you opened it', '55000');
SELECT pg_temp.assert(NOT (public.set_inventory_replenishment_rule_enabled(pg_temp.u(101), (pg_temp.val('rule1')->>'ruleId')::uuid, false,
  (SELECT updated_at FROM pg_temp.rules() WHERE id = (pg_temp.val('rule1')->>'ruleId')::uuid))->>'enabled')::boolean
  AND pg_temp.events(pg_temp.loc('Label Loc'), 'rule_disabled') = 1, 'staff turn a rule off');
SELECT pg_temp.expect_error(format($$SELECT public.set_inventory_replenishment_rule(%L, %L, %L, 1, 2)$$,
  pg_temp.u(101), pg_temp.item('R1'), pg_temp.unassigned(pg_temp.u(101))), 'Unassigned cannot have a replenishment rule', '22023');
SELECT pg_temp.expect_error(format($$SELECT * FROM public.list_inventory_location_replenishment_rules(%L, %L)$$,
  pg_temp.u(101), pg_temp.loc('Label Loc')), 'Forbidden: owner or admin access required', '42501');

-- ---------------------------------------------------------------------------------------
-- 10. Setup changes while a count is open or waiting.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.shelf('OPEN', 2, 0);
SELECT pg_temp.as_user(3);
SELECT pg_temp.put('open_lines', pg_temp.lines(101, pg_temp.loc('OPEN')));
SELECT public.assign_inventory_location_items(pg_temp.u(101), pg_temp.loc('OPEN'), ARRAY[pg_temp.item('E_ZERO')]);
SELECT pg_temp.expect_error($$SELECT public.submit_inventory_count(pg_temp.u(101), pg_temp.loc('OPEN'), pg_temp.val('open_lines'), 'open-1', '{}')$$,
  'Inventory changed while you were counting', '55000');
-- A first count of an assigned product (rule O) waits for review; it cannot be removed meanwhile.
SELECT pg_temp.shelf('PEND', 0, 0);
SELECT pg_temp.as_user(3);
SELECT public.assign_inventory_location_items(pg_temp.u(101), pg_temp.loc('PEND'), ARRAY[pg_temp.item('PEND')]);
SELECT pg_temp.put('line:pend', to_jsonb(pg_temp.c(3, 'PEND', '1', 'pend-1')));
SELECT pg_temp.assert(pg_temp.codes(pg_temp.id('line:pend')) = '{O}', 'an opening count of one is held O');
SELECT pg_temp.as_user(2);
SELECT pg_temp.expect_error($$SELECT public.unassign_inventory_location_item(pg_temp.u(101), pg_temp.loc('PEND'), pg_temp.item('PEND'), true)$$,
  'waiting for an admin to check', '55000');
SELECT pg_temp.expect_error($$SELECT public.archive_inventory_location(pg_temp.u(101), pg_temp.loc('PEND'), NULL, 'pend-arch')$$,
  'Review the counts awaiting approval at PEND', '55000');
SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:pend')], 'reject', 'pend-rj');
SELECT pg_temp.assert((public.unassign_inventory_location_item(pg_temp.u(101), pg_temp.loc('PEND'), pg_temp.item('PEND'), false)->>'changed')::boolean,
  'removable once the count is decided');

-- ---------------------------------------------------------------------------------------
-- 11. Phantom-stock guard: automatic gains (G1-D9 rule U).
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.shelf('G_PLUS1', 5, 0); SELECT pg_temp.shelf('G_PLUS2', 5, 0); SELECT pg_temp.shelf('G_U', 8, 2);
SELECT pg_temp.assert(pg_temp.ev(pg_temp.c(3, 'G_PLUS1', '6', 'g-1'))->>'outcome' = 'auto_applied' AND pg_temp.here('G_PLUS1') = 6, '+1 applies with nothing in Unassigned');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.c(3, 'G_PLUS2', '7', 'g-2'))->>'outcome' = 'auto_applied' AND pg_temp.here('G_PLUS2') = 7, '+2 applies with nothing in Unassigned');
SELECT pg_temp.put('gu_ver', to_jsonb(pg_temp.ver(pg_temp.item('G_U'), pg_temp.loc('G_U'))));
SELECT pg_temp.put('gu_ledger', pg_temp.ledger());
SELECT pg_temp.put('line:gu', to_jsonb(pg_temp.c(3, 'G_U', '9', 'g-3')));
SELECT pg_temp.assert(pg_temp.codes(pg_temp.id('line:gu')) = '{U}' AND pg_temp.ev(pg_temp.id('line:gu'))->>'outcome' = 'held', '+1 is held U while Unassigned has stock');
SELECT pg_temp.assert(pg_temp.line_adjustments(pg_temp.id('line:gu')) = 0 AND pg_temp.here('G_U') = 8 AND pg_temp.total(pg_temp.item('G_U')) = 10
  AND pg_temp.ledger()->'adjustments' = pg_temp.val('gu_ledger')->'adjustments', 'held: no ledger row, no quantity');
SELECT pg_temp.assert(pg_temp.ver(pg_temp.item('G_U'), pg_temp.loc('G_U')) = (pg_temp.val('gu_ver') #>> '{}')::bigint + 1, 'held: version moves once');
-- Losses and unchanged lines never carry U.
SELECT pg_temp.shelf('G_LOSS', 8, 2);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.c(3, 'G_LOSS', '7', 'g-4')) = '{}' AND pg_temp.here('G_LOSS') = 7, 'a loss applies whatever Unassigned holds');
-- A larger gain carries U beside the 7G.4 codes.
SELECT pg_temp.shelf('G_BIG', 8, 2);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.c(3, 'G_BIG', '12', 'g-5')) = '{G,CG,U}', 'U is added to the existing codes');
-- One session: the loss and the unchanged line apply; the gain waits.
SELECT pg_temp.shelf('MIX', 5, 2);
RESET ROLE;
SELECT pg_temp.mkitem('MIX_L', 9); SELECT pg_temp.mkitem('MIX_S', 4);
SET LOCAL ROLE authenticated;
SELECT pg_temp.move('MIX_L', pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('MIX'), 9, 'mix-l');
SELECT pg_temp.move('MIX_S', pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('MIX'), 4, 'mix-s');
SELECT pg_temp.as_user(3);
SELECT pg_temp.expect_error($$SELECT public.submit_inventory_count(pg_temp.u(101), pg_temp.loc('MIX'),
  pg_temp.lines(101, pg_temp.loc('MIX'), jsonb_build_object(pg_temp.item('MIX')::text, '6')), 'mix-old')$$, 'Refresh the page to update SportSpend');
SELECT pg_temp.count(3, 'MIX', '{"MIX": "6", "MIX_L": "8"}', 'mix-1');
SELECT pg_temp.assert(pg_temp.codes(pg_temp.line('mix-1', 'MIX')) = '{U}' AND pg_temp.here('MIX') = 5
  AND pg_temp.qty(pg_temp.item('MIX_L'), pg_temp.loc('MIX')) = 8 AND pg_temp.line_adjustments(pg_temp.line('mix-1', 'MIX_L')) = 1
  AND pg_temp.line_adjustments(pg_temp.line('mix-1', 'MIX')) = 0 AND pg_temp.line_adjustments(pg_temp.line('mix-1', 'MIX_S')) = 1
  AND pg_temp.qty(pg_temp.item('MIX_S'), pg_temp.loc('MIX')) = 4, 'mixed session: only the gain waits (an unchanged line writes its zero checkpoint)');

-- ---------------------------------------------------------------------------------------
-- 12. Held approvals while Unassigned has stock: put away and recount, correct, or additional stock.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.shelf('HA', 5, 3);
SELECT pg_temp.put('line:ha', to_jsonb(pg_temp.c(3, 'HA', '8', 'ha-1')));
SELECT pg_temp.put('ha_ledger', pg_temp.ledger()); SELECT pg_temp.put('ha_dec', to_jsonb(pg_temp.decisions()));
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:ha')], 'approve', 'ha-ap')$$, '3 each of P7G1 HA are still in Unassigned', '55000');
SELECT pg_temp.assert(pg_temp.ledger() = pg_temp.val('ha_ledger') AND to_jsonb(pg_temp.decisions()) = pg_temp.val('ha_dec'), 'the refused approval wrote nothing');
-- Route A: put away, recount; the recount supersedes and the total never rose.
SELECT pg_temp.put_away(3, 'HA', 'HA', 3, 'ha-pa');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.c(3, 'HA', '8', 'ha-2'))->>'outcome' IS DISTINCT FROM 'held' AND pg_temp.dec(pg_temp.id('line:ha'))->>'decision' = 'superseded'
  AND pg_temp.here('HA') = 8 AND pg_temp.total(pg_temp.item('HA')) = 8, 'route A: recount supersedes, total still 8');
-- Route B: Unassigned was wrong; correct it, then recount. The correction took stock out of
-- Unassigned after the count, so the old line is not approved (section 13).
SELECT pg_temp.shelf('HB', 5, 2);
SELECT pg_temp.put('line:hb', to_jsonb(pg_temp.c(3, 'HB', '9', 'hb-1')));
SELECT pg_temp.fix_unassigned('HB', -2);
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:hb')], 'approve', 'hb-ap')$$, 'Recount HB; the new count replaces this one', '55000');
SELECT pg_temp.put('line:hb2', to_jsonb(pg_temp.c(3, 'HB', '9', 'hb-2')));
SELECT pg_temp.assert(pg_temp.codes(pg_temp.id('line:hb2')) = '{G,CG}' AND pg_temp.dec(pg_temp.id('line:hb'))->>'decision' = 'superseded', 'route B: the recount replaces the line, without U');
SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:hb2')], 'approve', 'hb-ap2');
SELECT pg_temp.assert(pg_temp.here('HB') = 9 AND pg_temp.total(pg_temp.item('HB')) = 9 AND (pg_temp.dec(pg_temp.id('line:hb2'))->>'unassigned_quantity')::numeric = 0
  AND NOT (pg_temp.dec(pg_temp.id('line:hb2'))->>'additional_stock_acknowledged')::boolean, 'route B: the recount is approved against an empty Unassigned');
-- Route C: additional stock, acknowledged by an administrator.
SELECT pg_temp.shelf('HC', 5, 3);
SELECT pg_temp.put('line:hc', to_jsonb(pg_temp.c(7, 'HC', '6', 'hc-1')));
SELECT pg_temp.expect_error($$SELECT pg_temp.additional(2, ARRAY[pg_temp.id('line:hc')], 'too short', 'hc-ap')$$, 'Explain in 10 to 500 characters', '22023');
SELECT pg_temp.expect_error($$SELECT pg_temp.additional(3, ARRAY[pg_temp.id('line:hc')], 'Donated by the club', 'hc-ap')$$, 'Forbidden: owner or admin access required', '42501');
SELECT pg_temp.expect_error($$SELECT pg_temp.additional(7, ARRAY[pg_temp.id('line:hc')], 'Donated by the club', 'hc-ap')$$, 'Another administrator must approve your own count');
SELECT pg_temp.expect_error($$SELECT pg_temp.additional(7, ARRAY[pg_temp.id('line:hc')], 'Donated by the club', 'hc-ap', true)$$, 'only administrator');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:hc')], 'approve', 'hc-plain')$$, 'still in Unassigned', '55000');
SELECT pg_temp.put('hc1', pg_temp.additional(2, ARRAY[pg_temp.id('line:hc')], 'Donated by the club', 'hc-ap'));
SELECT pg_temp.assert(pg_temp.here('HC') = 6 AND pg_temp.total(pg_temp.item('HC')) = 9 AND pg_temp.line_adjustments(pg_temp.id('line:hc')) = 1, 'route C applies the gain once');
SELECT pg_temp.assert((pg_temp.dec(pg_temp.id('line:hc'))->>'additional_stock_acknowledged')::boolean
  AND (pg_temp.dec(pg_temp.id('line:hc'))->>'unassigned_quantity')::numeric = 3 AND pg_temp.dec(pg_temp.id('line:hc'))->>'reason' = 'Donated by the club',
  'acknowledgment, Unassigned quantity and reason recorded');
SELECT pg_temp.put('hc_ledger', pg_temp.ledger());
SELECT pg_temp.additional(2, ARRAY[pg_temp.id('line:hc')], 'Donated by the club', 'hc-ap');
SELECT pg_temp.assert(pg_temp.ledger() = pg_temp.val('hc_ledger'), 'a retry applies nothing again');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:hc')], 'approve', 'hc-ap', 'Donated by the club')$$, 'no longer awaiting review');
-- The acknowledgment does not leak into a later plain approval in the same transaction.
SELECT pg_temp.shelf('HD', 5, 3);
SELECT pg_temp.put('line:hd', to_jsonb(pg_temp.c(3, 'HD', '6', 'hd-1')));
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:hd')], 'approve', 'hd-ap')$$, 'still in Unassigned', '55000');
SELECT pg_temp.assert(pg_temp.decide(2, ARRAY[pg_temp.id('line:hd')], 'reject', 'hd-rj') IS NOT NULL AND pg_temp.here('HD') = 5, 'a held gain can always be rejected');
-- With nothing in Unassigned the additional-stock call is an ordinary approval.
SELECT pg_temp.shelf('HE', 5, 0);
SELECT pg_temp.put('line:he', to_jsonb(pg_temp.c(3, 'HE', '9', 'he-1')));
SELECT pg_temp.additional(2, ARRAY[pg_temp.id('line:he')], 'Found in the old store', 'he-ap');
SELECT pg_temp.assert(pg_temp.here('HE') = 9 AND NOT (pg_temp.dec(pg_temp.id('line:he'))->>'additional_stock_acknowledged')::boolean, 'nothing to acknowledge');
-- Single administrator: only the flagged exception may approve their own count.
SELECT pg_temp.shelf('HX', 5, 3, 103);
SELECT pg_temp.put('line:hx', to_jsonb(pg_temp.c(8, 'HX', '6', 'hx-1', 103)));
SELECT pg_temp.expect_error($$SELECT pg_temp.additional(8, ARRAY[pg_temp.id('line:hx')], 'Bought locally today', 'hx-ap', false, 103)$$, 'your own count');
SELECT pg_temp.additional(8, ARRAY[pg_temp.id('line:hx')], 'Bought locally today', 'hx-ap', true, 103);
SELECT pg_temp.assert(pg_temp.here('HX') = 6 AND (pg_temp.dec(pg_temp.id('line:hx'))->>'exceptional_self_approval')::boolean, 'the single-administrator exception is flagged');
-- History for administrators.
SELECT pg_temp.as_user(2);
SELECT pg_temp.assert((SELECT count(*) = 1 AND bool_and(r->>'itemName' = 'P7G1 HC' AND r->>'unassignedQuantity' = '3' AND r->>'appliedDelta' = '1' AND pg_temp.no_money(r))
  FROM public.list_inventory_additional_stock_approvals(pg_temp.u(101)) r), 'additional-stock history lists only acknowledged approvals of this organization');
SELECT pg_temp.as_user(3);
SELECT pg_temp.expect_error($$SELECT public.list_inventory_additional_stock_approvals(pg_temp.u(101))$$, 'Forbidden: owner or admin access required', '42501');

-- ---------------------------------------------------------------------------------------
-- 13. Stale gains (D9-3). After a count, any change of the item at the counted place, or any of
--     it leaving Unassigned by any path to any place, means only a recount can tell. In every
--     scenario 8 units exist: 5 recorded on the counted shelf, 3 delivered and still in
--     Unassigned, and all 8 physically on the shelf. The total must never pass 8.
-- ---------------------------------------------------------------------------------------
-- '<counted shelf>/<other shelf>/<Unassigned>/<total>' for an item.
CREATE FUNCTION pg_temp.spread(_code text, _other text)
RETURNS text LANGUAGE sql AS $$
  SELECT concat_ws('/', trim_scale(pg_temp.here(_code)), trim_scale(coalesce(pg_temp.qty(pg_temp.item(_code), pg_temp.loc(_other)), 0)),
    trim_scale(pg_temp.qty(pg_temp.item(_code), pg_temp.unassigned(pg_temp.u(101)))), trim_scale(pg_temp.total(pg_temp.item(_code)))) $$;
CREATE FUNCTION pg_temp.checks(_line uuid)
RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.as_user(2);
  RETURN (SELECT r FROM public.list_inventory_count_gain_checks(pg_temp.u(101), ARRAY[_line]) r);
END $$;
-- Neither approval applies the line, nothing is written, and the review screen says the same.
CREATE FUNCTION pg_temp.stale(_code text, _places text, _other text, _spread text)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE _line uuid := pg_temp.id('line:' || _code); _ledger jsonb := pg_temp.ledger(); _decisions bigint := pg_temp.decisions(); _call text;
BEGIN
  FOREACH _call IN ARRAY ARRAY[
    format('SELECT pg_temp.decide(2, ARRAY[%L]::uuid[], ''approve'', %L)', _line, _code || '-plain'),
    format('SELECT pg_temp.additional(2, ARRAY[%L]::uuid[], ''Really is additional'', %L)', _line, _code || '-add')] LOOP
    PERFORM pg_temp.expect_error(_call, 'Recount ' || _places || '; the new count replaces this one.', '55000');
  END LOOP;
  PERFORM pg_temp.assert(pg_temp.ledger() = _ledger AND pg_temp.decisions() = _decisions, _code || ': the refusals wrote nothing');
  PERFORM pg_temp.assert(pg_temp.spread(_code, _other) = _spread, _code || ': expected ' || _spread || ', got ' || pg_temp.spread(_code, _other));
  PERFORM pg_temp.assert(pg_temp.checks(_line) @> jsonb_build_object('recountPlaces', _places, 'recountHere', true), _code || ': the review screen names the same places');
END $$;
-- A scenario: 5 on the shelf <code>, 3 in Unassigned, a second shelf '<code> B', counted 8 and held.
CREATE FUNCTION pg_temp.scenario(_code text, _counted text DEFAULT '8')
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.shelf(_code, 5, 3);
  PERFORM pg_temp.mk(7, _code || ' B', NULL, 'shelf', 101);
  PERFORM pg_temp.put('line:' || _code, to_jsonb(pg_temp.c(3, _code, _counted, _code || '-count')));
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.id('line:' || _code))->>'outcome' = 'held', _code || ': held');
END $$;

-- Straight to the counted shelf, by Staff or by an admin.
SELECT pg_temp.scenario('LATE');
SELECT pg_temp.put_away(3, 'LATE', 'LATE', 3, 'late-pa');
SELECT pg_temp.stale('LATE', 'LATE', 'LATE B', '8/0/0/8');
SELECT pg_temp.scenario('LATE2', '6');
SELECT pg_temp.move('LATE2', pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('LATE2'), 1, 'late2-mv', 2);
SELECT pg_temp.stale('LATE2', 'LATE2', 'LATE2 B', '6/0/2/8');
-- Exploit 1: Unassigned -> B, then Staff remove B into the counted shelf.
SELECT pg_temp.scenario('X1');
SELECT pg_temp.put_away(3, 'X1', 'X1 B', 3, 'x1-pa');
SELECT pg_temp.as_user(3);
SELECT public.archive_inventory_location(pg_temp.u(101), pg_temp.loc('X1 B'), pg_temp.loc('X1'), 'x1-ar');
SELECT pg_temp.stale('X1', 'X1', 'X1 B', '8/0/0/8');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.c(3, 'X1', '8', 'x1-again'))->>'outcome' = 'auto_applied' AND pg_temp.spread('X1', 'X1 B') = '8/0/0/8', 'X1: the recount agrees at 8');
-- Exploit 2: Unassigned -> B, then an admin moves it to the counted shelf.
SELECT pg_temp.scenario('X2');
SELECT pg_temp.put_away(3, 'X2', 'X2 B', 3, 'x2-pa');
SELECT pg_temp.move('X2', pg_temp.loc('X2 B'), pg_temp.loc('X2'), 3, 'x2-mv', 2);
SELECT pg_temp.stale('X2', 'X2', 'X2 B', '8/0/0/8');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.c(3, 'X2', '8', 'x2-again'))->>'outcome' = 'auto_applied' AND pg_temp.spread('X2', 'X2 B') = '8/0/0/8', 'X2: the recount agrees at 8');
-- Exploit 3: Unassigned -> B, where it stays although it is really on the counted shelf. Both
-- shelves are named; recounting both brings each to the truth.
SELECT pg_temp.scenario('X3');
SELECT pg_temp.put_away(3, 'X3', 'X3 B', 3, 'x3-pa');
SELECT pg_temp.stale('X3', 'X3 and X3 B', 'X3 B', '5/3/0/8');
SELECT pg_temp.count(3, 'X3 B', '{"X3": "0"}', 'x3-b');
SELECT pg_temp.decide(2, ARRAY[pg_temp.line('x3-b', 'X3')], 'approve', 'x3-b-ap');
SELECT pg_temp.put('line:x3-again', to_jsonb(pg_temp.c(3, 'X3', '8', 'x3-again')));
SELECT pg_temp.settle(2, ARRAY[pg_temp.id('line:x3-again')], ARRAY[pg_temp.line('x3-b', 'X3')], 'x3-ap');
SELECT pg_temp.assert(pg_temp.spread('X3', 'X3 B') = '8/0/0/8', 'X3: recounting both shelves ends at 8');
-- Recounting only the counted shelf finds the same 3 again. That gain waits, plain or as
-- additional stock, until the other shelf is counted too, however many counts came between.
SELECT pg_temp.scenario('X4');
SELECT pg_temp.put_away(3, 'X4', 'X4 B', 3, 'x4-pa');
SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:X4')], 'reject', 'x4-rj');
SELECT pg_temp.c(3, 'X4', '8', 'x4-second');
SELECT pg_temp.put('line:x4-third', to_jsonb(pg_temp.c(3, 'X4', '8', 'x4-third')));
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:x4-third')], 'approve', 'x4-ap')$$, 'moved after an earlier count here, so approving this count could count the same stock twice. Recount X4 B first.', '55000');
SELECT pg_temp.expect_error($$SELECT pg_temp.additional(2, ARRAY[pg_temp.id('line:x4-third')], 'Really is additional', 'x4-add')$$, 'Recount X4 B first', '55000');
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('line:x4-third')) @> '{"recountPlaces": "X4 B", "recountHere": false}' AND pg_temp.spread('X4', 'X4 B') = '5/3/0/8', 'X4: the review screen names the other shelf');
SELECT pg_temp.count(3, 'X4 B', '{"X4": "0"}', 'x4-b');
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('line:x4-third'))->>'recountPlaces' IS NULL, 'X4: once the other shelf is counted, no recount is asked for');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:x4-third')], 'approve', 'x4-ap2')$$, 'was counted short at X4 B', '55000');
SELECT pg_temp.settle(2, ARRAY[pg_temp.id('line:x4-third')], ARRAY[pg_temp.line('x4-b', 'X4')], 'x4-ap3');
SELECT pg_temp.assert(pg_temp.spread('X4', 'X4 B') = '8/0/0/8', 'X4: ends at 8');
-- The other shelf was counted empty, but its loss is not settled: its stock on paper, moved on,
-- is still what the counted shelf holds. Refused until the next shelf is counted; then 8.
SELECT pg_temp.scenario('X10'); SELECT pg_temp.mk(2, 'X10 C', NULL, 'shelf', 101);
SELECT pg_temp.put_away(3, 'X10', 'X10 B', 3, 'x10-pa');
SELECT pg_temp.put('line:x10-2', to_jsonb(pg_temp.c(3, 'X10', '8', 'x10-second')));
SELECT pg_temp.count(3, 'X10 B', '{"X10": "0"}', 'x10-b');
SELECT pg_temp.move('X10', pg_temp.loc('X10 B'), pg_temp.loc('X10 C'), 3, 'x10-bc', 2);
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:x10-2')], 'approve', 'x10-ap')$$, 'Recount X10 C first', '55000');
SELECT pg_temp.assert(pg_temp.spread('X10', 'X10 C') = '5/3/0/8', 'X10: nothing applied');
SELECT pg_temp.count(3, 'X10 C', '{"X10": "0"}', 'x10-c');
SELECT pg_temp.settle(2, ARRAY[pg_temp.id('line:x10-2')], ARRAY[pg_temp.line('x10-c', 'X10')], 'x10-ap2');
SELECT pg_temp.assert(pg_temp.spread('X10', 'X10 C') = '8/0/0/8', 'X10: ends at 8');
-- Stock that leaves Unassigned while the count page is open. The page is stale for a gain, of
-- any size and by any path; a loss, an unchanged count or another item is still saved.
CREATE FUNCTION pg_temp.open_page(_code text, _unassigned integer) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.shelf(_code, 5, _unassigned);
  PERFORM pg_temp.mk(7, _code || ' B', NULL, 'shelf', 101);
  PERFORM pg_temp.as_user(3);
  PERFORM pg_temp.put('page:' || _code, public.get_inventory_count_location(pg_temp.u(101), pg_temp.loc(_code)));
END $$;
CREATE FUNCTION pg_temp.save_page(_code text, _counted text, _key text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.as_user(3);
  RETURN public.submit_inventory_count(pg_temp.u(101), pg_temp.loc(_code), (
    SELECT jsonb_agg(jsonb_build_object('inventoryItemId', i->>'inventoryItemId', 'observedVersion', (i->>'version')::bigint,
      'observedUnassignedLeftAt', i->'unassignedLeftAt', 'countedQuantity', _counted))
    FROM jsonb_array_elements(pg_temp.val('page:' || _code)->'items') i), _key, '{}'::jsonb)->>'heldCount';
END $$;
SELECT pg_temp.open_page('OPEN1', 3); SELECT pg_temp.open_page('OPEN2', 2); SELECT pg_temp.open_page('OPEN3', 3);
SELECT pg_temp.open_page('OPEN4', 3); SELECT pg_temp.open_page('OPEN5', 3); SELECT pg_temp.open_page('OPEN6', 0);
SELECT pg_temp.put_away(3, 'OPEN1', 'OPEN1 B', 3, 'w1-pa'); SELECT pg_temp.put_away(3, 'OPEN2', 'OPEN2 B', 2, 'w2-pa');
SELECT pg_temp.fix_unassigned('OPEN3', -3); SELECT pg_temp.fix_unassigned('OPEN3', 3);
SELECT pg_temp.put_away(3, 'OPEN4', 'OPEN4 B', 3, 'w4-pa'); SELECT pg_temp.put_away(3, 'OPEN5', 'OPEN5 B', 3, 'w5-pa');
SELECT pg_temp.fix_unassigned('OPEN6', 3);
SELECT pg_temp.put('w_ledger', pg_temp.ledger());
SELECT pg_temp.expect_error($$SELECT pg_temp.save_page('OPEN1', '8', 'w1')$$, 'Inventory changed while you were counting. Some P7G1 OPEN1 left Unassigned after you opened this location', '55000');
SELECT pg_temp.expect_error($$SELECT pg_temp.save_page('OPEN2', '7', 'w2')$$, 'Inventory changed while you were counting', '55000');
SELECT pg_temp.expect_error($$SELECT pg_temp.save_page('OPEN3', '8', 'w3')$$, 'Inventory changed while you were counting', '55000');
SELECT pg_temp.assert(pg_temp.ledger() = pg_temp.val('w_ledger') AND pg_temp.spread('OPEN1', 'OPEN1 B') = '5/3/0/8'
  AND pg_temp.spread('OPEN2', 'OPEN2 B') = '5/2/0/7' AND pg_temp.spread('OPEN3', 'OPEN3 B') = '5/0/3/8', 'a refused page writes nothing');
SELECT pg_temp.assert((public.preview_inventory_count(pg_temp.u(101), pg_temp.loc('OPEN1'), (
    SELECT jsonb_agg(jsonb_build_object('inventoryItemId', i->>'inventoryItemId', 'observedVersion', (i->>'version')::bigint,
      'observedUnassignedLeftAt', i->'unassignedLeftAt', 'countedQuantity', '8')) FROM jsonb_array_elements(pg_temp.val('page:OPEN1')->'items') i))->>'stale')::boolean, 'the preview says the page is stale');
SELECT pg_temp.assert(pg_temp.save_page('OPEN4', '5', 'w4') = '0' AND pg_temp.spread('OPEN4', 'OPEN4 B') = '5/3/0/8', 'an unchanged count from the open page is saved');
SELECT pg_temp.assert(pg_temp.save_page('OPEN5', '4', 'w5') = '0' AND pg_temp.spread('OPEN5', 'OPEN5 B') = '4/3/0/7', 'a loss from the open page is saved');
SELECT pg_temp.assert(pg_temp.save_page('OPEN6', '8', 'w6') = '1', 'a delivery while the page is open does not make it stale; rule U holds the gain');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.c(3, 'OPEN2', '7', 'w2-again')) @> '{"outcome": "held", "rule_codes": ["M"]}', 'a reloaded page is current, but 2 extra may be the 2 recorded on the other shelf');
-- A save that already went through answers the same again, whatever moved since.
SELECT pg_temp.open_page('OPEN7', 3); SELECT pg_temp.save_page('OPEN7', '8', 'w7'); SELECT pg_temp.put_away(3, 'OPEN7', 'OPEN7 B', 3, 'w7-pa');
SELECT pg_temp.assert(pg_temp.save_page('OPEN7', '8', 'w7') = '1', 'a repeated request is a replay, not a new count');
-- A longer way round, part of it left on the way: every place that still holds some is named.
SELECT pg_temp.scenario('X5');
SELECT pg_temp.mk(7, 'X5 C', NULL, 'shelf', 101);
SELECT pg_temp.put_away(3, 'X5', 'X5 B', 3, 'x5-pa');
SELECT pg_temp.move('X5', pg_temp.loc('X5 B'), pg_temp.loc('X5 C'), 2, 'x5-mv', 2);
SELECT pg_temp.stale('X5', 'X5 and X5 B and X5 C', 'X5 C', '5/2/0/8');
-- Some still waits in Unassigned: the answer is still a recount, not "approve as additional".
SELECT pg_temp.scenario('X6');
SELECT pg_temp.put_away(3, 'X6', 'X6 B', 1, 'x6-pa');
SELECT pg_temp.stale('X6', 'X6 and X6 B', 'X6 B', '5/1/2/8');
-- The counted shelf gave stock away, or gave it away and got it back.
SELECT pg_temp.shelf('X7', 5, 0); SELECT pg_temp.mk(7, 'X7 B', NULL, 'shelf', 101);
SELECT pg_temp.put('line:X7', to_jsonb(pg_temp.c(3, 'X7', '8', 'x7-count')));
SELECT pg_temp.move('X7', pg_temp.loc('X7'), pg_temp.loc('X7 B'), 2, 'x7-out', 2);
SELECT pg_temp.stale('X7', 'X7 and X7 B', 'X7 B', '3/2/0/5');
SELECT pg_temp.move('X7', pg_temp.loc('X7 B'), pg_temp.loc('X7'), 2, 'x7-back', 2);
SELECT pg_temp.stale('X7', 'X7', 'X7 B', '5/0/0/5');
-- The same moves made with corrections instead: Unassigned down and B up, or the shelf itself up.
SELECT pg_temp.scenario('X8');
SELECT pg_temp.fix_unassigned('X8', -3);
SELECT public.adjust_inventory_location_quantity(pg_temp.u(101), pg_temp.item('X8'), pg_temp.loc('X8 B'), 3, 'Correction');
SELECT pg_temp.stale('X8', 'X8 and X8 B', 'X8 B', '5/3/0/8');
SELECT pg_temp.shelf('X9', 5, 0); SELECT pg_temp.mk(7, 'X9 B', NULL, 'shelf', 101);
SELECT pg_temp.put('line:X9', to_jsonb(pg_temp.c(3, 'X9', '8', 'x9-count')));
SELECT pg_temp.as_user(1);
SELECT public.adjust_inventory_location_quantity(pg_temp.u(101), pg_temp.item('X9'), pg_temp.loc('X9'), 3, 'Correction');
SELECT pg_temp.stale('X9', 'X9', 'X9 B', '8/0/0/8');
-- An invoice removal lowers Unassigned and deletes its receipt rows: no transfer or adjustment
-- is left to find, and the gain is stale all the same.
RESET ROLE;
INSERT INTO public.vendors (id, organization_id, name, normalized_name) VALUES (pg_temp.u(301), pg_temp.u(101), 'Phase 7G.1 Vendor', 'phase 7g.1 vendor');
INSERT INTO public.products (id, organization_id, name, normalized_name, unit_of_measure, approved, active, staff_requestable)
  VALUES (pg_temp.u(401), pg_temp.u(101), 'Phase 7G.1 Received', 'phase 7g.1 received', 'each', true, true, false);
INSERT INTO public.vendor_invoices (id, organization_id, uploaded_by, storage_path, original_filename, file_size, mime_type)
  VALUES (pg_temp.u(601), pg_temp.u(101), pg_temp.u(1), pg_temp.u(101) || '/phase7g1-1.pdf', '1.pdf', 1, 'application/pdf');
INSERT INTO public.invoices (id, organization_id, source_file_id, vendor_id, vendor_name, invoice_number, processing_status, invoice_date)
  VALUES (pg_temp.u(701), pg_temp.u(101), pg_temp.u(601), pg_temp.u(301), 'Phase 7G.1 Vendor', '7G1-1', 'review_required', '2026-12-01');
INSERT INTO public.invoice_items (id, invoice_id, organization_id, line_number, sku, description, quantity, unit_of_measure, unit_price, total_price, product_id)
  VALUES (pg_temp.u(801), pg_temp.u(701), pg_temp.u(101), 1, 'RCV-7G1', 'Phase 7G.1 Received', 3, 'each', 2, 6, pg_temp.u(401));
SELECT pg_temp.shelf('INV', 5, 0); SELECT pg_temp.mk(7, 'INV B', NULL, 'shelf', 101);
UPDATE public.inventory_items SET product_id = pg_temp.u(401) WHERE id = pg_temp.item('INV');
CREATE FUNCTION pg_temp.remove_posted() RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT public.remove_posted_financial_document(organization_id, source_file_id, posted_at, invoice_number, 'Behaviour test removal of a posted document')
  FROM public.invoices WHERE id = pg_temp.u(701) $$;
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(1);
SELECT public.post_reviewed_invoice(pg_temp.u(101), pg_temp.u(601));
SELECT pg_temp.assert(pg_temp.spread('INV', 'INV B') = '5/0/3/8', 'the delivery is in Unassigned');
SELECT pg_temp.put('line:INV', to_jsonb(pg_temp.c(3, 'INV', '8', 'inv-count')));
SELECT pg_temp.as_user(1);
SELECT pg_temp.remove_posted();
SELECT pg_temp.stale('INV', 'INV', 'INV B', '5/0/0/5');
-- A stale line can always be rejected; that changes no stock.
SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:INV')], 'reject', 'inv-rj');
SELECT pg_temp.assert(pg_temp.spread('INV', 'INV B') = '5/0/0/5' AND pg_temp.checks(pg_temp.id('line:INV')) IS NULL, 'rejected: no stock change, no longer listed');

-- Controls: none of these makes a gain stale.
SELECT pg_temp.shelf('OK1', 5, 0); SELECT pg_temp.shelf('OK1X', 4, 4);
SELECT pg_temp.mk(7, 'OK1 B', NULL, 'shelf', 101); SELECT pg_temp.mk(7, 'OK1 C', NULL, 'shelf', 101);
SELECT pg_temp.as_user(1);
SELECT public.adjust_inventory_location_quantity(pg_temp.u(101), pg_temp.item('OK1'), pg_temp.loc('OK1 B'), 4, 'Correction');
SELECT pg_temp.put('line:OK1', to_jsonb(pg_temp.c(3, 'OK1', '9', 'ok1-count')));
-- another item leaves Unassigned and passes through the counted shelf;
SELECT pg_temp.put_away(3, 'OK1X', 'OK1', 2, 'ok1-other'); SELECT pg_temp.move('OK1X', pg_temp.loc('OK1'), pg_temp.loc('OK1 B'), 2, 'ok1-other2', 2);
-- the same item moves between two other shelves.
SELECT pg_temp.move('OK1', pg_temp.loc('OK1 B'), pg_temp.loc('OK1 C'), 2, 'ok1-elsewhere', 2);
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('line:OK1')) @> '{"recountPlaces": null, "unassignedQuantity": "0"}', 'OK1: still approvable');
SELECT pg_temp.additional(2, ARRAY[pg_temp.id('line:OK1')], 'New box, not from B or C', 'ok1-ap');
SELECT pg_temp.assert(pg_temp.spread('OK1', 'OK1 C') = '9/2/0/13' AND pg_temp.qty(pg_temp.item('OK1'), pg_temp.loc('OK1 B')) = 2
  AND pg_temp.total(pg_temp.item('OK1X')) = 8, 'other items and other shelves do not block');
-- Everything put away before the count, here and elsewhere.
SELECT pg_temp.shelf('OK2', 5, 3); SELECT pg_temp.mk(7, 'OK2 B', NULL, 'shelf', 101);
SELECT pg_temp.put_away(3, 'OK2', 'OK2', 1, 'ok2-pa'); SELECT pg_temp.put_away(3, 'OK2', 'OK2 B', 2, 'ok2-pb');
SELECT pg_temp.put('line:OK2', to_jsonb(pg_temp.c(3, 'OK2', '9', 'ok2-count')));
SELECT pg_temp.additional(2, ARRAY[pg_temp.id('line:OK2')], 'Counted B as well: new', 'ok2-ap');
SELECT pg_temp.assert(pg_temp.spread('OK2', 'OK2 B') = '9/2/0/11', 'put away before the count: the gain applies');
-- Genuinely additional stock, nothing moved since: only the acknowledged approval, with evidence.
SELECT pg_temp.scenario('OK3', '7'); SELECT pg_temp.put('ok3', pg_temp.checks(pg_temp.id('line:OK3')));
SELECT pg_temp.assert(pg_temp.val('ok3') @> '{"recountPlaces": null, "unassignedQuantity": "3"}', 'OK3: current, with 3 in Unassigned');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:OK3')], 'approve', 'ok3-plain')$$, 'still in Unassigned', '55000');
SELECT pg_temp.additional(2, ARRAY[pg_temp.id('line:OK3')], 'Extra from the away kit', 'ok3-add');
SELECT pg_temp.assert(pg_temp.spread('OK3', 'OK3 B') = '7/0/3/10' AND pg_temp.dec(pg_temp.id('line:OK3')) @>
  '{"additional_stock_acknowledged": true, "unassigned_quantity": 3, "reason": "Extra from the away kit"}', 'additional stock: applied once, with its evidence');
-- A delivery arriving after the count is not a move: the same acknowledgment is asked for.
SELECT pg_temp.shelf('OK4', 5, 0); SELECT pg_temp.mk(7, 'OK4 B', NULL, 'shelf', 101);
SELECT pg_temp.put('line:OK4', to_jsonb(pg_temp.c(3, 'OK4', '8', 'ok4-count')));
SELECT pg_temp.fix_unassigned('OK4', 3);
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:OK4')], 'approve', 'ok4-plain')$$, 'still in Unassigned', '55000');
SELECT pg_temp.additional(2, ARRAY[pg_temp.id('line:OK4')], 'Checked: not the new box', 'ok4-add');
SELECT pg_temp.assert(pg_temp.spread('OK4', 'OK4 B') = '8/0/3/11', 'a later delivery: approved as additional');
-- Losses and unchanged counts keep the 7G.4 rules, whatever moved since.
SELECT pg_temp.shelf('OK5', 10, 3); SELECT pg_temp.mk(7, 'OK5 B', NULL, 'shelf', 101);
SELECT pg_temp.put('line:OK5', to_jsonb(pg_temp.c(3, 'OK5', '6', 'ok5-count')));
SELECT pg_temp.put_away(3, 'OK5', 'OK5', 3, 'ok5-pa');
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('line:OK5')) IS NULL, 'OK5: losses are not gain checks');
SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:OK5')], 'approve', 'ok5-ap');
SELECT pg_temp.assert(pg_temp.spread('OK5', 'OK5 B') = '9/0/0/9', 'a held loss still applies to the stock as it is now');
SELECT pg_temp.shelf('OK6', 5, 3); SELECT pg_temp.mk(7, 'OK6 B', NULL, 'shelf', 101);
SELECT pg_temp.assert(pg_temp.ev(pg_temp.c(3, 'OK6', '5', 'ok6-count'))->>'outcome' = 'auto_applied' AND pg_temp.spread('OK6', 'OK6 B') = '5/0/3/8', 'an unchanged count applies');
-- An approved gain closes the matter: what other shelves receive later is not held against the next.
SELECT pg_temp.scenario('OK7'); SELECT pg_temp.mk(7, 'OK7 C', NULL, 'shelf', 101);
SELECT pg_temp.as_user(1);
SELECT public.adjust_inventory_location_quantity(pg_temp.u(101), pg_temp.item('OK7'), pg_temp.loc('OK7 C'), 2, 'Correction');
SELECT pg_temp.put_away(3, 'OK7', 'OK7 B', 3, 'ok7-pa');
SELECT pg_temp.count(3, 'OK7 B', '{"OK7": "6"}', 'ok7-b'); SELECT pg_temp.count(3, 'OK7 C', '{"OK7": "2"}', 'ok7-c');
SELECT pg_temp.additional(2, ARRAY[pg_temp.line('ok7-b', 'OK7')], 'New box on B, not from C', 'ok7-b-ap');
SELECT pg_temp.put('line:ok7-2', to_jsonb(pg_temp.c(3, 'OK7', '8', 'ok7-second')));
SELECT pg_temp.additional(2, ARRAY[pg_temp.id('line:ok7-2')], 'Both others were counted', 'ok7-ap');
SELECT pg_temp.fix_unassigned('OK7', 2); SELECT pg_temp.put_away(3, 'OK7', 'OK7 B', 2, 'ok7-later');
SELECT pg_temp.put('line:ok7-3', to_jsonb(pg_temp.c(3, 'OK7', '12', 'ok7-third')));
SELECT pg_temp.additional(2, ARRAY[pg_temp.id('line:ok7-3')], 'A second new box here', 'ok7-ap2');
SELECT pg_temp.assert(pg_temp.spread('OK7', 'OK7 B') = '12/8/0/22', 'OK7: both shelves were counted, so these are real gains');
-- A stated recount that agrees with a record that caught up resolved the old gain: later moves to other shelves are not held against a new one.
SELECT pg_temp.scenario('OK8');
SELECT pg_temp.put_away(3, 'OK8', 'OK8', 3, 'ok8-pa');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.c(3, 'OK8', '8', 'ok8-second'))->>'outcome' = 'auto_applied', 'OK8: the recount agrees');
SELECT pg_temp.fix_unassigned('OK8', 4); SELECT pg_temp.put_away(3, 'OK8', 'OK8 B', 4, 'ok8-pb');
SELECT pg_temp.put('line:ok8-3', to_jsonb(pg_temp.c(3, 'OK8', '12', 'ok8-third')));
SELECT pg_temp.additional(2, ARRAY[pg_temp.id('line:ok8-3')], 'A later, separate box', 'ok8-ap');
SELECT pg_temp.assert(pg_temp.spread('OK8', 'OK8 B') = '12/4/0/16', 'OK8: a separate, later gain is approved');
-- An unresolved earlier gain waits only for shelves its stock can have reached. A move between
-- two others does not matter, nor one out of a shelf that has been counted.
SELECT pg_temp.shelf('OK9', 5, 7);
SELECT pg_temp.mk(2, 'OK9 B', NULL, 'shelf', 101); SELECT pg_temp.mk(2, 'OK9 C', NULL, 'shelf', 101); SELECT pg_temp.mk(2, 'OK9 D', NULL, 'shelf', 101);
SELECT pg_temp.put_away(3, 'OK9', 'OK9 C', 4, 'ok9-pc');
SELECT pg_temp.c(3, 'OK9', '8', 'ok9-first');
SELECT pg_temp.put_away(3, 'OK9', 'OK9 B', 3, 'ok9-pb');
SELECT pg_temp.move('OK9', pg_temp.loc('OK9 C'), pg_temp.loc('OK9 D'), 1, 'ok9-cd', 2);
SELECT pg_temp.put('line:ok9-2', to_jsonb(pg_temp.c(3, 'OK9', '8', 'ok9-second')));
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('line:ok9-2'))->>'recountPlaces' = 'OK9 B', 'OK9: only the shelf that received the delivery');
SELECT pg_temp.count(3, 'OK9 B', '{"OK9": "3"}', 'ok9-b');
SELECT pg_temp.move('OK9', pg_temp.loc('OK9 B'), pg_temp.loc('OK9 C'), 1, 'ok9-bc', 2);
SELECT pg_temp.assert(pg_temp.checks(pg_temp.id('line:ok9-2'))->>'recountPlaces' IS NULL, 'OK9: moved on after it was counted');
SELECT pg_temp.additional(2, ARRAY[pg_temp.id('line:ok9-2')], 'B was counted, C is untouched', 'ok9-ap');
SELECT pg_temp.assert(pg_temp.spread('OK9', 'OK9 B') = '8/2/0/15', 'OK9: all shelves together 15');
-- The check read: administrators of this organization only.
SELECT pg_temp.as_user(3);
SELECT pg_temp.expect_error($$SELECT public.list_inventory_count_gain_checks(pg_temp.u(101), ARRAY[pg_temp.id('line:LATE')])$$, 'Forbidden: owner or admin access required', '42501');
SELECT pg_temp.as_user(5);
SELECT pg_temp.expect_error($$SELECT public.list_inventory_count_gain_checks(pg_temp.u(101), ARRAY[pg_temp.id('line:LATE')])$$, 'Forbidden: owner or admin access required', '42501');
SELECT pg_temp.assert(NOT EXISTS (SELECT 1 FROM public.list_inventory_count_gain_checks(pg_temp.u(102), ARRAY[pg_temp.id('line:LATE')])), 'another organization''s lines are not listed');
SELECT pg_temp.as_user(2);
SELECT pg_temp.expect_error($$SELECT public.list_inventory_count_gain_checks(pg_temp.u(101), array_fill(pg_temp.id('line:LATE'), ARRAY[201]))$$, 'at most 200', '22023');

-- ---------------------------------------------------------------------------------------
-- 14. Batches: one blocked line refuses the whole batch.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.shelf('BAT1', 5, 0); SELECT pg_temp.shelf('BAT2', 5, 2);
SELECT pg_temp.put('line:bat1', to_jsonb(pg_temp.c(3, 'BAT1', '9', 'bat-1'))); SELECT pg_temp.put('line:bat2', to_jsonb(pg_temp.c(3, 'BAT2', '6', 'bat-2')));
SELECT pg_temp.put('bat_ledger', pg_temp.ledger()); SELECT pg_temp.put('bat_dec', to_jsonb(pg_temp.decisions()));
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:bat1'), pg_temp.id('line:bat2')], 'approve', 'bat-ap')$$, 'P7G1 BAT2 are still in Unassigned', '55000');
SELECT pg_temp.assert(pg_temp.ledger() = pg_temp.val('bat_ledger') AND to_jsonb(pg_temp.decisions()) = pg_temp.val('bat_dec'), 'nothing in the batch was applied');
SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:bat1')], 'approve', 'bat-ap2');
SELECT pg_temp.assert(pg_temp.here('BAT1') = 9 AND pg_temp.here('BAT2') = 5, 'without the blocked line it applies');

-- ---------------------------------------------------------------------------------------
-- 15. Cumulative windows (R3.1) are unchanged by rule U.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.shelf('W1', 5, 1);
SELECT pg_temp.put('line:w1', to_jsonb(pg_temp.c(3, 'W1', '6', 'w1-1')));
SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:w1')], 'reject', 'w1-rj');
SELECT pg_temp.fix_unassigned('W1', -1);
SELECT pg_temp.put('line:w1b', to_jsonb(pg_temp.c(3, 'W1', '7', 'w1-2')));
SELECT pg_temp.assert(pg_temp.codes(pg_temp.id('line:w1b')) = '{}' AND (pg_temp.ev(pg_temp.id('line:w1b'))->>'prior_gain')::numeric = 0, 'a U-held gain never enters the prior sum');
-- An additional-stock approval restarts gains only.
SELECT pg_temp.shelf('W2', 20, 0);
SELECT pg_temp.c(3, 'W2', '18', 'w2-1'); SELECT pg_temp.c(3, 'W2', '19', 'w2-2');
SELECT pg_temp.fix_unassigned('W2', 1);
SELECT pg_temp.put('line:w2', to_jsonb(pg_temp.c(3, 'W2', '20', 'w2-3')));
SELECT pg_temp.assert(pg_temp.codes(pg_temp.id('line:w2')) = '{U}', 'gain 1 plus prior 1 is under the threshold: U alone');
SELECT pg_temp.additional(2, ARRAY[pg_temp.id('line:w2')], 'Confirmed as extra stock', 'w2-add');
SELECT pg_temp.fix_unassigned('W2', -1);
SELECT pg_temp.assert(pg_temp.codes(pg_temp.c(3, 'W2', '19', 'w2-4')) = '{CL}', 'the loss window was not restarted');
-- Not CG. M: the loss just before it was never decided, so a higher count waits (spec 19.2, R-2).
SELECT pg_temp.put('line:w2b', to_jsonb(pg_temp.c(3, 'W2', '22', 'w2-5')));
SELECT pg_temp.assert(pg_temp.codes(pg_temp.id('line:w2b')) = '{M}' AND (pg_temp.ev(pg_temp.id('line:w2b'))->>'prior_gain')::numeric = 0, 'the gain window was restarted');
-- A rejection restarts neither.
SELECT pg_temp.shelf('W3', 20, 0);
SELECT pg_temp.c(3, 'W3', '22', 'w3-1');
SELECT pg_temp.put('line:w3', to_jsonb(pg_temp.c(3, 'W3', '23', 'w3-2')));
SELECT pg_temp.decide(2, ARRAY[pg_temp.id('line:w3')], 'reject', 'w3-rj');
SELECT pg_temp.assert(pg_temp.codes(pg_temp.c(3, 'W3', '23', 'w3-3')) = '{CG}', 'a rejection does not restart the gain window');

-- ---------------------------------------------------------------------------------------
-- 16. The ledger backstop holds for any writer, and only the acknowledged approval opens it.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.shelf('RAW', 10, 2);
SELECT pg_temp.put('line:raw', to_jsonb(pg_temp.c(3, 'RAW', '5', 'raw-1')));
RESET ROLE;
CREATE FUNCTION pg_temp.raw_gain(_code text, _line uuid) RETURNS void LANGUAGE sql AS $$
  INSERT INTO public.inventory_adjustments (organization_id, inventory_item_id, inventory_location_id, adjustment_amount,
    previous_quantity, new_quantity, reason, created_by, source_type, inventory_count_line_id)
  VALUES (pg_temp.u(101), pg_temp.item(_code), pg_temp.loc(_code), 1, 10, 11, 'Physical count', pg_temp.u(2), 'physical_count', _line) $$;
SELECT pg_temp.expect_error($$SELECT pg_temp.raw_gain('RAW', pg_temp.id('line:raw'))$$, '2 each of P7G1 RAW are still in Unassigned', '55000');
SELECT pg_temp.expect_error($$SELECT pg_temp.raw_gain('X3', pg_temp.id('line:X3'))$$, 'Recount X3', '55000');
SELECT pg_temp.assert((SELECT array_agg(p.proname::text ORDER BY p.proname::text) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
    AND position('medspend.count_additional_stock' IN p.prosrc) > 0)
  = ARRAY['approve_inventory_count_lines_as_additional', 'tg_check_inventory_count_gain_decision', 'tg_guard_inventory_count_gain'],
  'exactly three functions know the acknowledgment setting');
SELECT pg_temp.assert(NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc ~ 'set_config\(\s*_'),
  'no public function sets a caller-named setting');
SELECT pg_temp.assert(NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid IN ('public.inventory_adjustments'::regclass, 'public.inventory_count_line_decisions'::regclass)
  AND tgname IN ('inventory_adjustments_unassigned_gain_guard', 'inventory_count_line_decisions_unassigned_gain') AND tgenabled <> 'O'), 'both guards are enabled');

-- ---------------------------------------------------------------------------------------
-- 17. count-review-v2 (G1-D10).
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.assert((SELECT bool_and(rule_version = 'count-review-v2') FROM public.inventory_count_line_evaluations
  WHERE organization_id IN (pg_temp.u(101), pg_temp.u(103))), 'every new evaluation is v2');
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(3);
SELECT pg_temp.assert(public.preview_inventory_count(pg_temp.u(101), pg_temp.loc('G_LOSS'), pg_temp.lines(101, pg_temp.loc('G_LOSS')))->>'ruleVersion' = 'count-review-v2',
  'preview reports v2');
SELECT pg_temp.shelf('V1', 20, 0);
SELECT pg_temp.put('line:v1', to_jsonb(pg_temp.c(3, 'V1', '22', 'v1-1')));
RESET ROLE;
-- Stand in for a count submitted before this migration.
ALTER TABLE public.inventory_count_line_evaluations DISABLE TRIGGER USER;
SELECT pg_temp.expect_error($$UPDATE public.inventory_count_line_evaluations SET rule_version = 'count-review-v1' WHERE count_line_id = pg_temp.id('line:gu')$$,
  'rule_u_version_check', '23514');
UPDATE public.inventory_count_line_evaluations SET rule_version = 'count-review-v1' WHERE count_line_id = pg_temp.id('line:v1');
ALTER TABLE public.inventory_count_line_evaluations ENABLE TRIGGER USER;
-- The evidence rules are constraints too, whatever wrote the row.
ALTER TABLE public.inventory_count_line_decisions DISABLE TRIGGER USER;
SELECT pg_temp.expect_error($$UPDATE public.inventory_count_line_decisions SET reason = 'short' WHERE count_line_id = pg_temp.id('line:hc')$$,
  'additional_stock_check', '23514');
SELECT pg_temp.expect_error($$UPDATE public.inventory_count_line_decisions SET unassigned_quantity = NULL WHERE count_line_id = pg_temp.id('line:hb2')$$,
  'gain_evidence_check', '23514');
ALTER TABLE public.inventory_count_line_decisions ENABLE TRIGGER USER;
SET LOCAL ROLE authenticated;
SELECT pg_temp.assert(pg_temp.codes(pg_temp.c(3, 'V1', '23', 'v1-2')) = '{CG}', 'a v1 gain still counts toward a v2 gain');

-- ---------------------------------------------------------------------------------------
-- 18. History and registry integrity, for privileged writers too.
-- ---------------------------------------------------------------------------------------
RESET ROLE;
SELECT pg_temp.expect_error($$UPDATE public.inventory_location_events SET details = '{}' WHERE organization_id = pg_temp.u(101)$$, 'append-only');
SELECT pg_temp.expect_error($$DELETE FROM public.inventory_location_events WHERE organization_id = pg_temp.u(101)$$, 'append-only');
SELECT pg_temp.expect_error($$UPDATE public.inventory_location_items SET active = false WHERE organization_id = pg_temp.u(101)$$, 'change only through the location functions', '42501');
SELECT pg_temp.expect_error($$DELETE FROM public.inventory_location_items WHERE organization_id = pg_temp.u(101)$$, 'Assignments are never deleted', '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.inventory_location_items (organization_id, inventory_location_id, inventory_item_id, source)
  VALUES (pg_temp.u(101), pg_temp.loc('Shelf 1'), pg_temp.item('E_ZERO'), 'manual')$$, 'change only through the location functions', '42501');

-- ---------------------------------------------------------------------------------------
-- 19. "Can't find it?" item requests (G1-D11).
-- ---------------------------------------------------------------------------------------
-- What a request must never touch: stock, catalog, purchasing or budgets.
CREATE FUNCTION pg_temp.world() RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE _table regclass; _hash text; _out jsonb := pg_temp.ledger();
BEGIN
  FOR _table IN SELECT c.oid::regclass FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r'
      AND c.relname ~ '^(catalog|products|supply_request|budget|invoice|vendor|purchas|notification)' ORDER BY 1 LOOP
    EXECUTE format('SELECT count(*) || md5(coalesce(string_agg(r::text, %L ORDER BY r::text), %L)) FROM %s r', ',', '', _table) INTO _hash;
    _out := _out || jsonb_build_object(_table::text, _hash);
  END LOOP;
  RETURN _out;
END $$;
SELECT pg_temp.put('world', pg_temp.world());
SELECT pg_temp.assert((SELECT count(*) FROM jsonb_object_keys(pg_temp.val('world'))) > 15, 'the comparison covers the purchasing, catalog and budget tables');
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(3);
SELECT pg_temp.put('rq1', public.request_inventory_item(pg_temp.u(101), pg_temp.loc('Shelf 1'), '  Leukotape   P 38 mm ', 'Beiersdorf, tan', 'rq-1'));
SELECT pg_temp.assert(pg_temp.val('rq1')->>'status' = 'open' AND NOT (pg_temp.val('rq1')->>'duplicate')::boolean AND NOT (pg_temp.val('rq1')->>'replayed')::boolean, 'staff ask for an item');
SELECT pg_temp.assert((public.request_inventory_item(pg_temp.u(101), pg_temp.loc('Shelf 1'), '  Leukotape   P 38 mm ', 'Beiersdorf, tan', 'rq-1')->>'replayed')::boolean, 'a retry replays');
SELECT pg_temp.expect_error($$SELECT public.request_inventory_item(pg_temp.u(101), pg_temp.loc('Shelf 1'), 'Something else', NULL, 'rq-1')$$, 'already used for a different request', '23505');
SELECT pg_temp.as_user(4);
SELECT pg_temp.put('rq1d', public.request_inventory_item(pg_temp.u(101), pg_temp.loc('Shelf 1'), 'leukotape p 38 MM', NULL, 'rq-2'));
SELECT pg_temp.assert((pg_temp.val('rq1d')->>'duplicate')::boolean AND pg_temp.val('rq1d')->>'requestId' = pg_temp.val('rq1')->>'requestId'
  AND NOT (pg_temp.val('rq1d')->>'requestedByMe')::boolean, 'the same item at the same place returns the open request');
SELECT pg_temp.assert(NOT (public.request_inventory_item(pg_temp.u(101), NULL, 'Leukotape P 38 mm', NULL, 'rq-3')->>'duplicate')::boolean
  AND (public.request_inventory_item(pg_temp.u(101), NULL, 'LEUKOTAPE P 38 mm', NULL, 'rq-4')->>'duplicate')::boolean
  AND (SELECT count(*) = 2 FROM pg_temp.requests()), 'without a location it is a separate request, itself de-duplicated');
SELECT pg_temp.assert(pg_temp.events(pg_temp.loc('Shelf 1'), 'item_requested') = 1, 'one event for the request at the location');
SELECT pg_temp.expect_error($$SELECT public.request_inventory_item(pg_temp.u(101), NULL, '   ', NULL, 'rq-bad')$$, 'Say what the item is', '22023');
SELECT pg_temp.expect_error($$SELECT public.request_inventory_item(pg_temp.u(101), pg_temp.loc('Old Kit'), 'X', NULL, 'rq-bad')$$, 'Choose an active cabinet', '22023');
SELECT pg_temp.expect_error($$SELECT public.request_inventory_item(pg_temp.u(101), pg_temp.unassigned(pg_temp.u(101)), 'X', NULL, 'rq-bad')$$, 'Choose an active cabinet', '22023');
SELECT pg_temp.as_user(5);
SELECT pg_temp.expect_error($$SELECT public.request_inventory_item(pg_temp.u(102), pg_temp.loc('Shelf 1'), 'X', NULL, 'rq-bad')$$, 'Inventory location not found', 'P0002');
SELECT pg_temp.expect_error($$SELECT public.request_inventory_item(pg_temp.u(101), NULL, 'X', NULL, 'rq-bad')$$, 'Forbidden: organization membership required', '42501');
-- Staff see the request at the location; only administrators see and resolve the list.
SELECT pg_temp.as_user(3);
SELECT pg_temp.assert(public.get_inventory_location_home(pg_temp.u(101), pg_temp.loc('Shelf 1'))->'itemRequests'->0->>'status' = 'open', 'Cabinet Home shows it as open');
SELECT pg_temp.expect_error($$SELECT public.list_inventory_item_requests(pg_temp.u(101))$$, 'Forbidden: owner or admin access required', '42501');
SELECT pg_temp.expect_error($$SELECT public.resolve_inventory_item_request(pg_temp.u(101), (pg_temp.val('rq1')->>'requestId')::uuid, 'added', pg_temp.item('E_ZERO'), true, NULL, 'rs-1')$$,
  'Forbidden: owner or admin access required', '42501');
SELECT pg_temp.as_user(2);
SELECT pg_temp.assert((SELECT count(*) = 2 AND bool_and(pg_temp.no_money(r)) AND bool_or(r->>'locationPath' = 'Training Room › Cabinet A › Shelf 1' AND r->>'details' = 'Beiersdorf, tan')
  FROM public.list_inventory_item_requests(pg_temp.u(101)) r), 'administrators see both, with place and details, and no money fields');
SELECT pg_temp.put('rq3id', (SELECT r->'id' FROM public.list_inventory_item_requests(pg_temp.u(101)) r WHERE r->>'locationPath' IS NULL));
-- Declining needs a note and changes nothing else.
SELECT pg_temp.expect_error($$SELECT public.resolve_inventory_item_request(pg_temp.u(101), pg_temp.id('rq3id'), 'declined', NULL, false, ' ', 'rs-3')$$, 'Say why', '22023');
SELECT pg_temp.assert(public.resolve_inventory_item_request(pg_temp.u(101), pg_temp.id('rq3id'), 'declined', NULL, false, 'We use Strappal', 'rs-3')->>'status' = 'declined', 'declined with a note');
RESET ROLE;
SELECT pg_temp.assert(pg_temp.world() = pg_temp.val('world'), 'asking and declining touch no stock, catalog, purchasing or budget row');
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(2);
-- Adding links an existing active item of this organization.
SELECT pg_temp.expect_error($$SELECT public.resolve_inventory_item_request(pg_temp.u(101), (pg_temp.val('rq1')->>'requestId')::uuid, 'added', NULL, true, NULL, 'rs-1')$$, 'Choose an item in your inventory', 'P0002');
SELECT pg_temp.expect_error($$SELECT public.resolve_inventory_item_request(pg_temp.u(101), (pg_temp.val('rq1')->>'requestId')::uuid, 'added', pg_temp.item('AS_B'), true, NULL, 'rs-1')$$, 'Choose an item in your inventory', 'P0002');
SELECT pg_temp.expect_error($$SELECT public.resolve_inventory_item_request(pg_temp.u(101), (pg_temp.val('rq1')->>'requestId')::uuid, 'added', pg_temp.item('AS_OFF'), true, NULL, 'rs-1')$$, 'is archived', '55000');
SELECT pg_temp.put('rs_ledger', pg_temp.ledger());
SELECT pg_temp.put('rs1', public.resolve_inventory_item_request(pg_temp.u(101), (pg_temp.val('rq1')->>'requestId')::uuid, 'added', pg_temp.item('E_ZERO'), true, NULL, 'rs-1'));
SELECT pg_temp.assert(pg_temp.val('rs1')->>'status' = 'added' AND (pg_temp.val('rs1')->>'assigned')::boolean AND pg_temp.assigned(pg_temp.item('E_ZERO'), pg_temp.loc('Shelf 1')), 'added and placed at the location');
SELECT pg_temp.i1(pg_temp.val('rs_ledger'), 'resolve as added');
SELECT pg_temp.assert((public.resolve_inventory_item_request(pg_temp.u(101), (pg_temp.val('rq1')->>'requestId')::uuid, 'added', pg_temp.item('E_ZERO'), true, NULL, 'rs-1')->>'replayed')::boolean, 'a retry replays');
SELECT pg_temp.expect_error($$SELECT public.resolve_inventory_item_request(pg_temp.u(101), (pg_temp.val('rq1')->>'requestId')::uuid, 'declined', NULL, false, 'Changed my mind', 'rs-9')$$, 'already resolved', '55000');
SELECT pg_temp.assert((SELECT requested_name = 'Leukotape   P 38 mm' AND details = 'Beiersdorf, tan' AND requested_by = pg_temp.u(3) FROM pg_temp.requests()
  WHERE id = (pg_temp.val('rq1')->>'requestId')::uuid), 'the staff member''s words are kept as written');
SELECT pg_temp.as_user(3);
SELECT pg_temp.assert((SELECT r->>'status' = 'added' AND r->>'resolvedItemName' = 'P7G1 E_ZERO' AND (r->>'requestedByMe')::boolean
  FROM jsonb_array_elements(public.get_inventory_location_home(pg_temp.u(101), pg_temp.loc('Shelf 1'))->'itemRequests') r), 'staff see the outcome');
SELECT pg_temp.assert(NOT (public.request_inventory_item(pg_temp.u(101), pg_temp.loc('Shelf 1'), 'Leukotape P 38 mm', NULL, 'rq-5')->>'duplicate')::boolean, 'after resolution it can be asked for again');
SELECT public.request_inventory_item(pg_temp.u(101), NULL, 'Limit ' || n, NULL, 'lim-' || n) FROM generate_series(1, 18) n;
SELECT pg_temp.expect_error($$SELECT public.request_inventory_item(pg_temp.u(101), NULL, 'Limit 19', NULL, 'lim-19')$$, 'You have sent 20 item requests', '55000');
RESET ROLE;
SELECT pg_temp.expect_error($$UPDATE public.inventory_item_requests SET requested_name = 'Rewritten' WHERE id = (pg_temp.val('rq1')->>'requestId')::uuid$$, 'original request cannot be changed', '42501');
SELECT pg_temp.expect_error($$UPDATE public.inventory_item_requests SET details = 'Rewritten' WHERE request_key = 'lim-1'$$, 'original request cannot be changed', '42501');
SELECT pg_temp.expect_error($$UPDATE public.inventory_item_requests SET status = 'open' WHERE id = (pg_temp.val('rq1')->>'requestId')::uuid$$, 'already resolved', '55000');
SELECT pg_temp.expect_error($$DELETE FROM public.inventory_item_requests WHERE organization_id = pg_temp.u(101)$$, 'Item requests are kept', '42501');
SELECT pg_temp.assert((SELECT array_agg(DISTINCT confrelid::regclass::text ORDER BY confrelid::regclass::text) FROM pg_constraint
    WHERE contype = 'f' AND conrelid = 'public.inventory_item_requests'::regclass)
  <@ ARRAY['auth.users', 'inventory_items', 'inventory_locations', 'organizations'], 'no link to purchasing, budget or catalog tables');

-- ---------------------------------------------------------------------------------------
-- 20. Member reads.
-- ---------------------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(3);
SELECT pg_temp.put('home', public.get_inventory_location_home(pg_temp.u(101), pg_temp.loc('MIX')));
SELECT pg_temp.assert(pg_temp.val('home')->>'role' = 'staff' AND pg_temp.no_money(pg_temp.val('home')), 'Cabinet Home names the role and no money');
SELECT pg_temp.assert(pg_temp.val('home')->'capabilities' = '{"count": true, "addItems": true, "putAway": true, "manageLocation": true, "manageLabels": false,
  "archiveToUnassigned": false, "use": false, "move": false}', 'staff capabilities');
SELECT pg_temp.assert((SELECT (i->>'underReview')::boolean AND i->>'quantity' = '5' AND i->>'unassignedQuantity' = '2' AND (i->>'assigned')::boolean AND NOT (i->>'neverCounted')::boolean
  FROM jsonb_array_elements(pg_temp.val('home')->'items') i WHERE i->>'name' = 'P7G1 MIX'), 'the waiting item reads as under review at its recorded quantity');
SELECT pg_temp.assert((SELECT (i->>'recountRequested')::boolean FROM jsonb_array_elements(public.get_inventory_location_home(pg_temp.u(101), pg_temp.loc('HD'))->'items') i),
  'a rejected count asks for a recount');
SELECT pg_temp.as_user(2);
SELECT pg_temp.assert(public.get_inventory_location_home(pg_temp.u(101), pg_temp.loc('MIX'))->'capabilities' @> '{"manageLabels": true, "archiveToUnassigned": true}', 'admin capabilities');
SELECT pg_temp.as_user(3);
SELECT pg_temp.assert((SELECT jsonb_agg(b->>'name') = '["Training Room", "Cabinet A", "Shelf 1"]' FROM jsonb_array_elements(
  public.get_inventory_location_home(pg_temp.u(101), pg_temp.loc('Shelf 1'))->'location'->'breadcrumb') b), 'breadcrumb from the top');
SELECT pg_temp.assert((SELECT t.path = 'Training Room › Cabinet A › Shelf 1' AND t.depth = 3 AND t.child_count = 1 AND t.assigned_count = 2 AND t.stocked_count = 1
  FROM public.list_inventory_location_tree(pg_temp.u(101)) t WHERE t.id = pg_temp.loc('Shelf 1')), 'tree row');
SELECT pg_temp.assert(NOT EXISTS (SELECT 1 FROM public.list_inventory_location_tree(pg_temp.u(101)) t WHERE t.id = pg_temp.loc('Old Kit'))
  AND EXISTS (SELECT 1 FROM public.list_inventory_location_tree(pg_temp.u(101), true) t WHERE t.id = pg_temp.loc('Old Kit') AND NOT t.active), 'archived locations only on request');
SELECT pg_temp.assert((SELECT r->>'unassignedQuantity' = '2' AND (r->>'assignedHere')::boolean AND r->'locations'->0->>'path' = 'MIX' AND pg_temp.no_money(r)
  FROM public.search_inventory_stock(pg_temp.u(101), 'p7g1 mix', pg_temp.loc('MIX')) r WHERE r->>'name' = 'P7G1 MIX'), 'search shows where stock is');
SELECT pg_temp.assert((SELECT bool_and((r->>'unassignedQuantity')::numeric > 0) AND count(*) > 0 FROM public.search_inventory_stock(pg_temp.u(101), NULL, NULL, true) r), 'put-away list: only stock not yet put away');
SELECT pg_temp.assert((SELECT count(*) = 0 FROM public.search_inventory_stock(pg_temp.u(101), '%') r), 'wildcards are literal');
SELECT pg_temp.assert((SELECT count(*) = 0 FROM public.search_inventory_stock(pg_temp.u(101), 'P_B') r), 'other organizations'' items never appear');
SELECT pg_temp.assert((SELECT count(*) = 2 AND bool_and(pg_temp.no_money(r)) FROM public.list_inventory_location_events(pg_temp.u(101), pg_temp.loc('Shelf 1'), 2) r), 'history pages');
SELECT pg_temp.as_user(5);
SELECT pg_temp.expect_error($$SELECT public.get_inventory_location_home(pg_temp.u(101), pg_temp.loc('MIX'))$$, 'Forbidden: organization membership required', '42501');
SELECT pg_temp.expect_error($$SELECT public.get_inventory_location_home(pg_temp.u(102), pg_temp.loc('MIX'))$$, 'Inventory location not found', 'P0002');
SELECT pg_temp.expect_error($$SELECT * FROM public.list_inventory_location_tree(pg_temp.u(101))$$, 'Forbidden: organization membership required', '42501');
SELECT pg_temp.expect_error($$SELECT public.search_inventory_stock(pg_temp.u(101))$$, 'Forbidden: organization membership required', '42501');
SELECT pg_temp.expect_error($$SELECT public.list_inventory_location_events(pg_temp.u(102), pg_temp.loc('MIX'))$$, 'Inventory location not found', 'P0002');

-- ---------------------------------------------------------------------------------------
-- 21. Direct access: none for clients.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.as_user(1);
SELECT pg_temp.expect_error($$SELECT * FROM public.inventory_location_items$$, 'permission denied', '42501');
SELECT pg_temp.expect_error($$SELECT * FROM public.inventory_location_events$$, 'permission denied', '42501');
SELECT pg_temp.expect_error($$SELECT * FROM public.inventory_item_requests$$, 'permission denied', '42501');
SELECT pg_temp.expect_error($$SELECT public.inventory_transfer_internal(pg_temp.u(101), pg_temp.item('P1'), pg_temp.loc('Away Cart'), pg_temp.loc('Shelf 1'), 1, 'x', 'manual', 'owner')$$, 'permission denied', '42501');
SELECT pg_temp.expect_error($$SELECT public.inventory_assign_location_item(pg_temp.u(101), pg_temp.loc('Shelf 1'), pg_temp.item('P1'), 'manual', 'owner')$$, 'permission denied', '42501');
SET LOCAL ROLE anon;
SELECT pg_temp.expect_error($$SELECT public.get_inventory_location_home(NULL, NULL)$$, 'permission denied', '42501');
SELECT pg_temp.expect_error($$SELECT public.put_away_inventory_stock(NULL, NULL, NULL, 1, 'x')$$, 'permission denied', '42501');
RESET ROLE;

SET CONSTRAINTS ALL IMMEDIATE;
SELECT 'Phase 7G.1 staff locations behavior: PASS' AS result;
ROLLBACK;
