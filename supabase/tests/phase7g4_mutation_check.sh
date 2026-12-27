#!/usr/bin/env bash
# Phase 7G.4 mutation check. Proves phase7g4_count_review_behavior.sql fails when a critical
# rule of 20261208120000_phase7g4_inventory_count_review.sql is broken. Disposable databases
# only: never point this at production.
#
# Usage:
#   supabase/tests/phase7g4_mutation_check.sh <database> [<shard>/<shards>]
#
# Mutants run one after another. To go faster, run shards at the same time, each on its own
# copy of the database (1/4, 2/4, ...); together they cover every mutant.
#
# <database> must have every migration applied, through the 7G.1 migration. Each mutant
# re-creates the 7G.4 functions as 7G.1 left them (with one rule broken) inside one
# transaction, runs the suite there, and rolls everything back.
#
# A mutant counts as killed only when a behavioral assertion catches it: the suite's
# "Check failed", "Expected error ... got" or "unexpectedly succeeded". Any other error (a
# fixture or setup failure, a syntax error in the mutant) is reported as SETUP and fails
# the run, so no kill can come from test setup. A mutant stopped by one of the migration's
# own review-table constraints before any assertion runs is reported as SCHEMA: the
# constraint is a second line of defence, and it is listed, not counted as a kill.
set -euo pipefail

database="${1:?usage: $0 <database> [<shard>/<shards>]}"
shard="${2:-1/1}"
[[ "$shard" =~ ^[1-9][0-9]*/[1-9][0-9]*$ ]] || { echo "bad shard: $shard" >&2; exit 2; }
export PGUSER="${PGUSER:-postgres}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
migration="$root/supabase/migrations/20261208120000_phase7g4_inventory_count_review.sql"
suite="$root/supabase/tests/phase7g4_count_review_behavior.sql"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

python3 - "$migration" "$suite" "$work" "$root/supabase/migrations/20261214120000_phase7g1_staff_locations.sql" <<'PY'
import json, re, sys
migration, suite, work, later = sys.argv[1:5]
text = open(migration).read()
functions = "\n".join(block for block, _ in re.findall(
    r"(CREATE (?:OR REPLACE )?FUNCTION .*?\nAS (\$\$|\$function\$)\n.*?\n\2;)", text, re.S))
if functions.count("CREATE") < 20:
    sys.exit("expected the migration's functions")
functions = functions.replace("CREATE FUNCTION", "CREATE OR REPLACE FUNCTION")
# Phase 7G.1 replaced the evaluation (rule U) and, in the two callers, only the version literal.
evaluate = r"CREATE OR REPLACE FUNCTION public\.inventory_count_review_evaluate\(.*?\nAS (\$\$|\$function\$)\n.*?\n\1;"
new = re.search(evaluate, open(later).read(), re.S)
old = re.search(evaluate, functions, re.S)
if not new or not old:
    sys.exit("inventory_count_review_evaluate not found in both migrations")
functions = functions.replace(old.group(0), new.group(0))
if functions.count("'count-review-v1'") != 2:
    sys.exit("expected the version literal in submit and preview only")
functions = functions.replace("'count-review-v1'", "'count-review-v2'")
# It also gave the page, the save and the preview one insertion each (the $observed$ block).
observed = re.search(r"DO \$observed\$\n.*?\n\$observed\$;", open(later).read(), re.S)
changes = re.findall(r"::regprocedure,\n\s*'((?:[^']|'')*)',\n\s*'((?:[^']|'')*)'\)", observed.group(0)) if observed else []
if len(changes) != 3:
    sys.exit("expected three observed-stock insertions")
for anchor, replacement in changes:
    anchor, replacement = anchor.replace("''", "'"), replacement.replace("''", "'")
    if functions.count(anchor) != 1:
        sys.exit(f"insertion point found {functions.count(anchor)} times: {anchor}")
    functions = functions.replace(anchor, replacement)

