#!/usr/bin/env bash
# Client-TRUNCATE security release check, run as the coordinated production sequence on a
# disposable Postgres. Never reads .env files or talks to a hosted project.
#
#   1. Static: the migration and every release file pass through the SQL Editor's "Run and
#      enable RLS" rewrite unchanged; nothing follows COMMIT; the migration writes no row.
#   2. Boot, apply every migration before Phase 7G.4, seed inventory in use (7B.1 fixture).
#   3. Order guards: the security precheck and migration both refuse before 7G.4 and change
#      nothing.
#   4. Phase 7G.4 release: its precheck, migration and postcheck (the original grants).
#   5. Security release: precheck (exactly 29 tables truncatable by each client role, and a real
#      TRUNCATE as `authenticated` succeeds in a rolled-back transaction); postcheck and an
#      induced failure before COMMIT both leave everything unchanged; the migration; a second
#      run (idempotent); postcheck. Pre and post differ only in the documented lines; every data
#      row is identical.
#   6. Refusal: anon and authenticated are refused TRUNCATE on each of the 29 tables (with and
#      without CASCADE); service_role still truncates; a new table postgres creates gives
#      clients no TRUNCATE; the Phase 7G.4 postcheck now stops on its grants rows (expected).
#   7. Behaviour: a staff count that 7G.4 holds, approved by another administrator, and a
#      direct PostgREST-style write the policies refuse, both as before.
#   8. Rollback: rollback.sql restores the precheck fingerprint byte for byte; the generator,
#      run on that state, reproduces precheck.sql, postcheck.sql and rollback.sql exactly; the
#      migration then applies again and postcheck passes.
#
# Requires Docker, node, python3 and public.ecr.aws/supabase/postgres:17.6.1.167.
# Usage: supabase/tests/security_client_truncate_release_check.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
container="medspend_truncate_release_$$"
port="${MEDSPEND_TRUNCATE_RELEASE_PORT:-55997}"
work="$(mktemp -d)"
export PGPASSWORD=postgres PGHOST=127.0.0.1 PGPORT="$port" PGOPTIONS="-c client_min_messages=warning"
migration="20261210120000_security_revoke_client_truncate.sql"
g4_migration="20261208120000_phase7g4_inventory_count_review.sql"
rewrite="$root/supabase/tests/support/studio_sql_editor_rewrite.mjs"
release="$root/supabase/release/security_client_truncate"
g4_release="$root/supabase/release/phase7g4"
owner='7b1c0000-0000-4000-8000-000000000001'
admin='7b1c0000-0000-4000-8000-000000000002'
staff='7b1c0000-0000-4000-8000-000000000003'
org='7b1c0000-0000-4000-8000-000000000101'
TABLES="inventory_adjustments inventory_categories inventory_items inventory_price_history invoice_extraction_candidates
invoice_extraction_runs invoice_items invoice_line_items invoice_processing_jobs invoices locations organization_budgets
organization_invites organization_memberships organizations product_aliases product_categories products profiles
supply_request_commitment_items supply_request_commitments supply_request_items supply_request_updates supply_requests
teams vendor_identity_signatures vendor_invoices vendor_products vendors"

