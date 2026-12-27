-- Phase 7G.4 rollback-only behavioral verification: inventory count review and reconciliation.
-- Run against a disposable database after every migration through
-- 20261208120000_phase7g4_inventory_count_review.sql. Every fixture and mutation is rolled
-- back; SET CONSTRAINTS ALL IMMEDIATE before the rollback evaluates the deferred quantity
-- invariant for every row this suite touched.
--
-- Sections: 1 thresholds (count-review-v1 matrix), 2 cumulative (window, reset, gross,
-- auto-only), 3 notes, 4 idempotency and staleness, 5 the deployed application's 4-argument
-- call, 6 preview, 7 review queue, 8 approve, 9 reject, 10 self-approval and the
-- single-administrator exception, 11 negative and stale approvals, 12 batch atomicity,
-- 13 supersession, 14 count page, history and session reads, 15 archive guard,
-- 16 immutability and record integrity, 17 grants and tenant isolation, 18 invoice removal,
-- 19 cascades.

BEGIN;

DO $phase7g4_fixture_guard$
BEGIN
  IF EXISTS (SELECT 1 FROM auth.users
             WHERE id BETWEEN '74470000-0000-4000-8000-000000000001'::uuid AND '74470000-0000-4000-8000-000000000099'::uuid)
     OR EXISTS (SELECT 1 FROM public.organizations
             WHERE id BETWEEN '74470000-0000-4000-8000-000000000101'::uuid AND '74470000-0000-4000-8000-000000000199'::uuid) THEN
    RAISE EXCEPTION 'Phase 7G.4 rollback-test fixture IDs already exist';
  END IF;
END
$phase7g4_fixture_guard$;

