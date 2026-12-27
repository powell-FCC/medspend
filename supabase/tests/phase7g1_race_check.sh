#!/usr/bin/env bash
# Phase 7G.1 concurrency checks on a disposable Postgres with every migration applied and
# committed fixtures. In the two-session scenarios session 1 opens a transaction, makes a real
# call and holds its locks; session 2 makes the competing call meanwhile. Each scenario checks
# the committed result. Every scenario has its own organization (location-tree changes are
# serialized per organization), so all of them run at the same time.
#
# Never reads .env files or talks to a hosted project.
# Usage: supabase/tests/phase7g1_race_check.sh
#   MEDSPEND_7G1_RACE_DB=<db> with PGHOST/PGPORT set: use an existing disposable, migrated
#   database (fixtures are committed there) instead of booting a container.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
export PGPASSWORD="${PGPASSWORD:-postgres}" PGOPTIONS="-c client_min_messages=warning"
work="$(mktemp -d)"; container=""
cleanup() { rm -rf "$work"; [ -z "$container" ] || docker rm -f "$container" >/dev/null 2>&1 || true; }
trap cleanup EXIT

if [ -n "${MEDSPEND_7G1_RACE_DB:-}" ]; then
  db="$MEDSPEND_7G1_RACE_DB"
  case "${PGHOST:?set PGHOST}" in 127.0.0.1|localhost) ;; *) echo "refusing a non-local database" >&2; exit 1;; esac
  : "${PGPORT:?set PGPORT}"; [ "$PGPORT" != "54322" ] || { echo "port 54322 belongs to another project" >&2; exit 1; }