cleanup() { docker rm -f "$container" >/dev/null 2>&1 || true; rm -rf "$work"; }
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# 1. Static checks.
cd "$root"
for file in "supabase/migrations/$migration" "$release"/*.sql; do
  [ -z "$(node "$rewrite" "$file" --tables)" ] || fail "the SQL Editor would append RLS statements to $file"
  cmp -s "$file" <(node "$rewrite" "$file") || fail "the SQL Editor would rewrite $file"
done
for file in "supabase/migrations/$migration" "$release/rollback.sql"; do
  python3 - "$file" <<'PY' || fail "statements follow the final COMMIT in $file"
import re, sys
text = open(sys.argv[1]).read()
tail = text[text.rindex("\nCOMMIT;") + len("\nCOMMIT;"):]
sys.exit(0 if re.sub(r"--[^\n]*", "", tail).strip() == "" else 1)
PY
done
python3 - "supabase/migrations/$migration" <<'PY' || fail "the migration contains a data-changing statement"
import re, sys
sql = re.sub(r"--[^\n]*", "", open(sys.argv[1]).read())
sql = re.sub(r"(\$[a-z_]*\$)[\s\S]*?\1", "", sql)  # DO bodies are read-only assertions
statements = [s.strip() for s in sql.split(";") if s.strip()]
allowed = re.compile(r"^(BEGIN|COMMIT|DO|REVOKE TRUNCATE ON TABLE|ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE TRUNCATE ON TABLES FROM anon, authenticated$)")
bad = [s[:60] for s in statements if not allowed.match(s)]
sys.exit(1 if bad else 0)
PY
grep -qi "create[[:space:]]\+temp" "supabase/migrations/$migration" && fail "the migration creates temp tables"
echo "ok - static: SQL Editor sends every file unchanged; nothing follows COMMIT; only REVOKE TRUNCATE and read-only checks"

# 2. Boot and seed.
docker run -d --log-opt max-size=10m --log-opt max-file=1 --name "$container" -e POSTGRES_PASSWORD=postgres \
  -p "127.0.0.1:$port:5432" public.ecr.aws/supabase/postgres:17.6.1.167 >/dev/null
for _ in $(seq 1 60); do
  if psql -U supabase_admin -d postgres -Atc "select 1 from pg_roles where rolname = 'authenticator'" 2>/dev/null | grep -q 1; then break; fi
  sleep 2
done
sleep 5
psql -q -v ON_ERROR_STOP=1 -U supabase_admin -d postgres -f supabase/tests/integration/local_stack_setup.sql >/dev/null
for file in supabase/migrations/*.sql; do
  [[ "$(basename "$file")" < "$g4_migration" ]] || continue
  psql -q -v ON_ERROR_STOP=1 -U postgres -d postgres -f "$file" >/dev/null
done
psql -q -v ON_ERROR_STOP=1 -U postgres -d postgres -f supabase/tests/integration/phase7b1_workspace_fixture.sql >/dev/null

editor() { psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -At -F ' | ' -c "$(node "$rewrite" "$1")"; }
readonly_editor() { PGOPTIONS="$PGOPTIONS -c default_transaction_read_only=on" editor "$@"; }
fingerprint() { readonly_editor "$release/fingerprint.sql"; }
expect_failure() { # <label> <expected message> <command...>
  local label="$1" expected="$2"; shift 2
  if out="$("$@" 2>&1)"; then fail "$label unexpectedly succeeded"; fi
  echo "$out" | grep -qF "$expected" || fail "$label: unexpected error: $out"
  echo "ok - $label refused: $expected"
}
as_user() { # <user> <sql>: as that signed-in user (role authenticated)
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -At \
    -c "SELECT set_config('request.jwt.claim.sub', '$1', false)" -c "SET ROLE authenticated" -c "$2"
}
try_truncate() { # <role> <table> [CASCADE] -> "ok" or the error; always rolled back
  psql -X -q -U postgres -d postgres -At -c "BEGIN" -c "SET LOCAL ROLE $1" -c "TRUNCATE public.$2 ${3:-}" -c "ROLLBACK" 2>&1 \
    | grep -m1 'ERROR' | sed 's/^.*ERROR: *//' | grep . || echo ok
}

# 3. Order guards before 7G.4.
fingerprint > "$work/before_g4.txt"
expect_failure "security precheck before 7G.4" "precheck: Phase 7G.4 is not applied" readonly_editor "$release/precheck.sql"
expect_failure "security migration before 7G.4" "Phase 7G.4 is not applied; release Phase 7G.4 first" editor "supabase/migrations/$migration"
fingerprint | cmp -s - "$work/before_g4.txt" || fail "the refused security migration changed something"

# 4. Phase 7G.4 release, with the original grants.
readonly_editor "$g4_release/precheck.sql" > /dev/null || fail "Phase 7G.4 precheck"
editor "supabase/migrations/$g4_migration" > /dev/null || fail "Phase 7G.4 migration"
readonly_editor "$g4_release/postcheck.sql" > /dev/null || fail "Phase 7G.4 postcheck"
readonly_editor "$g4_release/fingerprint.sql" > "$work/g4_post.txt"
echo "ok - Phase 7G.4 precheck, migration and postcheck pass on the original grants"