CREATE FUNCTION pg_temp.expect_error(_statement text, _expected text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE _statement;
  EXCEPTION WHEN OTHERS THEN
    IF position(_expected IN SQLERRM) = 0 THEN
      RAISE EXCEPTION 'Expected error containing "%", got "%" (%)', _expected, SQLERRM, SQLSTATE;
    END IF;
    RETURN;
  END;
  RAISE EXCEPTION 'Statement unexpectedly succeeded; expected "%": %', _expected, _statement;
END;
$$;

CREATE FUNCTION pg_temp.assert(_condition boolean, _message text)
RETURNS void LANGUAGE plpgsql AS $$ BEGIN IF _condition IS NOT TRUE THEN RAISE EXCEPTION 'Check failed: %', _message; END IF; END; $$;

CREATE FUNCTION pg_temp.as_user(_user_id uuid)
RETURNS void LANGUAGE sql AS $$ SELECT pg_catalog.set_config('request.jwt.claim.sub', _user_id::text, true) $$;

CREATE FUNCTION pg_temp.u(_n integer)
RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('74470000-0000-4000-8000-' || lpad(_n::text, 12, '0'))::uuid $$;

CREATE TEMP TABLE phase7g4_values (name text PRIMARY KEY, value jsonb) ON COMMIT DROP;
GRANT ALL ON phase7g4_values TO authenticated, anon;

CREATE FUNCTION pg_temp.val(_name text)
RETURNS jsonb LANGUAGE sql AS $$ SELECT value FROM phase7g4_values WHERE name = _name $$;
CREATE FUNCTION pg_temp.put(_name text, _value jsonb)
RETURNS jsonb LANGUAGE sql AS $$
  INSERT INTO phase7g4_values VALUES (_name, _value) ON CONFLICT (name) DO UPDATE SET value = EXCLUDED.value RETURNING value $$;
CREATE FUNCTION pg_temp.item(_code text)
RETURNS uuid LANGUAGE sql AS $$ SELECT (value #>> '{}')::uuid FROM phase7g4_values WHERE name = 'item:' || _code $$;
CREATE FUNCTION pg_temp.loc(_code text)
RETURNS uuid LANGUAGE sql AS $$ SELECT (value #>> '{}')::uuid FROM phase7g4_values WHERE name = 'loc:' || _code $$;
CREATE FUNCTION pg_temp.org(_code text)
RETURNS uuid LANGUAGE sql AS $$ SELECT (value #>> '{}')::uuid FROM phase7g4_values WHERE name = 'org:' || _code $$;

CREATE FUNCTION pg_temp.qty(_code text)
RETURNS numeric LANGUAGE sql SECURITY DEFINER AS $$
  SELECT balance.quantity FROM public.inventory_location_balances balance, phase7g4_values item, phase7g4_values loc
  WHERE item.name = 'item:' || _code AND loc.name = 'loc:' || _code
    AND balance.inventory_item_id = (item.value #>> '{}')::uuid AND balance.inventory_location_id = (loc.value #>> '{}')::uuid $$;
CREATE FUNCTION pg_temp.ver(_code text)
RETURNS bigint LANGUAGE sql SECURITY DEFINER AS $$
  SELECT balance.version FROM public.inventory_location_balances balance, phase7g4_values item, phase7g4_values loc
  WHERE item.name = 'item:' || _code AND loc.name = 'loc:' || _code
    AND balance.inventory_item_id = (item.value #>> '{}')::uuid AND balance.inventory_location_id = (loc.value #>> '{}')::uuid $$;
CREATE FUNCTION pg_temp.total(_code text)
RETURNS numeric LANGUAGE sql SECURITY DEFINER AS $$
  SELECT quantity FROM public.inventory_items WHERE id = (SELECT (value #>> '{}')::uuid FROM phase7g4_values WHERE name = 'item:' || _code) $$;
CREATE FUNCTION pg_temp.unassigned(_organization uuid)
RETURNS uuid LANGUAGE sql SECURITY DEFINER AS $$
  SELECT id FROM public.inventory_locations WHERE organization_id = _organization AND kind = 'unassigned' $$;

-- The count line of a saved count for one item (by default, the only line).
CREATE FUNCTION pg_temp.line(_summary jsonb, _item uuid DEFAULT NULL)
RETURNS uuid LANGUAGE sql SECURITY DEFINER AS $$
  SELECT id FROM public.inventory_count_lines WHERE count_session_id = (_summary->>'sessionId')::uuid
    AND (_item IS NULL OR inventory_item_id = _item) $$;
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
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT coalesce(jsonb_agg(to_jsonb(adjustment) ORDER BY created_at), '[]')
  FROM public.inventory_adjustments adjustment WHERE inventory_count_line_id = _line $$;

-- The gross auto-applied loss (or gain) for a scenario shelf, all time. (Every scenario
-- runs within one transaction, so all of it is inside one 30-day window.)
CREATE FUNCTION pg_temp.auto_sum(_code text, _sign integer)
RETURNS numeric LANGUAGE sql SECURITY DEFINER AS $$
  SELECT coalesce(sum(abs(delta)), 0) FROM public.inventory_count_line_evaluations
  WHERE inventory_item_id = pg_temp.item(_code) AND inventory_location_id = pg_temp.loc(_code)
    AND outcome = 'auto_applied' AND sign(delta) = _sign $$;

-- Everything a refused count or decision must leave alone.
CREATE FUNCTION pg_temp.state(_organization uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT jsonb_build_object(
    'items', (SELECT coalesce(jsonb_agg(jsonb_build_array(id, quantity) ORDER BY id), '[]')
              FROM public.inventory_items WHERE organization_id = _organization),
    'balances', (SELECT coalesce(jsonb_agg(jsonb_build_array(inventory_item_id, inventory_location_id, quantity, version)
                 ORDER BY inventory_item_id, inventory_location_id), '[]')
                 FROM public.inventory_location_balances WHERE organization_id = _organization),
    'adjustments', (SELECT count(*) FROM public.inventory_adjustments WHERE organization_id = _organization),
    'sessions', (SELECT count(*) FROM public.inventory_count_sessions WHERE organization_id = _organization),
    'lines', (SELECT count(*) FROM public.inventory_count_lines WHERE organization_id = _organization),
    'evaluations', (SELECT count(*) FROM public.inventory_count_line_evaluations WHERE organization_id = _organization),
    'decisions', (SELECT coalesce(jsonb_agg(jsonb_build_array(count_line_id, decision) ORDER BY count_line_id), '[]')
                  FROM public.inventory_count_line_decisions WHERE organization_id = _organization))
$$;

-- A stocked one-item storage location per scenario, placed through the owner functions.
-- Runs as postgres with the owner's identity; a zero stock was placed once and moved out.
CREATE FUNCTION pg_temp.stock(_organization uuid, _code text, _quantity numeric)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
  _item uuid := gen_random_uuid();
  _location uuid;
  _owner uuid;
  _placed numeric := greatest(_quantity, 1);
BEGIN
  SELECT user_id INTO _owner FROM public.organization_memberships
  WHERE organization_id = _organization AND role = 'owner' AND active;
  INSERT INTO public.inventory_items (id, organization_id, name, unit, quantity, active)
  VALUES (_item, _organization, 'Phase 7G.4 ' || _code, 'each', _placed, true);
  PERFORM pg_temp.as_user(_owner);
  _location := public.create_inventory_location(_organization, 'Shelf ' || _code);
  PERFORM public.move_inventory_stock(_organization, _item, pg_temp.unassigned(_organization), _location, _placed, 'fx-in-' || _code);
  IF _quantity = 0 THEN
    -- Phase 7G.1: the unit is corrected away, not moved to Unassigned or another shelf, so rules U
    -- and M (count-review-v2) do not fire on opening counts that test the count-review-v1 rules.
    PERFORM public.adjust_inventory_location_quantity(_organization, _item, _location, -1, 'Correction');
  END IF;
  PERFORM pg_temp.put('item:' || _code, to_jsonb(_item));
  PERFORM pg_temp.put('loc:' || _code, to_jsonb(_location));
  PERFORM pg_temp.put('org:' || _code, to_jsonb(_organization));
END $$;

CREATE FUNCTION pg_temp.owner_of(_organization uuid)
RETURNS uuid LANGUAGE sql SECURITY DEFINER AS $$
  SELECT user_id FROM public.organization_memberships WHERE organization_id = _organization AND role = 'owner' AND active $$;

-- Owner moves stock between a scenario shelf and Unassigned (positive: out of the shelf).
CREATE FUNCTION pg_temp.move_out(_code text, _quantity numeric, _key text)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE _owner uuid; _caller text := current_setting('request.jwt.claim.sub', true);
BEGIN
  _owner := pg_temp.owner_of(pg_temp.org(_code));
  PERFORM pg_temp.as_user(_owner);
  PERFORM public.move_inventory_stock(pg_temp.org(_code), pg_temp.item(_code), pg_temp.loc(_code),
    pg_temp.unassigned(pg_temp.org(_code)), _quantity, _key);
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', _caller, true);
END $$;

-- The count lines a member would send for a scenario shelf right now.
-- Every item on the page is confirmed at its quantity except the scenario item.
CREATE FUNCTION pg_temp.lines(_code text, _counted text)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_agg(jsonb_build_object('inventoryItemId', page_item->>'inventoryItemId',
      'observedVersion', (page_item->>'version')::bigint,
      'countedQuantity', CASE WHEN (page_item->>'inventoryItemId')::uuid = pg_temp.item(_code) THEN _counted
                              ELSE page_item->>'quantity' END))
  FROM jsonb_array_elements(public.get_inventory_count_location(pg_temp.org(_code), pg_temp.loc(_code))->'items') page_item $$;

-- Count a scenario shelf as a user through the 7G.4 application's call (or the deployed 4-argument one).
CREATE FUNCTION pg_temp.count(_code text, _counted text, _user integer, _key text, _notes jsonb DEFAULT '{}', _old boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE _lines jsonb;
BEGIN
  PERFORM pg_temp.as_user(pg_temp.u(_user));
  _lines := pg_temp.lines(_code, _counted);
  IF _old THEN
    RETURN public.submit_inventory_count(pg_temp.org(_code), pg_temp.loc(_code), _lines, _key);
  END IF;
  RETURN public.submit_inventory_count(pg_temp.org(_code), pg_temp.loc(_code), _lines, _key, _notes);
END $$;

-- Count and remember the summary as <name>.
CREATE FUNCTION pg_temp.c(_name text, _code text, _counted text, _user integer DEFAULT 3, _notes jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.put('code:' || _name, to_jsonb(_code));
  SELECT pg_temp.put(_name, pg_temp.count(_code, _counted, _user, 'key-' || _name, _notes)) $$;
-- The scenario item's line of the count saved as <name>.
CREATE FUNCTION pg_temp.l(_name text)
RETURNS uuid LANGUAGE sql AS $$ SELECT pg_temp.line(pg_temp.val(_name), pg_temp.item(pg_temp.val('code:' || _name) #>> '{}')) $$;

CREATE FUNCTION pg_temp.decide(_user integer, _organization uuid, _lines uuid[], _decision text, _key text,
  _reason text DEFAULT NULL, _exceptional boolean DEFAULT false, _expected jsonb DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.as_user(pg_temp.u(_user));
  RETURN public.decide_inventory_count_lines(_organization, _lines, _decision, _reason, _exceptional, _key, _expected);
END $$;

CREATE FUNCTION pg_temp.queue(_user integer, _organization uuid)
RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.as_user(pg_temp.u(_user));
  RETURN public.list_inventory_count_review_queue(_organization);
END $$;
CREATE FUNCTION pg_temp.queued(_queue jsonb, _line uuid)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT row FROM jsonb_array_elements(_queue->'rows') row WHERE row->>'countLineId' = _line::text $$;

-- ---------------------------------------------------------------------------------------
-- Fixtures. A (101): owner 1, admin 2, staff 3, staff 4, admin 8 (removed later).
-- B (102): owner 5 (the only administrator), staff 6, admin 9 (inactive). 7 belongs to nothing.
-- ---------------------------------------------------------------------------------------
INSERT INTO auth.users (id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
SELECT pg_temp.u(n), 'authenticated', 'authenticated', 'phase7g4-' || n || '@example.invalid', '', now(), '{}', '{}', now(), now()
FROM generate_series(1, 9) n;

INSERT INTO public.organizations (id, name, created_by) VALUES
  (pg_temp.u(101), 'Phase 7G.4 Organization', pg_temp.u(1)),
  (pg_temp.u(102), 'Phase 7G.4 Single Admin Organization', pg_temp.u(5));

INSERT INTO public.organization_memberships (organization_id, user_id, role, active) VALUES
  (pg_temp.u(101), pg_temp.u(1), 'owner', true),
  (pg_temp.u(101), pg_temp.u(2), 'admin', true),
  (pg_temp.u(101), pg_temp.u(3), 'staff', true),
  (pg_temp.u(101), pg_temp.u(4), 'staff', true),
  (pg_temp.u(101), pg_temp.u(8), 'admin', true),
  (pg_temp.u(102), pg_temp.u(5), 'owner', true),
  (pg_temp.u(102), pg_temp.u(6), 'staff', true),
  (pg_temp.u(102), pg_temp.u(9), 'admin', false);

-- Threshold matrix: code, system, counted, held, codes. Codes fire independently (spec 3.3), so a
-- single loss or gain of 3 or more also fires CL or CG with a prior sum of 0.
CREATE TEMP TABLE phase7g4_matrix (code text PRIMARY KEY, s numeric, c text, held boolean, codes text[]) ON COMMIT DROP;
GRANT ALL ON phase7g4_matrix TO authenticated;
INSERT INTO phase7g4_matrix VALUES
  ('T20_19', 20, '19', false, '{}'),          -- required: automatic
  ('T20_16', 20, '16', true, '{L1,CL}'),         -- required: held
  ('T20_14', 20, '14', true, '{L1,L2,CL}'),         -- required: held
  ('T4_1', 4, '1', true, '{L1,L2,CL}'),          -- required: held
  ('T3_0', 3, '0', true, '{L1,L2,Z,CL}'),        -- required: held
  ('T17_0', 17, '0', true, '{L1,L2,Z,CL}'),      -- required: held
  ('T0_5', 0, '5', true, '{G,O,CG}'),            -- required: held
  ('T10_20', 10, '20', true, '{G,CG}'),          -- required: held
  ('T0_1', 0, '1', true, '{O}'),              -- opening count of one
  ('T0_2', 0, '2', true, '{O}'),
  ('T2_1', 2, '1', false, '{}'),              -- loss 1 never holds alone
  ('T2_0', 2, '0', true, '{L2,Z}'),
  ('T1_0', 1, '0', false, '{}'),              -- Z needs a system quantity of at least 2
  ('T8_6', 8, '6', true, '{L2}'),             -- L2 boundary: 2 is exactly 25% of 8
  ('T9_7', 9, '7', false, '{}'),              -- 2 is under 25% of 9
  ('T10_8', 10, '8', false, '{}'),
  ('T10_7', 10, '7', true, '{L1,L2,CL}'),        -- L1 boundary: loss of exactly 3
  ('T100_97', 100, '97', true, '{L1,CL}'),       -- L1 is absolute, not a percentage
  ('T100_98', 100, '98', false, '{}'),
  ('T10_12', 10, '12', false, '{}'),          -- gain of 2 applies
  ('T10_13', 10, '13', true, '{G,CG}'),          -- G boundary
  ('T10_10', 10, '10', false, '{}'),          -- unchanged
  ('T2.5_0', 2.5, '0', true, '{L2,Z}'),       -- exact decimals
  ('T1.5_0', 1.5, '0', false, '{}'),
  ('T10_12.999999', 10, '12.999999', false, '{}'),
  ('T10_7.000001', 10, '7.000001', true, '{L2}');  -- loss 2.999999: below L1, but at least 25% of 10

SELECT pg_temp.stock(pg_temp.u(101), code, s) FROM phase7g4_matrix;
-- Cumulative, decisions and the rest (all organization A unless noted).
SELECT pg_temp.stock(pg_temp.u(101), code, s) FROM (VALUES
  ('R', 20), ('RJ_CUM', 20), ('SUP_CUM', 20), ('GAIN', 10), ('GROSS', 10), ('WIN', 20),
  ('ADMIN_HELD', 20), ('ADMIN_AUTO', 20), ('OWNER_HELD', 20),
  ('NOTE', 20), ('IDEM', 20), ('STALE', 20), ('OLD', 20), ('OLD_ZERO', 0), ('OLD_SUP', 20), ('PREVIEW', 20),
  ('AP', 20), ('RJ', 20), ('SELF', 20), ('SELF_RJ', 20), ('NEG', 20), ('EXPECT', 20), ('BATCH1', 20), ('BATCH2', 20),
  ('SS', 20), ('SS_AUTO', 20), ('ARCH', 0), ('CHECK', 20), ('REMOVED', 20),
  ('NR_SELF', 20), ('NR_CYCLE', 20), ('NR_OTHER', 20), ('NR_OTHER_G', 10), ('NR_SELF_G', 10), ('NR_SUP_G', 10),
  ('NR_REPLAY', 20), ('DIR_LOSS', 20), ('DIR_GAIN', 20)) fixture(code, s);
SELECT pg_temp.stock(pg_temp.u(102), code, s) FROM (VALUES ('B_SELF', 20), ('B_STAFF', 20), ('B_SECOND', 20), ('B_NR', 20)) fixture(code, s);
-- A second item on the CHECK shelf, so supersession rules can be tested one condition at a time.
INSERT INTO public.inventory_items (id, organization_id, name, unit, quantity, active) VALUES
  (pg_temp.u(502), pg_temp.u(101), 'Phase 7G.4 CHECK other', 'each', 5, true);
SELECT pg_temp.as_user(pg_temp.u(1));
SELECT public.move_inventory_stock(pg_temp.u(101), pg_temp.u(502), pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('CHECK'), 5, 'fx-check-other');
SELECT pg_temp.put('item:CHECK_OTHER', to_jsonb(pg_temp.u(502))), pg_temp.put('loc:CHECK_OTHER', pg_temp.val('loc:CHECK')),
  pg_temp.put('org:CHECK_OTHER', to_jsonb(pg_temp.u(101)));
SELECT pg_temp.as_user(pg_temp.u(1));
RESET ROLE;

SELECT pg_temp.assert(NOT EXISTS (SELECT 1 FROM public.inventory_count_line_evaluations WHERE organization_id IN (pg_temp.u(101), pg_temp.u(102)))
  AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions WHERE organization_id IN (pg_temp.u(101), pg_temp.u(102))),
  'stock placement writes no review rows');

-- ---------------------------------------------------------------------------------------
-- 1. count-review-v1 threshold matrix (staff counter).
-- ---------------------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
DO $thresholds$
DECLARE
  _row record;
  _version bigint;
  _total numeric;
  _summary jsonb;
  _line uuid;
  _evaluation jsonb;
BEGIN
  FOR _row IN SELECT * FROM phase7g4_matrix ORDER BY code LOOP
    _version := pg_temp.ver(_row.code);
    _total := pg_temp.total(_row.code);
    _summary := pg_temp.c('m:' || _row.code, _row.code, _row.c);
    _line := pg_temp.line(_summary);
    _evaluation := pg_temp.ev(_line);
    PERFORM pg_temp.assert((_evaluation->>'outcome') = CASE WHEN _row.held THEN 'held' ELSE 'auto_applied' END,
      format('%s outcome (%s)', _row.code, _evaluation->>'outcome'));
    PERFORM pg_temp.assert(pg_temp.codes(_line) = _row.codes,
      format('%s codes %s, expected %s', _row.code, pg_temp.codes(_line), _row.codes));
    PERFORM pg_temp.assert(_evaluation->>'rule_version' = 'count-review-v2', _row.code || ' rule version');
    PERFORM pg_temp.assert(_evaluation->>'counter_role' = 'staff', _row.code || ' counter role');
    PERFORM pg_temp.assert((_evaluation->>'system_quantity')::numeric = _row.s
      AND (_evaluation->>'counted_quantity')::numeric = _row.c::numeric
      AND (_evaluation->>'delta')::numeric = _row.c::numeric - _row.s, _row.code || ' evaluation quantities');
    PERFORM pg_temp.assert(pg_temp.ver(_row.code) = _version + 1, _row.code || ' version moves once either way');
    PERFORM pg_temp.assert((_summary->>'lineCount')::int = 1
      AND (_summary->>'heldCount')::int = CASE WHEN _row.held THEN 1 ELSE 0 END
      AND (_summary->>'differenceCount')::int = CASE WHEN _row.c::numeric <> _row.s THEN 1 ELSE 0 END
      AND (_summary->>'changedCount')::int = CASE WHEN NOT _row.held AND _row.c::numeric <> _row.s THEN 1 ELSE 0 END
      AND (_summary->>'appliedCount') = (_summary->>'changedCount'), _row.code || ' summary counts');
    IF _row.held THEN
      PERFORM pg_temp.assert(pg_temp.qty(_row.code) = _row.s, _row.code || ' held: quantity unchanged');
      PERFORM pg_temp.assert(pg_temp.total(_row.code) = _total, _row.code || ' held: organization total unchanged');
      PERFORM pg_temp.assert(pg_temp.line_adjustments(_line) = '[]'::jsonb, _row.code || ' held: no ledger row');
      PERFORM pg_temp.assert(_evaluation->>'applied_adjustment_id' IS NULL, _row.code || ' held: no applied adjustment');
      PERFORM pg_temp.assert(jsonb_array_length(_summary->'heldItems') = 1
        AND _summary->'heldItems'->0->>'difference' = trim_scale(_row.c::numeric - _row.s)::text
        AND _summary->'heldItems'->0->'ruleCodes' = to_jsonb(_row.codes), _row.code || ' held item in the summary');
    ELSE
      PERFORM pg_temp.assert(pg_temp.qty(_row.code) = _row.c::numeric, _row.code || ' auto: quantity is the count');
      PERFORM pg_temp.assert(pg_temp.total(_row.code) = _total + (_row.c::numeric - _row.s), _row.code || ' auto: total moves by the difference');
      PERFORM pg_temp.assert(jsonb_array_length(pg_temp.line_adjustments(_line)) = 1
        AND (pg_temp.line_adjustments(_line)->0->>'adjustment_amount')::numeric = _row.c::numeric - _row.s
        AND pg_temp.line_adjustments(_line)->0->>'created_by' = pg_temp.u(3)::text
        AND pg_temp.line_adjustments(_line)->0->>'id' = _evaluation->>'applied_adjustment_id', _row.code || ' auto: one ledger row');
      PERFORM pg_temp.assert(_summary->'heldItems' = '[]'::jsonb, _row.code || ' auto: nothing held');
    END IF;
  END LOOP;
END
$thresholds$;

-- Administrators and owners count under the same rule.
DO $counter_roles$
BEGIN
  PERFORM pg_temp.c('admin_held', 'ADMIN_HELD', '16', 2);
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('admin_held'))->>'outcome' = 'held'
    AND pg_temp.ev(pg_temp.l('admin_held'))->>'counter_role' = 'admin'
    AND pg_temp.codes(pg_temp.l('admin_held')) = '{L1,CL}', 'an admin count of 20 -> 16 is held');
  PERFORM pg_temp.c('admin_auto', 'ADMIN_AUTO', '19', 2);
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('admin_auto'))->>'outcome' = 'auto_applied' AND pg_temp.qty('ADMIN_AUTO') = 19,
    'an admin count of 20 -> 19 applies');
  PERFORM pg_temp.c('owner_held', 'OWNER_HELD', '16', 1);
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('owner_held'))->>'outcome' = 'held'
    AND pg_temp.ev(pg_temp.l('owner_held'))->>'counter_role' = 'owner' AND pg_temp.qty('OWNER_HELD') = 20,
    'an owner count of 20 -> 16 is held');
END
$counter_roles$;

-- ---------------------------------------------------------------------------------------
-- 2. Cumulative: repeated small losses, a checkpoint only at an approval of the same
--    direction (never at a rejection or a supersession), gross directional sums, the 30-day
--    window, only auto-applied lines.
-- ---------------------------------------------------------------------------------------
DO $cumulative$
DECLARE _evaluation jsonb;
BEGIN
  PERFORM pg_temp.c('r1', 'R', '19');
  PERFORM pg_temp.c('r2', 'R', '18');
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('r1'))->>'outcome' = 'auto_applied'
    AND pg_temp.ev(pg_temp.l('r2'))->>'outcome' = 'auto_applied'
    AND (pg_temp.ev(pg_temp.l('r2'))->>'prior_loss')::numeric = 1, 'two single losses apply');
  PERFORM pg_temp.c('r3', 'R', '17');
  _evaluation := pg_temp.ev(pg_temp.l('r3'));
  PERFORM pg_temp.assert(_evaluation->>'outcome' = 'held' AND pg_temp.codes(pg_temp.l('r3')) = '{CL}'
    AND (_evaluation->>'prior_loss')::numeric = 2 AND (_evaluation->>'prior_gain')::numeric = 0
    AND _evaluation->'prior_line_ids' = jsonb_build_array(pg_temp.l('r1'), pg_temp.l('r2'))
    AND _evaluation->>'loss_reset_at' IS NULL AND _evaluation->>'gain_reset_at' IS NULL
    AND (_evaluation->>'window_start')::timestamptz = (_evaluation->>'submitted_at')::timestamptz - interval '30 days',
    'the third small loss in 30 days is held (CL) with its evidence');
  PERFORM pg_temp.assert(pg_temp.qty('R') = 18, 'held CL line leaves 18');
  -- A held line never counts toward the cumulative sum.
  PERFORM pg_temp.c('r3b', 'R', '17');
  PERFORM pg_temp.assert((pg_temp.ev(pg_temp.l('r3b'))->>'prior_loss')::numeric = 2
    AND pg_temp.codes(pg_temp.l('r3b')) = '{CL}', 'a recount after a held line sees only auto-applied losses');
  PERFORM pg_temp.assert(pg_temp.dec(pg_temp.l('r3'))->>'decision' = 'superseded', 'the recount superseded the first held line');
  -- An approved loss restarts the loss count.
  PERFORM pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('r3b')], 'approve', 'r-approve');
  PERFORM pg_temp.assert(pg_temp.qty('R') = 17, 'approved CL line applies');
  PERFORM pg_temp.c('r4', 'R', '16');
  _evaluation := pg_temp.ev(pg_temp.l('r4'));
  PERFORM pg_temp.assert(_evaluation->>'outcome' = 'auto_applied' AND (_evaluation->>'prior_loss')::numeric = 0
    AND _evaluation->'prior_line_ids' = '[]'::jsonb
    AND (_evaluation->>'loss_reset_at')::timestamptz = (pg_temp.dec(pg_temp.l('r3b'))->>'decided_at')::timestamptz
    AND _evaluation->>'gain_reset_at' IS NULL,
    'an approved loss restarts the loss count');
  PERFORM pg_temp.c('r5', 'R', '15');
  PERFORM pg_temp.c('r6', 'R', '14');
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('r5'))->>'outcome' = 'auto_applied'
    AND pg_temp.ev(pg_temp.l('r6'))->>'outcome' = 'held' AND pg_temp.codes(pg_temp.l('r6')) = '{CL}',
    'the cumulative count rebuilds after the reset');

  -- A rejection (another administrator, staff counter) never restarts the count.
  PERFORM pg_temp.c('rj1', 'RJ_CUM', '19');
  PERFORM pg_temp.c('rj2', 'RJ_CUM', '18');
  PERFORM pg_temp.c('rj3', 'RJ_CUM', '17');
  PERFORM pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('rj3')], 'reject', 'rj-reject', 'Count again please');
  PERFORM pg_temp.c('rj4', 'RJ_CUM', '17');
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('rj4'))->>'outcome' = 'held' AND pg_temp.codes(pg_temp.l('rj4')) = '{CL}'
    AND (pg_temp.ev(pg_temp.l('rj4'))->>'prior_loss')::numeric = 2 AND pg_temp.ev(pg_temp.l('rj4'))->>'loss_reset_at' IS NULL
    AND pg_temp.qty('RJ_CUM') = 18,
    'rejection does not restart the cumulative count');

  -- Supersede does not reset.
  PERFORM pg_temp.c('su1', 'SUP_CUM', '19');
  PERFORM pg_temp.c('su2', 'SUP_CUM', '18');
  PERFORM pg_temp.c('su3', 'SUP_CUM', '17');
  PERFORM pg_temp.c('su4', 'SUP_CUM', '18');   -- unchanged recount: applies, supersedes su3
  PERFORM pg_temp.assert(pg_temp.dec(pg_temp.l('su3'))->>'decision' = 'superseded'
    AND pg_temp.ev(pg_temp.l('su4'))->>'outcome' = 'auto_applied', 'an unchanged recount supersedes a held line and applies');
  PERFORM pg_temp.c('su5', 'SUP_CUM', '17');
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('su5'))->>'outcome' = 'held'
    AND (pg_temp.ev(pg_temp.l('su5'))->>'prior_loss')::numeric = 2 AND pg_temp.ev(pg_temp.l('su5'))->>'loss_reset_at' IS NULL,
    'supersession does not restart the cumulative count');

  -- Gains accumulate the same way (CG).
  PERFORM pg_temp.c('g1', 'GAIN', '11');
  PERFORM pg_temp.c('g2', 'GAIN', '12');
  PERFORM pg_temp.c('g3', 'GAIN', '13');
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('g3'))->>'outcome' = 'held' AND pg_temp.codes(pg_temp.l('g3')) = '{CG}'
    AND (pg_temp.ev(pg_temp.l('g3'))->>'prior_gain')::numeric = 2 AND pg_temp.qty('GAIN') = 12, 'the third small gain is held (CG)');

  -- Gross and directional: losses and gains never net out.
  PERFORM pg_temp.c('x1', 'GROSS', '11');
  PERFORM pg_temp.c('x2', 'GROSS', '10');
  PERFORM pg_temp.c('x3', 'GROSS', '11');
  PERFORM pg_temp.c('x4', 'GROSS', '10');
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('x4'))->>'outcome' = 'auto_applied'
    AND (pg_temp.ev(pg_temp.l('x4'))->>'prior_loss')::numeric = 1 AND (pg_temp.ev(pg_temp.l('x4'))->>'prior_gain')::numeric = 2,
    'alternating single changes: gross sums by direction');
  PERFORM pg_temp.c('x5', 'GROSS', '11');
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('x5'))->>'outcome' = 'held' AND pg_temp.codes(pg_temp.l('x5')) = '{CG}',
    'a third gain is held although the net change is +1');
  PERFORM pg_temp.c('x6', 'GROSS', '9');
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('x6'))->>'outcome' = 'held' AND pg_temp.codes(pg_temp.l('x6')) = '{CL}'
    AND pg_temp.dec(pg_temp.l('x5'))->>'decision' = 'superseded', 'a third loss is held (CL) and supersedes the held gain');

  PERFORM pg_temp.c('w1', 'WIN', '19');
  PERFORM pg_temp.c('w2', 'WIN', '18');
