#!/usr/bin/env bash
# Phase 7G.4 release check on a disposable Postgres. Never reads .env files or talks to a
# hosted project.
#
#   1. Every release file and the migration are sent the way the Supabase SQL Editor sends
#      them: rewritten by the Editor's "Run and enable RLS" logic
#      (support/studio_sql_editor_rewrite.mjs), then as ONE simple query. The rewrite must flag
#      nothing and change nothing; no temp tables; nothing may follow COMMIT.
#   2. Boot a fresh container, apply every migration before 7G.4 (main 1e3c59f), and seed
#      inventory in use (the 7B.1 fixture: 1100 items, locations, moves), QR labels and a
#      physical count submitted by staff before 7G.4.
#   3. precheck; postcheck and rollback refused before the migration; an induced failure
#      just before COMMIT (must roll back completely); the migration (success, no output);
#      postcheck; a second application and a repeat precheck (both refused). Pre and post
#      differ only in the documented lines; every data hash is identical.
#   4. Rollback while nothing has been evaluated: rollback.sql, then precheck passes and the
#      fingerprint is byte-identical to the original precheck; the migration is applied again
#      and postcheck passes.
#   5. Old application (the four-argument submit the deployed app calls): a count with no
#      difference that needs review applies exactly as before; a count that would hold a line
#      is refused with 55000 and saves nothing; the pre-7G.4 count reads back unchanged
#      through both history reads.
#   6. New application: a held count and its approval keep every integrity row at 0 and the
#      postcheck passing; the rollback then refuses (counts have been evaluated).
#
# Requires Docker, node, python3 and public.ecr.aws/supabase/postgres:17.6.1.167.
# Usage: supabase/tests/phase7g4_release_check.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
container="medspend_7g4_release_$$"
port="${MEDSPEND_7G4_RELEASE_PORT:-55993}"
work="$(mktemp -d)"
export PGPASSWORD=postgres PGHOST=127.0.0.1 PGPORT="$port" PGOPTIONS="-c client_min_messages=warning"
migration="20261208120000_phase7g4_inventory_count_review.sql"
rewrite="$root/supabase/tests/support/studio_sql_editor_rewrite.mjs"
release="$root/supabase/release/phase7g4"
owner='7b1c0000-0000-4000-8000-000000000001'
admin='7b1c0000-0000-4000-8000-000000000002'
staff='7b1c0000-0000-4000-8000-000000000003'
org='7b1c0000-0000-4000-8000-000000000101'

cleanup() { docker rm -f "$container" >/dev/null 2>&1 || true; rm -rf "$work"; }
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