# 5. Security release.
readonly_editor "$release/precheck.sql" > "$work/pre.txt"
cmp -s "$work/pre.txt" <(fingerprint) || fail "precheck output is not exactly the fingerprint"
grep -qx 'summary | client truncate tables | 29' "$work/pre.txt" || fail "expected 29 truncatable tables"
[ "$(try_truncate authenticated inventory_price_history)" = ok ] || fail "the exposure did not reproduce"
[ "$(try_truncate anon organization_memberships CASCADE)" = ok ] || fail "the exposure did not reproduce (anon)"
echo "ok - exposure reproduced: 29 tables; authenticated and anon TRUNCATE succeed (rolled back)"
expect_failure "postcheck before the migration" "postcheck: grants differ from the reviewed state" readonly_editor "$release/postcheck.sql"
python3 - "supabase/migrations/$migration" "$work/broken.sql" <<'PY'
import sys
text = open(sys.argv[1]).read()
i = text.rindex("\nCOMMIT;")
open(sys.argv[2], "w").write(text[:i] + "\nDO $x$ BEGIN RAISE EXCEPTION 'induced failure'; END $x$;" + text[i:])
PY
expect_failure "induced failure before COMMIT" "induced failure" editor "$work/broken.sql"
fingerprint | cmp -s - "$work/pre.txt" || fail "the failed migration left a change behind"
echo "ok - the failed migration rolled back completely"

[ -z "$(editor "supabase/migrations/$migration")" ] || fail "the migration returned rows"
fingerprint > "$work/after_first.txt"
[ -z "$(editor "supabase/migrations/$migration")" ] || fail "the second run returned rows"
fingerprint | cmp -s - "$work/after_first.txt" || fail "the second run changed something"
echo "ok - migration applied; a second run succeeds and changes nothing more"
readonly_editor "$release/postcheck.sql" > "$work/post.txt"
cmp -s "$work/post.txt" <(fingerprint) || fail "postcheck output is not exactly the fingerprint"
expect_failure "precheck after the migration" "already applied" readonly_editor "$release/precheck.sql"

python3 - "$work/pre.txt" "$work/post.txt" <<'PY' || fail "pre/post differ beyond the documented lines"
import sys
def rows(p):
    out = {}
    for line in open(p).read().splitlines():
        s, k, v = line.split(" | ", 2)
        out[(s, k)] = v
    return out
pre, post = rows(sys.argv[1]), rows(sys.argv[2])
assert pre.keys() == post.keys(), set(pre) ^ set(post)
changed = {k for k in pre if pre[k] != post[k]}
acl = {k for k in changed if k[0] == "acl"}
other = changed - acl - {("default acl", "postgres public r"), ("summary", "client truncate tables")}
assert len(acl) == 29, sorted(acl)
assert not other, sorted(other)
assert post[("summary", "client truncate tables")] == "0"
def strip_client_d(acl_text):
    import re
    return re.sub(r"((?:^|[{,])(?:anon|authenticated)=)([a-zA-Z*]*)", lambda m: m.group(1) + m.group(2).replace("D", ""), acl_text)
for k in acl | {("default acl", "postgres public r")}:
    assert strip_client_d(pre[k]) == post[k], (k, pre[k], post[k])
    assert pre[k] != post[k]
data = [k for k in pre if k[0] == "rows"]
assert len(data) == 67 and all(pre[k] == post[k] for k in data)
print("ok - pre/post: exactly 29 acl rows and the postgres/public default lose client TRUNCATE (D) and nothing else; all 67 data rows identical")
PY

# 6. Refusal, service role, new tables, and the 7G.4 postcheck.
for table in $TABLES; do
  for role in anon authenticated; do
    out="$(try_truncate $role $table)"; [ "$out" = "permission denied for table $table" ] || fail "$role TRUNCATE $table: $out"
    out="$(try_truncate $role $table CASCADE)"; echo "$out" | grep -q "permission denied" || fail "$role TRUNCATE $table CASCADE: $out"
  done