else
  db=postgres; container="medspend_7g1_race_$$"; export PGHOST=127.0.0.1 PGPORT="${MEDSPEND_7G1_RACE_PORT:-55477}"
  docker run -d --name "$container" -e POSTGRES_PASSWORD=postgres -p "127.0.0.1:$PGPORT:5432" public.ecr.aws/supabase/postgres:17.6.1.167 >/dev/null
  ok=0; for _ in $(seq 1 90); do
    if psql -X -At -U supabase_admin -d postgres -c "select 1" >/dev/null 2>&1; then ok=$((ok+1)); [ "$ok" -ge 4 ] && break; else ok=0; fi; sleep 1
  done
  psql -X -q -v ON_ERROR_STOP=1 -U supabase_admin -d postgres -f "$root/supabase/tests/integration/local_stack_setup.sql" >/dev/null
  for migration in "$root"/supabase/migrations/*.sql; do psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -f "$migration" >/dev/null; done
fi

id() { printf '71e19000-0000-4000-8000-%012d' "$1"; }
owner="$(id 1)"; admin="$(id 2)"; staff="$(id 3)"; staff2="$(id 4)"
sql() { psql -X -q -v ON_ERROR_STOP=1 -U postgres -d "$db" -At -c "$1"; }
as() {  # <user> [-c <sql>]... <sql>
  local user="$1"; shift
  local last="${*: -1}"
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d "$db" -At \
    -c "SELECT pg_catalog.set_config('request.jwt.claim.sub', '$user', false)" "${@:1:$#-1}" -c "$last" | tail -n +2
}
fail() { echo "FAIL $scenario: $*" >&2; exit 1; }
expect() { [ "$2" = "$3" ] || fail "$1: expected $3, got $2"; }
refused() { grep -q "$3" <<<"$2" || fail "$1: unexpected outcome: $2"; }
ms() { perl -MTime::HiRes=time -e 'printf "%d", time*1000'; }
nap() { perl -e 'select(undef,undef,undef,shift)' "$1"; }

# hold <user> <sql>: run it in a transaction kept open; returns once the call has finished.
hold() {
  local mark="$work/$scenario.held"; rm -f "$mark"
  ( as "$1" -c "BEGIN" -c "$2" -c "\\! touch $mark" "SELECT pg_sleep(1.5); COMMIT" >"$work/$scenario.first" 2>&1 ) & held=$!
  for _ in $(seq 1 200); do [ -e "$mark" ] && return 0; kill -0 $held 2>/dev/null || break; nap 0.02; done
  fail "the first session failed: $(cat "$work/$scenario.first")"
}
# then_try <user> <sql>: the competing call; sets out, code and waited (ms); joins the first session.
then_try() {
  local start; start="$(ms)"; code=0
  out="$(as "$1" "$2" 2>&1)" || code=$?
  waited=$(( $(ms) - start ))
  wait "$held" || fail "the first session failed: $(cat "$work/$scenario.first")"
  [ "$waited" -ge 700 ] || fail "the second call did not wait (${waited} ms)"
}

org=""; un=""
neworg() {  # <n>
  org="$(id "$1")"
  sql "INSERT INTO public.organizations (id, name, created_by) VALUES ('$org', 'Race 7G.1 $1', '$owner');
       INSERT INTO public.organization_memberships (organization_id, user_id, role, active) VALUES
         ('$org', '$owner', 'owner', true), ('$org', '$admin', 'admin', true), ('$org', '$staff', 'staff', true), ('$org', '$staff2', 'staff', true);
       SELECT public.ensure_inventory_unassigned_location('$org')" >/dev/null
  un="$(sql "SELECT id FROM public.inventory_locations WHERE organization_id = '$org' AND kind = 'unassigned'")"
}
item() { sql "INSERT INTO public.inventory_items (organization_id, name, unit, quantity, active) VALUES ('$org', '$1', 'each', $2, true) RETURNING id"; }
# Nobody may add more than 50 locations an hour; the settling scenarios add theirs as the admin.
loc() { as "${maker:-$owner}" "SELECT public.create_inventory_location('$org', '$1', NULL, ${2:-NULL}, 'cabinet', 'loc-$1')->>'locationId'"; }
move() { as "$owner" "SELECT public.move_inventory_stock('$org', '$1', '$2', '$3', $4, '$5')" >/dev/null; }
put() { echo "SELECT public.put_away_inventory_stock('$org', '$1', '$2', $3, '$4')"; }
receive() { echo "SELECT * FROM public.receive_invoice_inventory_item('$org', NULL, '$1', 'V', $2, 'each', NULL, 1)"; }
lines() { as "$1" "SELECT jsonb_agg(jsonb_build_object('inventoryItemId', i->>'inventoryItemId', 'observedVersion', (i->>'version')::bigint, 'observedUnassignedLeftAt', i->'unassignedLeftAt',
      'countedQuantity', '$3')) FROM jsonb_array_elements(public.get_inventory_count_location('$org', '$2')->'items') i"; }
submit() { echo "SELECT public.submit_inventory_count('$org', '$1', '$2'::jsonb, '$3', '{}'::jsonb)"; }
ev() { sql "SELECT e.$2::text FROM public.inventory_count_line_evaluations e JOIN public.inventory_count_sessions s ON s.id = e.count_session_id
            WHERE s.organization_id = '$org' AND s.idempotency_key = '$1'"; }
held_count() { local p; p="$(lines "$staff" "$1" "$2")"; as "$staff" "$(submit "$1" "$p" "$3")" >/dev/null; expect "count $3" "$(ev "$3" outcome)" held; ev "$3" count_line_id; }
approve() { echo "SELECT public.decide_inventory_count_lines('$org', ARRAY['$1']::uuid[], 'approve', NULL, false, '$2')"; }
additional() { echo "SELECT public.approve_inventory_count_lines_as_additional('$org', ARRAY['$1']::uuid[], 'Genuinely extra stock', false, '$2')"; }
qty() { sql "SELECT trim_scale(quantity) FROM public.inventory_location_balances WHERE inventory_item_id = '$1' AND inventory_location_id = '$2'"; }
total() { sql "SELECT trim_scale(quantity) FROM public.inventory_items WHERE id = '$1'"; }
parent() { echo "SELECT public.set_inventory_location_parent('$org', '$1', '$2')"; }
archive() { echo "SELECT public.archive_inventory_location('$org', '$1', ${2:-NULL}, '$3')"; }

s01_opposite_moves() { neworg 201; a="$(loc A)"; b="$(loc B)"
  hold "$staff" "$(parent "$a" "$b")"; then_try "$staff2" "$(parent "$b" "$a")"
  refused "second move" "$out" "inside itself"
  expect "A under B" "$(sql "SELECT count(*) FROM public.inventory_locations WHERE (id = '$a' AND parent_id = '$b') OR (id = '$b' AND parent_id IS NULL)")" 2; }
s02_same_name() { neworg 202
  hold "$staff" "SELECT public.create_inventory_location('$org', 'Twin', NULL, NULL, 'bin', 'k1')"
  then_try "$staff2" "SELECT public.create_inventory_location('$org', 'twin ', NULL, NULL, 'bin', 'k2')"
  refused "second create" "$out" "already exists here"; }
s03_same_key() { neworg 203; q="SELECT public.create_inventory_location('$org', 'Once', NULL, NULL, 'bin', 'k1')"
  hold "$staff" "$q"; then_try "$staff" "$q"; refused "retry" "$out" '"replayed": true'
  expect "rows" "$(sql "SELECT count(*) FROM public.inventory_locations WHERE organization_id = '$org' AND name = 'Once'")" 1; }
s04_label_cap() { neworg 204; a="$(loc A)"; pids=()
  for _ in $(seq 1 20); do ( as "$staff" "SELECT public.issue_inventory_location_label('$org', '$a')" >/dev/null 2>&1 || true ) & pids+=($!); done; wait "${pids[@]}"
  expect "working labels" "$(sql "SELECT count(*) FROM public.inventory_location_labels WHERE inventory_location_id = '$a' AND revoked_at IS NULL")" 10; }
s05_archive_then_put() { neworg 205; i="$(item X 5)"; a="$(loc A)"; b="$(loc B)"; move "$i" "$un" "$a" 2 m
  hold "$staff" "$(archive "$a" "'$b'" ar)"; then_try "$staff2" "$(put "$i" "$a" 1 p)"
  refused "put-away" "$out" "is archived"; expect "archived stock" "$(qty "$i" "$a")" 0; expect "moved" "$(qty "$i" "$b")" 2; }
s06_put_new_item_then_archive() { neworg 206; i="$(item X 5)"; a="$(loc A)"; b="$(loc B)"
  hold "$staff" "$(put "$i" "$a" 1 p)"; then_try "$staff2" "$(archive "$a" "'$b'" ar)"
  refused "archive" "$out" "Stock just arrived"; expect "still there" "$(qty "$i" "$a")" 1
  expect "active" "$(sql "SELECT active FROM public.inventory_locations WHERE id = '$a'")" t; }
s07_put_more_then_archive() { neworg 207; i="$(item X 5)"; a="$(loc A)"; b="$(loc B)"; move "$i" "$un" "$a" 2 m
  hold "$staff" "$(put "$i" "$a" 1 p)"; then_try "$staff2" "$(archive "$a" "'$b'" ar)"
  expect "archive accepted" "$code" 0; expect "archived stock" "$(qty "$i" "$a")" 0; expect "all moved" "$(qty "$i" "$b")" 3; }
s08_child_then_archive() { neworg 208; a="$(loc A)"
  hold "$staff" "SELECT public.create_inventory_location('$org', 'Child', NULL, '$a', 'bin', 'c')"; then_try "$staff2" "$(archive "$a" NULL ar)"
  refused "archive" "$out" "locations inside A first"; }
s09_archive_then_child() { neworg 209; a="$(loc A)"
  hold "$staff" "$(archive "$a" NULL ar)"; then_try "$staff2" "SELECT public.create_inventory_location('$org', 'Child', NULL, '$a', 'bin', 'c')"
  refused "child" "$out" "A is archived"; }
s10_same_put_away() { neworg 210; i="$(item X 5)"; a="$(loc A)"; pids=()
  for _ in $(seq 1 10); do as "$staff" "$(put "$i" "$a" 2 same)" >/dev/null & pids+=($!); done
  for p in "${pids[@]}"; do wait "$p" || fail "a retry errored"; done
  expect "one transfer" "$(sql "SELECT count(*) FROM public.inventory_transfers WHERE organization_id = '$org'")" 1; expect "moved once" "$(qty "$i" "$a")" 2; }
s11_put_then_count() { neworg 211; i="$(item X 5)"; a="$(loc A)"; move "$i" "$un" "$a" 2 m; p="$(lines "$staff2" "$a" 2)"
  hold "$staff" "$(put "$i" "$a" 1 p)"; then_try "$staff2" "$(submit "$a" "$p" c)"
  refused "count" "$out" "Inventory changed while you were counting"; expect "quantity" "$(qty "$i" "$a")" 3; }
s12_count_then_put() { neworg 212; i="$(item X 5)"; a="$(loc A)"; move "$i" "$un" "$a" 2 m; p="$(lines "$staff2" "$a" 1)"
  hold "$staff2" "$(submit "$a" "$p" c)"; then_try "$staff" "$(put "$i" "$a" 1 p)"
  expect "put-away accepted" "$code" 0; expect "quantity" "$(qty "$i" "$a")" 2; expect "total" "$(total "$i")" 4; }
s13_receive_then_gain() { neworg 213; i="$(item 'Recv 13' 5)"; a="$(loc A)"; move "$i" "$un" "$a" 5 m; p="$(lines "$staff" "$a" 6)"
  hold "$owner" "$(receive 'Recv 13' 4)"; then_try "$staff" "$(submit "$a" "$p" c)"
  expect "count saved" "$code" 0; expect "held" "$(ev c outcome)" held; expect "codes" "$(ev c rule_codes)" "{U}"; expect "total" "$(total "$i")" 9; }
s14_gain_then_receive() { neworg 214; i="$(item 'Recv 14' 5)"; a="$(loc A)"; move "$i" "$un" "$a" 5 m; p="$(lines "$staff" "$a" 6)"
  hold "$staff" "$(submit "$a" "$p" c)"; then_try "$owner" "$(receive 'Recv 14' 4)"
  expect "received" "$code" 0; expect "applied" "$(ev c outcome)" auto_applied; expect "total" "$(total "$i")" 10; }
s15_put_then_approve() { neworg 215; i="$(item X 8)"; a="$(loc A)"; move "$i" "$un" "$a" 5 m; l="$(held_count "$a" 8 c)"
  hold "$staff" "$(put "$i" "$a" 3 p)"; then_try "$admin" "$(approve "$l" ap)"
  refused "approval" "$out" "Recount A; the new count"; expect "total" "$(total "$i")" 8; expect "shelf" "$(qty "$i" "$a")" 8; }
s16_additional_then_put() { neworg 216; i="$(item X 8)"; a="$(loc A)"; move "$i" "$un" "$a" 5 m; l="$(held_count "$a" 6 c)"
  hold "$admin" "$(additional "$l" ad)"; then_try "$staff" "$(put "$i" "$a" 3 p)"
  expect "put-away accepted" "$code" 0; expect "shelf" "$(qty "$i" "$a")" 9; expect "total" "$(total "$i")" 9; }
s17_receive_then_approve() { neworg 217; i="$(item 'Recv 17' 5)"; a="$(loc A)"; move "$i" "$un" "$a" 5 m; l="$(held_count "$a" 9 c)"
  hold "$owner" "$(receive 'Recv 17' 4)"; then_try "$admin" "$(approve "$l" ap)"
  refused "approval" "$out" "still in Unassigned"; expect "shelf" "$(qty "$i" "$a")" 5; }
s18_approve_then_receive() { neworg 218; i="$(item 'Recv 18' 5)"; a="$(loc A)"; move "$i" "$un" "$a" 5 m; l="$(held_count "$a" 9 c)"
  hold "$admin" "$(approve "$l" ap)"; then_try "$owner" "$(receive 'Recv 18' 4)"
  expect "received" "$code" 0; expect "total" "$(total "$i")" 13; }
s19_same_additional() { neworg 219; i="$(item X 8)"; a="$(loc A)"; move "$i" "$un" "$a" 5 m; l="$(held_count "$a" 6 c)"; pids=()
  for n in $(seq 1 20); do ( as "$admin" "$(additional "$l" "k$((n % 2))")" >/dev/null 2>&1 || true ) & pids+=($!); done; wait "${pids[@]}"
  expect "one decision" "$(sql "SELECT count(*) FROM public.inventory_count_line_decisions WHERE count_line_id = '$l'")" 1; expect "applied once" "$(qty "$i" "$a")" 6; }
s20_same_item_request() { neworg 220; a="$(loc A)"; pids=()
  for n in $(seq 1 10); do as "$staff" "SELECT public.request_inventory_item('$org', '$a', 'Leukotape', NULL, 'k$n')" >/dev/null & pids+=($!); done
  for p in "${pids[@]}"; do wait "$p" || fail "a duplicate errored instead of returning the open request"; done
  expect "one request" "$(sql "SELECT count(*) FROM public.inventory_item_requests WHERE organization_id = '$org'")" 1; }
# A held gain (5 on A, 3 in Unassigned, 8 counted) against stock moving at the same moment.
gain() { neworg "$1"; i="$(item X 8)"; a="$(loc A)"; b="$(loc B)"; move "$i" "$un" "$a" 5 m; l="$(held_count "$a" 8 c)"; }
spread() { echo "$(qty "$i" "$a")/$(qty "$i" "$b")/$(qty "$i" "$un")/$(total "$i")"; }
s22_put_elsewhere_then_approve() { gain 222
  hold "$staff" "$(put "$i" "$b" 3 p)"; then_try "$admin" "$(approve "$l" ap)"
  refused "approval" "$out" "Recount A and B; the new count"; expect "stock" "$(spread)" "5/3/0/8"; }
s23_put_elsewhere_then_additional() { gain 223
  hold "$staff" "$(put "$i" "$b" 1 p)"; then_try "$admin" "$(additional "$l" ad)"
  refused "additional approval" "$out" "Recount A and B; the new count"; expect "stock" "$(spread)" "5/1/2/8"; }
s24_move_here_then_approve() { gain 224; as "$staff" "$(put "$i" "$b" 3 p)" >/dev/null
  hold "$owner" "SELECT public.move_inventory_stock('$org', '$i', '$b', '$a', 3, 'mv')"; then_try "$admin" "$(approve "$l" ap)"
  refused "approval" "$out" "Recount A; the new count"; expect "stock" "$(spread)" "8/0/0/8"; }
s25_remove_shelf_then_approve() { gain 225; as "$staff" "$(put "$i" "$b" 3 p)" >/dev/null
  hold "$staff" "$(archive "$b" "'$a'" ar)"; then_try "$admin" "$(approve "$l" ap)"
  refused "approval" "$out" "Recount A; the new count"; expect "stock" "$(spread)" "8/0/0/8"; }
s26_correct_then_approve() { gain 226
  hold "$owner" "SELECT public.adjust_inventory_location_quantity('$org', '$i', '$un', -3, 'Correction')"; then_try "$admin" "$(approve "$l" ap)"
  refused "approval" "$out" "Recount A; the new count"; expect "total" "$(total "$i")" 5; }
# The approval wins: 11 is what the administrator acknowledged, and the put-away then only moves.
s27_additional_then_put_elsewhere() { gain 227
  hold "$admin" "$(additional "$l" ad)"; then_try "$staff" "$(put "$i" "$b" 3 p)"
  expect "put-away accepted" "$code" 0; expect "stock" "$(spread)" "8/3/0/11"; }
# The correction's transaction begins before the count and waits for it: it still counts as later.
s28_correction_begun_before_the_count() { neworg 228; i="$(item X 8)"; a="$(loc A)"; b="$(loc B)"; move "$i" "$un" "$a" 5 m; p="$(lines "$staff" "$a" 8)"
  hold "$staff" "$(submit "$a" "$p" c)"; then_try "$owner" "SELECT public.adjust_inventory_location_quantity('$org', '$i', '$un', -3, 'Correction')"
  expect "corrected" "$code" 0; l="$(ev c count_line_id)"
  out="$(as "$admin" "$(approve "$l" ap)" 2>&1 || true)"; refused "approval" "$out" "Recount A; the new count"; expect "total" "$(total "$i")" 5; }
# The page was open while the stock left Unassigned; the save waits for that move, then refuses.
s29_put_elsewhere_then_save() { neworg 229; i="$(item X 8)"; a="$(loc A)"; b="$(loc B)"; move "$i" "$un" "$a" 5 m; p="$(lines "$staff" "$a" 8)"
  hold "$staff2" "$(put "$i" "$b" 3 p)"; then_try "$staff" "$(submit "$a" "$p" c)"
  refused "save" "$out" "Inventory changed while you were counting"; expect "stock" "$(spread)" "5/3/0/8"; }
# Corrections instead of moves: the shelf that went up is named, and must be counted before a
# second count of A can be approved.
s30_corrections_name_the_shelf() { gain 230
  as "$owner" "SELECT public.adjust_inventory_location_quantity('$org', '$i', '$un', -3, 'Correction')" >/dev/null
  as "$owner" "SELECT public.adjust_inventory_location_quantity('$org', '$i', '$b', 3, 'Correction')" >/dev/null
  out="$(as "$admin" "$(approve "$l" ap)" 2>&1 || true)"; refused "approval" "$out" "Recount A and B; the new count"
  l="$(held_count "$a" 8 c2)"; out="$(as "$admin" "$(approve "$l" ap2)" 2>&1 || true)"; refused "second approval" "$out" "Recount B first"
  expect "stock" "$(spread)" "5/3/0/8"; }
# The correction's transaction began before the count and waited for it: its shelf is named too.
s31_overlapping_correction_names_the_shelf() { neworg 231; i="$(item X 8)"; a="$(loc A)"; b="$(loc B)"; move "$i" "$un" "$a" 5 m; p="$(lines "$staff" "$a" 8)"
  hold "$staff" "$(submit "$a" "$p" c)"; then_try "$owner" "SELECT public.adjust_inventory_location_quantity('$org', '$i', '$un', -3, 'Correction'); SELECT public.adjust_inventory_location_quantity('$org', '$i', '$b', 3, 'Correction')"
  expect "corrected" "$code" 0; l="$(held_count "$a" 8 c2)"
  out="$(as "$admin" "$(approve "$l" ap)" 2>&1 || true)"; refused "second approval" "$out" "Recount B first"; expect "stock" "$(spread)" "5/3/0/8"; }
# Reconciliation between places. 5 on A and 10 on B; A is counted 10 higher, B at 0: 15 exist.
versions() { sql "SELECT jsonb_object_agg(l.id, b.version) FROM public.inventory_count_lines l JOIN public.inventory_location_balances b ON b.inventory_item_id = l.inventory_item_id AND b.inventory_location_id = l.inventory_location_id WHERE l.id IN ('$1', '$2')"; }
settle() { echo "SELECT public.reconcile_inventory_count_lines('$org', ARRAY['$1']::uuid[], ARRAY['$2']::uuid[], NULL, false, '$3', '$(versions "$1" "$2")')"; }
reject() { echo "SELECT public.decide_inventory_count_lines('$org', ARRAY['$1']::uuid[], 'reject', 'Please count again', false, '$2')"; }
decided() { sql "SELECT coalesce(string_agg(d.decision, ',' ORDER BY d.decision), 'none') FROM public.inventory_count_line_decisions d WHERE d.count_line_id IN ('$1', '$2')"; }
links() { sql "SELECT coalesce(sum(quantity), 0)::int FROM public.inventory_count_relocations WHERE organization_id = '$org'"; }
pair() { maker="$admin"; neworg "$1"; i="$(item X 15)"; a="$(loc A)"; b="$(loc B)"; move "$i" "$un" "$a" 5 m1; move "$i" "$un" "$b" 10 m2; }
both() { pair "$1"; l="$(held_count "$a" 15 ca)"; m="$(held_count "$b" 0 cb)"; }
s32_loss_then_small_gain() { pair 232; p="$(lines "$staff" "$b" 10)"; as "$staff" "$(submit "$b" "$p" ok)" >/dev/null
  p="$(lines "$staff2" "$a" 6)"; q="$(lines "$staff" "$b" 4)"
  hold "$staff" "$(submit "$b" "$q" cb)"; then_try "$staff2" "$(submit "$a" "$p" ca)"
  expect "saved" "$code" 0; expect "codes" "$(ev ca rule_codes)" "{M}"; expect "stock" "$(spread)" "5/10/0/15"; }
s33_loss_then_approve_gain() { pair 233; l="$(held_count "$a" 15 ca)"; q="$(lines "$staff" "$b" 0)"
  hold "$staff" "$(submit "$b" "$q" cb)"; then_try "$admin" "$(additional "$l" ad)"
  refused "new stock" "$out" "counted short at B, and that is not settled"; expect "stock" "$(spread)" "5/10/0/15"; expect "decisions" "$(decided "$l" "$l")" none; }
s34_reject_loss_then_settle() { both 234; q="$(settle "$l" "$m" st)"
  hold "$owner" "$(reject "$m" rj)"; then_try "$admin" "$q"
  refused "match" "$out" "can no longer be matched"; expect "stock" "$(spread)" "5/10/0/15"; expect "decisions" "$(decided "$l" "$m")" rejected; expect "links" "$(links)" 0
  out="$(as "$admin" "$(additional "$l" ad)" 2>&1 || true)"; refused "new stock" "$out" "counted short at B"; }
s35_settle_then_other_admin() { both 235; q="$(reject "$m" rj)"
  hold "$owner" "$(settle "$l" "$m" st)"; then_try "$admin" "$q"
  refused "rejecting" "$out" "already"; expect "stock" "$(spread)" "15/0/0/15"; expect "decisions" "$(decided "$l" "$m")" approved,approved; expect "links" "$(links)" 10; }
s36_transfer_then_settle() { both 236; c="$(loc C)"; q="$(settle "$l" "$m" st)"
  hold "$owner" "SELECT public.move_inventory_stock('$org', '$i', '$b', '$c', 4, 'mv')"; then_try "$admin" "$q"
  refused "match" "$out" "Recount"; expect "stock" "$(spread)/$(qty "$i" "$c")" "5/6/0/15/4"; expect "decisions" "$(decided "$l" "$m")" none; }
s37_settle_then_transfer() { both 237; c="$(loc C)"
  hold "$admin" "$(settle "$l" "$m" st)"; then_try "$owner" "SELECT public.move_inventory_stock('$org', '$i', '$b', '$c', 4, 'mv')"
  refused "move" "$out" "ERROR"; expect "stock" "$(spread)" "15/0/0/15"; }
s38_same_settlement() { both 238; pids=(); q0="$(settle "$l" "$m" k0)"; q1="$(settle "$l" "$m" k1)"
  for n in $(seq 1 20); do if [ $((n % 2)) = 0 ]; then u="$owner"; q="$q0"; else u="$admin"; q="$q1"; fi
    ( as "$u" "$q" >/dev/null 2>&1 || true ) & pids+=($!); done; wait "${pids[@]}"
  expect "decisions" "$(decided "$l" "$m")" approved,approved; expect "links" "$(links)" 10; expect "stock" "$(spread)" "15/0/0/15"; }
s39_approve_loss_then_gain() { both 239
  hold "$owner" "$(approve "$m" al)"; then_try "$admin" "$(approve "$l" ag)"
  refused "gain" "$out" "also recorded at B"; expect "stock" "$(spread)" "5/0/0/5"; expect "decisions" "$(decided "$l" "$m")" approved
  as "$admin" "$(settle "$l" "$m" st)" >/dev/null; expect "settled" "$(spread)" "15/0/0/15"; }
# Two administrators, two items: neither waits for the other.
s40_other_item_is_not_blocked() { both 240; j="$(item Y 2)"; d="$(loc D)"; move "$j" "$un" "$d" 2 m3; n="$(held_count "$d" 9 cd)"
  hold "$owner" "$(settle "$l" "$m" st)"; start="$(ms)"; as "$admin" "$(approve "$n" ap)" >/dev/null
  [ $(( $(ms) - start )) -lt 1200 ] || fail "waited for another item"; wait "$held"
  expect "stock" "$(spread)/$(total "$j")" "15/0/0/15/9"; }
# Counting, settling, approving and moving two items at three shelves at once: no deadlock, and
# the total never rises, because nobody says that anything is new.
s41_no_deadlock_settling() { maker="$admin"; neworg 241; i="$(item X 60)"; j="$(item Y 60)"; a="$(loc A)"; b="$(loc B)"
  for k in "$i" "$j"; do move "$k" "$un" "$a" 30 "ma$k"; move "$k" "$un" "$b" 30 "mb$k"; done
  worker() { { echo "SELECT pg_catalog.set_config('request.jwt.claim.sub', '$2', false);"; for k in $(seq 1 40); do echo "${3//:k/$1-$round-$k}"; done; } | psql -X -q -U postgres -d "$db" -At >"$work/s41.$1" 2>&1 || true; }
  count_at() { echo "SELECT public.submit_inventory_count('$org', '$1', (SELECT jsonb_agg(jsonb_build_object('inventoryItemId', x->>'inventoryItemId', 'observedVersion', (x->>'version')::bigint, 'observedUnassignedLeftAt', x->'unassignedLeftAt', 'countedQuantity', greatest(0, (x->>'quantity')::numeric + $2)::text, 'quantityConfirmed', true)) FROM jsonb_array_elements(public.get_inventory_count_location('$org', '$1')->'items') x), 'w:k', '{}'::jsonb);"; }
  held_lines="SELECT array_agg(e.count_line_id ORDER BY random()) FROM public.inventory_count_line_evaluations e WHERE e.organization_id = '$org' AND e.outcome = 'held' AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions d WHERE d.evaluation_id = e.id)"
  vers="(SELECT jsonb_object_agg(l.id, b.version) FROM public.inventory_count_lines l JOIN public.inventory_location_balances b ON b.inventory_item_id = l.inventory_item_id AND b.inventory_location_id = l.inventory_location_id WHERE l.organization_id = '$org')"
  # Usually one round. Under load the settling workers may find nothing waiting; then again.
  for round in 1 2 3 4 5; do pids=()
  worker 1 "$staff" "$(count_at "$a" 5)" & pids+=($!)
  worker 2 "$staff2" "$(count_at "$b" -5)" & pids+=($!)
  worker 3 "$admin" "SELECT public.reconcile_inventory_count_lines('$org', ($held_lines AND e.delta > 0 AND e.inventory_item_id = '$i'), ($held_lines AND e.delta < 0 AND e.inventory_item_id = '$i'), NULL, false, 'w:k', $vers); SELECT pg_sleep(0.03);" & pids+=($!)
  worker 4 "$owner" "SELECT public.reconcile_inventory_count_lines('$org', ($held_lines AND e.delta > 0 AND e.inventory_item_id = '$j'), ($held_lines AND e.delta < 0 AND e.inventory_item_id = '$j'), NULL, false, 'w:k', $vers); SELECT pg_sleep(0.03);" & pids+=($!)
  worker 5 "$owner" "SELECT public.decide_inventory_count_lines('$org', ($held_lines), 'approve', NULL, false, 'd:k'); SELECT pg_sleep(0.03);" & pids+=($!)
  worker 6 "$admin" "SELECT public.move_inventory_stock('$org', '$i', '$a', '$b', 1, 'w:k'); SELECT public.move_inventory_stock('$org', '$i', '$b', '$a', 1, 'x:k');" & pids+=($!)
  wait "${pids[@]}"
  ! grep -l "deadlock detected" "$work"/s41.* >/dev/null || fail "deadlock: $(grep -h -A4 'deadlock detected' "$work"/s41.* | head -6)"
  [ "$(links)" -eq 0 ] || break; done
  [ "$(links)" -gt 0 ] || fail "nothing was settled: $(grep -h ERROR "$work"/s41.3 "$work"/s41.4 | cut -c1-120 | sort | uniq -c | head -5)"
  expect "totals" "$(sql "SELECT count(*) FROM public.inventory_items WHERE organization_id = '$org' AND quantity > 60")" 0; }
# Sustained mixed traffic on the same two items and shelves. Business refusals are fine; a
# deadlock is not.
s21_no_deadlock() { neworg 221; i="$(item X 500)"; j="$(item Y 500)"; a="$(loc A)"; b="$(loc B)"; c="$(loc C)"
  move "$i" "$un" "$a" 100 m1; move "$j" "$un" "$b" 100 m2
  as "$admin" "SELECT public.set_inventory_replenishment_rule('$org', '$j', '$c', 1, 2)" >/dev/null
  worker() {  # <n> <user> <sql using :k>
    { echo "SELECT pg_catalog.set_config('request.jwt.claim.sub', '$2', false);"; for k in $(seq 1 60); do echo "${3//:k/$1-$k}"; done; } \
      | psql -X -q -U postgres -d "$db" -At >"$work/s21.$1" 2>&1 || true; }
  rule="(SELECT id FROM public.inventory_replenishment_rules WHERE organization_id = '$org')"; stamp="(SELECT updated_at FROM public.inventory_replenishment_rules WHERE organization_id = '$org')"
  pids=()
  worker 1 "$admin" "SELECT public.move_inventory_stock('$org', '$i', '$a', '$b', 1, 'w:k');" & pids+=($!)
  worker 2 "$owner" "SELECT public.move_inventory_stock('$org', '$j', '$b', '$a', 1, 'w:k');" & pids+=($!)
  worker 3 "$staff" "$(put "$i" "$b" 1 "w:k"); $(put "$j" "$a" 1 "x:k");" & pids+=($!)
  worker 4 "$staff2" "SELECT public.assign_inventory_location_items('$org', '$c', ARRAY['$i', '$j']::uuid[]);" & pids+=($!)
  worker 5 "$admin" "SELECT public.unassign_inventory_location_item('$org', '$c', '$j', true); SELECT public.unassign_inventory_location_item('$org', '$c', '$i', true);" & pids+=($!)
  worker 6 "$staff" "SELECT public.set_inventory_replenishment_rule_enabled('$org', $rule, true, $stamp);" & pids+=($!)
  worker 7 "$owner" "SELECT public.set_inventory_replenishment_rule('$org', '$j', '$c', 1, 2, $stamp);" & pids+=($!)
  worker 8 "$staff2" "SELECT public.set_inventory_location_parent('$org', '$c', '$a'); SELECT public.set_inventory_location_parent('$org', '$c', NULL);" & pids+=($!)
  worker 9 "$staff2" "SELECT public.submit_inventory_count('$org', '$a', (SELECT jsonb_agg(jsonb_build_object('inventoryItemId', x->>'inventoryItemId', 'observedVersion', (x->>'version')::bigint, 'countedQuantity', x->>'quantity')) FROM jsonb_array_elements(public.get_inventory_count_location('$org', '$a')->'items') x), 'w:k', '{}'::jsonb);" & pids+=($!)
  wait "${pids[@]}"
  ! grep -l "deadlock detected" "$work"/s21.* >/dev/null || fail "deadlock: $(grep -h -A4 'deadlock detected' "$work"/s21.* | head -6)"
  ! grep -hE "ERROR" "$work"/s21.* | grep -vE "changed since you opened it|Inventory changed while you were counting" | head -3 | grep . || fail "unexpected error under load"
  expect "totals" "$(total "$i")/$(total "$j")" "500/500"; }

sql "INSERT INTO auth.users (id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
     SELECT ('71e19000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, 'authenticated', 'authenticated', 'race7g1-' || n || '@example.invalid', '', now(), '{}', '{}', now(), now()
     FROM generate_series(1, 4) n" >/dev/null

names=($(declare -F | awk '{print $3}' | grep -E '^s[0-9][0-9]_')); jobs=()
[ "${#names[@]}" -eq 41 ] || { echo "expected 41 scenarios, found ${#names[@]}" >&2; exit 1; }
for scenario in "${names[@]}"; do ( "$scenario"; echo "PASS $scenario" ) >"$work/$scenario.out" 2>&1 & jobs+=($!); done
bad=0; for n in "${!jobs[@]}"; do wait "${jobs[$n]}" || bad=1; cat "$work/${names[$n]}.out"; done
scenario=end
expect "quantity invariant" "$(sql "SELECT count(*) FROM public.inventory_items i WHERE i.quantity <> coalesce((SELECT sum(quantity) FROM public.inventory_location_balances b WHERE b.inventory_item_id = i.id), -1)
  OR EXISTS (SELECT 1 FROM public.inventory_location_balances b JOIN public.inventory_locations l ON l.id = b.inventory_location_id WHERE b.inventory_item_id = i.id AND (b.quantity < 0 OR (NOT l.active AND b.quantity > 0)))")" 0
[ "$bad" = 0 ] || exit 1
echo "Phase 7G.1 race check: PASS (41 scenarios)"