cd "$root"
for file in "supabase/migrations/$migration" "$release"/*.sql; do
  [ -z "$(node "$rewrite" "$file" --tables)" ] || fail "the SQL Editor would append RLS statements to $file"
  cmp -s "$file" <(node "$rewrite" "$file") || fail "the SQL Editor would rewrite $file"
done
grep -qi "create[[:space:]]\+temp" "supabase/migrations/$migration" && fail "the 7G.4 migration creates temp tables"
for file in "supabase/migrations/$migration" "$release/rollback.sql"; do
  python3 - "$file" <<'PY' || fail "statements follow the final COMMIT in $file"
import re, sys
text = open(sys.argv[1]).read()
tail = text[text.rindex("\nCOMMIT;") + len("\nCOMMIT;"):]
sys.exit(0 if re.sub(r"--[^\n]*", "", tail).strip() == "" else 1)
PY
done
echo "ok - the SQL Editor sends the 7G.4 migration and release files unchanged (no RLS modal); nothing follows COMMIT"

docker run -d --log-opt max-size=10m --log-opt max-file=1 --name "$container" -e POSTGRES_PASSWORD=postgres \
  -p "127.0.0.1:$port:5432" public.ecr.aws/supabase/postgres:17.6.1.167 >/dev/null
for _ in $(seq 1 60); do
  if psql -U supabase_admin -d postgres -Atc "select 1 from pg_roles where rolname = 'authenticator'" 2>/dev/null | grep -q 1; then break; fi
  sleep 2
done
sleep 5
psql -q -v ON_ERROR_STOP=1 -U supabase_admin -d postgres -f supabase/tests/integration/local_stack_setup.sql >/dev/null
for file in supabase/migrations/*.sql; do
  [[ "$(basename "$file")" < "$migration" ]] || continue
  psql -q -v ON_ERROR_STOP=1 -U postgres -d postgres -f "$file" >/dev/null
done

# Inventory in use (the 7B.1 fixture), labels, and a count submitted by staff before 7G.4.
psql -q -v ON_ERROR_STOP=1 -U postgres -d postgres -f supabase/tests/integration/phase7b1_workspace_fixture.sql >/dev/null
as_user() { # <user> <sql>: as that signed-in user (role authenticated), one value per line
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -At \
    -c "SELECT set_config('request.jwt.claim.sub', '$1', false)" -c "SET ROLE authenticated" -c "$2"
}
location_id() { psql -X -U postgres -d postgres -Atc "SELECT id FROM public.inventory_locations WHERE organization_id = '$org' AND name = '$1'"; }
as_user "$owner" "
  SELECT public.issue_inventory_location_label('$org', '$(location_id 'Bulk Cabinet')');
  SELECT public.issue_inventory_location_label('$org', '$(location_id 'Side Cart')');
  SELECT public.revoke_inventory_location_labels('$org', '$(location_id 'Side Cart')');" >/dev/null
count_lines() { # <user> <location id> <loss on the largest line> -> the lines JSON a count page sends
  as_user "$1" "
    WITH page AS (SELECT public.get_inventory_count_location('$org', '$2') AS p),
    items AS (SELECT i, row_number() OVER (ORDER BY (i->>'quantity')::numeric DESC, i->>'inventoryItemId') AS n
              FROM page, jsonb_array_elements(page.p->'items') i)
    SELECT jsonb_agg(jsonb_build_object('inventoryItemId', i->>'inventoryItemId',
      'observedVersion', (i->>'version')::bigint,
      'countedQuantity', CASE WHEN n = 1 THEN (i->>'quantity')::numeric - $3 ELSE (i->>'quantity')::numeric END))
    FROM items" | tail -1
}
side_cart="$(location_id 'Side Cart')"
legacy="$(as_user "$staff" "SELECT public.submit_inventory_count('$org', '$side_cart', '$(count_lines "$staff" "$side_cart" 1)'::jsonb, 'release-legacy-count')->>'sessionId'" | tail -1)"
[ -n "$legacy" ] || fail "the pre-7G.4 count was not saved"
history_reads() { # -> the pre-7G.4 count through both history reads, as the owner
  as_user "$owner" "
    SELECT public.get_inventory_count_session('$org', '$legacy');
    SELECT public.list_inventory_count_history('$org', NULL, NULL, false, NULL, NULL, 50, NULL, NULL);" | tail -n +2
}
history_reads > "$work/history_pre.txt"
echo "seeded: $(psql -X -U postgres -d postgres -Atc "SELECT (SELECT count(*) FROM inventory_items) || ' items, ' || (SELECT count(*) FROM inventory_locations) || ' locations, ' || (SELECT count(*) FROM inventory_count_lines) || ' count lines, ' || (SELECT count(*) FROM inventory_adjustments) || ' ledger rows'")"

# The SQL Editor path: Studio's rewrite, then the whole text as ONE simple query.
editor() { psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -At -F ' | ' -c "$(node "$rewrite" "$1")"; }
readonly_editor() { PGOPTIONS="$PGOPTIONS -c default_transaction_read_only=on" editor "$@"; }
fingerprint() { readonly_editor "$release/fingerprint.sql"; }
expect_failure() { # <label> <expected message> <command...>
  local label="$1" expected="$2"; shift 2
  if out="$("$@" 2>&1)"; then fail "$label unexpectedly succeeded"; fi
  echo "$out" | grep -qF "$expected" || fail "$label: unexpected error: $out"
  echo "ok - $label refused: $expected"
}
objects() { psql -X -U postgres -d postgres -Atc "SELECT (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND proname IN ('preview_inventory_count', 'decide_inventory_count_lines', 'inventory_count_submit')) + (SELECT count(*) FROM pg_class WHERE relname LIKE 'inventory\_count\_line\_%')"; }

readonly_editor "$release/precheck.sql" > "$work/pre.txt"
cmp -s "$work/pre.txt" <(fingerprint) || fail "precheck output is not exactly the fingerprint"
grep -q '^rows | inventory_count_lines hash | [0-9a-f]\{32\}$' "$work/pre.txt" || fail "counts were not fingerprinted"
grep -q '^integrity | negative location balances | 0$' "$work/pre.txt" || fail "integrity rows missing"
[ "$(grep -c '^stock entry point | ' "$work/pre.txt")" = "9" ] || fail "expected 9 stock entry points before 7G.4: $(grep '^stock entry point' "$work/pre.txt")"
echo "ok - precheck passed on inventory in use ($(wc -l < "$work/pre.txt" | tr -d ' ') rows; 9 stock entry points; integrity 0)"
expect_failure "postcheck before the migration" "postcheck: differs from the reviewed state" readonly_editor "$release/postcheck.sql"
expect_failure "rollback before the migration" "rollback: Phase 7G.4 is not applied" editor "$release/rollback.sql"

python3 - "supabase/migrations/$migration" "$work/broken.sql" <<'PY'
import sys
text = open(sys.argv[1]).read()
marker = "\nCOMMIT;\n"
assert text.count(marker) == 1
open(sys.argv[2], "w").write(text.replace(marker, "\nDO $induced$ BEGIN RAISE EXCEPTION 'induced failure before COMMIT'; END $induced$;\nCOMMIT;\n"))
PY
expect_failure "induced failure before COMMIT" "induced failure before COMMIT" editor "$work/broken.sql"
[ "$(objects)" = "0" ] || fail "partial 7G.4 objects survived the failed migration"
cmp -s "$work/pre.txt" <(fingerprint) || fail "the failed migration left changes behind"
echo "ok - induced failure rolled back completely; the fingerprint is unchanged"

apply() {
  out="$(editor "supabase/migrations/$migration" 2>&1)" || fail "the migration failed: $out"
  [ -z "$out" ] || fail "the migration printed output: $out"
}
apply
echo "ok - migration (as the SQL Editor sends it) returned success with no output"
readonly_editor "$release/postcheck.sql" > "$work/post.txt"
cmp -s "$work/post.txt" <(fingerprint) || fail "postcheck output is not exactly the fingerprint"
echo "ok - postcheck passed"
expect_failure "second application" "Phase 7G.4 count review objects already exist unexpectedly" editor "supabase/migrations/$migration"
expect_failure "precheck after the migration" "precheck: Phase 7G.4 objects already exist" readonly_editor "$release/precheck.sql"
cmp -s "$work/post.txt" <(fingerprint) || fail "the refused reapplication changed something"

# Only the documented lines differ; every data hash is identical.
python3 - "$work/pre.txt" "$work/post.txt" <<'PY'
import re, sys
def load(path):
    rows = {}
    for line in open(path):
        line = line.rstrip("\n")
        if " | " in line:
            section, key, value = (line.split(" | ", 2) + [""])[:3]
            rows[(section, key)] = value
    return rows
pre, post = load(sys.argv[1]), load(sys.argv[2])
sig = lambda key: re.sub(r"^public\.", "", key).replace(", ", ",")
changed = {"submit_inventory_count(uuid,uuid,jsonb,text)", "inventory_count_summary(uuid,boolean)",
           "get_inventory_count_location(uuid,uuid)", "tg_guard_inventory_location()",
           "list_inventory_count_history(uuid,uuid,uuid,boolean,timestamp with time zone,timestamp with time zone,integer,timestamp with time zone,uuid)",
           "get_inventory_count_session(uuid,uuid)"}
new_tables = ("inventory_count_line_evaluations", "inventory_count_line_decisions")
new_entry_points = {"submit_inventory_count(uuid,uuid,jsonb,text,jsonb)", "decide_inventory_count_lines(uuid,uuid[],text,text,boolean,text,jsonb)"}
bad, new_functions = [], []
for key in sorted(set(pre) | set(post)):
    a, b = pre.get(key, "(none)"), post.get(key, "(none)")
    section, name = key
    if a == b:
        continue
    if section == "function" and sig(name) in changed and a != "(none)" and b != "(none)":
        if a.split(" ", 1)[1] != b.split(" ", 1)[1]:
            bad.append(f"{name}: access changed {a} -> {b}")
        continue
    if section == "function" and a == "(none)":
        new_functions.append(sig(name)); continue
    if section == "overloads" or (section == "count" and name != "public policies"):
        continue
    if section in ("table", "policies", "grants") and name in new_tables and a == "(none)":
        continue
    if section in ("index", "constraint", "trigger") and name.startswith(new_tables) and a == "(none)":
        continue
    if section == "stock entry point" and sig(name) in new_entry_points and a == "(none)":
        continue
    if section == "rows" and name.startswith(new_tables) and (a, b) == ("absent", "empty"):
        continue
    if section == "integrity" and (a, b) == ("absent", "0"):
        continue
    if section == "review" and a == "absent" and b in ("0", "none"):
        continue
    bad.append(f"{section} | {name}: {a} -> {b}")
for name in changed:
    if not any(sig(k[1]) == name and pre[k] != post.get(k) for k in pre if k[0] == "function"):
        bad.append(f"{name} did not change")
if len(new_functions) != 15:
    bad.append(f"expected 15 new functions, found {len(new_functions)}: {new_functions}")
if bad:
    print("\n".join(bad)); sys.exit(1)
rows = [k for k in pre if k[0] == "rows" and pre[k] != "absent"]
print(f"ok - precheck -> postcheck differs only in documented lines: 6 replaced and 15 new functions, 2 new tables; all {len(rows)} data hashes identical")
for kind in ("functions", "tables", "indexes", "policies", "triggers"):
    print(f"     public {kind}: {pre[('count', 'public ' + kind)]} -> {post[('count', 'public ' + kind)]}")
PY

# Rollback while nothing has been evaluated restores the reviewed pre-7G.4 state exactly.
out="$(editor "$release/rollback.sql" 2>&1)" || fail "rollback failed: $out"
readonly_editor "$release/precheck.sql" > "$work/pre_after_rollback.txt" || fail "precheck failed after rollback"
cmp -s "$work/pre.txt" "$work/pre_after_rollback.txt" || { diff "$work/pre.txt" "$work/pre_after_rollback.txt" | head; fail "rollback did not restore the pre-7G.4 fingerprint"; }
history_reads | cmp -s - "$work/history_pre.txt" || fail "history reads differ after rollback"
echo "ok - rollback.sql restored the pre-7G.4 state: precheck passes and every fingerprint row is identical"
apply
readonly_editor "$release/postcheck.sql" | cmp -s - "$work/post.txt" || fail "postcheck after re-applying differs"
echo "ok - the migration re-applied after rollback; postcheck identical"

# The pre-7G.4 count reads back unchanged: same values, plus the new review fields only.
history_reads > "$work/history_post.txt"
python3 - "$work/history_pre.txt" "$work/history_post.txt" <<'PY'
import json, sys
added = {"countLineId", "observedDelta", "review", "observedDifferenceCount", "reviewSummary", "appliedCount", "heldCount", "differenceCount", "heldItems"}
def strip(value, extra):
    if isinstance(value, dict):
        return {k: strip(v, extra) for k, v in value.items() if not (extra and k in added)}
    if isinstance(value, list):
        return [strip(v, extra) for v in value]
    return value
pre_lines = [line.rstrip("\n") for line in open(sys.argv[1]) if line.strip()]
post_lines = [line.rstrip("\n") for line in open(sys.argv[2]) if line.strip()]
# Line 1: the session (jsonb); the rest: history rows (text), which must be byte-identical.
pre, post = [json.loads(pre_lines[0])], [json.loads(post_lines[0])]
if strip(pre[0], False) != strip(post[0], True):
    a, b = strip(pre[0], False), strip(post[0], True)
    for k in sorted(set(a) | set(b)):
        if a.get(k) != b.get(k): print("session differs at", k, ":", json.dumps(a.get(k))[:300], "->", json.dumps(b.get(k))[:300])
    sys.exit(1)
if pre_lines[1:] != post_lines[1:] or len(pre_lines) < 2:
    print("history rows differ:", pre_lines[1:3], post_lines[1:3]); sys.exit(1)
lines = post[0]["lines"]
states = sorted({line["review"]["state"] for line in lines})
if states != ["legacy"]:
    print("pre-7G.4 lines are not legacy:", states); sys.exit(1)
print(f"ok - the pre-7G.4 count reads back unchanged: session ({len(lines)} lines, review state legacy) and {len(post_lines) - 1} history rows identical")
PY

# Old application: four-argument submit.
# A small shelf to count (Bulk Cabinet exceeds one count's 1000 items): the owner moves 8 of
# two items there from Bulk Cabinet, an ordinary move.
bulk="$(location_id 'Empty Shelf 002')"
cabinet="$(location_id 'Bulk Cabinet')"
[ -n "$bulk" ] && [ -n "$cabinet" ] || fail "fixture shelves missing"
for item in $(psql -X -U postgres -d postgres -Atc "SELECT inventory_item_id FROM public.inventory_location_balances
    WHERE inventory_location_id = '$cabinet' AND quantity >= 8 ORDER BY inventory_item_id LIMIT 2"); do
  as_user "$owner" "SELECT public.move_inventory_stock('$org', '$item', '$cabinet', '$bulk', 8, 'release-move-$item')" >/dev/null
done
snapshot() { fingerprint | grep -E '^(rows|integrity|review) \| '; }
before="$(snapshot)"
expect_failure "old-app count that needs review (loss of 5)" "cannot send them for review" \
  as_user "$staff" "SELECT public.submit_inventory_count('$org', '$bulk', '$(count_lines "$staff" "$bulk" 5)'::jsonb, 'release-old-held')"
[ "$(snapshot)" = "$before" ] || fail "the refused old-app count changed data"
echo "ok - the refusal saved nothing (every data, integrity and review row identical)"
result="$(as_user "$staff" "SELECT public.submit_inventory_count('$org', '$bulk', '$(count_lines "$staff" "$bulk" 1)'::jsonb, 'release-old-applied')" | tail -1)"
echo "$result" | python3 -c 'import json,sys; r=json.load(sys.stdin); assert r["changedCount"]==1 and r.get("heldCount",0)==0, r' \
  || fail "old-app count with a loss of 1 did not apply: $result"
echo "ok - old-app count with a loss of 1 applied as before (changedCount 1, held 0)"

# New application: a held line, then another administrator approves it.
held="$(as_user "$staff" "SELECT public.submit_inventory_count('$org', '$bulk', '$(count_lines "$staff" "$bulk" 5)'::jsonb, 'release-new-held', '{}'::jsonb)" | tail -1)"
echo "$held" | python3 -c 'import json,sys; r=json.load(sys.stdin); assert r["heldCount"]==1, r' || fail "new-app count was not held: $held"
readonly_editor "$release/postcheck.sql" > "$work/post_held.txt" || fail "postcheck failed with a held line"
grep -q '^review | held | 1$' "$work/post_held.txt" || fail "held line not reported"
line="$(psql -X -U postgres -d postgres -Atc "SELECT count_line_id FROM public.inventory_count_line_evaluations WHERE outcome = 'held'")"
as_user "$admin" "SELECT public.decide_inventory_count_lines('$org', ARRAY['$line']::uuid[], 'approve', NULL, false, 'release-approve')" >/dev/null \
  || fail "the administrator could not approve"
readonly_editor "$release/postcheck.sql" > "$work/post_approved.txt" || fail "postcheck failed after the approval"
grep -q '^review | decisions by kind | approved=1$' "$work/post_approved.txt" || fail "approval not reported: $(grep '^review' "$work/post_approved.txt")"
grep -E '^integrity \| ' "$work/post_approved.txt" | grep -v ' | 0$' && fail "an integrity row is not 0"
echo "ok - new-app held count approved by another administrator: postcheck passes, every integrity row 0"
expect_failure "rollback after counts were evaluated" "rollback: counts have been evaluated under 7G.4" editor "$release/rollback.sql"
readonly_editor "$release/postcheck.sql" | cmp -s - "$work/post_approved.txt" || fail "the refused rollback changed something"

echo "--- documented pre/post differences (structure)"
diff "$work/pre.txt" "$work/post.txt" | grep -E "^[<>] (count|stock entry point|overloads) " || true
echo "phase7g4_release_check: all checks passed"