done
echo "ok - anon and authenticated refused TRUNCATE on all 29 tables (116 attempts, with and without CASCADE)"
[ "$(try_truncate service_role inventory_price_history)" = ok ] || fail "service_role lost TRUNCATE"
[ "$(psql -X -U postgres -d postgres -Atc "SELECT has_table_privilege('service_role', 'public.vendors', 'TRUNCATE') AND has_table_privilege('authenticated', 'public.vendors', 'SELECT') AND has_table_privilege('authenticated', 'public.vendors', 'INSERT') AND has_table_privilege('authenticated', 'public.vendors', 'UPDATE') AND has_table_privilege('authenticated', 'public.vendors', 'DELETE') AND has_table_privilege('anon', 'public.vendors', 'SELECT')")" = t ] \
  || fail "service_role or a client SELECT/INSERT/UPDATE/DELETE grant changed"
new="$(psql -X -U postgres -d postgres -At -c "BEGIN" -c "CREATE TABLE public.zz_new_table_probe (id int)" \
  -c "SELECT has_table_privilege('anon', 'public.zz_new_table_probe', 'TRUNCATE') || ',' || has_table_privilege('authenticated', 'public.zz_new_table_probe', 'TRUNCATE') || ',' || (has_table_privilege('authenticated', 'public.zz_new_table_probe', 'SELECT') AND has_table_privilege('authenticated', 'public.zz_new_table_probe', 'INSERT') AND has_table_privilege('authenticated', 'public.zz_new_table_probe', 'UPDATE') AND has_table_privilege('authenticated', 'public.zz_new_table_probe', 'DELETE')) || ',' || has_table_privilege('service_role', 'public.zz_new_table_probe', 'TRUNCATE')" -c "ROLLBACK" | grep ',')"
[ "$new" = "false,false,true,true" ] || fail "default privileges for a new postgres table: $new"
echo "ok - service_role still truncates; a new postgres table gives clients every privilege but TRUNCATE"
expect_failure "Phase 7G.4 postcheck after the security release (documented)" "differs from the reviewed state" readonly_editor "$g4_release/postcheck.sql"
readonly_editor "$g4_release/fingerprint.sql" > "$work/g4_after.txt"
python3 - "$work/g4_post.txt" "$work/g4_after.txt" <<'PY2' || fail "the 7G.4 fingerprint changed beyond client TRUNCATE in its grants rows"
import sys
a = open(sys.argv[1]).read().splitlines(); b = open(sys.argv[2]).read().splitlines()
assert len(a) == len(b)
changed = [(x, y) for x, y in zip(a, b) if x != y]
def drop_client_truncate(line):
    head, value = line.rsplit(" | ", 1)
    return head + " | " + ";".join(
        ",".join(p for p in seg.split(",") if p != "TRUNCATE") if seg.startswith(("anon=", "authenticated=")) else seg
        for seg in value.split(";"))
assert changed and all(x.startswith("grants | ") and drop_client_truncate(x) == y for x, y in changed), changed
assert all(l.endswith(" | 0") for l in b if l.startswith("integrity | ")), [l for l in b if l.startswith("integrity | ")]
print(f"ok - the 7G.4 fingerprint differs only in {len(changed)} grants rows (anon/authenticated lose TRUNCATE); every integrity row 0")
PY2