END
$cumulative$;

-- ---------------------------------------------------------------------------------------
-- 2a. Rejection never restarts cumulative protection (post-review refinement of D-2/D-3,
--     2026-12-09), whoever rejects; an approval checkpoints only its own direction.
-- ---------------------------------------------------------------------------------------
DO $no_reset$
DECLARE _evaluation jsonb; _i integer; _before jsonb;
BEGIN
  -- A. One administrator: two small losses, a held third, rejected by that same administrator,
  --    then another small loss. The loss is held; the rejection restarted nothing.
  PERFORM pg_temp.c('nr_s1', 'NR_SELF', '19', 2);
  PERFORM pg_temp.c('nr_s2', 'NR_SELF', '18', 2);
  PERFORM pg_temp.c('nr_s3', 'NR_SELF', '17', 2);
  PERFORM pg_temp.assert(pg_temp.codes(pg_temp.l('nr_s3')) = '{CL}' AND pg_temp.qty('NR_SELF') = 18, 'A: the third loss is held');
  PERFORM pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('nr_s3')], 'reject', 'nr-s-reject', 'My own miscount');
  PERFORM pg_temp.assert(pg_temp.dec(pg_temp.l('nr_s3'))->>'decision' = 'rejected'
    AND pg_temp.dec(pg_temp.l('nr_s3'))->>'decided_by' = pg_temp.u(2)::text
    AND pg_temp.dec(pg_temp.l('nr_s3'))->>'reason' = 'My own miscount'
    AND pg_temp.dec(pg_temp.l('nr_s3'))->>'decided_at' IS NOT NULL
    AND pg_temp.ev(pg_temp.l('nr_s3'))->>'counted_quantity' = '17'
    AND pg_temp.qty('NR_SELF') = 18 AND pg_temp.line_adjustments(pg_temp.l('nr_s3')) = '[]'::jsonb,
    'A: the self-rejection is recorded with reviewer, time and reason, and changes no stock');
  PERFORM pg_temp.c('nr_s4', 'NR_SELF', '17', 2);
  _evaluation := pg_temp.ev(pg_temp.l('nr_s4'));
  PERFORM pg_temp.assert(_evaluation->>'outcome' = 'held' AND pg_temp.codes(pg_temp.l('nr_s4')) = '{CL}'
    AND (_evaluation->>'prior_loss')::numeric = 2 AND _evaluation->>'loss_reset_at' IS NULL
    AND _evaluation->'prior_line_ids' = jsonb_build_array(pg_temp.l('nr_s1'), pg_temp.l('nr_s2'))
    AND pg_temp.qty('NR_SELF') = 18,
    'A/D: after a self-rejection the next small loss is still held, with the same earlier losses');

  -- B. Repeated reject-and-recount cycles cannot drift stock: every further loss is held,
  --    the stock stays put, and the unreviewed loss stays under 3 however the losses are sliced.
  PERFORM pg_temp.c('nr_c1', 'NR_CYCLE', '19', 2);
  PERFORM pg_temp.c('nr_c2', 'NR_CYCLE', '18', 2);
  FOR _i IN 1..4 LOOP
    PERFORM pg_temp.c('nr_cy' || _i, 'NR_CYCLE', '17', 2);
    PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('nr_cy' || _i))->>'outcome' = 'held'
      AND (pg_temp.ev(pg_temp.l('nr_cy' || _i))->>'prior_loss')::numeric = 2, 'B: cycle ' || _i || ' loss is held');
    PERFORM pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('nr_cy' || _i)], 'reject', 'nr-cy-reject-' || _i, 'Count it again');
    PERFORM pg_temp.assert(pg_temp.qty('NR_CYCLE') = 18, 'B: cycle ' || _i || ' leaves the stock at 18');
  END LOOP;
  -- Smaller slices approach but never reach a third unit without review.
  PERFORM pg_temp.c('nr_f1', 'NR_CYCLE', '17.5', 2);
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('nr_f1'))->>'outcome' = 'auto_applied', 'B: a half-unit loss after the rejections applies');
  PERFORM pg_temp.c('nr_f2', 'NR_CYCLE', '17', 2);
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('nr_f2'))->>'outcome' = 'held'
    AND (pg_temp.ev(pg_temp.l('nr_f2'))->>'prior_loss')::numeric = 2.5, 'B: the next half unit is held at a cumulative 3');
  PERFORM pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('nr_f2')], 'reject', 'nr-f-reject', 'Count it again');
  PERFORM pg_temp.c('nr_f3', 'NR_CYCLE', '17', 2);
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('nr_f3'))->>'outcome' = 'held'
    AND pg_temp.auto_sum('NR_CYCLE', -1) = 2.5 AND pg_temp.qty('NR_CYCLE') = 17.5,
    'B: after five rejections the unreviewed loss is still under 3 and the stock moved only 2.5');

  -- C. Another administrator rejects: no reset, losses and gains.
  PERFORM pg_temp.c('nr_o1', 'NR_OTHER', '19');
  PERFORM pg_temp.c('nr_o2', 'NR_OTHER', '18');
  PERFORM pg_temp.c('nr_o3', 'NR_OTHER', '17');
  PERFORM pg_temp.decide(8, pg_temp.u(101), ARRAY[pg_temp.l('nr_o3')], 'reject', 'nr-o-reject', 'Wrong shelf');
  PERFORM pg_temp.c('nr_o4', 'NR_OTHER', '17');
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('nr_o4'))->>'outcome' = 'held'
    AND (pg_temp.ev(pg_temp.l('nr_o4'))->>'prior_loss')::numeric = 2 AND pg_temp.qty('NR_OTHER') = 18,
    'C: another administrator''s rejection does not restart the loss count');
  PERFORM pg_temp.c('nr_og1', 'NR_OTHER_G', '11');
  PERFORM pg_temp.c('nr_og2', 'NR_OTHER_G', '12');
  PERFORM pg_temp.c('nr_og3', 'NR_OTHER_G', '13');
  PERFORM pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('nr_og3')], 'reject', 'nr-og-reject', 'Wrong shelf');
  PERFORM pg_temp.c('nr_og4', 'NR_OTHER_G', '13');
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('nr_og4'))->>'outcome' = 'held' AND pg_temp.codes(pg_temp.l('nr_og4')) = '{CG}'
    AND (pg_temp.ev(pg_temp.l('nr_og4'))->>'prior_gain')::numeric = 2 AND pg_temp.ev(pg_temp.l('nr_og4'))->>'gain_reset_at' IS NULL
    AND pg_temp.qty('NR_OTHER_G') = 12,
    'C: another administrator''s rejection does not restart the gain count');

  -- D. An administrator rejects their own held gain: no reset.
  PERFORM pg_temp.c('nr_sg1', 'NR_SELF_G', '11', 2);
  PERFORM pg_temp.c('nr_sg2', 'NR_SELF_G', '12', 2);
  PERFORM pg_temp.c('nr_sg3', 'NR_SELF_G', '13', 2);
  PERFORM pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('nr_sg3')], 'reject', 'nr-sg-reject', 'My own miscount');
  PERFORM pg_temp.c('nr_sg4', 'NR_SELF_G', '13', 2);
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('nr_sg4'))->>'outcome' = 'held'
    AND (pg_temp.ev(pg_temp.l('nr_sg4'))->>'prior_gain')::numeric = 2 AND pg_temp.qty('NR_SELF_G') = 12,
    'D: a self-rejected gain does not restart the gain count');

  -- E. A superseded held gain restarts nothing either.
  PERFORM pg_temp.c('nr_e1', 'NR_SUP_G', '11');
  PERFORM pg_temp.c('nr_e2', 'NR_SUP_G', '12');
  PERFORM pg_temp.c('nr_e3', 'NR_SUP_G', '13');
  PERFORM pg_temp.c('nr_e4', 'NR_SUP_G', '13');
  PERFORM pg_temp.assert(pg_temp.dec(pg_temp.l('nr_e3'))->>'decision' = 'superseded'
    AND pg_temp.ev(pg_temp.l('nr_e4'))->>'outcome' = 'held' AND (pg_temp.ev(pg_temp.l('nr_e4'))->>'prior_gain')::numeric = 2
    AND pg_temp.ev(pg_temp.l('nr_e4'))->>'gain_reset_at' IS NULL, 'E: supersession does not restart the gain count');

  -- F. An approved loss checkpoints losses only; earlier gains still count.
  PERFORM pg_temp.c('dl1', 'DIR_LOSS', '21');
  PERFORM pg_temp.c('dl2', 'DIR_LOSS', '22');
  PERFORM pg_temp.c('dl3', 'DIR_LOSS', '21');
  PERFORM pg_temp.c('dl4', 'DIR_LOSS', '20');
  PERFORM pg_temp.assert((pg_temp.ev(pg_temp.l('dl4'))->>'prior_gain')::numeric = 2
    AND (pg_temp.ev(pg_temp.l('dl4'))->>'prior_loss')::numeric = 1 AND pg_temp.ev(pg_temp.l('dl4'))->>'outcome' = 'auto_applied',
    'F: two small gains and two small losses apply');
  PERFORM pg_temp.c('dl5', 'DIR_LOSS', '17');
  PERFORM pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('dl5')], 'approve', 'dl-approve');
  PERFORM pg_temp.assert(pg_temp.qty('DIR_LOSS') = 17, 'F: the approved loss applies');
  PERFORM pg_temp.c('dl6', 'DIR_LOSS', '18');
  _evaluation := pg_temp.ev(pg_temp.l('dl6'));
  PERFORM pg_temp.assert(_evaluation->>'outcome' = 'held' AND pg_temp.codes(pg_temp.l('dl6')) = '{CG}'
    AND (_evaluation->>'prior_gain')::numeric = 2 AND (_evaluation->>'prior_loss')::numeric = 0
    AND _evaluation->>'gain_reset_at' IS NULL
    AND (_evaluation->>'loss_reset_at')::timestamptz = (pg_temp.dec(pg_temp.l('dl5'))->>'decided_at')::timestamptz
    AND _evaluation->'prior_line_ids' = jsonb_build_array(pg_temp.l('dl1'), pg_temp.l('dl2')),
    'F: an approved loss leaves the earlier gains counting');
  PERFORM pg_temp.c('dl7', 'DIR_LOSS', '16');
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('dl7'))->>'outcome' = 'auto_applied'
    AND (pg_temp.ev(pg_temp.l('dl7'))->>'prior_loss')::numeric = 0 AND pg_temp.qty('DIR_LOSS') = 16,
    'F: losses before the approved loss are closed');

  -- F. An approved gain checkpoints gains only; earlier losses still count.
  PERFORM pg_temp.c('dg1', 'DIR_GAIN', '19');
  PERFORM pg_temp.c('dg2', 'DIR_GAIN', '18');
  PERFORM pg_temp.c('dg_g', 'DIR_GAIN', '19');
  PERFORM pg_temp.c('dg3', 'DIR_GAIN', '22');
  PERFORM pg_temp.assert(pg_temp.codes(pg_temp.l('dg3')) = '{G,CG}', 'F: a gain of 3 is held');
  PERFORM pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('dg3')], 'approve', 'dg-approve');
  PERFORM pg_temp.c('dg4', 'DIR_GAIN', '21');
  _evaluation := pg_temp.ev(pg_temp.l('dg4'));
  PERFORM pg_temp.assert(_evaluation->>'outcome' = 'held' AND pg_temp.codes(pg_temp.l('dg4')) = '{CL}'
    AND (_evaluation->>'prior_loss')::numeric = 2 AND _evaluation->>'loss_reset_at' IS NULL
    AND (_evaluation->>'gain_reset_at')::timestamptz = (pg_temp.dec(pg_temp.l('dg3'))->>'decided_at')::timestamptz
    AND pg_temp.qty('DIR_GAIN') = 22,
    'F: an approved gain leaves the earlier losses counting');
  PERFORM pg_temp.c('dg5', 'DIR_GAIN', '24');
  -- Phase 7G.1: it waits (M alone), because the undecided loss just before it is not settled by a
  -- higher count. The gain sum was restarted all the same: no CG.
  PERFORM pg_temp.assert(pg_temp.codes(pg_temp.l('dg5')) = '{M}'
    AND (pg_temp.ev(pg_temp.l('dg5'))->>'prior_gain')::numeric = 0 AND pg_temp.qty('DIR_GAIN') = 22,
    'F: gains before the approved gain are closed');

  -- I. A repeated rejection call: one decision, no stock change, no reset.
  PERFORM pg_temp.c('nr_r1', 'NR_REPLAY', '19');
  PERFORM pg_temp.c('nr_r2', 'NR_REPLAY', '18');
  PERFORM pg_temp.c('nr_r3', 'NR_REPLAY', '17');
  PERFORM pg_temp.put('nr_r_first', pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('nr_r3')], 'reject', 'nr-r-reject', 'Count it again'));
  _before := pg_temp.state(pg_temp.u(101));
  PERFORM pg_temp.put('nr_r_again', pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('nr_r3')], 'reject', 'nr-r-reject', 'Count it again'));
  PERFORM pg_temp.assert((pg_temp.val('nr_r_again')->>'replayed')::boolean
    AND pg_temp.val('nr_r_again')->'lines' = pg_temp.val('nr_r_first')->'lines'
    AND pg_temp.state(pg_temp.u(101)) = _before,
    'I: the replayed rejection returns the first result and writes nothing');
  PERFORM pg_temp.expect_error(format($$SELECT pg_temp.decide(8, pg_temp.u(101), ARRAY[%L::uuid], 'reject', 'nr-r-reject-2', 'Again')$$,
    pg_temp.l('nr_r3')), 'no longer awaiting review');
  PERFORM pg_temp.assert(pg_temp.state(pg_temp.u(101)) = _before AND pg_temp.qty('NR_REPLAY') = 18
    AND pg_temp.dec(pg_temp.l('nr_r3'))->>'decided_by' = pg_temp.u(2)::text,
    'I: a second rejection is refused; one decision row');
  PERFORM pg_temp.c('nr_r4', 'NR_REPLAY', '17');
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('nr_r4'))->>'outcome' = 'held'
    AND (pg_temp.ev(pg_temp.l('nr_r4'))->>'prior_loss')::numeric = 2, 'I: no reset after the repeated rejection');

  -- Later sections count the administrator's own pending lines: unchanged staff recounts
  -- supersede the ones left here (and, being unchanged, restart nothing).
  PERFORM pg_temp.c('nr_s_end', 'NR_SELF', '18');
  PERFORM pg_temp.c('nr_c_end', 'NR_CYCLE', '17.5');
  PERFORM pg_temp.c('nr_sg_end', 'NR_SELF_G', '12');
  PERFORM pg_temp.assert(pg_temp.dec(pg_temp.l('nr_s4'))->>'decision' = 'superseded'
    AND pg_temp.dec(pg_temp.l('nr_f3'))->>'decision' = 'superseded' AND pg_temp.dec(pg_temp.l('nr_sg4'))->>'decision' = 'superseded'
    AND (pg_temp.ev(pg_temp.l('nr_s_end'))->>'prior_loss')::numeric = 2, 'the scenario lines are superseded, history intact');
