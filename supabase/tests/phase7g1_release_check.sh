#!/usr/bin/env bash
# Phase 7G.1 release check on a disposable Postgres. Never reads .env files or talks to a
# hosted project.
#
#   1. The migration and every release file are sent the way the Supabase SQL Editor sends them
#      (support/studio_sql_editor_rewrite.mjs, then ONE simple query). The rewrite must change
#      nothing; no temp tables; nothing may follow COMMIT.
#   2. Every migration before 7G.1, then inventory in use: the 7B.1 fixture (1100 items, 200+
#      locations, moves) and support/phase7g1_release_seed.sql (labels, v1 counts applied, held
#      and approved, rules with and without a balance row, archived items with and without stock).
#   3. precheck; postcheck and rollback refused before the migration; an induced failure just
#      before COMMIT leaves nothing behind; the migration; postcheck; a second application and a
#      repeat precheck refused. Existing data is unchanged; assignments equal the old count pages.
#   4. rollback.sql restores a byte-identical precheck; the migration applies again.
#   5. The deployed (7G.4) application's calls work on the migrated database.
#   6. A v1 held line is still decided; Staff set up a cabinet and put stock away; every
#      integrity row stays 0, the postcheck passes, and the rollback then refuses.
#
# Usage: supabase/tests/phase7g1_release_check.sh
#   MEDSPEND_7G1_RELEASE_BASE=<db> with PGHOST/PGPORT set: clone that database (migrated up to,
#   not including, 7G.1) on a local disposable server instead of booting a container.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$root"
work="$(mktemp -d)"; container=""; db=rel7g1
export PGPASSWORD="${PGPASSWORD:-postgres}" PGOPTIONS="-c client_min_messages=warning"
migration="supabase/migrations/20261214120000_phase7g1_staff_locations.sql"
release="supabase/release/phase7g1"; rewrite="supabase/tests/support/studio_sql_editor_rewrite.mjs"
org='7b1c0000-0000-4000-8000-000000000101'; owner='7b1c0000-0000-4000-8000-000000000001'
admin='7b1c0000-0000-4000-8000-000000000002'; staff='7b1c0000-0000-4000-8000-000000000003'
super() { psql -X -q -v ON_ERROR_STOP=1 -U supabase_admin -d template1 "$@" >/dev/null; }
cleanup() {
  if [ -n "$container" ]; then docker rm -f "$container" >/dev/null 2>&1 || true
  else super -c "DROP DATABASE IF EXISTS $db WITH (FORCE)" 2>/dev/null || true; fi
  rm -rf "$work"
}
fail() { echo "FAIL: $*" >&2; exit 1; }

