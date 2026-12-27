// Phase 7G.1: static checks of the migration, its release files and the stock-entry-point audit.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync, readdirSync } from "node:fs";
import test from "node:test";

const read = (path: string) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");
const release = (name: string) => read(`supabase/release/phase7g1/${name}`);
const MIGRATION = "20261214120000_phase7g1_staff_locations.sql";
const migration = read(`supabase/migrations/${MIGRATION}`);
const fingerprint = release("fingerprint.sql");
const select = fingerprint.slice(fingerprint.indexOf("SELECT section, key, value FROM ("));

// Top-level statements only: comments and every dollar-quoted body removed.
const topLevel = (sql: string) =>
  sql.replace(/--[^\n]*/g, "").replace(/(\$[a-z0-9_]*\$)[\s\S]*?\1/g, "$$body$$");

// The body of the definition of a function whose parameter list contains the given text.
function functionBody(sql: string, name: string, parameters = ""): string {
  const pattern = new RegExp(`CREATE (?:OR REPLACE )?FUNCTION public\\.${name}\\(`, "g");
  const starts = [...sql.matchAll(pattern)]
    .map((match) => match.index)
    .filter((start) => sql.slice(start, sql.indexOf("RETURNS", start)).includes(parameters));
  assert.ok(starts.length > 0, `no definition of ${name}(${parameters})`);
  const start = starts[starts.length - 1];
  const open = /\bAS (\$[a-z_]*\$)/.exec(sql.slice(start));
  assert.ok(open, `no body for ${name}`);
  const bodyStart = start + open.index + open[0].length;
  return sql.slice(bodyStart, sql.indexOf(open[1], bodyStart));
}

const NEW_TABLES = [
  "inventory_location_items",
  "inventory_location_events",
  "inventory_item_requests",
  "inventory_count_relocations",
];

// The security audit: every client-callable function that 7G.1 lets reach a balance row, the
// check it makes first, and what it can do to stock. The eleven from 7G.4 stay, except that
// move_inventory_stock now also admits admins (tests/phase7g4-release-files.test.ts).
const MEMBER = /inventory_assert_member\(_organization_id\)/;
const ADMIN = /inventory_assert_admin\(_organization_id\)/;
const NEW_ENTRY_POINTS: Record<string, { guard: RegExp; why: string }> = {
  "put_away_inventory_stock(uuid,uuid,uuid,numeric,text)": {
    guard: MEMBER,
    why: "moves stock out of Unassigned only; the item total never changes",
  },
  "archive_inventory_location(uuid,uuid,uuid,text)": {
    guard: MEMBER,
    why: "moves everything left to one other location; the item total never changes",
  },
  "assign_inventory_location_items(uuid,uuid,uuid[])": {
    guard: MEMBER,
    why: "creates a zero balance row; never changes a quantity",
  },
  "set_inventory_replenishment_rule(uuid,uuid,uuid,numeric,numeric,timestamp with time zone)": {
    guard: MEMBER,
    why: "assigns the item (a zero balance row); never changes a quantity",
  },
  "set_inventory_replenishment_rule_enabled(uuid,uuid,boolean,timestamp with time zone)": {
    guard: MEMBER,
    why: "assigns the item (a zero balance row); never changes a quantity",
  },
  "resolve_inventory_item_request(uuid,uuid,text,uuid,boolean,text,text)": {
    guard: ADMIN,
    why: "may assign the linked item (a zero balance row); never changes a quantity",
  },
  "approve_inventory_count_lines_as_additional(uuid,uuid[],text,boolean,text,jsonb)": {
    guard: ADMIN,
    why: "applies a held gain while the item is on record elsewhere, with a recorded reason",
  },
  "reconcile_inventory_count_lines(uuid,uuid[],uuid[],text,boolean,text,jsonb)": {
    guard: ADMIN,
    why: "applies held gains only up to counted losses at other places, decided together",
  },
};
const entryPoints = (sql: string) =>
  [...sql.matchAll(/\('stock entry point', '([^']+)', '([^']+)'\)/g)].map(
    (match) => [match[1], match[2]] as const,
  );