END
$no_reset$;
RESET ROLE;

-- G. Rejected-over history still ages out of the 30-day window normally (losses and gains).
DO $no_reset_window$
DECLARE
  _s2 timestamptz := (pg_temp.ev(pg_temp.l('nr_s2'))->>'submitted_at')::timestamptz;
  _g2 timestamptz := (pg_temp.ev(pg_temp.l('nr_sg2'))->>'submitted_at')::timestamptz;
  _result record;
BEGIN
  SELECT * INTO _result FROM public.inventory_count_review_evaluate(pg_temp.u(101), pg_temp.item('NR_SELF'), pg_temp.loc('NR_SELF'), 18, 17,
    _s2 + interval '29 days');
  PERFORM pg_temp.assert(_result.held AND _result.prior_loss = 2 AND _result.loss_reset_at IS NULL, 'G: losses inside 30 days still count after a rejection');
  SELECT * INTO _result FROM public.inventory_count_review_evaluate(pg_temp.u(101), pg_temp.item('NR_SELF'), pg_temp.loc('NR_SELF'), 18, 17,
    _s2 + interval '30 days');
  PERFORM pg_temp.assert(NOT _result.held AND _result.prior_loss = 0 AND _result.prior_line_ids = '{}', 'G: rejected-over losses age out at 30 days');
  SELECT * INTO _result FROM public.inventory_count_review_evaluate(pg_temp.u(101), pg_temp.item('NR_SELF_G'), pg_temp.loc('NR_SELF_G'), 12, 13,
    _g2 + interval '29 days');
  PERFORM pg_temp.assert(_result.held AND _result.prior_gain = 2, 'G: gains inside 30 days still count after a rejection');
  SELECT * INTO _result FROM public.inventory_count_review_evaluate(pg_temp.u(101), pg_temp.item('NR_SELF_G'), pg_temp.loc('NR_SELF_G'), 12, 13,
    _g2 + interval '30 days');
  PERFORM pg_temp.assert(NOT _result.held AND _result.prior_gain = 0, 'G: rejected-over gains age out at 30 days');
END
$no_reset_window$;

-- The only administrator: a self-rejection restarts nothing; the flagged exceptional approval
-- is an approval and checkpoints its own direction (losses here).
SET LOCAL ROLE authenticated;
DO $no_reset_single_admin$
BEGIN
  PERFORM pg_temp.c('bn1', 'B_NR', '19', 5);
  PERFORM pg_temp.c('bn2', 'B_NR', '18', 5);
  PERFORM pg_temp.c('bn3', 'B_NR', '17', 5);
  PERFORM pg_temp.decide(5, pg_temp.u(102), ARRAY[pg_temp.l('bn3')], 'reject', 'bn-reject', 'My own miscount');
  PERFORM pg_temp.c('bn4', 'B_NR', '17', 5);
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('bn4'))->>'outcome' = 'held'
    AND (pg_temp.ev(pg_temp.l('bn4'))->>'prior_loss')::numeric = 2 AND pg_temp.qty('B_NR') = 18,
    'the only administrator''s self-rejection does not restart the count');
  PERFORM pg_temp.expect_error(format($$SELECT pg_temp.decide(5, pg_temp.u(102), ARRAY[%L::uuid], 'approve', 'bn-plain')$$,
    pg_temp.l('bn4')), 'Another administrator must approve your own count');
  PERFORM pg_temp.decide(5, pg_temp.u(102), ARRAY[pg_temp.l('bn4')], 'approve', 'bn-approve', 'Confirmed by shelf audit', true);
  PERFORM pg_temp.assert(pg_temp.qty('B_NR') = 17 AND (pg_temp.dec(pg_temp.l('bn4'))->>'exceptional_self_approval')::boolean,
    'the flagged exceptional approval applies');
  PERFORM pg_temp.c('bn5', 'B_NR', '16', 5);
  PERFORM pg_temp.assert(pg_temp.ev(pg_temp.l('bn5'))->>'outcome' = 'auto_applied'
    AND (pg_temp.ev(pg_temp.l('bn5'))->>'prior_loss')::numeric = 0
    AND (pg_temp.ev(pg_temp.l('bn5'))->>'loss_reset_at')::timestamptz = (pg_temp.dec(pg_temp.l('bn4'))->>'decided_at')::timestamptz,
    'the exceptional approval checkpoints losses like any approval');
END
$no_reset_single_admin$;
RESET ROLE;

-- The 30-day window, exclusive at its start: evaluated directly at chosen instants.
DO $window$
DECLARE
  _w1 timestamptz := (pg_temp.ev(pg_temp.l('w1'))->>'submitted_at')::timestamptz;
  _w2 timestamptz := (pg_temp.ev(pg_temp.l('w2'))->>'submitted_at')::timestamptz;
  _result record;
BEGIN
  SELECT * INTO _result FROM public.inventory_count_review_evaluate(pg_temp.u(101), pg_temp.item('WIN'), pg_temp.loc('WIN'), 18, 17,
    _w2 + interval '29 days');
  PERFORM pg_temp.assert(_result.held AND _result.prior_loss = 2 AND _result.rule_codes = '{CL}', 'both losses inside 30 days');
  SELECT * INTO _result FROM public.inventory_count_review_evaluate(pg_temp.u(101), pg_temp.item('WIN'), pg_temp.loc('WIN'), 18, 17,
    _w1 + interval '30 days');
  PERFORM pg_temp.assert(NOT _result.held AND _result.prior_loss = 1 AND _result.prior_line_ids = ARRAY[pg_temp.l('w2')],
    'a line exactly 30 days old has left the window');
  SELECT * INTO _result FROM public.inventory_count_review_evaluate(pg_temp.u(101), pg_temp.item('WIN'), pg_temp.loc('WIN'), 18, 17,
    _w1 + interval '30 days' - interval '1 microsecond');
  PERFORM pg_temp.assert(_result.held AND _result.prior_loss = 2, 'a line one microsecond short of 30 days is inside');
  SELECT * INTO _result FROM public.inventory_count_review_evaluate(pg_temp.u(101), pg_temp.item('WIN'), pg_temp.loc('WIN'), 18, 17,
    _w2 + interval '31 days');
  PERFORM pg_temp.assert(NOT _result.held AND _result.prior_loss = 0, 'both losses outside 30 days');
  SELECT * INTO _result FROM public.inventory_count_review_evaluate(pg_temp.u(101), pg_temp.item('WIN'), pg_temp.loc('WIN'), 18, 17, _w2);
  PERFORM pg_temp.assert(_result.prior_loss = 1, 'the window ends strictly before the evaluated count');
  -- Per item and location: another item's losses do not count here.
  SELECT * INTO _result FROM public.inventory_count_review_evaluate(pg_temp.u(101), pg_temp.item('R'), pg_temp.loc('WIN'), 18, 17, now() + interval '1 day');
  PERFORM pg_temp.assert(_result.prior_loss = 0, 'cumulative sums are per item and location');
END
$window$;

-- ---------------------------------------------------------------------------------------
-- 3. Counter notes: optional, per item, at most 500 characters, outside the request hash.
-- ---------------------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.expect_error($$SELECT pg_temp.count('NOTE', '14', 3, 'note-bad-1', '[]')$$, 'Count notes must be keyed by inventory item');
SELECT pg_temp.expect_error($$SELECT pg_temp.count('NOTE', '14', 3, 'note-bad-2', jsonb_build_object(pg_temp.item('AP'), 'x'))$$,
  'A count note names an item that is not in this count');
SELECT pg_temp.expect_error($$SELECT pg_temp.count('NOTE', '14', 3, 'note-bad-3', jsonb_build_object(pg_temp.item('NOTE'), 5))$$,
  'Count notes must be text');
SELECT pg_temp.expect_error($$SELECT pg_temp.count('NOTE', '14', 3, 'note-bad-4', jsonb_build_object(pg_temp.item('NOTE'), repeat('x', 501)))$$,
  'Count notes can be at most 500 characters');
SELECT pg_temp.c('note', 'NOTE', '14', 3, jsonb_build_object(upper(pg_temp.item('NOTE')::text), 'Box was crushed on the shelf'));
SELECT pg_temp.assert(pg_temp.ev(pg_temp.l('note'))->>'counter_note' = 'Box was crushed on the shelf',
  'a note keyed by an upper-case item id is kept with the line');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.l('note'))->>'location_label_snapshot' = 'Shelf NOTE', 'the location name is snapshotted');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.l('m:T20_14'))->>'counter_note' IS NULL, 'notes are optional');
-- The same request with a different note is the same count.
SELECT pg_temp.as_user(pg_temp.u(3));
SELECT pg_temp.assert((public.submit_inventory_count(pg_temp.u(101), pg_temp.loc('NOTE'),
  jsonb_build_array(jsonb_build_object('inventoryItemId', pg_temp.item('NOTE'), 'observedVersion', pg_temp.ver('NOTE') - 1, 'countedQuantity', '14')),
  'key-note', jsonb_build_object(pg_temp.item('NOTE'), 'different'))->>'replayed')::boolean,
  'notes are not part of the request hash');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.l('note'))->>'counter_note' = 'Box was crushed on the shelf', 'a replay never rewrites a note');

-- ---------------------------------------------------------------------------------------
-- 4. Idempotent retries and stale counts.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.c('idem', 'IDEM', '14');
RESET ROLE;
SELECT pg_temp.put('idem_state', pg_temp.state(pg_temp.u(101)));
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(pg_temp.u(3));
SELECT pg_temp.put('idem_replay', public.submit_inventory_count(pg_temp.u(101), pg_temp.loc('IDEM'),
  jsonb_build_array(jsonb_build_object('inventoryItemId', pg_temp.item('IDEM'), 'observedVersion', pg_temp.ver('IDEM') - 1, 'countedQuantity', '14')),
  'key-idem', '{}'));
SELECT pg_temp.assert((pg_temp.val('idem_replay')->>'replayed')::boolean
  AND pg_temp.val('idem_replay')->>'sessionId' = pg_temp.val('idem')->>'sessionId'
  AND (pg_temp.val('idem_replay')->>'heldCount')::int = 1
  AND pg_temp.val('idem_replay')->'heldItems' = pg_temp.val('idem')->'heldItems', 'a retry returns the original held result');
SELECT pg_temp.expect_error($$SELECT public.submit_inventory_count(pg_temp.u(101), pg_temp.loc('IDEM'),
  jsonb_build_array(jsonb_build_object('inventoryItemId', pg_temp.item('IDEM'), 'observedVersion', pg_temp.ver('IDEM') - 1, 'countedQuantity', '15')),
  'key-idem', '{}')$$, 'This count request key was already used for a different count');
-- The 4-argument retry of a held count replays too (the guard only refuses new holds).
SELECT pg_temp.assert((public.submit_inventory_count(pg_temp.u(101), pg_temp.loc('IDEM'),
  jsonb_build_array(jsonb_build_object('inventoryItemId', pg_temp.item('IDEM'), 'observedVersion', pg_temp.ver('IDEM') - 1, 'countedQuantity', '14')),
  'key-idem')->>'replayed')::boolean, 'a 4-argument retry of the same key replays');