ADMIN = """IF auth.uid() IS NULL OR NOT public.is_org_admin(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: owner or admin access required' USING ERRCODE = '42501';
  END IF;
"""
MEMBER = """IF auth.uid() IS NULL OR NOT public.is_org_member(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: organization membership required' USING ERRCODE = '42501';
  END IF;
"""
# name, [(exact text, replacement), ...]
mutants = [
  # count-review-v1, rule by rule and boundary by boundary
  ("L1 removed", [("IF _loss >= 3 THEN _codes := _codes || 'L1'::text; END IF;", "")]),
  ("L1 needs a loss of 4", [("IF _loss >= 3 THEN _codes := _codes || 'L1'", "IF _loss >= 4 THEN _codes := _codes || 'L1'")]),
  ("L2 removed", [("IF _loss >= 2 AND _loss >= 0.25 * _system_quantity THEN _codes := _codes || 'L2'::text; END IF;", "")]),
  ("L2 at 30%", [("_loss >= 0.25 * _system_quantity", "_loss >= 0.3 * _system_quantity")]),
  ("L2 strict 25%", [("_loss >= 0.25 * _system_quantity", "_loss > 0.25 * _system_quantity")]),
  ("L2 needs a loss of 1", [("IF _loss >= 2 AND _loss >= 0.25", "IF _loss >= 1 AND _loss >= 0.25")]),
  ("Z removed", [("IF _counted_quantity = 0 AND _system_quantity >= 2 THEN _codes := _codes || 'Z'::text; END IF;", "")]),
  ("Z from 1", [("_counted_quantity = 0 AND _system_quantity >= 2", "_counted_quantity = 0 AND _system_quantity >= 1")]),
  ("G removed", [("IF _gain >= 3 THEN _codes := _codes || 'G'::text; END IF;", "")]),
  ("G strict", [("IF _gain >= 3 THEN", "IF _gain > 3 THEN")]),
  ("O removed", [("IF _system_quantity = 0 AND _counted_quantity > 0 THEN _codes := _codes || 'O'::text; END IF;", "")]),
  ("CL removed", [("IF _loss > 0 AND _loss + prior_loss >= 3 THEN _codes := _codes || 'CL'::text; END IF;", "")]),
  ("CG removed", [("IF _gain > 0 AND _gain + prior_gain >= 3 THEN _codes := _codes || 'CG'::text; END IF;", "")]),
  ("cumulative nets losses against gains",
   [("coalesce(sum(-earlier.delta) FILTER (WHERE earlier.delta < 0), 0)", "greatest(coalesce(-sum(earlier.delta), 0), 0)")]),
  ("window of 31 days", [("window_start := _submitted_at - interval '30 days';", "window_start := _submitted_at - interval '31 days';")]),
  ("window inclusive at its start", [("AND earlier.submitted_at > window_start", "AND earlier.submitted_at >= window_start")]),
  ("held lines count toward the cumulative sum", [("    AND earlier.outcome = 'auto_applied'\n", "\n")]),
  # cumulative checkpoints: approvals only, each in its own direction (D-2/D-3 refinement)
  ("rejection resets (the 7G.4 review finding)",
   [("    AND decision.decision = 'approved';", "    AND decision.decision IN ('approved', 'rejected');")]),
  ("supersession resets", [("    AND decision.decision = 'approved';", ";")]),
  ("approved loss never resets losses",
   [("(loss_reset_at IS NULL OR earlier.submitted_at > loss_reset_at)", "true")]),
  ("approved gain never resets gains",
   [("(gain_reset_at IS NULL OR earlier.submitted_at > gain_reset_at)", "true")]),
  ("approved gain resets losses",
   [("max(decision.decided_at) FILTER (WHERE reviewed.delta < 0)", "max(decision.decided_at)")]),
  ("approved loss resets gains",
   [("max(decision.decided_at) FILTER (WHERE reviewed.delta > 0)", "max(decision.decided_at)")]),
  ("one checkpoint for both directions",
   [("max(decision.decided_at) FILTER (WHERE reviewed.delta < 0)", "max(decision.decided_at)"),
    ("max(decision.decided_at) FILTER (WHERE reviewed.delta > 0)", "max(decision.decided_at)")]),
  # submission
  ("held lines applied at submission",
   [("PERFORM public.inventory_apply_balance_delta(_organization_id, _item_ids[_i], _location.id, 0);",
     "PERFORM public.inventory_apply_balance_delta(_organization_id, _item_ids[_i], _location.id, _quantities[_i] - _previous);")]),
  ("held lines leave the version", [("PERFORM public.inventory_apply_balance_delta(_organization_id, _item_ids[_i], _location.id, 0);", "")]),
  ("4-argument guard removed", [("IF NOT _allow_review THEN", "IF false THEN")]),
  ("4-argument call allows review", [("_lines, _idempotency_key, NULL, false);", "_lines, _idempotency_key, NULL, true);")]),
  ("no supersession", [("      AND pending.outcome = 'held'\n      AND NOT EXISTS", "      AND false\n      AND NOT EXISTS")]),
  ("supersession reaches decided lines", [("""      AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided
                      WHERE decided.evaluation_id = pending.id)
    ORDER BY pending.submitted_at""", "\n    ORDER BY pending.submitted_at")]),
  ("notes over 500 characters accepted", [("IF char_length(_note) > 500 THEN\n        RAISE EXCEPTION 'Count notes", "IF char_length(_note) > 600 THEN\n        RAISE EXCEPTION 'Count notes")]),
  ("notes not saved", [("_notes->>lower(_item_ids[_i]::text)", "NULL")]),
  ("summary counts held lines as changed",
   [("count(*) FILTER (WHERE line.delta <> 0 AND evaluation.outcome IS DISTINCT FROM 'held')", "count(*) FILTER (WHERE line.delta <> 0)")]),
  ("preview skips the membership check", [(MEMBER + """  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id;
  IF NOT FOUND OR _location.kind <> 'storage' OR NOT _location.active THEN
    RAISE EXCEPTION 'This inventory location is not available for counting' USING ERRCODE = 'P0002';
  END IF;
  IF _lines IS NULL""", """SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id;
  IF NOT FOUND OR _location.kind <> 'storage' OR NOT _location.active THEN
    RAISE EXCEPTION 'This inventory location is not available for counting' USING ERRCODE = 'P0002';
  END IF;
  IF _lines IS NULL""")]),
  # decisions
  ("decide skips both administrator checks",
   [(ADMIN + "  IF _decision IS NULL", "IF _decision IS NULL"),
    ("  IF NOT public.is_org_admin(_organization_id, auth.uid()) THEN\n    RAISE EXCEPTION 'Forbidden: owner or admin access required'",
     "  IF false THEN\n    RAISE EXCEPTION 'Forbidden: owner or admin access required'")]),
  ("self-approval allowed", [("IF _line.counted_by = auth.uid() THEN", "IF false THEN")]),
  ("exception ignores other administrators", [("IF _other_admins > 0 THEN", "IF false THEN")]),
  ("exception reason of 1 character", [("char_length(coalesce(_note, '')) < 10", "char_length(coalesce(_note, '')) < 1")]),
  ("exception on others' counts", [("ELSIF _is_exceptional THEN", "ELSIF false THEN")]),
  ("exceptional flag not recorded", [("'approved', auth.uid(), _now, _note, _is_exceptional,", "'approved', auth.uid(), _now, _note, false,")]),
  ("decided lines decided again", [("IF _blocked IS NOT NULL THEN", "IF false THEN")]),
  ("foreign or auto lines accepted",
   [("        AND evaluation.outcome = 'held') <> cardinality(_ids) THEN", "        ) < 0 THEN")]),
  ("negative check removed (primitive's message instead)", [("IF _balance.quantity + _line.delta < 0 THEN", "IF false THEN")]),
  ("expected versions ignored", [("IS DISTINCT FROM _balance.version::text THEN", "IS DISTINCT FROM _balance.version::text AND false THEN")]),
  ("approval applies an absolute count",
   [("_organization_id, _line.inventory_item_id, _line.inventory_location_id, _line.delta);",
     "_organization_id, _line.inventory_item_id, _line.inventory_location_id, _line.counted_quantity - _balance.quantity);"),
    ("VALUES (_organization_id, _line.inventory_item_id, _line.inventory_location_id, _line.delta,",
     "VALUES (_organization_id, _line.inventory_item_id, _line.inventory_location_id, _line.counted_quantity - _balance.quantity,")]),
  ("approval ledger row credited to the counter", [("auth.uid(), _now, 'physical_count', _line.count_line_id)", "_line.counted_by, _now, 'physical_count', _line.count_line_id)")]),
  ("replay ignores the request hash", [("               AND request_hash <> _request_hash) THEN", "               AND false) THEN")]),
  ("request hash omits the caller", [("_organization_id::text, auth.uid()::text, _decision,", "_organization_id::text, _decision,")]),
  # reads
  ("queue shows decided lines", [("""      AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided
                      WHERE decided.evaluation_id = evaluation.id)
      AND (_inventory_location_id IS NULL""", "\n      AND (_inventory_location_id IS NULL")]),
  ("queue skips the administrator check", [(ADMIN + "  IF _limit IS NULL OR _limit < 1 OR _limit > 200 THEN\n    RAISE EXCEPTION 'Page size must be between 1 and 200' USING ERRCODE = '22023';\n  END IF;\n  IF (_after_submitted_at IS NULL) <> (_after_count_line_id IS NULL)",
     "IF _limit IS NULL OR _limit < 1 OR _limit > 200 THEN\n    RAISE EXCEPTION 'Page size must be between 1 and 200' USING ERRCODE = '22023';\n  END IF;\n  IF (_after_submitted_at IS NULL) <> (_after_count_line_id IS NULL)")]),
  ("staff see other counters' lines", [("        AND session.counted_by = auth.uid()\n", "\n")]),
  ("session shows pending differences as applied", [("'delta', CASE WHEN lines.applied THEN trim_scale(lines.delta) ELSE 0 END", "'delta', trim_scale(lines.delta)")]),
  ("count page hides rejections", [("WHERE decided.decision IS NULL OR decided.decision = 'rejected'", "WHERE decided.decision IS NULL")]),
  ("archive guard removed", [("    RAISE EXCEPTION 'Review the counts awaiting approval at % before archiving it', OLD.name USING ERRCODE = '55000';", "    NULL;")]),
  # integrity triggers
  ("review rows updatable", [("  RAISE EXCEPTION 'Inventory count review history cannot be changed' USING ERRCODE = '42501';\nEND;", "  RETURN NEW;\nEND;")]),
  ("review rows deletable", [("    RAISE EXCEPTION 'Inventory count review history cannot be deleted' USING ERRCODE = '42501';", "    RETURN OLD;")]),
  ("auto lines decidable", [("IF NOT FOUND OR _evaluation.outcome <> 'held' THEN", "IF NOT FOUND THEN")]),
  ("approval delta unchecked", [("IF NEW.decision = 'approved' AND NEW.applied_delta <> _evaluation.delta THEN", "IF false THEN")]),
  ("supersession by another item", [("      AND later.inventory_item_id = _evaluation.inventory_item_id\n", "\n")]),
  ("supersession by an earlier line", [("      AND later.created_at >= _evaluation.submitted_at\n", "\n")]),
]
json.dump({"functions": functions, "suite": open(suite).read(), "mutants": mutants}, open(f"{work}/plan.json", "w"))
PY