for file in "$migration" "$release"/*.sql; do
  [ -z "$(node "$rewrite" "$file" --tables)" ] || fail "the SQL Editor would append RLS statements to $file"
  cmp -s "$file" <(node "$rewrite" "$file") || fail "the SQL Editor would rewrite $file"
done
! grep -qi "create[[:space:]]\+temp" "$migration" || fail "the migration creates temp tables"
for file in "$migration" "$release/rollback.sql"; do
  python3 -I - "$file" <<'PY' || fail "statements follow the final COMMIT in $file"
import re, sys
text = open(sys.argv[1]).read()
sys.exit(0 if re.sub(r"--[^\n]*", "", text[text.rindex("\nCOMMIT;") + 8:]).strip() == "" else 1)
PY
done
echo "ok - the SQL Editor sends the migration and release files unchanged; nothing follows COMMIT"

if [ -n "${MEDSPEND_7G1_RELEASE_BASE:-}" ]; then
  case "${PGHOST:?set PGHOST}" in 127.0.0.1|localhost) ;; *) fail "refusing a non-local database";; esac
  [ "${PGPORT:?set PGPORT}" != "54322" ] || fail "port 54322 belongs to another project"
  trap cleanup EXIT
  super -c "DROP DATABASE IF EXISTS $db WITH (FORCE)" -c "CREATE DATABASE $db TEMPLATE $MEDSPEND_7G1_RELEASE_BASE OWNER postgres"
else
  db=postgres; container="medspend_7g1_release_$$"; export PGHOST=127.0.0.1 PGPORT="${MEDSPEND_7G1_RELEASE_PORT:-55994}"; trap cleanup EXIT
  docker run -d --name "$container" -e POSTGRES_PASSWORD=postgres -p "127.0.0.1:$PGPORT:5432" public.ecr.aws/supabase/postgres:17.6.1.167 >/dev/null
  ok=0; for _ in $(seq 1 90); do
    if psql -X -At -U supabase_admin -d postgres -c "select 1" >/dev/null 2>&1; then ok=$((ok+1)); [ "$ok" -ge 4 ] && break; else ok=0; fi; sleep 1
  done
  psql -X -q -v ON_ERROR_STOP=1 -U supabase_admin -d postgres -f supabase/tests/integration/local_stack_setup.sql >/dev/null
  for file in supabase/migrations/*.sql; do
    [[ "$file" < "$migration" ]] || continue
    psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -f "$file" >/dev/null
  done
fi
run() { psql -X -q -v ON_ERROR_STOP=1 -U postgres -d "$db" -At "$@"; }
run -f supabase/tests/integration/phase7b1_workspace_fixture.sql -f supabase/tests/support/phase7g1_release_seed.sql >/dev/null

editor() { run -F ' | ' -c "$(node "$rewrite" "$1")"; }
readonly_editor() { PGOPTIONS="$PGOPTIONS -c default_transaction_read_only=on" editor "$@"; }
fingerprint() { readonly_editor "$release/fingerprint.sql"; }
as_user() { run -c "SELECT set_config('request.jwt.claim.sub', '$1', false)" -c "SET ROLE authenticated" -c "$2" | tail -n +2; }
loc() { run -c "SELECT id FROM public.inventory_locations WHERE organization_id = '$org' AND name = '$1'"; }
expect_failure() {
  local label="$1" expected="$2" out; shift 2
  if out="$("$@" 2>&1)"; then fail "$label unexpectedly succeeded"; fi
  grep -qF "$expected" <<<"$out" || fail "$label: unexpected error: $out"
  echo "ok - $label refused: $expected"
}
apply() { local out; out="$(editor "$migration" 2>&1)" || fail "the migration failed: $out"; [ -z "$out" ] || fail "the migration printed output: $out"; }
# What every storage location's count page listed under the 7A.2 rule, and what it lists now.
old_pages="SELECT b.inventory_location_id, b.inventory_item_id FROM public.inventory_location_balances b JOIN public.inventory_locations l ON l.id = b.inventory_location_id
  JOIN public.inventory_items i ON i.id = b.inventory_item_id WHERE l.kind = 'storage' AND (i.active OR b.quantity > 0) ORDER BY 1, 2"
new_pages="SELECT l.id, c.inventory_item_id FROM public.inventory_locations l CROSS JOIN LATERAL public.inventory_countable_balances(l.organization_id, l.id) c WHERE l.kind = 'storage' ORDER BY 1, 2"

run -c "$old_pages" > "$work/pages_pre"
# A label printed before 7G.1, scanned before and after.
token="$(as_user "$owner" "SELECT public.issue_inventory_location_label('$org', '$(loc 'Side Cart')')->>'token'")"
scan() { as_user "$staff" "SELECT r->>'status', r->>'locationId' FROM public.resolve_inventory_count_label('$token') r"; }
[ "$(scan)" = "available|$(loc 'Side Cart')" ] || fail "the label does not resolve before the migration: $(scan)"
readonly_editor "$release/precheck.sql" > "$work/pre.txt"
cmp -s "$work/pre.txt" <(fingerprint) || fail "precheck output is not exactly the fingerprint"
echo "ok - precheck passed on inventory in use ($(wc -l < "$work/pre.txt" | tr -d ' ') rows)"
expect_failure "postcheck before the migration" "postcheck: differs from the reviewed state" readonly_editor "$release/postcheck.sql"
expect_failure "rollback before the migration" "rollback: Phase 7G.1 is not applied" editor "$release/rollback.sql"
python3 -I - "$migration" "$work/broken.sql" <<'PY'
import sys
text = open(sys.argv[1]).read()
assert text.count("\nCOMMIT;\n") == 1
open(sys.argv[2], "w").write(text.replace("\nCOMMIT;\n", "\nDO $x$ BEGIN RAISE EXCEPTION 'induced failure before COMMIT'; END $x$;\nCOMMIT;\n"))
PY
expect_failure "induced failure before COMMIT" "induced failure before COMMIT" editor "$work/broken.sql"
cmp -s "$work/pre.txt" <(fingerprint) || fail "the failed migration left changes behind"
echo "ok - the induced failure rolled back completely"

started=$(perl -MTime::HiRes=time -e 'printf "%d", time*1000'); apply
echo "ok - migration returned success with no output ($(( $(perl -MTime::HiRes=time -e 'printf "%d", time*1000') - started )) ms)"
readonly_editor "$release/postcheck.sql" > "$work/post.txt"
cmp -s "$work/post.txt" <(fingerprint) || fail "postcheck output is not exactly the fingerprint"
echo "ok - postcheck passed"
expect_failure "second application" "Phase 7G.1 preflight: already applied" editor "$migration"
expect_failure "precheck after the migration" "precheck: Phase 7G.1 objects already exist" readonly_editor "$release/precheck.sql"

run -c "$new_pages" > "$work/pages_post"
added="$(comm -13 <(sort "$work/pages_pre") <(sort "$work/pages_post"))"; gone="$(comm -23 <(sort "$work/pages_pre") <(sort "$work/pages_post"))"
[ -z "$gone" ] && [ "$(wc -l <<<"$added" | tr -d ' ')" = 2 ] || fail "count pages changed: gone [$gone] added [$added]"
[ "$(scan)" = "available|$(loc 'Side Cart')" ] || fail "a printed label resolves differently: $(scan)"
changed_rows="$(diff <(grep '^rows |' "$work/pre.txt") <(grep '^rows |' "$work/post.txt") | grep '^>' | cut -d'|' -f2 | sort | tr -d '\n' || true)"
[ "$changed_rows" = " inventory_count_relocations hash  inventory_item_requests hash  inventory_location_balances hash  inventory_location_events hash  inventory_location_items hash " ] || fail "unexpected data changes: $changed_rows"
grep -q '^setup | assignments by source | backfill=[0-9]* rule=2$' "$work/post.txt" || fail "backfill: $(grep '^setup' "$work/post.txt")"
echo "ok - count pages identical ($(wc -l < "$work/pages_pre" | tr -d ' ') lines) plus the 2 products that had only a rule; the printed label opens the same location; no other row changed"

out="$(editor "$release/rollback.sql" 2>&1)" || fail "rollback failed: $out"
readonly_editor "$release/precheck.sql" > "$work/pre2.txt" || fail "precheck failed after rollback"
cmp -s "$work/pre.txt" "$work/pre2.txt" || { diff "$work/pre.txt" "$work/pre2.txt" | head >&2; fail "rollback did not restore the fingerprint"; }
apply
# The two zero balance rows and the assignments are new rows each time (ids, times); all else is equal.
again='^rows \| inventory_location_(items|balances) hash'
diff <(grep -vE "$again" "$work/post.txt") <(readonly_editor "$release/postcheck.sql" | grep -vE "$again") >/dev/null || fail "postcheck after re-applying differs"
echo "ok - rollback restored a byte-identical precheck; the migration applied again"

# The deployed application, on the migrated database: its signatures, its answers.
shelf="$(loc 'Empty Shelf 001')"; bulk="$(loc 'Bulk Cabinet')"; un="$(loc 'Unassigned')"
count_lines() { # <location> <difference on the last line>
  as_user "$staff" "SELECT jsonb_agg(jsonb_build_object('inventoryItemId', i->>'inventoryItemId', 'observedVersion', (i->>'version')::bigint,
    'countedQuantity', (i->>'quantity')::numeric + CASE WHEN n = 1 THEN $2 ELSE 0 END)) FROM (SELECT i, row_number() OVER (ORDER BY (i->>'quantity')::numeric DESC, i->>'inventoryItemId') n
    FROM jsonb_array_elements(public.get_inventory_count_location('$org', '$1')->'items') i) x"
}
old="$(as_user "$owner" "SELECT public.create_inventory_location('$org', 'Old App Shelf', 'from the old app')")"
[[ "$old" =~ ^[0-9a-f-]{36}$ ]] || fail "three-argument create no longer returns the id: $old"
item="$(run -c "SELECT inventory_item_id FROM public.inventory_location_balances WHERE inventory_location_id = '$bulk' AND quantity = 10 ORDER BY 1 LIMIT 1")"
as_user "$owner" "SELECT public.move_inventory_stock('$org', '$item', '$bulk', '$old', 10, 'old-move', 'manual')" >/dev/null
as_user "$owner" "SELECT public.update_inventory_location('$org', '$old', 'Old App Shelf 2', NULL)" >/dev/null
as_user "$owner" "SELECT public.issue_inventory_location_label('$org', '$old')" >/dev/null
grep -q '"ruleVersion": "count-review-v2"' <<<"$(as_user "$staff" "SELECT public.preview_inventory_count('$org', '$old', '$(count_lines "$old" -1)'::jsonb)")" || fail "preview"
grep -q '"changedCount": 1' <<<"$(as_user "$staff" "SELECT public.submit_inventory_count('$org', '$old', '$(count_lines "$old" -1)'::jsonb, 'old-c4')")" || fail "four-argument count"
grep -q '"heldCount": 1' <<<"$(as_user "$staff" "SELECT public.submit_inventory_count('$org', '$old', '$(count_lines "$old" -5)'::jsonb, 'old-c5', '{}'::jsonb)")" || fail "five-argument count"
expect_failure "old-app archive of a shelf with stock" "Move all stock out of Old App Shelf 2 before archiving it" as_user "$owner" "SELECT public.set_inventory_location_active('$org', '$old', false)"
# Its counts carry no marker for stock leaving Unassigned. A gain after a put-away to this shelf
# is saved; one after stock went elsewhere is refused, because that stock may be what was counted.
late="$(run -c "SELECT id FROM public.inventory_items WHERE name = 'Old App Item'" )"
[ -n "$late" ] || late="$(run -c "INSERT INTO public.inventory_items (organization_id, name, unit, quantity, active) VALUES ('$org', 'Old App Item', 'each', 8, true) RETURNING id")"
gain="$(as_user "$owner" "SELECT public.create_inventory_location('$org', 'Old App Gain', NULL)")"
as_user "$owner" "SELECT public.move_inventory_stock('$org', '$late', '$un', '$gain', 5, 'old-gain', 'manual')" >/dev/null
grep -q '"changedCount": 0' <<<"$(as_user "$staff" "SELECT public.submit_inventory_count('$org', '$gain', '$(count_lines "$gain" 0)'::jsonb, 'old-g0')")" || fail "old-app unchanged count"
as_user "$owner" "SELECT public.move_inventory_stock('$org', '$late', '$gain', '$un', 1, 'old-back', 'manual')" >/dev/null
as_user "$owner" "SELECT public.move_inventory_stock('$org', '$late', '$un', '$gain', 1, 'old-gain2', 'manual')" >/dev/null
grep -q '"heldCount": 1' <<<"$(as_user "$staff" "SELECT public.submit_inventory_count('$org', '$gain', '$(count_lines "$gain" 3)'::jsonb, 'old-g1', '{}'::jsonb)")" || fail "old-app gain after a put-away here"
as_user "$owner" "SELECT public.move_inventory_stock('$org', '$late', '$un', '$bulk', 3, 'old-away', 'manual')" >/dev/null
expect_failure "old-app gain after stock went elsewhere" "Refresh the page to update SportSpend, then count again. Nothing was saved." as_user "$staff" "SELECT public.submit_inventory_count('$org', '$gain', '$(count_lines "$gain" 3)'::jsonb, 'old-g2', '{}'::jsonb)"
grep -q '"changedCount": 1' <<<"$(as_user "$staff" "SELECT public.submit_inventory_count('$org', '$gain', '$(count_lines "$gain" -1)'::jsonb, 'old-g3', '{}'::jsonb)")" || fail "old-app loss after stock went elsewhere"
echo "ok - the deployed application's create, move, rename, label, preview and count calls work"

# A line held under count-review-v1 before the migration is still decided.
line="$(run -c "SELECT e.count_line_id FROM public.inventory_count_line_evaluations e WHERE e.outcome = 'held' AND e.rule_version = 'count-review-v1' AND e.delta < 0
  AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions d WHERE d.evaluation_id = e.id)")"
as_user "$admin" "SELECT public.decide_inventory_count_lines('$org', ARRAY['$line']::uuid[], 'approve', NULL, false, 'v1-after')" >/dev/null || fail "a v1 held line could not be approved"
# So is a v1 gain, unless its stock left Unassigned after the count.
v1_line() { run -c "SELECT l.id FROM public.inventory_count_lines l JOIN public.inventory_items i ON i.id = l.inventory_item_id WHERE i.name = 'V1 Late $1'"; }
v1_total() { run -c "SELECT trim_scale(quantity) FROM public.inventory_items WHERE name = 'V1 Late $1'"; }
v1_approve() { as_user "$admin" "SELECT public.decide_inventory_count_lines('$org', ARRAY['$(v1_line "$1")']::uuid[], 'approve', NULL, false, 'v1-late-$1')"; }
v1_approve 1 >/dev/null || fail "a v1 gain with nothing in Unassigned could not be approved"
expect_failure "v1 gain, then put away on another shelf" "Recount V1 Shelf and V1 Kit; the new count replaces this one" v1_approve 2
expect_failure "v1 gain, then Unassigned corrected" "Recount V1 Shelf; the new count replaces this one" v1_approve 3
[ "$(v1_total 1)/$(v1_total 2)/$(v1_total 3)" = "8/8/5" ] || fail "v1 gains: totals $(v1_total 1)/$(v1_total 2)/$(v1_total 3)"
# Counted by the deployed application: 10 more on one shelf, 10 fewer on another (15 exist). Its
# plain approval of the gain is refused in words it can show; the new one settles both.
swap="$(run -c "INSERT INTO public.inventory_items (organization_id, name, unit, quantity, active) VALUES ('$org', 'Swap Item', 'each', 15, true) RETURNING id")"
sa="$(as_user "$owner" "SELECT public.create_inventory_location('$org', 'Swap A', NULL)")"; sb="$(as_user "$owner" "SELECT public.create_inventory_location('$org', 'Swap B', NULL)")"
as_user "$owner" "SELECT public.move_inventory_stock('$org', '$swap', '$un', '$sb', 10, 'swap-b', 'manual')" >/dev/null
as_user "$owner" "SELECT public.move_inventory_stock('$org', '$swap', '$un', '$sa', 5, 'swap-a', 'manual')" >/dev/null
as_user "$staff" "SELECT public.submit_inventory_count('$org', '$sa', '$(count_lines "$sa" 10)'::jsonb, 'swap-ca', '{}'::jsonb)" >/dev/null
as_user "$staff" "SELECT public.submit_inventory_count('$org', '$sb', '$(count_lines "$sb" -10)'::jsonb, 'swap-cb', '{}'::jsonb)" >/dev/null
swap_line() { run -c "SELECT id FROM public.inventory_count_lines WHERE inventory_item_id = '$swap' AND inventory_location_id = '$1'"; }
swap_total() { run -c "SELECT trim_scale(quantity) FROM public.inventory_items WHERE id = '$swap'"; }
decide_swap() { as_user "$admin" "SELECT public.decide_inventory_count_lines('$org', ARRAY['$1']::uuid[], '$2', 'Old app', false, 'swap-$2')"; }
expect_failure "old-app approval of a gain while another shelf is short" "Swap Item was counted short at Swap B, and that is not settled" decide_swap "$(swap_line "$sa")" approve
[ "$(swap_total)" = 15 ] || fail "swap total $(swap_total)"
as_user "$admin" "SELECT public.reconcile_inventory_count_lines('$org', ARRAY['$(swap_line "$sa")']::uuid[], ARRAY['$(swap_line "$sb")']::uuid[], NULL, false, 'swap',
  (SELECT jsonb_object_agg(q->>'countLineId', (q->>'currentVersion')::bigint) FROM jsonb_array_elements(public.list_inventory_count_review_queue('$org', NULL, 200, NULL, NULL)->'rows') q))" >/dev/null || fail "settling both shelves"
[ "$(swap_total)" = 15 ] || fail "swap total after settling $(swap_total)"
echo "ok - gain and loss at two shelves: refused one-sided, settled together, total unchanged"
# Staff: a cabinet inside a room, an item at zero, stock put away, a request.
room="$(as_user "$staff" "SELECT public.create_inventory_location('$org', 'First Team ATR', NULL, NULL, 'room', 'n1')->>'locationId'")"
cab="$(as_user "$staff" "SELECT public.create_inventory_location('$org', 'Cabinet A', NULL, '$room', 'cabinet', 'n2')->>'locationId'")"
spare="$(run -c "SELECT inventory_item_id FROM public.inventory_location_balances WHERE inventory_location_id = '$un' AND quantity >= 5 ORDER BY 1 LIMIT 1")"
as_user "$staff" "SELECT public.assign_inventory_location_items('$org', '$cab', ARRAY['$spare']::uuid[])" >/dev/null
as_user "$staff" "SELECT public.put_away_inventory_stock('$org', '$spare', '$cab', 3, 'n3')" >/dev/null
as_user "$staff" "SELECT public.request_inventory_item('$org', '$cab', 'Leukotape P', NULL, 'n4')" >/dev/null
grep -q '"heldCount": 1' <<<"$(as_user "$staff" "SELECT public.submit_inventory_count('$org', '$cab', '$(count_lines "$cab" 1)'::jsonb, 'n5', '{}'::jsonb)")" || fail "a gain over Unassigned stock was not held"
readonly_editor "$release/postcheck.sql" > "$work/used.txt" || fail "postcheck failed after use"
! grep '^integrity | ' "$work/used.txt" | grep -v ' | 0$' || fail "an integrity row is not 0"
echo "ok - v1 held line approved; Staff set up a cabinet, put stock away and asked for an item; postcheck passes, integrity 0"
expect_failure "rollback after use" "rollback: 7G.1 has been used" editor "$release/rollback.sql"
readonly_editor "$release/postcheck.sql" | cmp -s - "$work/used.txt" || fail "the refused rollback changed something"
echo "Phase 7G.1 release check: PASS"
