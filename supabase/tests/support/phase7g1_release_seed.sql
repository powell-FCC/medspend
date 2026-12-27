-- Data that exists before 7G.1, on top of integration/phase7b1_workspace_fixture.sql: labels,
-- counts evaluated under count-review-v1 (applied, held, approved), rules with and without a
-- balance row, archived items with and without stock. Local disposable databases only.
DO $seed$
DECLARE
  _org uuid := '7b1c0000-0000-4000-8000-000000000101';
  _owner text := '7b1c0000-0000-4000-8000-000000000001';
  _admin text := '7b1c0000-0000-4000-8000-000000000002';
  _staff text := '7b1c0000-0000-4000-8000-000000000003';
  _side uuid; _shelf uuid; _bulk uuid; _i uuid[]; _lines jsonb; _held uuid;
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
  -- An archived item with stock on a shelf, and an archived item whose shelf balance is zero.
  PERFORM set_config('request.jwt.claim.sub', _owner, true);
  PERFORM public.move_inventory_stock(_org, _i[15], _bulk, _side, 1, 'seed-m3');
  PERFORM public.move_inventory_stock(_org, _i[15], _side, _bulk, 1, 'seed-m4');
  UPDATE public.inventory_items SET active = false WHERE id IN (_i[15], _i[18]);
END
$seed$;