build() {  # <index or -1> <target>
  python3 - "$work/plan.json" "$1" "$2" <<'PY'
import json, sys
plan, index, target = json.load(open(sys.argv[1])), int(sys.argv[2]), sys.argv[3]
text = plan["functions"]
if index >= 0:
    for needle, replacement in plan["mutants"][index][1]:
        if text.count(needle) != 1:
            sys.exit(f"mutation target must occur exactly once ({text.count(needle)}): {needle[:80]!r}")
        text = text.replace(needle, replacement)
body = plan["suite"].replace("BEGIN;\n", "", 1).replace("\nROLLBACK;\n", "\n")
open(target, "w").write("BEGIN;\n" + text + "\n" + body + "\nROLLBACK;\n")
PY
}

count=$(python3 -c "import json,sys; print(len(json.load(open(sys.argv[1]))['mutants']))" "$work/plan.json")
build -1 "$work/control.sql"
psql -q -v ON_ERROR_STOP=1 -d "$database" -f "$work/control.sql" >/dev/null 2>"$work/err" \
  || { echo "control run failed: $(grep -m1 'ERROR' "$work/err")"; exit 1; }

survived=0; setup=0; schema=0; killed=0
for ((i = ${shard%/*} - 1; i < count; i += ${shard#*/})); do
  name=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['mutants'][int(sys.argv[2])][0])" "$work/plan.json" "$i")
  build "$i" "$work/mutant.sql"
  if psql -q -v ON_ERROR_STOP=1 -d "$database" -f "$work/mutant.sql" >/dev/null 2>"$work/err"; then
    echo "SURVIVED - $name"; survived=$((survived + 1))
  elif grep -qE 'Check failed|Expected error containing|unexpectedly succeeded' "$work/err"; then
    killed=$((killed + 1))
    echo "KILLED - $name: $(grep -m1 -oE '(Check failed|Expected error containing|Statement unexpectedly succeeded).*' "$work/err" | head -c 140)"
  elif grep -qE 'violates (check|unique) constraint "inventory_count_line_(evaluations|decisions)_' "$work/err"; then
    echo "SCHEMA - $name: $(grep -m1 -o 'violates .*' "$work/err" | head -c 140)"; schema=$((schema + 1))
  else
    echo "SETUP - $name: $(grep -m1 -o 'ERROR: .*' "$work/err" | head -c 140)"; setup=$((setup + 1))
  fi
done

if [ "$survived" -ne 0 ] || [ "$setup" -ne 0 ]; then
  echo "$survived survived, $setup failed outside an assertion (of $count)"
  exit 1
fi
echo "shard $shard: $killed of $((killed + schema)) mutants run ($count in all) killed by behavioral assertions, $schema stopped by review-table constraints; control passed"
