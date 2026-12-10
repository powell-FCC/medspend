#!/usr/bin/env bash
# Phase 7G.4 two-session concurrency checks for count review, on a disposable Postgres (every
# migration applied, committed fixtures). Session 1 opens a transaction, takes its locks
# through a real call and holds them with pg_sleep; session 2 makes the competing call
# meanwhile. Each scenario checks the committed result: one decision per line, a difference
# applied at most once, never below zero, never an approval of a superseded line, never a
# stale absolute quantity, retries replay, the single-administrator exception cannot be
# overtaken by a role change, a rejection racing a new count never restarts the cumulative
# count, and nothing deadlocks.
#
# Never reads .env files or talks to a hosted project.
# Requires Docker and public.ecr.aws/supabase/postgres:17.6.1.167.
# Usage: supabase/tests/phase7g4_race_check.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
container="medspend_7g4_race_$$"
port="${MEDSPEND_7G4_RACE_PORT:-55476}"
export PGPASSWORD=postgres PGHOST=127.0.0.1 PGPORT="$port" PGOPTIONS="-c client_min_messages=warning"

cleanup() { docker rm -f "$container" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker run -d --name "$container" -e POSTGRES_PASSWORD=postgres -p "127.0.0.1:$port:5432" \
  public.ecr.aws/supabase/postgres:17.6.1.167 >/dev/null
for _ in $(seq 1 60); do
  if psql -U supabase_admin -d postgres -Atc "select 1 from pg_roles where rolname = 'authenticator'" 2>/dev/null | grep -q 1; then break; fi
  sleep 2
done
sleep 5
psql -q -v ON_ERROR_STOP=1 -U supabase_admin -d postgres -f "$root/supabase/tests/integration/local_stack_setup.sql" >/dev/null
for migration in "$root"/supabase/migrations/*.sql; do
  psql -q -v ON_ERROR_STOP=1 -U postgres -d postgres -f "$migration" >/dev/null
done

id() { printf '74479000-0000-4000-8000-%012d' "$1"; }
owner="$(id 1)"; admin="$(id 2)"; staff="$(id 3)"; staff2="$(id 4)"; solo="$(id 5)"; soloStaff="$(id 6)"; second="$(id 7)"
org="$(id 101)"; soloOrg="$(id 102)"

sql() { psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -At -c "$1"; }
# SQL as a user in its own session. Extra psql -c commands may precede the final SQL.
as() {
  local user="$1"; shift
  local last="${*: -1}"
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -At \
    -c "SELECT pg_catalog.set_config('request.jwt.claim.sub', '$user', false)" "${@:1:$#-1}" -c "$last" | tail -n +2
}
fail() { echo "FAIL: $*" >&2; exit 1; }
expect() { [ "$2" = "$3" ] || fail "$1: expected $3, got $2"; }

sql "INSERT INTO auth.users (id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
     SELECT ('74479000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, 'authenticated', 'authenticated', 'race7g4-' || n || '@example.invalid',
       '', now(), '{}', '{}', now(), now() FROM generate_series(1, 7) n;
     INSERT INTO public.organizations (id, name, created_by) VALUES ('$org', 'Race 7G.4', '$owner'), ('$soloOrg', 'Race 7G.4 Solo', '$solo');
     INSERT INTO public.organization_memberships (organization_id, user_id, role, active) VALUES
       ('$org', '$owner', 'owner', true), ('$org', '$admin', 'admin', true), ('$org', '$staff', 'staff', true), ('$org', '$staff2', 'staff', true),
       ('$soloOrg', '$solo', 'owner', true), ('$soloOrg', '$soloStaff', 'staff', true), ('$soloOrg', '$second', 'admin', false);" >/dev/null

# A one-item storage shelf with <qty> on it; prints "<item> <location>".
shelf() {
  local organization="$1" code="$2" qty="$3" boss item location unassigned
  boss="$owner"; [ "$organization" = "$soloOrg" ] && boss="$solo"
  item="$(sql "INSERT INTO public.inventory_items (organization_id, name, unit, quantity, active) VALUES ('$organization', 'Race $code', 'each', $qty, true) RETURNING id")"
  unassigned="$(sql "SELECT id FROM public.inventory_locations WHERE organization_id = '$organization' AND kind = 'unassigned'")"
  location="$(as "$boss" "SELECT public.create_inventory_location('$organization', 'Shelf $code')")"
  as "$boss" "SELECT public.move_inventory_stock('$organization', '$item', '$unassigned', '$location', $qty, 'setup-$code')" >/dev/null
  echo "$item $location"
}
lines() {  # <user> <organization> <location> <counted>: the page as loaded now, the one item counted
  as "$1" "SELECT jsonb_agg(jsonb_build_object('inventoryItemId', i->>'inventoryItemId', 'observedVersion', (i->>'version')::bigint,
      'countedQuantity', '$4')) FROM jsonb_array_elements(public.get_inventory_count_location('$2', '$3')->'items') i"
}
submit() { echo "SELECT public.submit_inventory_count('$1', '$2', '$3'::jsonb, '$4', '{}'::jsonb)"; }
count_held() {  # <user> <organization> <location> <counted> <key>; prints the held line id
  local p
  p="$(lines "$1" "$2" "$3" "$4")"
  as "$1" "$(submit "$2" "$3" "$p" "$5")" >/dev/null
  sql "SELECT e.count_line_id FROM public.inventory_count_line_evaluations e JOIN public.inventory_count_sessions s ON s.id = e.count_session_id
       WHERE s.idempotency_key = '$5' AND e.outcome = 'held'"
}
decide() { echo "SELECT public.decide_inventory_count_lines('$1', ARRAY['$2']::uuid[], '$3', ${5:-NULL}, ${6:-false}, '$4')"; }
qty() { sql "SELECT trim_scale(quantity) FROM public.inventory_location_balances WHERE inventory_item_id = '$1' AND inventory_location_id = '$2'"; }
decisions() { sql "SELECT coalesce(string_agg(decision, ',' ORDER BY decided_at), '') FROM public.inventory_count_line_decisions WHERE count_line_id = '$1'"; }
invariant() {
  local bad
  bad="$(sql "SELECT count(*) FROM public.inventory_items i WHERE i.quantity <> coalesce((SELECT sum(b.quantity) FROM public.inventory_location_balances b WHERE b.inventory_item_id = i.id), -1) OR EXISTS (SELECT 1 FROM public.inventory_location_balances b WHERE b.inventory_item_id = i.id AND b.quantity < 0)")"
  [ "$bad" = "0" ] || fail "$1: quantity invariant broken for $bad items"
  bad="$(sql "SELECT count(*) FROM public.inventory_count_line_evaluations e WHERE
       (SELECT count(*) FROM public.inventory_adjustments a WHERE a.inventory_count_line_id = e.count_line_id)
       <> CASE WHEN e.outcome = 'auto_applied' OR EXISTS (SELECT 1 FROM public.inventory_count_line_decisions d WHERE d.count_line_id = e.count_line_id AND d.decision = 'approved') THEN 1 ELSE 0 END")"
  [ "$bad" = "0" ] || fail "$1: $bad count lines whose ledger rows do not match their outcome"
  bad="$(sql "SELECT count(*) FROM public.inventory_count_line_decisions d JOIN public.inventory_adjustments a ON a.id = d.applied_adjustment_id
       WHERE a.adjustment_amount <> d.applied_delta OR d.balance_after <> d.balance_before + d.applied_delta")"
  [ "$bad" = "0" ] || fail "$1: $bad approvals do not match their ledger rows"
}
waited_since() { echo $(( $(date +%s) - $1 )); }

# 1. Two administrators approve the same line at once: one applies, the other is refused.
read -r item loc <<<"$(shelf "$org" R1 20)"
line="$(count_held "$staff" "$org" "$loc" 14 r1-count)"
as "$admin" -c "BEGIN" -c "$(decide "$org" "$line" approve r1-a)" "SELECT pg_sleep(2); COMMIT" >/dev/null &
sleep 0.7; start=$(date +%s)
if out="$(as "$owner" "$(decide "$org" "$line" approve r1-b)" 2>&1)"; then wait; fail "1: second approval accepted: $out"; fi
wait; w=$(waited_since "$start")
[ "$w" -ge 1 ] || fail "1: second approval did not wait"
echo "$out" | grep -q "no longer awaiting review.*already approved" || fail "1: unexpected refusal: $out"
expect "1 quantity" "$(qty "$item" "$loc")" "14"
expect "1 decisions" "$(decisions "$line")" "approved"
invariant 1
echo "PASS 1: concurrent approvals (second waited ${w}s, refused; applied once)"

# 2. The same approval retried while the first is in flight: the retry replays.
read -r item loc <<<"$(shelf "$org" R2 20)"
line="$(count_held "$staff" "$org" "$loc" 14 r2-count)"
as "$admin" -c "BEGIN" -c "$(decide "$org" "$line" approve r2-key)" "SELECT pg_sleep(2); COMMIT" >/dev/null &
sleep 0.7
out="$(as "$admin" "$(decide "$org" "$line" approve r2-key)" 2>&1)" || { wait; fail "2: retry refused: $out"; }
wait
echo "$out" | grep -q '"replayed": true' || fail "2: retry did not replay: $out"
expect "2 quantity" "$(qty "$item" "$loc")" "14"
expect "2 decisions" "$(decisions "$line")" "approved"
invariant 2
echo "PASS 2: concurrent retry of one approval replays (applied once)"

# 3a. Approval in flight; a recount loaded before it is submitted: the recount is stale.
read -r item loc <<<"$(shelf "$org" R3A 20)"
line="$(count_held "$staff" "$org" "$loc" 14 r3a-count)"
p="$(lines "$staff2" "$org" "$loc" 13)"
as "$admin" -c "BEGIN" -c "$(decide "$org" "$line" approve r3a-ok)" "SELECT pg_sleep(2); COMMIT" >/dev/null &
sleep 0.7
if out="$(as "$staff2" "$(submit "$org" "$loc" "$p" r3a-recount)" 2>&1)"; then wait; fail "3a: stale recount accepted: $out"; fi
wait
echo "$out" | grep -q "Inventory changed while you were counting" || fail "3a: unexpected refusal: $out"
expect "3a quantity" "$(qty "$item" "$loc")" "14"
expect "3a decisions" "$(decisions "$line")" "approved"
invariant 3a
echo "PASS 3a: approval then recount (recount refused as stale; no absolute overwrite)"

# 3b. Recount in flight (it supersedes the held line); an approval of the old line arrives.
read -r item loc <<<"$(shelf "$org" R3B 20)"
line="$(count_held "$staff" "$org" "$loc" 14 r3b-count)"
p="$(lines "$staff2" "$org" "$loc" 15)"
as "$staff2" -c "BEGIN" -c "$(submit "$org" "$loc" "$p" r3b-recount)" "SELECT pg_sleep(2); COMMIT" >/dev/null &
sleep 0.7; start=$(date +%s)
if out="$(as "$admin" "$(decide "$org" "$line" approve r3b-ok)" 2>&1)"; then wait; fail "3b: superseded line approved: $out"; fi
wait; w=$(waited_since "$start")
[ "$w" -ge 1 ] || fail "3b: approval did not wait for the recount"
echo "$out" | grep -q "replaced by a later count" || fail "3b: unexpected refusal: $out"
expect "3b quantity" "$(qty "$item" "$loc")" "20"
expect "3b decisions" "$(decisions "$line")" "superseded"
invariant 3b
echo "PASS 3b: recount then approval (approval waited ${w}s, refused: superseded line never applied)"

# 4a. Stock moved out while an approval arrives: the approval would go below zero.
read -r item loc <<<"$(shelf "$org" R4A 20)"
line="$(count_held "$staff" "$org" "$loc" 14 r4a-count)"
unassigned="$(sql "SELECT id FROM public.inventory_locations WHERE organization_id = '$org' AND kind = 'unassigned'")"
as "$owner" -c "BEGIN" -c "SELECT public.move_inventory_stock('$org', '$item', '$loc', '$unassigned', 18, 'r4a-move')" "SELECT pg_sleep(2); COMMIT" >/dev/null &
sleep 0.7
if out="$(as "$admin" "$(decide "$org" "$line" approve r4a-ok)" 2>&1)"; then wait; fail "4a: negative approval accepted: $out"; fi
wait
echo "$out" | grep -q "Recount needed" || fail "4a: unexpected refusal: $out"
expect "4a quantity" "$(qty "$item" "$loc")" "2"
expect "4a decisions" "$(decisions "$line")" ""
invariant 4a
echo "PASS 4a: move then approval (approval refused: Recount needed; never negative)"

# 4b. Approval in flight; a move that only fits the old quantity is refused after it.
read -r item loc <<<"$(shelf "$org" R4B 20)"
line="$(count_held "$staff" "$org" "$loc" 14 r4b-count)"
as "$admin" -c "BEGIN" -c "$(decide "$org" "$line" approve r4b-ok)" "SELECT pg_sleep(2); COMMIT" >/dev/null &
sleep 0.7
if out="$(as "$owner" "SELECT public.move_inventory_stock('$org', '$item', '$loc', '$unassigned', 18, 'r4b-move')" 2>&1)"; then wait; fail "4b: overdrawn move accepted: $out"; fi
wait
expect "4b quantity" "$(qty "$item" "$loc")" "14"
invariant 4b
echo "PASS 4b: approval then move (move refused; never negative)"

# 5a. A second administrator is activated while the only administrator approves their own
#     count exceptionally: the approval waits for the membership change and is refused.
read -r item loc <<<"$(shelf "$soloOrg" R5A 20)"
line="$(count_held "$solo" "$soloOrg" "$loc" 14 r5a-count)"
psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c "BEGIN" \
  -c "UPDATE public.organization_memberships SET active = true WHERE organization_id = '$soloOrg' AND user_id = '$second'" \
  -c "SELECT pg_sleep(2)" -c "COMMIT" >/dev/null &
sleep 0.7; start=$(date +%s)
if out="$(as "$solo" "$(decide "$soloOrg" "$line" approve r5a-ok "'Only administrator here today'" true)" 2>&1)"; then wait; fail "5a: exception accepted beside a second admin: $out"; fi
wait; w=$(waited_since "$start")
[ "$w" -ge 1 ] || fail "5a: exceptional approval did not wait for the membership change"
echo "$out" | grep -q "only when you are the organization's only administrator" || fail "5a: unexpected refusal: $out"
expect "5a quantity" "$(qty "$item" "$loc")" "20"
sql "UPDATE public.organization_memberships SET active = false WHERE organization_id = '$soloOrg' AND user_id = '$second'" >/dev/null
invariant 5a
echo "PASS 5a: role change then exceptional approval (approval waited ${w}s, refused)"

# 5b. The exceptional approval is in flight: the activation waits until it commits.
read -r item loc <<<"$(shelf "$soloOrg" R5B 20)"
line="$(count_held "$solo" "$soloOrg" "$loc" 14 r5b-count)"
as "$solo" -c "BEGIN" -c "$(decide "$soloOrg" "$line" approve r5b-ok "'Only administrator here today'" true)" "SELECT pg_sleep(2); COMMIT" >/dev/null &
sleep 0.7; start=$(date +%s)
sql "UPDATE public.organization_memberships SET active = true WHERE organization_id = '$soloOrg' AND user_id = '$second'" >/dev/null
wait; w=$(waited_since "$start")
[ "$w" -ge 1 ] || fail "5b: membership change did not wait for the exceptional approval"
expect "5b quantity" "$(qty "$item" "$loc")" "14"
expect "5b exceptional" "$(sql "SELECT exceptional_self_approval FROM public.inventory_count_line_decisions WHERE count_line_id = '$line'")" "t"
invariant 5b
echo "PASS 5b: exceptional approval then role change (change waited ${w}s)"

# 6. Two counters submit held counts from the same page: the second is stale.
read -r item loc <<<"$(shelf "$org" R6 20)"
p1="$(lines "$staff" "$org" "$loc" 14)"; p2="$(lines "$staff2" "$org" "$loc" 13)"
as "$staff" -c "BEGIN" -c "$(submit "$org" "$loc" "$p1" r6-a)" "SELECT pg_sleep(2); COMMIT" >/dev/null &
sleep 0.7
if out="$(as "$staff2" "$(submit "$org" "$loc" "$p2" r6-b)" 2>&1)"; then wait; fail "6: second held count accepted: $out"; fi
wait
echo "$out" | grep -q "Inventory changed while you were counting" || fail "6: unexpected refusal: $out"
expect "6 pending" "$(sql "SELECT count(*) FROM public.inventory_count_line_evaluations e WHERE e.inventory_location_id = '$loc' AND e.outcome = 'held'")" "1"
invariant 6
echo "PASS 6: concurrent held counts (second refused as stale; one pending line)"

# 7. Cumulative: the third small loss is evaluated after the second commits, never beside it.
read -r item loc <<<"$(shelf "$org" R7 20)"
as "$staff" "$(submit "$org" "$loc" "$(lines "$staff" "$org" "$loc" 19)" r7-1)" >/dev/null
p="$(lines "$staff" "$org" "$loc" 18)"
as "$staff" -c "BEGIN" -c "$(submit "$org" "$loc" "$p" r7-2)" "SELECT pg_sleep(2); COMMIT" >/dev/null &
sleep 0.7
p3="$(lines "$staff2" "$org" "$loc" 17)"   # read before the second commits: stale
if as "$staff2" "$(submit "$org" "$loc" "$p3" r7-3)" >/dev/null 2>&1; then wait; fail "7: count beside an in-flight count accepted"; fi
wait
p3="$(lines "$staff2" "$org" "$loc" 17)"
as "$staff2" "$(submit "$org" "$loc" "$p3" r7-4)" >/dev/null
expect "7 third loss held" "$(sql "SELECT outcome || ':' || array_to_string(rule_codes, ',') FROM public.inventory_count_line_evaluations e JOIN public.inventory_count_sessions s ON s.id = e.count_session_id WHERE s.idempotency_key = 'r7-4'")" "held:CL"
expect "7 quantity" "$(qty "$item" "$loc")" "18"
invariant 7
echo "PASS 7: cumulative losses evaluated in commit order (third held CL)"

# 8. A batch approval and a single-line rejection of a line in it, concurrently: all or nothing.
read -r item1 loc1 <<<"$(shelf "$org" R8A 20)"; read -r item2 loc2 <<<"$(shelf "$org" R8B 20)"
line1="$(count_held "$staff" "$org" "$loc1" 14 r8-count1)"; line2="$(count_held "$staff" "$org" "$loc2" 14 r8-count2)"
as "$owner" -c "BEGIN" -c "$(decide "$org" "$line2" reject r8-reject)" "SELECT pg_sleep(2); COMMIT" >/dev/null &
sleep 0.7
if out="$(as "$admin" "SELECT public.decide_inventory_count_lines('$org', ARRAY['$line1', '$line2']::uuid[], 'approve', NULL, false, 'r8-batch')" 2>&1)"; then
  wait; fail "8: batch with a rejected line accepted: $out"; fi
wait
echo "$out" | grep -q "already rejected" || fail "8: unexpected refusal: $out"
expect "8 line1 untouched" "$(qty "$item1" "$loc1"):$(decisions "$line1")" "20:"
expect "8 line2 rejected" "$(decisions "$line2")" "rejected"
invariant 8
echo "PASS 8: batch approval races a rejection (whole batch refused; nothing applied)"

# 9. A rejection and a new count of the same item at the same place, concurrently. Either order
#    is serialized on the item lock and gives a deterministic result; a rejection never
#    restarts the cumulative loss count, so the new small loss is held either way.
two_losses() {  # <code>: prints "<item> <location> <held third-loss line>"
  local item loc
  read -r item loc <<<"$(shelf "$org" "$1" 20)"
  as "$staff" "$(submit "$org" "$loc" "$(lines "$staff" "$org" "$loc" 19)" "$1-1")" >/dev/null
  as "$staff" "$(submit "$org" "$loc" "$(lines "$staff" "$org" "$loc" 18)" "$1-2")" >/dev/null
  echo "$item $loc $(count_held "$staff" "$org" "$loc" 17 "$1-3")"
}
new_line() { sql "SELECT outcome || ':' || array_to_string(rule_codes, ',') || ':' || trim_scale(prior_loss) FROM public.inventory_count_line_evaluations e
  JOIN public.inventory_count_sessions s ON s.id = e.count_session_id WHERE s.idempotency_key = '$1'"; }

# 9a. Rejection in flight; the new count waits for it, then is held on the same earlier losses.
read -r item loc line <<<"$(two_losses R9A)"
p="$(lines "$staff2" "$org" "$loc" 17)"
as "$admin" -c "BEGIN" -c "$(decide "$org" "$line" reject r9a-reject "'Count it again'")" "SELECT pg_sleep(2); COMMIT" >/dev/null &
sleep 0.7; start=$(date +%s)
out="$(as "$staff2" "$(submit "$org" "$loc" "$p" r9a-new)" 2>&1)" || { wait; fail "9a: new count refused: $out"; }
wait; w=$(waited_since "$start")
[ "$w" -ge 1 ] || fail "9a: new count did not wait for the rejection"
expect "9a decisions" "$(decisions "$line")" "rejected"
expect "9a new count" "$(new_line r9a-new)" "held:CL:2"
expect "9a quantity" "$(qty "$item" "$loc")" "18"
invariant 9a
echo "PASS 9a: rejection then new count (count waited ${w}s; held CL on prior loss 2; no reset)"

# 9b. New count in flight (it supersedes the held line); the rejection waits and is refused.
read -r item loc line <<<"$(two_losses R9B)"
p="$(lines "$staff2" "$org" "$loc" 17)"
as "$staff2" -c "BEGIN" -c "$(submit "$org" "$loc" "$p" r9b-new)" "SELECT pg_sleep(2); COMMIT" >/dev/null &
sleep 0.7; start=$(date +%s)
if out="$(as "$admin" "$(decide "$org" "$line" reject r9b-reject "'Count it again'")" 2>&1)"; then wait; fail "9b: superseded line rejected: $out"; fi
wait; w=$(waited_since "$start")
[ "$w" -ge 1 ] || fail "9b: rejection did not wait for the new count"
echo "$out" | grep -q "replaced by a later count" || fail "9b: unexpected refusal: $out"
expect "9b decisions" "$(decisions "$line")" "superseded"
expect "9b new count" "$(new_line r9b-new)" "held:CL:2"
expect "9b quantity" "$(qty "$item" "$loc")" "18"
invariant 9b
echo "PASS 9b: new count then rejection (rejection waited ${w}s, refused: superseded; new count held CL)"

echo "Phase 7G.4 race check: PASS (9 scenarios, 13 cases)"