# 7. Behaviour after the release.
# A small shelf to count (Bulk Cabinet exceeds one count's 1000 items): the owner moves 8 of
# two items there, an ordinary move, after the release.
location_id() { psql -X -U postgres -d postgres -Atc "SELECT id FROM public.inventory_locations WHERE organization_id = '$org' AND name = '$1'"; }
bulk="$(location_id 'Empty Shelf 002')"
cabinet="$(location_id 'Bulk Cabinet')"
for item in $(psql -X -U postgres -d postgres -Atc "SELECT inventory_item_id FROM public.inventory_location_balances
    WHERE inventory_location_id = '$cabinet' AND quantity >= 8 ORDER BY inventory_item_id LIMIT 2"); do
  as_user "$owner" "SELECT public.move_inventory_stock('$org', '$item', '$cabinet', '$bulk', 8, 'truncate-release-move-$item')" >/dev/null \
    || fail "an owner move failed after the release"
done
lines="$(as_user "$staff" "
  WITH page AS (SELECT public.get_inventory_count_location('$org', '$bulk') AS p),
  items AS (SELECT i, row_number() OVER (ORDER BY (i->>'quantity')::numeric DESC, i->>'inventoryItemId') AS n
            FROM page, jsonb_array_elements(page.p->'items') i)
  SELECT jsonb_agg(jsonb_build_object('inventoryItemId', i->>'inventoryItemId', 'observedVersion', (i->>'version')::bigint,
    'countedQuantity', CASE WHEN n = 1 THEN (i->>'quantity')::numeric - 5 ELSE (i->>'quantity')::numeric END)) FROM items" | tail -1)"
held="$(as_user "$staff" "SELECT public.submit_inventory_count('$org', '$bulk', '$lines'::jsonb, 'truncate-release-held', '{}'::jsonb)" | tail -1)"
echo "$held" | python3 -c 'import json,sys; r=json.load(sys.stdin); assert r["heldCount"]==1, r' || fail "count was not held: $held"
line="$(psql -X -U postgres -d postgres -Atc "SELECT count_line_id FROM public.inventory_count_line_evaluations WHERE outcome = 'held'")"
as_user "$admin" "SELECT public.decide_inventory_count_lines('$org', ARRAY['$line']::uuid[], 'approve', NULL, false, 'truncate-release-approve')" >/dev/null \
  || fail "the administrator could not approve"
readonly_editor "$release/postcheck.sql" >/dev/null || fail "security postcheck after real use"
[ "$(psql -X -U postgres -d postgres -Atc "SELECT count(*) FROM public.inventory_location_balances WHERE quantity < 0")" = 0 ] || fail "negative balance"
item="$(psql -X -U postgres -d postgres -Atc "SELECT id FROM public.inventory_items WHERE organization_id = '$org' ORDER BY id LIMIT 1")"
expect_failure "owner direct quantity write (as PostgREST would send it)" "can only change through an inventory location mutation" \
  as_user "$owner" "UPDATE public.inventory_items SET quantity = quantity + 1 WHERE id = '$item'"
[ "$(as_user "$staff" "WITH d AS (DELETE FROM public.inventory_adjustments RETURNING 1) SELECT count(*) FROM d" | tail -1)" = 0 ] \
  || fail "a staff DELETE on the ledger removed rows"
echo "ok - owner moves, staff count held and approved by another administrator; owner direct quantity write refused; ledger DELETE through RLS removes nothing"

# 8. Rollback and reproducibility.
editor "$release/rollback.sql" >/dev/null || fail "rollback.sql"
editor "$release/rollback.sql" >/dev/null || fail "rollback.sql second run"
readonly_editor "$release/precheck.sql" > "$work/pre_again.txt" || fail "precheck after rollback"
diff <(grep -v '^rows | ' "$work/pre.txt") <(grep -v '^rows | ' "$work/pre_again.txt") >/dev/null \
  || fail "rollback did not restore the precheck structure: $(diff <(grep -v '^rows | ' "$work/pre.txt") <(grep -v '^rows | ' "$work/pre_again.txt"))"
echo "ok - rollback.sql (twice) restores every privilege, policy and default exactly; precheck passes again"
mkdir "$work/gen"
bash "$root/supabase/tests/support/security_client_truncate_release_generate.sh" "$port" "$work/gen" >/dev/null
for f in precheck.sql postcheck.sql rollback.sql; do
  cmp -s "$work/gen/$f" "$release/$f" || fail "regenerated $f differs from the committed file"
done
echo "ok - the generator reproduces precheck.sql, postcheck.sql and rollback.sql byte for byte (and re-applied the migration)"
readonly_editor "$release/postcheck.sql" > "$work/post_again.txt" || fail "postcheck after re-application"
diff <(grep -v '^rows | ' "$work/post.txt") <(grep -v '^rows | ' "$work/post_again.txt") >/dev/null || fail "re-application differs from the first"
echo "security_client_truncate_release_check: all checks passed"
