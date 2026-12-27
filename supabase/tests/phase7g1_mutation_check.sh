#!/usr/bin/env bash
# Phase 7G.1 mutation check. Proves phase7g1_staff_locations_behavior.sql, or for the rules of spec
# §19 phase7g1_count_reconciliation_behavior.sql, fails when one rule of
# 20261214120000_phase7g1_staff_locations.sql is broken. Disposable databases only.
#
# Usage: PGHOST=127.0.0.1 PGPORT=<port> supabase/tests/phase7g1_mutation_check.sh <database>
# <database> must have every migration applied and no open sessions (it is cloned once per
# worker; the clones are dropped at the end). Workers run at the same time; each mutant and
# the suite run in one transaction that is rolled back.
#
# A mutant counts as killed only when an assertion catches it ("Check failed", "Expected
# error", "Unexpectedly succeeded"). Any other error is reported as SETUP and fails the run,
# except for the mutants that name the exact error a second guard must raise instead.
set -euo pipefail
database="${1:?usage: $0 <database>}"
case "${PGHOST:?set PGHOST}" in 127.0.0.1|localhost) ;; *) echo "refusing a non-local database" >&2; exit 1;; esac
[ "${PGPORT:?set PGPORT}" != "54322" ] || { echo "port 54322 belongs to another project" >&2; exit 1; }
export PGPASSWORD="${PGPASSWORD:-postgres}" PGOPTIONS="-c client_min_messages=warning"
root="$(cd "$(dirname "$0")/../.." && pwd)"; workers="${MEDSPEND_MUTATION_WORKERS:-6}"; work="$(mktemp -d)"
admin() { psql -X -q -v ON_ERROR_STOP=1 -U supabase_admin -d template1 "$@" >/dev/null; }
cleanup() { for k in $(seq 1 "$workers"); do admin -c "DROP DATABASE IF EXISTS mut7g1_$k WITH (FORCE)" 2>/dev/null || true; done; rm -rf "$work"; }
trap cleanup EXIT

python3 -I - "$root" "$work" <<'PY'
import re, sys
root, work = sys.argv[1:3]
text = open(root + '/supabase/migrations/20261214120000_phase7g1_staff_locations.sql').read()
suites = [open(root + f'/supabase/tests/phase7g1_{name}_behavior.sql').read() for name in ('staff_locations', 'count_reconciliation')]
assert all(suite.count('\nBEGIN;\n') == 1 for suite in suites)
blocks = {}
for body in re.findall(r"(CREATE (?:OR REPLACE )?FUNCTION public\..*?\nAS \$function\$\n.*?\n\$function\$;)", text, re.S):
    name = re.search(r"FUNCTION public\.(\w+)", body).group(1)
    blocks.setdefault(name, []).append(re.sub(r"^CREATE FUNCTION", "CREATE OR REPLACE FUNCTION", body))
def fn(name, old, new, which=-1):
    body = blocks[name][which]
    if body.count(old) != 1: sys.exit(f"mutant text found {body.count(old)} times in {name}: {old}")
    return body.replace(old, new)
def swap(signature):
    return ("DO $m$ BEGIN EXECUTE replace(pg_get_functiondef('%s'::regprocedure), '''count-review-v2''', '''count-review-v1'''); END $m$;" % signature)