RESET ROLE;
SELECT pg_temp.assert(pg_temp.state(pg_temp.u(101)) = pg_temp.val('idem_state'), 'replays write nothing');
SET LOCAL ROLE authenticated;
-- Stale: the page was read before another count moved the version.
SELECT pg_temp.put('stale_lines', pg_temp.lines('STALE', '14'));
SELECT pg_temp.c('stale_other', 'STALE', '20', 4);
SELECT pg_temp.as_user(pg_temp.u(3));
SELECT pg_temp.expect_error($$SELECT public.submit_inventory_count(pg_temp.u(101), pg_temp.loc('STALE'), pg_temp.val('stale_lines'), 'stale-1', '{}')$$,
  'Inventory changed while you were counting');
-- A held count moves the version too: a count opened before it is stale.
SELECT pg_temp.put('stale_lines2', pg_temp.lines('STALE', '20'));
SELECT pg_temp.c('stale_held', 'STALE', '14', 4);
SELECT pg_temp.as_user(pg_temp.u(3));
SELECT pg_temp.expect_error($$SELECT public.submit_inventory_count(pg_temp.u(101), pg_temp.loc('STALE'), pg_temp.val('stale_lines2'), 'stale-2', '{}')$$,
  'Inventory changed while you were counting');

-- ---------------------------------------------------------------------------------------
-- 5. The deployed application's 4-argument call can never hold a line.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.put('old_auto', pg_temp.count('OLD', '19', 3, 'old-auto', '{}', true));
SELECT pg_temp.assert((pg_temp.val('old_auto')->>'changedCount')::int = 1 AND pg_temp.qty('OLD') = 19
  AND pg_temp.ev(pg_temp.line(pg_temp.val('old_auto')))->>'outcome' = 'auto_applied',
  '4-argument: an automatic count applies and is evaluated');
RESET ROLE;
SELECT pg_temp.put('old_state', pg_temp.state(pg_temp.u(101)));
SET LOCAL ROLE authenticated;
SELECT pg_temp.expect_error($$SELECT pg_temp.count('OLD', '14', 3, 'old-held', '{}', true)$$,
  'Some of these differences need an administrator''s review, and this version of SportSpend cannot send them for review');
SELECT pg_temp.expect_error($$SELECT pg_temp.count('OLD_ZERO', '1', 3, 'old-open', '{}', true)$$,
  'cannot send them for review');
SELECT pg_temp.expect_error($$SELECT pg_temp.count('OLD', '18', 3, 'old-cum-1', '{}', true) || pg_temp.count('OLD', '17', 3, 'old-cum-2', '{}', true)$$,
  'cannot send them for review');
RESET ROLE;
SELECT pg_temp.assert(pg_temp.state(pg_temp.u(101)) = pg_temp.val('old_state'), '4-argument refusals save nothing, even mid-statement');
SET LOCAL ROLE authenticated;
-- A 4-argument count that applies may supersede a held line (it is complete and applied).
SELECT pg_temp.c('old_sup_held', 'OLD_SUP', '14');
SELECT pg_temp.put('old_sup', pg_temp.count('OLD_SUP', '20', 4, 'old-sup', '{}', true));
SELECT pg_temp.assert(pg_temp.dec(pg_temp.l('old_sup_held'))->>'decision' = 'superseded'
  AND pg_temp.dec(pg_temp.l('old_sup_held'))->>'superseded_by_line_id' = pg_temp.line(pg_temp.val('old_sup'))::text
  AND pg_temp.qty('OLD_SUP') = 20, 'an applied 4-argument recount supersedes the held line');
-- The 4-argument read contract: summary keys a deployed client knows are unchanged.
SELECT pg_temp.assert(pg_temp.val('old_auto') ?& ARRAY['sessionId', 'locationId', 'locationName', 'submittedAt', 'lineCount',
  'changedCount', 'replayed'], '4-argument summary keeps every 7A.2 key');

-- ---------------------------------------------------------------------------------------
-- 6. Preview: member-only, read-only, the same rule.
-- ---------------------------------------------------------------------------------------
RESET ROLE;
SELECT pg_temp.put('preview_state', pg_temp.state(pg_temp.u(101)));
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(pg_temp.u(3));
SELECT pg_temp.put('preview', public.preview_inventory_count(pg_temp.u(101), pg_temp.loc('PREVIEW'), pg_temp.lines('PREVIEW', '14')));
SELECT pg_temp.assert(pg_temp.val('preview')->>'ruleVersion' = 'count-review-v2' AND NOT (pg_temp.val('preview')->>'stale')::boolean
  AND (pg_temp.val('preview')->>'heldCount')::int = 1
  AND pg_temp.val('preview')->'items'->0->>'predictedOutcome' = 'held'
  AND pg_temp.val('preview')->'items'->0->'ruleCodes' = '["L1", "L2", "CL"]', 'preview predicts a hold');
SELECT pg_temp.assert(public.preview_inventory_count(pg_temp.u(101), pg_temp.loc('PREVIEW'), pg_temp.lines('PREVIEW', '19'))->'items'->0->>'predictedOutcome'
  = 'auto_applied', 'preview predicts an automatic count');
SELECT pg_temp.assert((public.preview_inventory_count(pg_temp.u(101), pg_temp.loc('PREVIEW'),
  jsonb_build_array(jsonb_build_object('inventoryItemId', pg_temp.item('PREVIEW'), 'observedVersion', 1, 'countedQuantity', '19')))->>'stale')::boolean,
  'preview reports a stale version');
SELECT pg_temp.assert(public.preview_inventory_count(pg_temp.u(101), pg_temp.loc('R'), pg_temp.lines('R', '13'))->'items'->0->'ruleCodes' = '["CL"]',
  'preview includes the cumulative rule');
SELECT pg_temp.expect_error($$SELECT public.preview_inventory_count(pg_temp.u(101), pg_temp.loc('PREVIEW'), '[]')$$,
  'A count must include every item at the location');
SELECT pg_temp.as_user(pg_temp.u(7));
SELECT pg_temp.expect_error($$SELECT public.preview_inventory_count(pg_temp.u(101), pg_temp.loc('PREVIEW'), pg_temp.val('stale_lines'))$$,
  'Forbidden: organization membership required');
SELECT pg_temp.as_user(pg_temp.u(6));
SELECT pg_temp.expect_error($$SELECT public.preview_inventory_count(pg_temp.u(102), pg_temp.loc('PREVIEW'), pg_temp.val('stale_lines'))$$,
  'This inventory location is not available for counting');
RESET ROLE;
SELECT pg_temp.assert(pg_temp.state(pg_temp.u(101)) = pg_temp.val('preview_state'), 'preview writes nothing');

-- ---------------------------------------------------------------------------------------
-- 7. Review queue.
-- ---------------------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.put('queue2', pg_temp.queue(2, pg_temp.u(101)));
SELECT pg_temp.put('note_row', pg_temp.queued(pg_temp.val('queue2'), pg_temp.l('note')));
SELECT pg_temp.assert(pg_temp.val('note_row')->>'counterNote' = 'Box was crushed on the shelf'
  AND pg_temp.val('note_row')->>'systemQuantity' = '20' AND pg_temp.val('note_row')->>'countedQuantity' = '14'
  AND pg_temp.val('note_row')->>'difference' = '-6' AND pg_temp.val('note_row')->'ruleCodes' = '["L1", "L2", "CL"]'
  AND pg_temp.val('note_row')->>'ruleVersion' = 'count-review-v2'
  AND pg_temp.val('note_row')->>'locationName' = 'Shelf NOTE'
  AND pg_temp.val('note_row')->>'countedBy' = pg_temp.u(3)::text AND pg_temp.val('note_row')->>'counterRole' = 'staff'
  AND NOT (pg_temp.val('note_row')->>'isOwnSubmission')::boolean AND NOT (pg_temp.val('note_row')->>'exceptionEligible')::boolean
  AND pg_temp.val('note_row')->>'currentQuantity' = '20' AND pg_temp.val('note_row')->>'projectedQuantity' = '14'
  AND NOT (pg_temp.val('note_row')->>'wouldGoBelowZero')::boolean
  AND (pg_temp.val('note_row')->>'currentVersion')::bigint = pg_temp.ver('NOTE')
  AND jsonb_array_length(pg_temp.val('note_row')->'recentMovements') BETWEEN 1 AND 5,
  'queue row: observation vs system, rules, location, note, current stock, movements');
SELECT pg_temp.assert((pg_temp.val('queue2')->>'otherAdministratorCount')::int = 2, 'queue counts the other administrators');
SELECT pg_temp.assert(pg_temp.queued(pg_temp.val('queue2'), pg_temp.l('m:T20_19')) IS NULL
  AND pg_temp.queued(pg_temp.val('queue2'), pg_temp.l('r3')) IS NULL, 'automatic and superseded lines are not queued');
SELECT pg_temp.assert(jsonb_array_length(public.list_inventory_count_review_queue(pg_temp.u(101), pg_temp.loc('NOTE'))->'rows') = 1,
  'queue filters by location');
-- Keyset paging walks the queue without repeats.
DO $paging$
DECLARE _page jsonb; _seen uuid[] := '{}'; _after_at timestamptz; _after_id uuid; _row jsonb;
BEGIN
  LOOP
    _page := public.list_inventory_count_review_queue(pg_temp.u(101), NULL, 3, _after_at, _after_id);
    EXIT WHEN jsonb_array_length(_page->'rows') = 0;
    FOR _row IN SELECT * FROM jsonb_array_elements(_page->'rows') LOOP
      PERFORM pg_temp.assert(NOT (_row->>'countLineId')::uuid = ANY (_seen), 'paging repeats nothing');
      _seen := _seen || (_row->>'countLineId')::uuid;
      _after_at := (_row->>'submittedAt')::timestamptz; _after_id := (_row->>'countLineId')::uuid;
    END LOOP;
  END LOOP;
  PERFORM pg_temp.assert(cardinality(_seen) = jsonb_array_length(pg_temp.val('queue2')->'rows'), 'paging covers the queue');
END
$paging$;
SELECT pg_temp.expect_error($$SELECT public.list_inventory_count_review_queue(pg_temp.u(101), NULL, 0)$$, 'Page size must be between 1 and 200');
SELECT pg_temp.expect_error($$SELECT public.list_inventory_count_review_queue(pg_temp.u(101), NULL, 10, now(), NULL)$$, 'An incomplete page cursor');
SELECT pg_temp.as_user(pg_temp.u(3));
SELECT pg_temp.expect_error($$SELECT public.list_inventory_count_review_queue(pg_temp.u(101))$$, 'Forbidden: owner or admin access required');
SELECT pg_temp.expect_error($$SELECT public.get_inventory_count_review_summary(pg_temp.u(101))$$, 'Forbidden: owner or admin access required');
SELECT pg_temp.expect_error($$SELECT public.list_inventory_count_review_history(pg_temp.u(101))$$, 'Forbidden: owner or admin access required');
SELECT pg_temp.as_user(pg_temp.u(5));
SELECT pg_temp.expect_error($$SELECT public.list_inventory_count_review_queue(pg_temp.u(101))$$, 'Forbidden: owner or admin access required');
SELECT pg_temp.as_user(pg_temp.u(7));
SELECT pg_temp.expect_error($$SELECT public.list_inventory_count_review_queue(pg_temp.u(101))$$, 'Forbidden: owner or admin access required');

-- ---------------------------------------------------------------------------------------
-- 8. Approve: applies exactly the observed difference, once, as the approver.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.c('ap', 'AP', '14');
SELECT pg_temp.as_user(pg_temp.u(3));
SELECT pg_temp.expect_error($$SELECT public.decide_inventory_count_lines(pg_temp.u(101), ARRAY[pg_temp.l('ap')], 'approve', NULL, false, 'ap-staff')$$,
  'Forbidden: owner or admin access required');
SELECT pg_temp.as_user(pg_temp.u(2));
SELECT pg_temp.expect_error($$SELECT public.decide_inventory_count_lines(pg_temp.u(101), ARRAY[pg_temp.l('ap')], 'maybe', NULL, false, 'ap-x')$$,
  'Choose approve or reject');
SELECT pg_temp.expect_error($$SELECT public.decide_inventory_count_lines(pg_temp.u(101), ARRAY[pg_temp.l('ap')], 'approve', NULL, false, '  ')$$,
  'A review request key is required');
SELECT pg_temp.expect_error($$SELECT public.decide_inventory_count_lines(pg_temp.u(101), ARRAY[]::uuid[], 'approve', NULL, false, 'ap-x')$$,
  'Choose at least one count to review');
SELECT pg_temp.expect_error($$SELECT public.decide_inventory_count_lines(pg_temp.u(101), ARRAY[pg_temp.l('ap'), NULL], 'approve', NULL, false, 'ap-x')$$,
  'Choose at least one count to review');
SELECT pg_temp.expect_error($$SELECT public.decide_inventory_count_lines(pg_temp.u(101), ARRAY[pg_temp.l('ap')], 'approve', repeat('x', 501), false, 'ap-x')$$,
  'A review reason can be at most 500 characters');
SELECT pg_temp.expect_error($$SELECT public.decide_inventory_count_lines(pg_temp.u(101), ARRAY[pg_temp.l('ap')], 'approve', NULL, false, 'ap-x', '[]')$$,
  'Expected versions must be keyed by count line');
SELECT pg_temp.expect_error($$SELECT public.decide_inventory_count_lines(pg_temp.u(101), ARRAY[pg_temp.l('m:T20_19')], 'approve', NULL, false, 'ap-x')$$,
  'One or more of these counts is not awaiting review');
SELECT pg_temp.expect_error($$SELECT public.decide_inventory_count_lines(pg_temp.u(101), ARRAY[gen_random_uuid()], 'approve', NULL, false, 'ap-x')$$,
  'One or more of these counts is not awaiting review');
SELECT pg_temp.put('ap_result', pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('ap')], 'approve', 'ap-1', 'Checked the shelf'));
SELECT pg_temp.assert(NOT (pg_temp.val('ap_result')->>'replayed')::boolean AND pg_temp.val('ap_result')->>'decision' = 'approve'
  AND pg_temp.val('ap_result')->'lines'->0->>'decision' = 'approved'
  AND pg_temp.val('ap_result')->'lines'->0->>'appliedDelta' = '-6'
  AND pg_temp.val('ap_result')->'lines'->0->>'balanceBefore' = '20'
  AND pg_temp.val('ap_result')->'lines'->0->>'balanceAfter' = '14', 'approval result');