const expected = (sql: string, section: string) =>
  new Map(
    [...sql.matchAll(new RegExp(`\\('${section}', '([^']+)', '([^']*)'\\)`, "g"))].map((match) => [
      match[1],
      match[2],
    ]),
  );

test("the migration is one transaction with a preflight and a postcheck, and sorts last", () => {
  const code = topLevel(migration);
  assert.equal((code.match(/^BEGIN;$/gm) ?? []).length, 1);
  assert.equal((code.match(/^COMMIT;$/gm) ?? []).length, 1);
  assert.ok(code.trimEnd().endsWith("COMMIT;"), "nothing may follow COMMIT");
  assert.match(migration, /Phase 7G\.1 preflight: already applied/);
  assert.match(migration, /Phase 7G\.1 preflight: Phase 7G\.4 is required/);
  assert.match(migration, /Phase 7G\.1 postcheck: ledger, quantities or versions changed/);
  assert.match(migration, /Phase 7G\.1 postcheck: the countable set changed/);
  assert.doesNotMatch(migration, /CREATE\s+(LOCAL\s+)?TEMP/i);
  assert.doesNotMatch(migration, /40001/, "a refusal must not look like a retryable failure");
  assert.doesNotMatch(code, /\bTRUNCATE\b|\bDROP\s+(TABLE|COLUMN|FUNCTION|POLICY|TRIGGER)\b/i);
  assert.deepEqual(
    [...code.matchAll(/DROP INDEX (\S+);/g)].map((match) => match[1]),
    ["public.inventory_locations_org_name_uq"],
  );
  const names = readdirSync(new URL("../supabase/migrations/", import.meta.url))
    .filter((name) => name.endsWith(".sql"))
    .sort();
  assert.equal(names.filter((name) => name.startsWith("20261214120000")).length, 1);
  const orderPrep = names.indexOf("20261211120000_admin_order_prep_listing_guard.sql");
  assert.ok(orderPrep > 0 && names.indexOf(MIGRATION) > orderPrep);
});

test("the new tables are closed to clients", () => {
  const code = topLevel(migration);
  const post = release("postcheck.sql");
  for (const table of NEW_TABLES) {
    assert.match(code, new RegExp(`CREATE TABLE public\\.${table} `));
    assert.match(code, new RegExp(`ALTER TABLE public\\.${table} ENABLE ROW LEVEL SECURITY;`));
    assert.equal(expected(post, "grants").get(table), "service_role=SELECT");
    assert.equal(expected(post, "policies").get(table), "none");
    assert.match(expected(post, "table").get(table) ?? "", /rls=true$/);
  }
});

test("precheck and postcheck are generated and end with the exact fingerprint SELECT", () => {
  for (const name of ["precheck.sql", "postcheck.sql"]) {
    const text = release(name);
    assert.ok(text.endsWith(select), `${name} must end with the fingerprint SELECT`);
    assert.match(text, /Generated by supabase\/tests\/support\/phase7g1_release_generate\.mjs/);
    assert.doesNotMatch(text.replace(select, ""), /^\s*(BEGIN|COMMIT|ROLLBACK)\s*;/im);
    assert.doesNotMatch(text, /^\\/m, "no psql meta-commands");
  }
  assert.match(release("precheck.sql"), /precheck: Phase 7G\.1 objects already exist/);
  const counts = (sql: string) =>
    ["functions", "tables", "indexes", "policies", "triggers"].map((name) =>
      expected(sql, "count").get(`public ${name}`),
    );
  assert.deepEqual(counts(release("precheck.sql")), ["267", "67", "260", "66", "104"]);
  assert.deepEqual(counts(release("postcheck.sql")), ["314", "71", "279", "66", "112"]);
});

