#!/usr/bin/env bash
# Phase 7G.1 mutation check. Proves phase7g1_staff_locations_behavior.sql fails when one rule
# of 20261214120000_phase7g1_staff_locations.sql is broken. Disposable databases only.
#
# Usage: PGHOST=127.0.0.1 PGPORT=<port> supabase/tests/phase7g1_mutation_check.sh <database>
# <database> must have every migration applied and no open sessions (it is cloned once per
# worker; the clones are dropped at the end). Workers run at the same time; each mutant and
# the suite run in one transaction that is rolled back.
#
# A mutant counts as killed only when an assertion catches it ("Check failed", "Expected
# error", "unexpectedly succeeded"). Any other error is reported as SETUP and fails the run,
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
suite = open(root + '/supabase/tests/phase7g1_staff_locations_behavior.sql').read()
assert suite.count('\nBEGIN;\n') == 1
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
 ('C5 moves between other places block', fn(G, "AND location.kind = 'unassigned';", 'ORDER BY balance.last_decreased_at DESC NULLS LAST LIMIT 1;'), 'Recount OK1'),
 ('C5 names only the counted place', fn(P, "place.kind = 'storage' AND", 'false AND')),
 ('C5 any move between shelves counts', fn(P, "(origin.kind = 'unassigned' OR origin.id = _counted_location_id)", 'true')),
 ('C5 moves out of the counted shelf forgotten', fn(P, " OR origin.id = _counted_location_id", '')),
 ('C5 onward moves not followed', fn(P, 'onward.created_at >= arrival.at', 'false')),
 ('C5 follows stock out of a counted shelf', fn(P, 'counted.created_at <= onward.created_at', 'false')),
 ('C5 an unsettled loss ends the trace', fn(P, 'missing.delta < 0', 'false')),
 ('C5 corrections do not name a place', fn(P, 'adjustment.adjustment_amount > 0', 'false')),
 ('C5 a recount that agreed does not resolve', fn(G, 'agreed.delta <= 0', 'false'), 'Recount OK8 B first'),
 ('C9 says recount here when it is elsewhere', fn('list_inventory_count_gain_checks', "starts_with(recount.places, here.path || ' and ')", 'true')),
 ('C5 names places that hold none', fn(P, ' AND balance.quantity > 0', '')),
 ('C5 an approved count is taken for a delivery', fn(P, "adjustment.source_type IS DISTINCT FROM 'physical_count'", 'true'), 'Recount OK7 B first'),
 ('C5 counted places still block', fn(P, 'counted.created_at >= last_arrival.at', 'false')),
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
 ('acknowledged without the setting', fn('tg_check_inventory_count_gain_decision', "coalesce(current_setting('medspend.count_additional_stock', true), '') = 'on' AND NEW.unassigned_quantity > 0", 'true'), 'inventory_count_line_decisions_additional_stock_check'),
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
for n, m in enumerate([('unchanged', '')] + mutants):
    sql = m[1]
    if n and '$function$' in sql and any(sql == b for bs in blocks.values() for b in bs): sys.exit(f'mutant "{m[0]}" changes nothing')
    open(f'{work}/{n:02d}.sql', 'w').write(suite.replace('\nBEGIN;\n', '\nBEGIN;\n' + sql + '\n', 1))
    open(f'{work}/{n:02d}.name', 'w').write(m[0] + '\n' + (m[2] if len(m) > 2 else ''))
PY
for k in $(seq 1 "$workers"); do admin -c "DROP DATABASE IF EXISTS mut7g1_$k WITH (FORCE)" -c "CREATE DATABASE mut7g1_$k TEMPLATE $database OWNER postgres"; done
files=("$work"/*.sql); pids=()
for k in $(seq 1 "$workers"); do (
  for ((i=k-1; i<${#files[@]}; i+=workers)); do f="${files[$i]}"; name="$(sed -n 1p "${f%.sql}.name")"; kind="$(sed -n 2p "${f%.sql}.name")"
    out="$(perl -e 'alarm 120; exec @ARGV' psql -X -q -At -v ON_ERROR_STOP=1 -U postgres -d "mut7g1_$k" -f "$f" 2>&1)" && rc=0 || rc=$?
    first="$(grep -m1 ERROR <<<"$out" | sed 's/.*ERROR:  //' | cut -c1-150 || true)"
    if [ "$name" = unchanged ]; then [ $rc -eq 0 ] && echo "BASELINE passes" || echo "SETUP baseline fails: $first"
    elif [ $rc -eq 0 ]; then echo "SURVIVED $name"
    elif grep -qE "Check failed|Expected error|unexpectedly succeeded" <<<"$first"; then echo "KILLED $name :: $first"
    elif [ -n "$kind" ] && grep -qF "$kind" <<<"$first"; then echo "KILLED (second guard) $name :: $first"
    else echo "SETUP $name :: $first"; fi
  done > "$work/result.$k" ) & pids+=($!); done
wait "${pids[@]}"
sort "$work"/result.*
killed="$(grep -h '^KILLED' "$work"/result.* | wc -l | tr -d ' ')"; expected=$(( ${#files[@]} - 1 ))
if grep -qE '^(SURVIVED|SETUP)' "$work"/result.* || [ "$killed" -ne "$expected" ] || ! grep -q '^BASELINE passes' "$work"/result.*; then echo "Phase 7G.1 mutation check: FAIL ($killed of $expected killed)"; exit 1; fi
echo "Phase 7G.1 mutation check: PASS ($killed of $expected killed)"