SELECT pg_temp.assert(pg_temp.qty('AP') = 14 AND pg_temp.total('AP') = 14, 'approval applies the difference to the location and the total');
SELECT pg_temp.assert(jsonb_array_length(pg_temp.line_adjustments(pg_temp.l('ap'))) = 1
  AND (pg_temp.line_adjustments(pg_temp.l('ap'))->0->>'adjustment_amount')::numeric = -6
  AND (pg_temp.line_adjustments(pg_temp.l('ap'))->0->>'previous_quantity')::numeric = 20
  AND (pg_temp.line_adjustments(pg_temp.l('ap'))->0->>'new_quantity')::numeric = 14
  AND pg_temp.line_adjustments(pg_temp.l('ap'))->0->>'created_by' = pg_temp.u(2)::text
  AND pg_temp.line_adjustments(pg_temp.l('ap'))->0->>'source_type' = 'physical_count'
  AND pg_temp.line_adjustments(pg_temp.l('ap'))->0->>'id' = pg_temp.dec(pg_temp.l('ap'))->>'applied_adjustment_id',
  'one ledger row, made by the approver, linked from the decision');
SELECT pg_temp.assert(pg_temp.dec(pg_temp.l('ap'))->>'decision' = 'approved' AND pg_temp.dec(pg_temp.l('ap'))->>'decided_by' = pg_temp.u(2)::text
  AND pg_temp.dec(pg_temp.l('ap'))->>'reason' = 'Checked the shelf' AND NOT (pg_temp.dec(pg_temp.l('ap'))->>'exceptional_self_approval')::boolean
  AND (pg_temp.dec(pg_temp.l('ap'))->>'applied_delta')::numeric = -6 AND (pg_temp.dec(pg_temp.l('ap'))->>'balance_before')::numeric = 20
  AND (pg_temp.dec(pg_temp.l('ap'))->>'balance_after')::numeric = 14
  AND pg_temp.dec(pg_temp.l('ap'))->>'evaluation_id' = pg_temp.ev(pg_temp.l('ap'))->>'id', 'the decision record');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.l('ap'))->>'outcome' = 'held' AND pg_temp.ev(pg_temp.l('ap'))->>'applied_adjustment_id' IS NULL,
  'the evaluation keeps what happened at submission');
RESET ROLE;
SELECT pg_temp.put('ap_state', pg_temp.state(pg_temp.u(101)));
SET LOCAL ROLE authenticated;
SELECT pg_temp.assert((pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('ap')], 'approve', 'ap-1', 'Checked the shelf')->>'replayed')::boolean
  AND pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('ap')], 'approve', 'ap-1', 'Checked the shelf')->'lines' = pg_temp.val('ap_result')->'lines',
  'a retried approval replays the original result');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('ap')], 'reject', 'ap-1', 'Checked the shelf')$$,
  'This review request key was already used for a different decision');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(1, pg_temp.u(101), ARRAY[pg_temp.l('ap')], 'approve', 'ap-1', 'Checked the shelf')$$,
  'This review request key was already used for a different decision');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(1, pg_temp.u(101), ARRAY[pg_temp.l('ap')], 'approve', 'ap-2')$$,
  'These counts are no longer awaiting review: Phase 7G.4 AP at Shelf AP (already approved)');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(1, pg_temp.u(101), ARRAY[pg_temp.l('ap')], 'reject', 'ap-3')$$,
  'already approved');
RESET ROLE;
SELECT pg_temp.assert(pg_temp.state(pg_temp.u(101)) = pg_temp.val('ap_state'), 'replays and refused decisions never apply twice');

-- ---------------------------------------------------------------------------------------
-- 9. Reject: nothing applied; the counter sees "recount requested".
-- ---------------------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.c('rj', 'RJ', '14');
SELECT pg_temp.put('rj_result', pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('rj')], 'reject', 'rj-1', 'Please recount the top shelf'));
SELECT pg_temp.assert(pg_temp.val('rj_result')->'lines'->0->>'decision' = 'rejected' AND pg_temp.qty('RJ') = 20
  AND pg_temp.line_adjustments(pg_temp.l('rj')) = '[]'::jsonb
  AND pg_temp.dec(pg_temp.l('rj'))->>'applied_adjustment_id' IS NULL AND pg_temp.dec(pg_temp.l('rj'))->>'applied_delta' IS NULL,
  'rejection applies nothing');
SELECT pg_temp.as_user(pg_temp.u(3));
SELECT pg_temp.put('rj_page', public.get_inventory_count_location(pg_temp.u(101), pg_temp.loc('RJ')));
SELECT pg_temp.assert(pg_temp.val('rj_page')->'items'->0->>'reviewState' = 'recount_requested'
  AND NOT (pg_temp.val('rj_page')->'items'->0->>'underReview')::boolean
  AND (pg_temp.val('rj_page')->'location'->>'pendingReviewCount')::int = 0, 'the count page asks for a recount');
SELECT pg_temp.put('mine', public.list_my_inventory_count_reviews(pg_temp.u(101), 100));
SELECT pg_temp.assert(EXISTS (SELECT 1 FROM jsonb_array_elements(pg_temp.val('mine')) row
    WHERE row->>'countLineId' = pg_temp.l('rj')::text AND row->>'state' = 'rejected' AND row->>'reviewNote' = 'Please recount the top shelf'),
  'staff see their rejected count and the note');
SELECT pg_temp.assert(EXISTS (SELECT 1 FROM jsonb_array_elements(pg_temp.val('mine')) row
    WHERE row->>'countLineId' = pg_temp.l('ap')::text AND row->>'state' = 'approved' AND row->>'reviewNote' IS NULL),
  'staff see their approved count');
SELECT pg_temp.assert(EXISTS (SELECT 1 FROM jsonb_array_elements(pg_temp.val('mine')) row
    WHERE row->>'countLineId' = pg_temp.l('note')::text AND row->>'state' = 'pending'), 'staff see their pending count');
SELECT pg_temp.assert(NOT EXISTS (SELECT 1 FROM jsonb_array_elements(pg_temp.val('mine')) row
    WHERE row->>'countLineId' IN (pg_temp.l('admin_held')::text, pg_temp.l('stale_held')::text)),
  'staff never see other counters'' lines');
SELECT pg_temp.assert(NOT EXISTS (SELECT 1 FROM jsonb_array_elements(pg_temp.val('mine')) row, jsonb_object_keys(row) key
    WHERE key IN ('countedBy', 'decidedBy', 'decidedByName', 'ruleCodes', 'reason')), 'staff rows carry no reviewer identity');
SELECT pg_temp.expect_error($$SELECT public.list_my_inventory_count_reviews(pg_temp.u(101), 101)$$, 'Page size must be between 1 and 100');
SELECT pg_temp.expect_error($$SELECT public.list_my_inventory_count_reviews(pg_temp.u(102))$$, 'Forbidden: organization membership required');
SELECT pg_temp.c('rj_recount', 'RJ', '19');
SELECT pg_temp.assert(public.get_inventory_count_location(pg_temp.u(101), pg_temp.loc('RJ'))->'items'->0->>'reviewState' IS NULL
  AND pg_temp.qty('RJ') = 19, 'a recount clears the request');

-- ---------------------------------------------------------------------------------------
-- 10. Self-approval: another administrator approves; the single-administrator exception.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.c('self', 'SELF', '14', 2);
SELECT pg_temp.assert((pg_temp.queued(pg_temp.queue(2, pg_temp.u(101)), pg_temp.l('self'))->>'isOwnSubmission')::boolean
  AND NOT (pg_temp.queued(pg_temp.queue(2, pg_temp.u(101)), pg_temp.l('self'))->>'exceptionEligible')::boolean,
  'own line in a multi-admin organization: not eligible for the exception');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('self')], 'approve', 'self-1')$$,
  'Another administrator must approve your own count of Phase 7G.4 SELF at Shelf SELF');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('self')], 'approve', 'self-2', 'Nobody else is around today', true)$$,
  'Exceptional approval is available only when you are the organization''s only administrator');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(1, pg_temp.u(101), ARRAY[pg_temp.l('self')], 'approve', 'self-3', 'Nobody else is around today', true)$$,
  'Exceptional approval applies only to your own counts');
-- Batches cannot smuggle an own line past the rule.
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('self'), pg_temp.l('m:T20_16')], 'approve', 'self-4')$$,
  'Another administrator must approve your own count');
SELECT pg_temp.assert(pg_temp.dec(pg_temp.l('m:T20_16')) IS NULL AND pg_temp.qty('T20_16') = 20, 'the refused batch applied nothing');
SELECT pg_temp.decide(1, pg_temp.u(101), ARRAY[pg_temp.l('self')], 'approve', 'self-5');
SELECT pg_temp.assert(pg_temp.qty('SELF') = 14 AND pg_temp.dec(pg_temp.l('self'))->>'decided_by' = pg_temp.u(1)::text,
  'another administrator approves an admin''s count');
-- Reject is unrestricted, including one's own count.
SELECT pg_temp.c('self_rj', 'SELF_RJ', '14', 2);
SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('self_rj')], 'reject', 'self-rj');
SELECT pg_temp.assert(pg_temp.dec(pg_temp.l('self_rj'))->>'decision' = 'rejected', 'an administrator may reject their own count');
-- The owner is an administrator too.
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(1, pg_temp.u(101), ARRAY[pg_temp.l('owner_held')], 'approve', 'owner-self')$$,
  'Another administrator must approve your own count');
SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('owner_held')], 'approve', 'owner-by-admin');
SELECT pg_temp.assert(pg_temp.qty('OWNER_HELD') = 16, 'an admin approves the owner''s count');

-- Single-administrator organization B.
SELECT pg_temp.c('b_self', 'B_SELF', '14', 5);
SELECT pg_temp.put('queue5', pg_temp.queue(5, pg_temp.u(102)));
SELECT pg_temp.assert((pg_temp.val('queue5')->>'otherAdministratorCount')::int = 0
  AND (pg_temp.queued(pg_temp.val('queue5'), pg_temp.l('b_self'))->>'exceptionEligible')::boolean,
  'the only administrator''s own line is eligible for the exception (an inactive admin does not count)');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(5, pg_temp.u(102), ARRAY[pg_temp.l('b_self')], 'approve', 'b-1')$$,
  'Another administrator must approve your own count');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(5, pg_temp.u(102), ARRAY[pg_temp.l('b_self')], 'approve', 'b-2', 'too short', true)$$,
  'Explain an exceptional approval in at least 10 characters');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(5, pg_temp.u(102), ARRAY[pg_temp.l('b_self')], 'approve', 'b-3', NULL, true)$$,
  'Explain an exceptional approval in at least 10 characters');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(5, pg_temp.u(102), ARRAY[pg_temp.l('b_self')], 'reject', 'b-4', 'Recounting myself later', true)$$,
  'Only an approval can be exceptional');
SELECT pg_temp.put('b_result', pg_temp.decide(5, pg_temp.u(102), ARRAY[pg_temp.l('b_self')], 'approve', 'b-5',
  'Counted twice, the box was empty', true));
SELECT pg_temp.assert((pg_temp.val('b_result')->>'exceptional')::boolean AND pg_temp.qty('B_SELF') = 14
  AND (pg_temp.dec(pg_temp.l('b_self'))->>'exceptional_self_approval')::boolean
  AND pg_temp.dec(pg_temp.l('b_self'))->>'reason' = 'Counted twice, the box was empty', 'exceptional self-approval is flagged with its reason');
SELECT pg_temp.as_user(pg_temp.u(5));
-- Two exceptional approvals in organization B: this one and section 2a's B_NR approval.
SELECT pg_temp.assert(jsonb_array_length(public.list_inventory_count_review_history(pg_temp.u(102), true)) = 2
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(public.list_inventory_count_review_history(pg_temp.u(102), true)) row
                  WHERE NOT (row->>'exceptional')::boolean),
  'exceptional approvals are listed for audit');
SELECT pg_temp.c('b_staff', 'B_STAFF', '14', 6);
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(5, pg_temp.u(102), ARRAY[pg_temp.l('b_staff')], 'approve', 'b-6', 'Not my own count at all', true)$$,
  'Exceptional approval applies only to your own counts');
SELECT pg_temp.decide(5, pg_temp.u(102), ARRAY[pg_temp.l('b_staff')], 'approve', 'b-7');
SELECT pg_temp.assert(pg_temp.qty('B_STAFF') = 14, 'the single administrator approves staff counts normally');
-- A second administrator appearing closes the exception.
SELECT pg_temp.c('b_second', 'B_SECOND', '14', 5);
RESET ROLE;
UPDATE public.organization_memberships SET active = true WHERE organization_id = pg_temp.u(102) AND user_id = pg_temp.u(9);
SET LOCAL ROLE authenticated;
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(5, pg_temp.u(102), ARRAY[pg_temp.l('b_second')], 'approve', 'b-8', 'Only me here, honestly', true)$$,
  'Exceptional approval is available only when you are the organization''s only administrator');
SELECT pg_temp.decide(9, pg_temp.u(102), ARRAY[pg_temp.l('b_second')], 'approve', 'b-9');
SELECT pg_temp.assert(pg_temp.qty('B_SECOND') = 14, 'the new administrator approves');

-- Removed administrators lose review access at once.
SELECT pg_temp.c('removed', 'REMOVED', '14');
RESET ROLE;
UPDATE public.organization_memberships SET active = false WHERE organization_id = pg_temp.u(101) AND user_id = pg_temp.u(8);
SET LOCAL ROLE authenticated;
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(8, pg_temp.u(101), ARRAY[pg_temp.l('removed')], 'approve', 'removed-1')$$,
  'Forbidden: owner or admin access required');
SELECT pg_temp.expect_error($$SELECT pg_temp.queue(8, pg_temp.u(101))$$, 'Forbidden: owner or admin access required');

-- ---------------------------------------------------------------------------------------
-- 11. Negative results and stale approvals.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.c('neg', 'NEG', '14');
SELECT pg_temp.move_out('NEG', 18, 'neg-move');
SELECT pg_temp.assert(pg_temp.queued(pg_temp.queue(2, pg_temp.u(101)), pg_temp.l('neg'))->>'projectedQuantity' = '-4'
  AND (pg_temp.queued(pg_temp.queue(2, pg_temp.u(101)), pg_temp.l('neg'))->>'wouldGoBelowZero')::boolean,
  'the queue warns that approval would go below zero');
RESET ROLE;
SELECT pg_temp.put('neg_state', pg_temp.state(pg_temp.u(101)));
SET LOCAL ROLE authenticated;
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('neg')], 'approve', 'neg-1')$$,
  'Recount needed: Phase 7G.4 NEG at Shelf NEG now has 2 each, so applying the counted difference of -6 would go below zero');
RESET ROLE;
SELECT pg_temp.assert(pg_temp.state(pg_temp.u(101)) = pg_temp.val('neg_state'), 'a refused approval writes nothing');
SET LOCAL ROLE authenticated;
SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('neg')], 'reject', 'neg-2', 'Stock moved, recount');
SELECT pg_temp.assert(pg_temp.qty('NEG') = 2, 'rejecting the stale count leaves the moved stock');