test("nothing outside inventory setup and count review changes between the checks", () => {
  const pre = expected(release("precheck.sql"), "function");
  const post = expected(release("postcheck.sql"), "function");
  const added = [...post.keys()].filter((key) => !pre.has(key));
  const changed = [...pre.keys()].filter((key) => pre.get(key) !== post.get(key));
  assert.equal(added.length, 47);
  assert.deepEqual(changed.map((key) => key.replace(/\(.*/, "")).sort(), [
    "create_inventory_location",
    "decide_inventory_count_lines",
    "get_inventory_count_location",
    "get_inventory_overview",
    "inventory_count_review_evaluate",
    "inventory_count_submit",
    "inventory_countable_balances",
    "issue_inventory_location_label",
    "list_inventory_location_count_status",
    "move_inventory_stock",
    "preview_inventory_count",
    "replace_inventory_location_labels",
    "resolve_inventory_count_label",
    "revoke_inventory_location_labels",
    "set_inventory_location_active",
    "set_inventory_replenishment_rule",
    "set_inventory_replenishment_rule_enabled",
    "update_inventory_location",
  ]);
  // Replacing a function never changes who may call it.
  const access = (value = "") => value.replace(/^\S+ /, "");
  for (const key of changed) assert.equal(access(post.get(key)), access(pre.get(key)), key);
  for (const key of added) assert.match(post.get(key) ?? "", /anon=false .*public=false/, key);
});

test("the stock entry points in the postcheck are exactly the audited set", () => {
  const before = entryPoints(release("precheck.sql")).map(([signature]) => signature);
  const after = entryPoints(release("postcheck.sql"));
  assert.equal(before.length, 11);
  assert.deepEqual(
    after
      .map(([signature]) => signature)
      .filter((signature) => !before.includes(signature))
      .sort(),
    Object.keys(NEW_ENTRY_POINTS).sort(),
  );
  assert.equal(after.length, before.length + Object.keys(NEW_ENTRY_POINTS).length);
  for (const [signature, access] of after)
    assert.equal(access, "secdef=true authenticated=true anon=false", signature);
});

test("every new stock entry point checks the caller before it touches anything", () => {
  for (const [signature, { guard, why }] of Object.entries(NEW_ENTRY_POINTS)) {
    const body = functionBody(migration, signature.replace(/\(.*/, ""));
    const at = body.search(guard);
    assert.ok(at >= 0, `${signature} (${why})`);
    const firstWrite = body.search(
      /\b(INSERT INTO|UPDATE public\.|DELETE FROM|inventory_transfer_internal|inventory_assign_location_item|decide_inventory_count_lines)\b/,
    );
    assert.ok(firstWrite < 0 || at < firstWrite, `${signature} writes before its check`);
  }
  assert.match(functionBody(migration, "move_inventory_stock"), ADMIN);
  // Staff can only take stock out of Unassigned; the source is not a parameter.
  const putAway = functionBody(migration, "put_away_inventory_stock");
  assert.match(putAway, /kind = 'unassigned'/);
  assert.doesNotMatch(putAway, /_from_inventory_location_id/);
  // One transfer body, and both stock-moving Staff actions use it.
  for (const name of ["put_away_inventory_stock", "archive_inventory_location"])
    assert.match(functionBody(migration, name), /inventory_transfer_internal\(/, name);
});

test("no 7G.1 function writes an item total, an adjustment, a purchase or a catalog row", () => {
  const code = migration.replace(/--[^\n]*/g, "");
  assert.doesNotMatch(
    code,
    /(INSERT INTO|UPDATE|DELETE FROM) public\.(inventory_items|inventory_adjustments|supply_\w+|invoices|invoice_items|catalog_\w+|vendors|budgets?\w*)\b/,
  );
});

test("the database itself refuses a count gain while the item has stock in Unassigned", () => {
  assert.match(
    migration,
    /CREATE TRIGGER inventory_adjustments_unassigned_gain_guard[\s\S]{0,200}ON public\.inventory_adjustments/,
  );
  assert.match(
    migration,
    /CREATE TRIGGER inventory_count_line_decisions_unassigned_gain[\s\S]{0,200}ON public\.inventory_count_line_decisions/,
  );
  assert.match(functionBody(migration, "inventory_count_review_evaluate"), /'U'/);
});

test("the database itself refuses a held gain while the item is short or on record elsewhere", () => {
  const guard = functionBody(migration, "tg_guard_inventory_count_gain");
  const loss = guard.indexOf("that is not settled");
  const elsewhere = guard.indexOf("is also recorded at");
  assert.ok(loss > 0 && loss < elsewhere);
  // An unsettled loss is not waived by calling the gain new stock.
  assert.match(guard, /IF cardinality\(_places\) > 0 THEN/);
  assert.match(guard, /IF NOT _additional AND jsonb_array_length\(_elsewhere\) > 0 THEN/);
  assert.match(functionBody(migration, "inventory_count_review_evaluate"), /'M'/);
  // Only the matching function sets the match, and it decides through the 7G.4 function.
  const settle = functionBody(migration, "reconcile_inventory_count_lines");
  assert.match(settle, /set_config\('medspend\.count_relocation', 'on', true\)/);
  assert.match(settle, /_result := public\.decide_inventory_count_lines\(/);
  assert.match(settle, /FOR UPDATE/);
});

test("the database itself refuses a held gain once its stock moved, whatever moved it", () => {
  // The ledger guard asks first, before "additional stock" can be considered.
  const guard = functionBody(migration, "tg_guard_inventory_count_gain");
  const recount = guard.indexOf("inventory_count_gain_recount(NEW.inventory_count_line_id, 1)");
  assert.ok(recount > 0 && recount < guard.indexOf("NOT _additional"));
  // Decided by item, place and time; never by which function made the change.
  const rule = functionBody(migration, "inventory_count_gain_recount");
  assert.match(rule, /balance\.version = line\.observed_version \+ 1 \+ _own_changes/);
  assert.match(rule, /coalesce\(_left_unassigned_at < _held\.submitted_at, true\)/);
  // And before that, when the count is saved: right after the version check, under its locks.
  assert.match(
    migration,
    /PERFORM public\.inventory_count_gains_moved\(_organization_id, _location\.id, _lines, true\);/,
  );
  assert.doesNotMatch(rule, /put_away|archive|move_inventory_stock|\.source\b/);
  assert.match(
    migration,
    /CREATE TRIGGER inventory_location_balances_stamp_decrease\s+BEFORE UPDATE ON public\.inventory_location_balances\s+FOR EACH ROW\s+WHEN \(NEW\.quantity < OLD\.quantity\)/,
  );
});

test("rollback refuses once 7G.1 is used, then restores before it drops", () => {
  const text = release("rollback.sql");
  assert.equal((text.match(/^BEGIN;$/gm) ?? []).length, 1);
  assert.ok(text.trimEnd().endsWith("COMMIT;"));
  assert.match(text, /rollback: Phase 7G\.1 is not applied/);
  const guard = text.indexOf("rollback: 7G.1 has been used");
  assert.ok(guard > 0);
  const restored = [...text.matchAll(/^CREATE OR REPLACE FUNCTION public\.(\w+)\(/gm)];
  const firstDrop = text.search(/^DROP FUNCTION /m);
  assert.equal(restored.length, 18);
  for (const match of restored) assert.ok(match.index > guard && match.index < firstDrop, match[1]);
  assert.equal((text.match(/^DROP FUNCTION /gm) ?? []).length, 47);
  assert.deepEqual(
    [...text.matchAll(/^DROP TABLE public\.(\w+);/gm)].map((match) => match[1]).sort(),
    [...NEW_TABLES].sort(),
  );
  assert.match(text, /^CREATE UNIQUE INDEX inventory_locations_org_name_uq /m);
  assert.doesNotMatch(functionBody(text, "move_inventory_stock"), /inventory_assert_admin/);
});

test("the README covers order, expected differences, the old application and rollback", () => {
  const text = release("README.md");
  for (const heading of [
    "What the migration does",
    "Old application",
    "Order (SQL Editor)",
    "Expected differences",
    "Rollback",
  ])
    assert.match(text, new RegExp(`^## ${heading.replace(/[()]/g, "\\$&")}`, "m"), heading);
  assert.match(text, /267 → 314/);
  // The migration that was reviewed, byte for byte.
  assert.ok(
    text.includes(createHash("sha256").update(migration).digest("hex")),
    "migration SHA-256",
  );
  assert.match(text, /phase7g4\/postcheck\.sql/);
  for (const signature of Object.keys(NEW_ENTRY_POINTS))
    assert.ok(text.includes(`\`${signature.replace(/\(.*/, "")}\``), signature);
});