T, I, E, R = 'tg_guard_inventory_location_tree', 'tg_guard_inventory_location_item', 'tg_guard_inventory_location_event', 'tg_guard_inventory_item_request'
MEMBER, ADMIN = 'public.inventory_assert_member(_organization_id)', 'public.inventory_assert_admin(_organization_id)'
C, G = 'public.inventory_count_line_decisions', 'inventory_count_gain_recount'
P, O = 'inventory_uncounted_receivers', 'inventory_count_gains_moved'
mutants = [
 ('cycle check off', fn(T, "RAISE EXCEPTION 'A location cannot be placed inside itself or one of its own sub-locations'", "EXIT; RAISE EXCEPTION 'A location cannot be placed inside itself or one of its own sub-locations'")),
 ('depth limit off', re.sub(r"RAISE EXCEPTION 'Locations can be nested at most 6 levels deep'[^;]*;", "NULL;", blocks[T][0])),
 ('archive with active children', re.sub(r"RAISE EXCEPTION 'Remove or move the locations inside % first'[^;]*;", "NULL;", blocks[T][0])),
 ('archived parents accepted', re.sub(r"RAISE EXCEPTION '% is archived\. Bring it back first[^;]*;", "NULL;", blocks[T][0])),
 ('sibling names not unique', 'DROP INDEX public.inventory_locations_sibling_name_uq;'),
 ('create limit off', fn('create_inventory_location', '>= 50 THEN', '>= 5000 THEN')),
 ('create key payload not compared', fn('create_inventory_location', '_event.request_hash <> _hash', 'false')),
 ('label cap 11', fn('issue_inventory_location_label', '>= 10 THEN', '>= 11 THEN')),
 ('staff revoke labels', fn('revoke_inventory_location_labels', ADMIN, MEMBER)),
 ('staff replace labels', fn('replace_inventory_location_labels', ADMIN, MEMBER)),
 ('staff move stock', "DO $m$ DECLARE d text := pg_get_functiondef('public.move_inventory_stock(uuid,uuid,uuid,uuid,numeric,text,text)'::regprocedure); BEGIN IF position('inventory_assert_admin' IN d) = 0 THEN RAISE 'setup'; END IF; EXECUTE replace(d, 'inventory_assert_admin', 'inventory_assert_member'); END $m$;"),
 ('non-members pass', "CREATE OR REPLACE FUNCTION public.inventory_assert_member(_organization_id uuid) RETURNS public.org_role LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$ SELECT 'staff'::public.org_role $$;"),
 ('staff archive to Unassigned', fn('archive_inventory_location', "_destination.kind = 'unassigned' AND NOT public.is_org_admin(_organization_id, auth.uid())", 'false')),
 # The table trigger refuses this archive too, so both guards are broken.
 ('archive ignores waiting counts', fn('archive_inventory_location', "pending.outcome = 'held'", 'false') + """
DO $m$ DECLARE d text := pg_get_functiondef('public.tg_guard_inventory_location()'::regprocedure); m text;
BEGIN m := regexp_replace(d, 'RAISE EXCEPTION ''Review the counts awaiting approval[^;]*;', 'NULL;');
IF m = d THEN RAISE 'mutant text not found'; END IF; EXECUTE m; END $m$;"""),
 ('unassign with stock', fn('unassign_inventory_location_item', 'coalesce(_quantity, 0) > 0', 'false')),
 ('unassign with a waiting count', fn('unassign_inventory_location_item', "pending.outcome = 'held'", 'false')),
 ('staff disable a rule by unassigning', fn('unassign_inventory_location_item', 'NOT public.is_org_admin(_organization_id, auth.uid())', 'false')),
 ('assignment creates a unit (I1)', fn('inventory_assign_location_item', 'VALUES (_organization_id, _inventory_item_id, _inventory_location_id, 0)', 'VALUES (_organization_id, _inventory_item_id, _inventory_location_id, 1)')),
 ('put-away into Unassigned', fn('put_away_inventory_stock', "_to.kind <> 'storage'", 'false')),
 ('put-away not recorded as put_away', fn('put_away_inventory_stock', "_request_key, 'put_away', _role", "_request_key, 'manual', _role")),
 ('arriving stock not assigned', fn('inventory_transfer_internal', "PERFORM public.inventory_assign_location_item(_organization_id, _to.id, _inventory_item_id, 'stock_arrived', _actor_role);", 'NULL;')),
 ('count ignores assignment', fn('inventory_countable_balances', '(assigned.id IS NOT NULL AND item.active)', 'item.active')),
 ('count skips assigned zeros', fn('inventory_countable_balances', '(assigned.id IS NOT NULL AND item.active) OR ', '')),
 ('C1 rule U off', fn('inventory_count_review_evaluate', "_codes := _codes || 'U'::text;", 'NULL;'), 'are still in Unassigned. Put them away'),
 ('U on losses too', fn('inventory_count_review_evaluate', 'IF _gain > 0 AND public.inventory_unassigned_quantity', 'IF _gain + _loss > 0 AND public.inventory_unassigned_quantity')),
 ('rejection restarts windows', fn('inventory_count_review_evaluate', "decision.decision = 'approved'", "decision.decision IN ('approved', 'rejected')")),
 ('C3 ledger guard off', 'DROP TRIGGER inventory_adjustments_unassigned_gain_guard ON public.inventory_adjustments;'),
 ('C4 acknowledgment constraint off', f'ALTER TABLE {C} DROP CONSTRAINT inventory_count_line_decisions_additional_stock_check;'),
 ('C4 evidence constraint off', f'ALTER TABLE {C} DROP CONSTRAINT inventory_count_line_decisions_gain_evidence_check;'),
 ('C5 changes at the counted place ignored', fn(G, 'balance.version = line.observed_version + 1 + _own_changes', 'true')),
 ('C5 compares quantity, not version', fn(G, 'balance.version = line.observed_version + 1 + _own_changes', 'balance.quantity = line.previous_quantity + _own_changes * line.delta')),
 ('C5 stock leaving Unassigned ignored', fn(G, 'coalesce(_left_unassigned_at < _held.submitted_at, true)', 'true')),
 ('C5 looks only for moves out of Unassigned', fn(G, 'coalesce(_left_unassigned_at < _held.submitted_at, true)', "NOT EXISTS (SELECT 1 FROM public.inventory_transfers t JOIN public.inventory_locations l ON l.id = t.from_inventory_location_id AND l.kind = 'unassigned' WHERE t.inventory_item_id = _held.inventory_item_id AND t.created_at >= _held.submitted_at)")),
 ('C5 earlier put-aways block', fn(G, 'coalesce(_left_unassigned_at < _held.submitted_at, true)', '_left_unassigned_at IS NULL'), 'Recount OK2; the new count'),
 ('C5 moves between other places block', fn(G, "AND location.kind = 'unassigned';", 'ORDER BY balance.last_decreased_at DESC NULLS LAST LIMIT 1;'), 'Recount X4;'),
 ('C5 names only the counted place', fn(P, "place.kind = 'storage' AND", 'false AND')),
 ('C5 any move between shelves counts', fn(P, '_event.place_id IN (_unassigned, _counted_location_id)', 'true')),
 ('C5 moves out of the counted shelf forgotten', fn(P, 'IN (_unassigned, _counted_location_id)', 'IN (_unassigned)')),
 ('C5 onward moves not followed', fn(P, 'ELSIF _arrived ? _here OR (', 'ELSIF (')),
 ('C5 follows stock out of a counted shelf', fn(P, '        _arrived := _arrived - _here;', '        _arrived := _arrived || jsonb_build_object(_here, \'counted\');')),
 ('C5 an unsettled loss ends the trace', fn(P, "_event.quantity < 0 AND _event.standing <> 'applied'", 'false')),
 ('C5 corrections do not name a place', fn(P, '_event.quantity > 0 AND NOT _event.from_count', 'false')),
 ('C5 a recount that agreed does not resolve', fn(G, 'agreed.delta <= 0\n', 'false\n'), 'Recount OK8 B first'),
 ('C9 says recount here when it is elsewhere', fn('list_inventory_count_gain_checks', "starts_with(recount.places, here.path || ' and ')", 'true')),
 ('C5 names places that hold none', fn(P, ' AND balance.quantity > 0', '')),
 ('C5 an approved count is taken for a delivery', fn(P, ' AND NOT _event.from_count', ''), 'Recount OK7 B first'),
 ('C5 counted places still block', fn(P, '        _arrived := _arrived - _here;', '        NULL;'), 'Recount OK7 B and OK7 C first'),
 ('C5 a second count forgets the first', fn(G, 'CASE WHEN _left_unassigned_at >= _since THEN _others END', 'NULL')),
 ('C5 only the latest count is remembered', fn(G, 'coalesce(min(earlier.submitted_at), _held.submitted_at)', 'coalesce(max(earlier.submitted_at), _held.submitted_at) + interval \'1 day\'')),
 ('C5 an approved gain does not close the chain', fn(G, "approval.decision = 'approved'", 'false'), 'Recount OK7 B first'),
 ('C10 open pages not checked', fn(O, 'IF NOT FOUND THEN', 'IF true THEN')),
 ('C10 losses refused too', fn(O, "::numeric > shelf.quantity", "::numeric <> shelf.quantity"), 'Inventory changed while you were counting'),
 ('C10 a delivery makes the page stale', fn('inventory_unassigned_left_at', 'max(balance.last_decreased_at)', "max(now() + balance.version * interval '1 second')"), 'Inventory changed while you were counting'),
 ('C5 not enforced on the ledger', fn('tg_guard_inventory_count_gain', '_recount IS NOT NULL', 'false')),
 ('C5 skipped for additional stock', fn('tg_guard_inventory_count_gain', '_recount IS NOT NULL', "_recount IS NOT NULL AND coalesce(current_setting('medspend.count_additional_stock', true), '') <> 'on'")),
 ('balance decreases not stamped', 'DROP TRIGGER inventory_location_balances_stamp_decrease ON public.inventory_location_balances;'),
 ('decreases stamped at transaction start', fn('tg_stamp_inventory_balance_decrease', 'clock_timestamp()', 'now()')),
 ('staff read gain checks', fn('list_inventory_count_gain_checks', ADMIN, MEMBER)),
 ('gain checks cross organizations', fn('list_inventory_count_gain_checks', 'evaluation.organization_id = _organization_id AND ', '')),
 ('acknowledged without the setting', fn('tg_check_inventory_count_gain_decision', "coalesce(current_setting('medspend.count_additional_stock', true), '') = 'on'\n    AND (NEW", "true AND (NEW"), 'inventory_count_line_decisions_additional_stock_check'),
 ('C6 leaves the setting on', fn('approve_inventory_count_lines_as_additional', "coalesce(_previous, '')", "'on'")),
 ('C6 short reasons', fn('approve_inventory_count_lines_as_additional', '< 10 OR', '< 0 OR')),
 ('C6 shares plain keys', fn('approve_inventory_count_lines_as_additional', "'additional:' || btrim(_request_key)", 'btrim(_request_key)')),
 ('C7 transaction-start transfer times', fn('inventory_transfer_internal', 'clock_timestamp()', 'now()')),
 ('submit stamps v1', swap('public.inventory_count_submit(uuid, uuid, jsonb, text, jsonb, boolean)'), 'inventory_count_line_evaluations_rule_u_version_check'),
 ('preview reports v1', swap('public.preview_inventory_count(uuid, uuid, jsonb)')),
 ('v1 may carry U', 'ALTER TABLE public.inventory_count_line_evaluations DROP CONSTRAINT inventory_count_line_evaluations_rule_u_version_check;'),
 ('history can be rewritten', 'ALTER TABLE public.inventory_location_events DISABLE TRIGGER USER;'),
 ('registry writable directly', re.sub(r"RAISE EXCEPTION 'Product assignments change only[^;]*;", 'NULL;', blocks[I][0])),
 ('staff words can be rewritten', re.sub(r"RAISE EXCEPTION 'The original request cannot be changed'[^;]*;", 'NULL;', blocks[R][0])),
 ('duplicate requests stored', fn('request_inventory_item', "AND normalized_name = lower(", "AND false AND normalized_name = lower("), 'inventory_item_requests_open_uq'),
 ('request limit off', fn('request_inventory_item', '>= 20 THEN', '>= 2000 THEN')),
 ('staff resolve requests', fn('resolve_inventory_item_request', ADMIN, MEMBER)),
 ('staff list requests', fn('list_inventory_item_requests', ADMIN, MEMBER)),
 ('decline without a note', fn('resolve_inventory_item_request', 'ELSIF _note_clean IS NULL THEN', 'ELSIF false THEN')),
 ('resolver leaks archived locations', fn('resolve_inventory_count_label', 'NOT public.is_org_member(_label.organization_id, auth.uid())', 'false')),
 ('search treats % as a wildcard', fn('search_inventory_stock', r"""replace(lower(btrim(coalesce(_query, ''))), '\', '\\'), '%', '\%')""", r"""replace(lower(btrim(coalesce(_query, ''))), '\', '\\'), '%', '%')""")),
]
# Reconciliation between places (R-1 to R-5), against the second suite.
L, M_, N, F, K = 'inventory_open_loss_places', 'inventory_count_review_evaluate', 'inventory_count_entry_needed', 'inventory_linkable_losses', 'reconcile_inventory_count_lines'
X, Y = 'tg_guard_inventory_count_gain', 'inventory_recorded_elsewhere'
matching = [
 ('R1 a rejected loss is settled', fn(L, "_event.quantity < 0 AND _event.standing <> 'applied'", "_event.quantity < 0 AND _event.standing = 'waiting'")),
 ('R1 a replaced loss is settled', fn('inventory_item_history', "WHEN decided.decision IS NULL THEN 'waiting' ELSE 'refused' END", "WHEN decided.decision IS NULL THEN 'waiting' WHEN decided.decision = 'superseded' THEN 'applied' ELSE 'refused' END")),
 ('R1 an approved loss stays open', fn('inventory_item_history', " OR decided.decision = 'approved' THEN 'applied'", " THEN 'applied'"), 'BOTH was counted short at BOTH A'),
 ('R1 an unstated count settles', fn(L, '_event.quantity <> 0 OR _event.quantity_confirmed IS TRUE', 'true')),
 ('R1 a stated matching count does not settle', fn(L, '_event.quantity <> 0 OR _event.quantity_confirmed IS TRUE', '_event.quantity <> 0')),
 ('R1 only a gain settles', fn(L, '_event.quantity <> 0 OR _event.quantity_confirmed IS TRUE', '_event.quantity > 0 OR _event.quantity = 0 AND _event.quantity_confirmed IS TRUE')),
 ('R1 a refused higher count settles', fn(L, "_event.step = 1 AND _event.standing = 'applied'", "_event.step = 1 AND (_event.standing = 'applied' OR _event.standing = 'refused' AND _event.quantity > 0)")),
 ('R1 a waiting higher count settles', fn(L, "_doubt := jsonb_set(_doubt, ARRAY[_here, 'state'], '\"review\"');", '_doubt := _doubt - _here;')),
 ('R1 a waiting higher count changes nothing', fn(L, "_doubt := jsonb_set(_doubt, ARRAY[_here, 'state'], '\"review\"');", 'NULL;')),
 ('R1 doubt stays behind when stock moves', fn(L, '_doubt ? _here AND NOT _doubt ? _there', 'false')),
 ('R1 a corrected place stays in doubt', fn(L, "<= (_doubt->_here->>'counted')::numeric", '< 0')),
 ('R1 a waiting newer count elsewhere does not block', fn(X, "NEW.inventory_item_id, NULL, 'infinity') doubt;", "NEW.inventory_item_id, NULL, 'infinity') doubt WHERE doubt.state <> 'review';")),
 ('R1 the rejected exception for two disputed places', fn(X, 'IF cardinality(_places) > 0 THEN', 'IF cardinality(_places) > 0 AND NOT (_in_review AND _in_doubt_here) THEN')),
 ('R1 an owner may waive two disputed places', fn(X, 'IF cardinality(_places) > 0 THEN', "IF cardinality(_places) > 0 AND NOT (_in_review AND public.has_role_in_org(auth.uid(), NEW.organization_id, 'owner')) THEN")),
 ('R1 two disputed places are sent in circles', fn(X, 'IF _in_review AND _in_doubt_here THEN', 'IF false THEN'), 'a newer count there is waiting'),
 ('R1 the guard runs before the ledger row', """DO $m$ DECLARE d text; BEGIN SELECT pg_get_triggerdef(oid) INTO d FROM pg_trigger WHERE tgname = 'inventory_adjustments_unassigned_gain_guard';
IF position('AFTER INSERT' IN d) = 0 THEN RAISE 'setup'; END IF; DROP TRIGGER inventory_adjustments_unassigned_gain_guard ON public.inventory_adjustments; EXECUTE replace(d, 'AFTER INSERT', 'BEFORE INSERT'); END $m$;""", 'came from a place that was counted short'),
 ('R1 a removed receipt is not kept', "DROP TRIGGER inventory_adjustments_receipt_removed ON public.inventory_adjustments;"),
 ('R1 a removed receipt is not in the history', fn('inventory_item_history', "removed.event_type = 'receipt_removed'", 'false')),
 ('R3 a settled short count is mentioned', fn(Y, 'short.counted_quantity < coalesce(balance.quantity, 0)', 'true')),
 ('R1 Unassigned hides doubt', fn(L, 'ON place.id = doubt.key::uuid AND', "ON place.id = doubt.key::uuid AND place.kind = 'storage' AND")),
 ('R2 stock moved here is settled by a higher count', fn(M_, 'own WHERE own.place_id = _inventory_location_id', "own WHERE own.state <> 'moved' AND own.place_id = _inventory_location_id")),
 ('R3 an earlier short count is not mentioned', fn(Y, "coalesce(place.short_count, '{}')", "'{}'")),
 ('R1 the reviewer is not told that this place is in doubt too', fn('list_inventory_count_gain_checks', 'WHERE doubt.place_id = evaluation.inventory_location_id', 'WHERE false')),
 ('R1 history starts from nothing', fn(L, 'balance.quantity - coalesce(later.quantity, 0)', 'balance.quantity')),
 ('R1 ignored on the ledger', fn(X, 'cardinality(_places) > 0', 'false')),
 ('R1 waived for new stock', fn(X, 'cardinality(_places) > 0', 'NOT _additional AND cardinality(_places) > 0')),
 ('R2 rule M off', fn(M_, "_codes := _codes || 'M'::text;", 'NULL;')),
 ('R2 M ignores unsettled losses', fn(M_, "EXISTS (SELECT 1 FROM public.inventory_open_loss_places(\n        _organization_id, _inventory_item_id, _inventory_location_id, 'infinity'))\n      OR ", '')),
 ('R2 a higher count settles its own place by itself', fn(M_, 'own WHERE own.place_id = _inventory_location_id', 'own WHERE false')),
 ('R2 M ignores unchecked arrivals', fn(M_, "\n      OR EXISTS (SELECT 1 FROM public.inventory_uncounted_receivers(\n        _organization_id, _inventory_item_id, _inventory_location_id, window_start, 'infinity'))", '')),
 ('R2 M whenever stock is elsewhere', fn(M_, "EXISTS (SELECT 1 FROM public.inventory_open_loss_places(\n        _organization_id, _inventory_item_id, _inventory_location_id, 'infinity'))", "jsonb_array_length(public.inventory_recorded_elsewhere(_organization_id, _inventory_item_id, _inventory_location_id)) > 0")),
 ('R2 M on losses too', fn(M_, 'IF _gain > 0 AND (\n', 'IF _gain + _loss > 0 AND (\n')),
 ('R3 stock elsewhere needs no answer', fn(X, 'NOT _additional AND jsonb_array_length(_elsewhere) > 0', 'false')),
 ('R3 a recent loss elsewhere is forgotten', fn(Y, ' OR lost.missing > 0', '')),
 ('R3 new stock is not recorded as such', fn('tg_check_inventory_count_gain_decision', ' OR jsonb_array_length(NEW.recorded_elsewhere) > 0', '')),
 ('R4 never asked', fn(N, '  SELECT EXISTS (', '  SELECT false AND EXISTS (') .replace('    OR EXISTS (\n      SELECT 1 FROM public.inventory_count_line_evaluations gain', '    OR false AND EXISTS (\n      SELECT 1 FROM public.inventory_count_line_evaluations gain')),
 ('R4 asked on every line', fn(N, '  SELECT EXISTS (', '  SELECT true OR EXISTS (')),
 ('R4 the place of an unsettled loss is not asked', fn(N, 'doubt.place_id = _inventory_location_id', 'false')),
 ('R4 the place of an open gain is not asked', fn(N, '(gain.inventory_location_id = _inventory_location_id\n', '(false\n')),
 ('R4 the place of an unchecked arrival is not asked', fn(N, 'receiver.place_id = _inventory_location_id', 'false')),
 ('R4 every unchanged line counts as stated', fn('inventory_count_confirmation', '_submitted_at) THEN false', '_submitted_at) THEN true')),
 ('R4 a stated number is ignored', fn('inventory_count_confirmation', "line.value->'quantityConfirmed' = 'true'::jsonb", 'false')),
 ('R4 unstated counts clear arrivals', fn(P, '_event.quantity_confirmed IS FALSE', 'false')),
 ('R4 constraint off', 'ALTER TABLE public.inventory_count_line_evaluations DROP CONSTRAINT inventory_count_line_evaluations_confirmed_check;'),
 ('C5 a matching count forgets an earlier gain', fn(G, 'agreed.counted_quantity >= earlier.counted_quantity', 'true')),
 ('R5 staff settle', fn(K, ADMIN, MEMBER), 'Forbidden'),
 ('R5 rejected losses match', fn(F, "(decided.decision IS NULL OR decided.decision = 'approved')", 'true')),
 ('R5 a loss is matched twice', fn(F, 'matched.loss_count_line_id = evaluation.count_line_id', 'false')),
 ('R5 a loss explains two gains', fn(F, "(gain.outcome = 'auto_applied' OR approval.decision = 'approved')", 'false')),
 ('R5 small gains do not use up a loss', fn(F, "(gain.outcome = 'auto_applied' OR approval.decision = 'approved')", "approval.decision = 'approved'")),
 ('R5 a matched gain uses up every loss', fn(F, 'matched.gain_count_line_id = gain.count_line_id', 'false'), 'Missing stock of EACH can no longer be matched'),
 ('R5 a corrected loss still matches', fn(F, 'found.adjustment_amount > 0', 'false')),
 ('R5 a loss at the same place matches', fn(F, 'evaluation.inventory_location_id <> _except_location_id AND ', '')),
 ('R5 more gain than loss', fn(K, 'IF _found > _missing THEN', 'IF false THEN'), 'could not be matched'),
 ('R5 a changed loss matches', fn(K, 'balance.version <> line.observed_version + 1', 'false')),
 ('R5 versions not needed', fn(K, "jsonb_typeof(_expected_versions) IS DISTINCT FROM 'object'\n     OR EXISTS (", 'false AND EXISTS (')),
 ('R5 several items at once', fn(K, 'cardinality(_items) <> 1', 'false')),
 ('R5 unneeded losses accepted', re.sub(r"RAISE EXCEPTION 'Choose only the missing stock[^;]*;", 'NULL;', blocks[K][0])),
 ('R5 a reused key is not noticed', fn(K, "ORDER BY 1) <> _losses THEN\n      RAISE", "ORDER BY 1) IS NULL THEN\n      RAISE")),
 ('R5 leaves the setting on', fn(K, "coalesce(_previous, '')", "'on'")),
 ('R5 Unassigned waived', fn(X, '_unassigned > 0 AND NOT _additional', '_unassigned > 0 AND NOT _additional AND NOT _matched')),
 ('R5 stale gains waived', fn(X, '_recount IS NOT NULL', '_recount IS NOT NULL AND NOT _matched')),
 ('R5 links can be rewritten', 'ALTER TABLE public.inventory_count_relocations DISABLE TRIGGER USER;'),
 ('R5 staff read the matches', fn('list_inventory_count_relocations', ADMIN, MEMBER)),
 ('R5 gains before losses', "DO $m$ DECLARE d text := pg_get_functiondef('public.decide_inventory_count_lines(uuid,uuid[],text,text,boolean,text,jsonb)'::regprocedure); BEGIN IF position('sign(evaluation.delta), ' IN d) = 0 THEN RAISE 'setup'; END IF; EXECUTE replace(d, 'sign(evaluation.delta), ', '-sign(evaluation.delta), '); END $m$;"),
]
everything = [(0, ('unchanged', '')), (1, ('unchanged', ''))] + [(0, m) for m in mutants] + [(1, m) for m in matching]
for n, (which, m) in enumerate(everything):
    sql, suite = m[1], suites[which]
    if n > 1 and '$function$' in sql and any(sql == b for bs in blocks.values() for b in bs): sys.exit(f'mutant "{m[0]}" changes nothing')
    open(f'{work}/{n:03d}.sql', 'w').write(suite.replace('\nBEGIN;\n', '\nBEGIN;\n' + sql + '\n', 1))
    open(f'{work}/{n:03d}.name', 'w').write(m[0] + '\n' + (m[2] if len(m) > 2 else ''))
