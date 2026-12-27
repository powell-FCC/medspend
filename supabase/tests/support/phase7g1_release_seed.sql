-- Data that exists before 7G.1, on top of integration/phase7b1_workspace_fixture.sql: labels,
-- counts evaluated under count-review-v1 (applied, held, approved), rules with and without a
-- balance row, archived items with and without stock. Local disposable databases only.
DO $seed$
DECLARE
  _org uuid := '7b1c0000-0000-4000-8000-000000000101';
  _owner text := '7b1c0000-0000-4000-8000-000000000001';
  _admin text := '7b1c0000-0000-4000-8000-000000000002';
  _staff text := '7b1c0000-0000-4000-8000-000000000003';
  _late uuid; _n integer; _side uuid; _shelf uuid; _bulk uuid; _i uuid[]; _lines jsonb; _held uuid;
BEGIN
  SELECT id INTO _side FROM public.inventory_locations WHERE organization_id = _org AND name = 'Side Cart';
  SELECT id INTO _bulk FROM public.inventory_locations WHERE organization_id = _org AND name = 'Bulk Cabinet';
  SELECT id INTO _shelf FROM public.inventory_locations WHERE organization_id = _org AND name = 'Empty Shelf 001';
  SELECT array_agg(id ORDER BY name) INTO _i FROM public.inventory_items WHERE organization_id = _org;
  PERFORM set_config('request.jwt.claim.sub', _owner, true);
  PERFORM public.issue_inventory_location_label(_org, _bulk);
  PERFORM public.issue_inventory_location_label(_org, _side);
  PERFORM public.revoke_inventory_location_labels(_org, _side);
  PERFORM public.issue_inventory_location_label(_org, _side);
  PERFORM public.move_inventory_stock(_org, _i[3], _bulk, _shelf, 8, 'seed-m1');
  PERFORM public.move_inventory_stock(_org, _i[6], _bulk, _shelf, 8, 'seed-m2');
  -- Rules: one where the product already is, two where it never was.
  PERFORM public.set_inventory_replenishment_rule(_org, _i[3], _shelf, 2, 9);
  PERFORM public.set_inventory_replenishment_rule(_org, _i[9], _shelf, 1, 4);
  PERFORM public.set_inventory_replenishment_rule(_org, _i[12], _side, 1, 4);
  -- A v1 count: one applied line, one held line, then approved; and one still waiting.
  PERFORM set_config('request.jwt.claim.sub', _staff, true);
  SELECT jsonb_agg(jsonb_build_object('inventoryItemId', x->>'inventoryItemId', 'observedVersion', (x->>'version')::bigint,
           'countedQuantity', CASE WHEN x->>'inventoryItemId' = _i[3]::text THEN 7 ELSE 2 END))
    INTO _lines FROM jsonb_array_elements(public.get_inventory_count_location(_org, _shelf)->'items') x;
  PERFORM public.submit_inventory_count(_org, _shelf, _lines, 'seed-c1', '{}'::jsonb);
  SELECT count_line_id INTO STRICT _held FROM public.inventory_count_line_evaluations WHERE organization_id = _org AND outcome = 'held';
  PERFORM set_config('request.jwt.claim.sub', _admin, true);
  PERFORM public.decide_inventory_count_lines(_org, ARRAY[_held], 'approve', NULL, false, 'seed-a1');
  PERFORM set_config('request.jwt.claim.sub', _staff, true);
  SELECT jsonb_agg(jsonb_build_object('inventoryItemId', x->>'inventoryItemId', 'observedVersion', (x->>'version')::bigint,
           'countedQuantity', CASE WHEN x->>'inventoryItemId' = _i[3]::text THEN 0 ELSE (x->>'quantity')::numeric END))
    INTO _lines FROM jsonb_array_elements(public.get_inventory_count_location(_org, _shelf)->'items') x;
  PERFORM public.submit_inventory_count(_org, _shelf, _lines, 'seed-c2', '{}'::jsonb);
  -- Three gains waiting under v1 (5 recorded, 8 counted; 3 were in Unassigned): one with nothing
  -- else in Unassigned, one put away on another shelf since, one corrected in Unassigned since.
  PERFORM set_config('request.jwt.claim.sub', _owner, true);
  _late := public.create_inventory_location(_org, 'V1 Shelf');
  PERFORM public.create_inventory_location(_org, 'V1 Kit');
  FOR _n IN 1..3 LOOP
    INSERT INTO public.inventory_items (organization_id, name, unit, quantity, active)
    VALUES (_org, 'V1 Late ' || _n, 'each', CASE WHEN _n = 1 THEN 5 ELSE 8 END, true);
    PERFORM public.move_inventory_stock(_org, item.id, unassigned.id, _late, 5, 'seed-v' || _n)
    FROM public.inventory_items item, public.inventory_locations unassigned
    WHERE item.name = 'V1 Late ' || _n AND item.organization_id = _org
      AND unassigned.organization_id = _org AND unassigned.kind = 'unassigned';
  END LOOP;
  -- The first one's delivery was put away days before the count.
  PERFORM set_config('medspend.inventory_sync', 'on', true);
  UPDATE public.inventory_location_balances SET updated_at = now() - interval '3 days'
  WHERE inventory_item_id = (SELECT id FROM public.inventory_items WHERE organization_id = _org AND name = 'V1 Late 1');
  PERFORM set_config('medspend.inventory_sync', 'off', true);
  PERFORM set_config('request.jwt.claim.sub', _staff, true);
  SELECT jsonb_agg(jsonb_build_object('inventoryItemId', x->>'inventoryItemId', 'observedVersion', (x->>'version')::bigint, 'countedQuantity', 8))
    INTO _lines FROM jsonb_array_elements(public.get_inventory_count_location(_org, _late)->'items') x;
  PERFORM public.submit_inventory_count(_org, _late, _lines, 'seed-late', '{}'::jsonb);
  -- An archived item with stock on a shelf, and an archived item whose shelf balance is zero.
  PERFORM set_config('request.jwt.claim.sub', _owner, true);
  PERFORM public.move_inventory_stock(_org, _i[15], _bulk, _side, 1, 'seed-m3');
  PERFORM public.move_inventory_stock(_org, _i[15], _side, _bulk, 1, 'seed-m4');
  UPDATE public.inventory_items SET active = false WHERE id IN (_i[15], _i[18]);
END
$seed$;

-- Later, in a transaction of its own, as in use.
DO $late$
DECLARE
  _org uuid := '7b1c0000-0000-4000-8000-000000000101';
  _owner text := '7b1c0000-0000-4000-8000-000000000001';
BEGIN
  PERFORM set_config('request.jwt.claim.sub', _owner, true);
  PERFORM public.move_inventory_stock(_org, item.id, unassigned.id, kit.id, 3, 'seed-late-move')
  FROM public.inventory_items item, public.inventory_locations unassigned, public.inventory_locations kit
  WHERE kit.organization_id = _org AND kit.name = 'V1 Kit' AND item.name = 'V1 Late 2' AND item.organization_id = _org AND unassigned.organization_id = _org AND unassigned.kind = 'unassigned';
  PERFORM public.adjust_inventory_location_quantity(_org, item.id, unassigned.id, -3, 'Correction')
  FROM public.inventory_items item, public.inventory_locations unassigned
  WHERE item.name = 'V1 Late 3' AND item.organization_id = _org AND unassigned.organization_id = _org AND unassigned.kind = 'unassigned';
END
$late$;