SELECT pg_temp.c('expect', 'EXPECT', '14');
SELECT pg_temp.put('expect_version', to_jsonb(pg_temp.ver('EXPECT')));
SELECT pg_temp.move_out('EXPECT', 1, 'expect-move');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('expect')], 'approve', 'expect-1', NULL, false,
  jsonb_build_object(pg_temp.l('expect'), pg_temp.val('expect_version')))$$,
  'Stock of Phase 7G.4 EXPECT at Shelf EXPECT changed since you opened the review');
SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('expect')], 'approve', 'expect-2', NULL, false,
  jsonb_build_object(pg_temp.l('expect'), pg_temp.ver('EXPECT')));
SELECT pg_temp.assert(pg_temp.qty('EXPECT') = 13 AND (pg_temp.dec(pg_temp.l('expect'))->>'balance_before')::numeric = 19
  AND (pg_temp.dec(pg_temp.l('expect'))->>'balance_after')::numeric = 13,
  'approval applies the difference to the current balance, never an absolute count');

-- ---------------------------------------------------------------------------------------
-- 12. Batch atomicity: one refusal refuses the whole decision.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.c('batch1', 'BATCH1', '14');
SELECT pg_temp.c('batch2', 'BATCH2', '14');
SELECT pg_temp.move_out('BATCH2', 17, 'batch-move');
RESET ROLE;
SELECT pg_temp.put('batch_state', pg_temp.state(pg_temp.u(101)));
SET LOCAL ROLE authenticated;
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('batch1'), pg_temp.l('batch2')], 'approve', 'batch-1')$$,
  'Recount needed');
RESET ROLE;
SELECT pg_temp.assert(pg_temp.state(pg_temp.u(101)) = pg_temp.val('batch_state'), 'no line of a refused batch is applied');
SET LOCAL ROLE authenticated;
SELECT pg_temp.put('batch_reject', pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('batch2'), pg_temp.l('batch1'), pg_temp.l('batch1')],
  'reject', 'batch-2', 'Both need a recount'));
SELECT pg_temp.assert(jsonb_array_length(pg_temp.val('batch_reject')->'lines') = 2
  AND pg_temp.dec(pg_temp.l('batch1'))->>'request_key' = 'batch-2' AND pg_temp.dec(pg_temp.l('batch2'))->>'request_key' = 'batch-2',
  'a batch decides each distinct line once under one request');
SELECT pg_temp.assert((pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('batch1'), pg_temp.l('batch2')], 'reject', 'batch-2',
  'Both need a recount')->>'replayed')::boolean, 'the batch replays in any order');

-- ---------------------------------------------------------------------------------------
-- 13. Supersession: append-only, latest observation wins, older lines never decide.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.c('ss1', 'SS', '14');
SELECT pg_temp.assert((public.get_inventory_count_location(pg_temp.u(101), pg_temp.loc('SS'))->'location'->>'pendingReviewCount')::int = 1
  AND public.get_inventory_count_location(pg_temp.u(101), pg_temp.loc('SS'))->'items'->0->>'reviewState' = 'pending'
  AND (public.get_inventory_count_location(pg_temp.u(101), pg_temp.loc('SS'))->'items'->0->>'underReview')::boolean,
  'the count page shows the pending review');
SELECT pg_temp.c('ss2', 'SS', '15', 4);
SELECT pg_temp.assert(pg_temp.dec(pg_temp.l('ss1'))->>'decision' = 'superseded'
  AND pg_temp.dec(pg_temp.l('ss1'))->>'superseded_by_line_id' = pg_temp.l('ss2')::text
  AND pg_temp.dec(pg_temp.l('ss1'))->>'decided_by' = pg_temp.u(4)::text
  AND pg_temp.dec(pg_temp.l('ss1'))->>'applied_adjustment_id' IS NULL
  AND pg_temp.ev(pg_temp.l('ss1'))->>'outcome' = 'held', 'the later count supersedes the older pending line');
SELECT pg_temp.assert(pg_temp.queued(pg_temp.queue(2, pg_temp.u(101)), pg_temp.l('ss1')) IS NULL
  AND pg_temp.queued(pg_temp.queue(2, pg_temp.u(101)), pg_temp.l('ss2')) IS NOT NULL, 'only the latest line is queued');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('ss1')], 'approve', 'ss-1')$$,
  'Phase 7G.4 SS at Shelf SS (replaced by a later count)');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('ss1'), pg_temp.l('ss2')], 'approve', 'ss-2')$$,
  'replaced by a later count');
SELECT pg_temp.assert(pg_temp.dec(pg_temp.l('ss2')) IS NULL AND pg_temp.qty('SS') = 20, 'the mixed batch applied nothing');
SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('ss2')], 'approve', 'ss-3');
SELECT pg_temp.assert(pg_temp.qty('SS') = 15 AND public.get_inventory_count_location(pg_temp.u(101), pg_temp.loc('SS'))->'items'->0->>'reviewState' IS NULL,
  'approving the latest line applies it once; the page is clear');
-- Superseding an approved line is impossible: it is no longer pending.
SELECT pg_temp.c('ss3', 'SS', '15');
SELECT pg_temp.assert(pg_temp.dec(pg_temp.l('ss2'))->>'decision' = 'approved', 'decided lines are never superseded');
-- An automatic recount supersedes too.
SELECT pg_temp.c('ss_auto1', 'SS_AUTO', '14');
SELECT pg_temp.c('ss_auto2', 'SS_AUTO', '19', 4);
SELECT pg_temp.assert(pg_temp.dec(pg_temp.l('ss_auto1'))->>'decision' = 'superseded' AND pg_temp.qty('SS_AUTO') = 19
  AND pg_temp.queued(pg_temp.queue(2, pg_temp.u(101)), pg_temp.l('ss_auto1')) IS NULL, 'an automatic recount supersedes');

-- ---------------------------------------------------------------------------------------
-- 14. History and session reads: applied-only semantics, review detail.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.as_user(pg_temp.u(2));
SELECT pg_temp.put('session_held', public.get_inventory_count_session(pg_temp.u(101), (pg_temp.val('m:T20_14')->>'sessionId')::uuid));
SELECT pg_temp.assert((pg_temp.val('session_held')->>'changedCount')::int = 0
  AND (pg_temp.val('session_held')->>'observedDifferenceCount')::int = 1
  AND (pg_temp.val('session_held')->'reviewSummary'->>'pending')::int = 1
  AND (pg_temp.val('session_held')->'lines'->0->>'delta')::numeric = 0
  AND (pg_temp.val('session_held')->'lines'->0->>'observedDelta')::numeric = -6
  AND pg_temp.val('session_held')->'lines'->0->'review'->>'state' = 'pending'
  AND pg_temp.val('session_held')->'lines'->0->'review'->'ruleCodes' = '["L1", "L2", "CL"]'
  AND pg_temp.val('session_held')->'lines'->0->'review'->'decision' = 'null'::jsonb
  AND pg_temp.val('session_held')->'correctionSummary' = '[]'::jsonb,
  'a pending line is a difference, not a correction');
SELECT pg_temp.put('session_ap', public.get_inventory_count_session(pg_temp.u(101), (pg_temp.val('ap')->>'sessionId')::uuid));
SELECT pg_temp.assert((pg_temp.val('session_ap')->>'changedCount')::int = 1
  AND (pg_temp.val('session_ap')->'lines'->0->>'delta')::numeric = -6
  AND pg_temp.val('session_ap')->'lines'->0->'review'->>'state' = 'approved'
  AND pg_temp.val('session_ap')->'lines'->0->'review'->'decision'->>'decidedBy' = pg_temp.u(2)::text
  AND pg_temp.val('session_ap')->'lines'->0->'review'->>'appliedAdjustmentId' = pg_temp.dec(pg_temp.l('ap'))->>'applied_adjustment_id',
  'an approved line is a correction');
SELECT pg_temp.assert((public.get_inventory_count_session(pg_temp.u(101), (pg_temp.val('ss1')->>'sessionId')::uuid)
  ->'lines'->0->'review'->'decision'->>'supersededBySessionId') = pg_temp.val('ss2')->>'sessionId', 'supersession links the later count');
SELECT pg_temp.assert((SELECT changed_count FROM public.list_inventory_count_history(pg_temp.u(101), pg_temp.loc('T20_14'))) = 0
  AND (SELECT changed_count FROM public.list_inventory_count_history(pg_temp.u(101), pg_temp.loc('AP'))) = 1
  AND (SELECT correction_summary FROM public.list_inventory_count_history(pg_temp.u(101), pg_temp.loc('T20_14'))) = '[]'::jsonb,
  'history counts applied corrections only');
SELECT pg_temp.assert(NOT EXISTS (SELECT 1 FROM public.list_inventory_count_history(pg_temp.u(101), pg_temp.loc('T20_14'), NULL, true)),
  'changed-only history skips a count whose difference is pending');
SELECT pg_temp.put('summaries', public.get_inventory_count_review_summaries(pg_temp.u(101),
  ARRAY[(pg_temp.val('m:T20_14')->>'sessionId')::uuid, (pg_temp.val('ap')->>'sessionId')::uuid, (pg_temp.val('m:T20_19')->>'sessionId')::uuid]));
SELECT pg_temp.assert(jsonb_typeof(pg_temp.val('summaries')) IS NOT NULL, 'review summaries for history rows');
SELECT pg_temp.put('history_all', public.list_inventory_count_review_history(pg_temp.u(101), false, 200));
SELECT pg_temp.assert(EXISTS (SELECT 1 FROM jsonb_array_elements(pg_temp.val('history_all')) row
    WHERE row->>'countLineId' = pg_temp.l('ss1')::text AND row->>'decision' = 'superseded')
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(pg_temp.val('history_all')) row
    WHERE row->>'countLineId' = pg_temp.l('ap')::text AND row->>'decision' = 'approved' AND row->>'decidedByName' IS NOT NULL),
  'review history lists every decision');
SELECT pg_temp.assert((public.get_inventory_count_review_summary(pg_temp.u(101))->>'pending')::int
  = jsonb_array_length(public.list_inventory_count_review_queue(pg_temp.u(101))->'rows'), 'the badge equals the queue');
SELECT pg_temp.assert((public.get_inventory_count_review_summary(pg_temp.u(101))->>'ownPending')::int = 1, 'own pending: the admin''s 20 -> 16');

-- ---------------------------------------------------------------------------------------
-- 15. A location with pending reviews cannot be archived.
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.c('arch', 'ARCH', '5');
SELECT pg_temp.assert(pg_temp.codes(pg_temp.l('arch')) = '{G,O,CG}' AND pg_temp.qty('ARCH') = 0, 'opening count of 5 is held');
SELECT pg_temp.as_user(pg_temp.u(1));
SELECT pg_temp.expect_error($$SELECT public.set_inventory_location_active(pg_temp.u(101), pg_temp.loc('ARCH'), false)$$,
  'Review the counts awaiting approval at Shelf ARCH before archiving it');
SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('arch')], 'reject', 'arch-1');
SELECT pg_temp.as_user(pg_temp.u(1));
SELECT public.set_inventory_location_active(pg_temp.u(101), pg_temp.loc('ARCH'), false);
SELECT pg_temp.assert(NOT (SELECT active FROM public.inventory_locations WHERE id = pg_temp.loc('ARCH')), 'archives once reviewed');
RESET ROLE;

-- ---------------------------------------------------------------------------------------
-- 16. Immutability and record integrity (even for the table owner).
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.expect_error($$UPDATE public.inventory_count_line_evaluations SET counter_note = 'changed' WHERE count_line_id = pg_temp.l('note')$$,
  'Inventory count review history cannot be changed');
SELECT pg_temp.expect_error($$DELETE FROM public.inventory_count_line_evaluations WHERE count_line_id = pg_temp.l('note')$$,
  'Inventory count review history cannot be deleted');
SELECT pg_temp.expect_error($$UPDATE public.inventory_count_line_decisions SET reason = 'changed' WHERE count_line_id = pg_temp.l('ap')$$,
  'Inventory count review history cannot be changed');
SELECT pg_temp.expect_error($$DELETE FROM public.inventory_count_line_decisions WHERE count_line_id = pg_temp.l('ap')$$,
  'Inventory count review history cannot be deleted');
SELECT pg_temp.expect_error($$INSERT INTO public.inventory_count_line_decisions (organization_id, evaluation_id, count_line_id,
    inventory_item_id, inventory_location_id, decision, decided_by, decided_at, request_key, request_hash)
  SELECT organization_id, id, count_line_id, inventory_item_id, inventory_location_id, 'rejected', pg_temp.u(2), now(), 'manual', repeat('a', 64)
  FROM public.inventory_count_line_evaluations WHERE count_line_id = pg_temp.l('m:T20_19')$$,
  'Only a count line held for review can be decided');
SET LOCAL ROLE authenticated;
SELECT pg_temp.c('check0', 'CHECK', '20');
SELECT pg_temp.c('check', 'CHECK', '14');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.l('check'))->>'outcome' = 'held'
  AND pg_temp.ev(pg_temp.line(pg_temp.val('check'), pg_temp.u(502)))->>'outcome' = 'auto_applied',
  'a two-item count: one line held, the unchanged line applied');
RESET ROLE;
SELECT pg_temp.expect_error($$INSERT INTO public.inventory_count_line_decisions (organization_id, evaluation_id, count_line_id,
    inventory_item_id, inventory_location_id, decision, decided_by, decided_at, applied_delta, balance_before, balance_after,
    applied_adjustment_id, request_key, request_hash)
  SELECT organization_id, id, count_line_id, inventory_item_id, inventory_location_id, 'approved', pg_temp.u(2), now(), -5, 20, 15,
    (SELECT id FROM public.inventory_adjustments LIMIT 1), 'manual', repeat('a', 64)
  FROM public.inventory_count_line_evaluations WHERE count_line_id = pg_temp.l('check')$$,
  'An approval applies exactly the observed difference');
SELECT pg_temp.expect_error($$INSERT INTO public.inventory_count_line_decisions (organization_id, evaluation_id, count_line_id,
    inventory_item_id, inventory_location_id, decision, decided_by, decided_at, superseded_by_line_id)
  SELECT organization_id, id, count_line_id, inventory_item_id, inventory_location_id, 'superseded', pg_temp.u(2), now(), pg_temp.l('m:T20_14')
  FROM public.inventory_count_line_evaluations WHERE count_line_id = pg_temp.l('check')$$,
  'A count line is superseded only by a later count of the same item at the same location');
-- Same location, another item.
SELECT pg_temp.expect_error($$INSERT INTO public.inventory_count_line_decisions (organization_id, evaluation_id, count_line_id,
    inventory_item_id, inventory_location_id, decision, decided_by, decided_at, superseded_by_line_id)
  SELECT organization_id, id, count_line_id, inventory_item_id, inventory_location_id, 'superseded', pg_temp.u(2), now(),
    pg_temp.line(pg_temp.val('check'), pg_temp.u(502))
  FROM public.inventory_count_line_evaluations WHERE count_line_id = pg_temp.l('check')$$,
  'A count line is superseded only by a later count of the same item at the same location');