PY
for k in $(seq 1 "$workers"); do admin -c "DROP DATABASE IF EXISTS mut7g1_$k WITH (FORCE)" -c "CREATE DATABASE mut7g1_$k TEMPLATE $database OWNER postgres"; done
files=("$work"/*.sql); pids=()
for k in $(seq 1 "$workers"); do (
  for ((i=k-1; i<${#files[@]}; i+=workers)); do f="${files[$i]}"; name="$(sed -n 1p "${f%.sql}.name")"; kind="$(sed -n 2p "${f%.sql}.name")"
    out="$(perl -e 'alarm 120; exec @ARGV' psql -X -q -At -v ON_ERROR_STOP=1 -U postgres -d "mut7g1_$k" -f "$f" 2>&1)" && rc=0 || rc=$?
    first="$(grep -m1 ERROR <<<"$out" | sed 's/.*ERROR:  //' | cut -c1-150 || true)"
    if [ "$name" = unchanged ]; then [ $rc -eq 0 ] && echo "BASELINE passes" || echo "SETUP baseline fails: $first"
    elif [ $rc -eq 0 ]; then echo "SURVIVED $name"
    elif grep -qE "Check failed|Expected error|Expected [0-9A-Z]{5} |nexpectedly succeeded" <<<"$first"; then echo "KILLED $name :: $first"
    elif [ -n "$kind" ] && grep -qF "$kind" <<<"$first"; then echo "KILLED (second guard) $name :: $first"
    else echo "SETUP $name :: $first"; fi
  done > "$work/result.$k" ) & pids+=($!); done
wait "${pids[@]}"
sort "$work"/result.*
killed="$(grep -h '^KILLED' "$work"/result.* | wc -l | tr -d ' ')"; expected=$(( ${#files[@]} - 2 ))
if grep -qE '^(SURVIVED|SETUP)' "$work"/result.* || [ "$killed" -ne "$expected" ] || [ "$(grep -h '^BASELINE passes' "$work"/result.* | wc -l)" -ne 2 ]; then echo "Phase 7G.1 mutation check: FAIL ($killed of $expected killed)"; exit 1; fi
echo "Phase 7G.1 mutation check: PASS ($killed of $expected killed)"