-- Same item and location, an earlier count.
SELECT pg_temp.expect_error($$INSERT INTO public.inventory_count_line_decisions (organization_id, evaluation_id, count_line_id,
    inventory_item_id, inventory_location_id, decision, decided_by, decided_at, superseded_by_line_id)
  SELECT organization_id, id, count_line_id, inventory_item_id, inventory_location_id, 'superseded', pg_temp.u(2), now(), pg_temp.l('check0')
  FROM public.inventory_count_line_evaluations WHERE count_line_id = pg_temp.l('check')$$,
  'A count line is superseded only by a later count of the same item at the same location');
SELECT pg_temp.expect_error($$INSERT INTO public.inventory_count_line_decisions (organization_id, evaluation_id, count_line_id,
    inventory_item_id, inventory_location_id, decision, decided_by, decided_at, request_key, request_hash)
  SELECT organization_id, id, count_line_id, inventory_item_id, inventory_location_id, 'rejected', pg_temp.u(2), now(), 'manual', repeat('a', 64)
  FROM public.inventory_count_line_evaluations WHERE count_line_id = pg_temp.l('ap')$$,
  'duplicate key');
SELECT pg_temp.expect_error($$INSERT INTO public.inventory_count_line_evaluations (organization_id, count_line_id, count_session_id,
    inventory_item_id, inventory_location_id, submitted_at, counter_role, system_quantity, counted_quantity, delta, outcome,
    rule_version, rule_codes, prior_loss, prior_gain, window_start, prior_line_ids, location_label_snapshot, quantity_confirmed)
  SELECT organization_id, count_line_id, count_session_id, inventory_item_id, inventory_location_id, submitted_at, counter_role,
    system_quantity, counted_quantity, delta, outcome, rule_version, rule_codes, prior_loss, prior_gain, window_start, prior_line_ids,
    location_label_snapshot, quantity_confirmed
  FROM public.inventory_count_line_evaluations WHERE count_line_id = pg_temp.l('ap')$$,
  'duplicate key');
-- Every evaluation matches its count line; every approval its ledger row.
SELECT pg_temp.assert(NOT EXISTS (
  SELECT 1 FROM public.inventory_count_line_evaluations evaluation
  JOIN public.inventory_count_lines line ON line.id = evaluation.count_line_id
  WHERE evaluation.organization_id IN (pg_temp.u(101), pg_temp.u(102))
    AND (line.previous_quantity <> evaluation.system_quantity OR line.counted_quantity <> evaluation.counted_quantity
      OR line.delta <> evaluation.delta OR line.count_session_id <> evaluation.count_session_id)), 'evaluations mirror their lines');
SELECT pg_temp.assert(NOT EXISTS (
  SELECT 1 FROM public.inventory_count_line_decisions decided
  JOIN public.inventory_adjustments adjustment ON adjustment.id = decided.applied_adjustment_id
  WHERE decided.organization_id IN (pg_temp.u(101), pg_temp.u(102))
    AND (adjustment.adjustment_amount <> decided.applied_delta OR adjustment.created_by <> decided.decided_by
      OR adjustment.inventory_count_line_id <> decided.count_line_id)), 'approvals mirror their ledger rows');
SELECT pg_temp.assert(NOT EXISTS (
  SELECT 1 FROM public.inventory_count_line_evaluations evaluation
  WHERE evaluation.organization_id IN (pg_temp.u(101), pg_temp.u(102)) AND evaluation.outcome = 'held'
    AND EXISTS (SELECT 1 FROM public.inventory_adjustments adjustment WHERE adjustment.inventory_count_line_id = evaluation.count_line_id)
    AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided WHERE decided.count_line_id = evaluation.count_line_id
                    AND decided.decision = 'approved')), 'no held line reached the ledger without an approval');
SELECT pg_temp.assert((SELECT count(*) FROM public.inventory_count_lines line WHERE line.organization_id IN (pg_temp.u(101), pg_temp.u(102))
  AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_evaluations evaluation WHERE evaluation.count_line_id = line.id)) = 0,
  'every 7G.4 count line has its evaluation');

-- ---------------------------------------------------------------------------------------
-- 17. Grants and tenant isolation.
-- ---------------------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(pg_temp.u(1));
SELECT pg_temp.expect_error($$SELECT * FROM public.inventory_count_line_evaluations$$, 'permission denied');
SELECT pg_temp.expect_error($$SELECT * FROM public.inventory_count_line_decisions$$, 'permission denied');
SELECT pg_temp.expect_error($$DELETE FROM public.inventory_count_line_decisions$$, 'permission denied');
SELECT pg_temp.expect_error($$SELECT public.inventory_count_submit(pg_temp.u(101), pg_temp.loc('AP'), '[]', 'x', '{}', true)$$, 'permission denied');
SELECT pg_temp.expect_error($$SELECT * FROM public.inventory_count_review_evaluate(pg_temp.u(101), pg_temp.item('AP'), pg_temp.loc('AP'), 1, 1, now())$$,
  'permission denied');
SELECT pg_temp.expect_error($$SELECT public.inventory_count_decision_replay(pg_temp.u(101), 'ap-1', 'x')$$, 'permission denied');
SELECT pg_temp.expect_error($$SELECT public.inventory_count_line_state('held', NULL)$$, 'permission denied');
-- Another organization's lines read exactly like unknown ids.
SELECT pg_temp.c('b_cross', 'B_STAFF', '8', 6);
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(1, pg_temp.u(101), ARRAY[pg_temp.l('b_cross')], 'reject', 'cross-1')$$,
  'One or more of these counts is not awaiting review');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(5, pg_temp.u(102), ARRAY[pg_temp.l('m:T20_16')], 'reject', 'cross-2')$$,
  'One or more of these counts is not awaiting review');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(5, pg_temp.u(101), ARRAY[pg_temp.l('m:T20_16')], 'reject', 'cross-3')$$,
  'Forbidden: owner or admin access required');
SELECT pg_temp.expect_error($$SELECT pg_temp.decide(7, pg_temp.u(101), ARRAY[pg_temp.l('m:T20_16')], 'reject', 'cross-4')$$,
  'Forbidden: owner or admin access required');
SELECT pg_temp.assert(pg_temp.queued(pg_temp.queue(5, pg_temp.u(102)), pg_temp.l('m:T20_16')) IS NULL, 'queues are per organization');
SELECT pg_temp.as_user(pg_temp.u(6));
SELECT pg_temp.expect_error($$SELECT public.get_inventory_count_review_summaries(pg_temp.u(102), ARRAY[]::uuid[])$$, 'Forbidden: owner or admin access required');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT pg_temp.expect_error($$SELECT public.decide_inventory_count_lines(pg_temp.u(101), ARRAY[pg_temp.l('m:T20_16')], 'reject', NULL, false, 'anon')$$,
  'permission denied');
SELECT pg_temp.expect_error($$SELECT public.submit_inventory_count(pg_temp.u(101), pg_temp.loc('AP'), '[]', 'x', '{}')$$, 'permission denied');
SELECT pg_temp.expect_error($$SELECT public.preview_inventory_count(pg_temp.u(101), pg_temp.loc('AP'), '[]')$$, 'permission denied');
SELECT pg_temp.expect_error($$SELECT public.list_inventory_count_review_queue(pg_temp.u(101))$$, 'permission denied');
SELECT pg_temp.expect_error($$SELECT public.list_my_inventory_count_reviews(pg_temp.u(101))$$, 'permission denied');
RESET ROLE;

-- ---------------------------------------------------------------------------------------
-- 18. Invoice removal: a held line is no checkpoint; an approval is, from its approval time.
-- ---------------------------------------------------------------------------------------
INSERT INTO public.products (id, organization_id, name, normalized_name, unit_of_measure, approved, active, staff_requestable) VALUES
  (pg_temp.u(401), pg_temp.u(101), 'Phase 7G.4 Received Tape', 'phase 7g.4 received tape', 'roll', true, true, true);
INSERT INTO public.inventory_items (id, organization_id, product_id, name, unit, quantity, active) VALUES
  (pg_temp.u(501), pg_temp.u(101), pg_temp.u(401), 'Phase 7G.4 Received Tape', 'roll', 10, true);
SELECT pg_temp.put('item:INV', to_jsonb(pg_temp.u(501))), pg_temp.put('org:INV', to_jsonb(pg_temp.u(101)));
SELECT pg_temp.as_user(pg_temp.u(1));
SELECT pg_temp.put('loc:INV', to_jsonb(public.create_inventory_location(pg_temp.u(101), 'Shelf INV')));
SELECT public.move_inventory_stock(pg_temp.u(101), pg_temp.u(501), pg_temp.unassigned(pg_temp.u(101)), pg_temp.loc('INV'), 10, 'fx-inv');
INSERT INTO public.vendors (id, organization_id, name, normalized_name, active) VALUES
  (pg_temp.u(301), pg_temp.u(101), 'Phase 7G.4 Vendor', 'phase 7g.4 vendor', true);
INSERT INTO public.vendor_invoices (id, organization_id, uploaded_by, storage_path, original_filename, file_size, mime_type) VALUES
  (pg_temp.u(601), pg_temp.u(101), pg_temp.u(1), pg_temp.u(101) || '/phase7g4-1.pdf', '1.pdf', 1, 'application/pdf'),
  (pg_temp.u(602), pg_temp.u(101), pg_temp.u(1), pg_temp.u(101) || '/phase7g4-2.pdf', '2.pdf', 1, 'application/pdf');
INSERT INTO public.invoices (id, organization_id, source_file_id, vendor_id, vendor_name, invoice_number, processing_status, invoice_date) VALUES
  (pg_temp.u(701), pg_temp.u(101), pg_temp.u(601), pg_temp.u(301), 'Phase 7G.4 Vendor', '7G4-1', 'review_required', '2026-12-01'),
  (pg_temp.u(702), pg_temp.u(101), pg_temp.u(602), pg_temp.u(301), 'Phase 7G.4 Vendor', '7G4-2', 'review_required', '2026-12-02');
INSERT INTO public.invoice_items (id, invoice_id, organization_id, line_number, sku, description, quantity, unit_of_measure, unit_price, total_price, product_id) VALUES
  (pg_temp.u(801), pg_temp.u(701), pg_temp.u(101), 1, 'TAPE-7G4', 'Phase 7G.4 Received Tape', 6, 'roll', 2, 12, pg_temp.u(401)),
  (pg_temp.u(802), pg_temp.u(702), pg_temp.u(101), 1, 'TAPE-7G4', 'Phase 7G.4 Received Tape', 2, 'roll', 2, 4, pg_temp.u(401));
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(pg_temp.u(1));
SELECT public.post_reviewed_invoice(pg_temp.u(101), pg_temp.u(601));
SELECT public.post_reviewed_invoice(pg_temp.u(101), pg_temp.u(602));
SELECT pg_temp.c('inv_held', 'INV', '4');
SELECT pg_temp.assert(pg_temp.ev(pg_temp.l('inv_held'))->>'outcome' = 'held' AND pg_temp.line_adjustments(pg_temp.l('inv_held')) = '[]',
  'received item: the shelf count is held');
SELECT pg_temp.as_user(pg_temp.u(1));
CREATE FUNCTION pg_temp.remove_posted(_source uuid)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT public.remove_posted_financial_document(invoice.organization_id, _source, invoice.posted_at,
    COALESCE(NULLIF(btrim(invoice.invoice_number), ''), 'REMOVE'), 'Behaviour test removal of a posted document')
  FROM public.invoices invoice WHERE invoice.source_file_id = _source $$;
RESET ROLE;
GRANT EXECUTE ON FUNCTION pg_temp.remove_posted(uuid) TO authenticated;
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user(pg_temp.u(1));
SELECT pg_temp.remove_posted(pg_temp.u(601));
SELECT pg_temp.assert(pg_temp.total('INV') = 12 AND pg_temp.qty('INV') = 10, 'a pending count does not block removing an earlier receipt');
SELECT pg_temp.decide(2, pg_temp.u(101), ARRAY[pg_temp.l('inv_held')], 'approve', 'inv-approve');
SELECT pg_temp.assert(pg_temp.qty('INV') = 4 AND pg_temp.total('INV') = 6, 'the approval applies after the removal');
SELECT pg_temp.as_user(pg_temp.u(1));
SELECT pg_temp.expect_error($$SELECT pg_temp.remove_posted(pg_temp.u(602))$$,
  'This invoice cannot be deleted because Phase 7G.4 Received Tape was physically counted after it was received.');
RESET ROLE;
SELECT pg_temp.assert(pg_temp.dec(pg_temp.l('inv_held'))->>'applied_adjustment_id' IS NOT NULL
  AND (SELECT created_at FROM public.inventory_adjustments WHERE id = (pg_temp.dec(pg_temp.l('inv_held'))->>'applied_adjustment_id')::uuid)
    = (pg_temp.dec(pg_temp.l('inv_held'))->>'decided_at')::timestamptz,
  'the approval''s ledger row is the checkpoint, dated at approval');

-- ---------------------------------------------------------------------------------------
-- 19. Cascades: the review trail leaves only with its count line or organization. (An
--     end-to-end organization deletion is blocked earlier by a pre-existing 7A.2 guard on
--     count sessions, so the cascade definitions are asserted from the catalog.)
-- ---------------------------------------------------------------------------------------
SELECT pg_temp.assert((SELECT array_agg(format('%s>%s:%s', conrelid::regclass, confrelid::regclass, confdeltype) ORDER BY 1)
  FROM pg_constraint WHERE contype = 'f'
    AND conrelid IN ('public.inventory_count_line_evaluations'::regclass, 'public.inventory_count_line_decisions'::regclass)
    AND confrelid IN ('public.organizations'::regclass, 'public.inventory_count_lines'::regclass,
                      'public.inventory_count_sessions'::regclass, 'public.inventory_count_line_evaluations'::regclass))
  @> ARRAY['inventory_count_line_decisions>inventory_count_line_evaluations:c',
           'inventory_count_line_evaluations>inventory_count_lines:c',
           'inventory_count_line_evaluations>inventory_count_sessions:c'],
  'evaluations cascade from their line and session; decisions from their evaluation');
SELECT pg_temp.assert(NOT EXISTS (SELECT 1 FROM pg_constraint WHERE contype = 'f'
    AND conrelid IN ('public.inventory_count_line_evaluations'::regclass, 'public.inventory_count_line_decisions'::regclass)
    AND confrelid = 'public.inventory_adjustments'::regclass AND confdeltype = 'c'),
  'removing a ledger row never silently removes review history');

SET CONSTRAINTS ALL IMMEDIATE;
SELECT 'Phase 7G.4 count review behavior: PASS' AS result;
ROLLBACK;
