// Phase 7G.4: static checks of the migration, its release files and the stock-entry-point audit.
import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync, readdirSync } from "node:fs";

const read = (path: string) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");
const release = (name: string) => read(`supabase/release/phase7g4/${name}`);
const MIGRATION = "20261208120000_phase7g4_inventory_count_review.sql";
const migration = read(`supabase/migrations/${MIGRATION}`);
const fingerprint = release("fingerprint.sql");
const select = fingerprint.slice(fingerprint.indexOf("SELECT section, key, value FROM ("));
const allMigrations = readdirSync(new URL("../supabase/migrations/", import.meta.url))
  .filter((name) => name.endsWith(".sql"))
  .sort()
  .map((name) => read(`supabase/migrations/${name}`))
  .join("\n");

// Top-level statements only: comments and every dollar-quoted body removed.
const topLevel = (sql: string) =>
  sql.replace(/--[^\n]*/g, "").replace(/(\$[a-z_]*\$)[\s\S]*?\1/g, "$$body$$");

// The body (between the dollar quotes) of the last definition of a function, optionally the
// last one whose parameter list contains a given text.
function functionBody(sql: string, name: string, parameters?: RegExp): string {
  const pattern = new RegExp(`CREATE (?:OR REPLACE )?FUNCTION public\\.${name}\\(`, "g");
  const starts = [...sql.matchAll(pattern)]
    .map((m) => m.index ?? -1)
    .filter(
      (start) => !parameters || parameters.test(sql.slice(start, sql.indexOf(")", start) + 200)),
    );
  if (starts.length === 0) return "";
  const start = starts[starts.length - 1];
  const open = /\bAS (\$[a-z_]*\$)/.exec(sql.slice(start));
  assert.ok(open, `no body for ${name}`);
  const bodyStart = start + open.index + open[0].length;
  return sql.slice(bodyStart, sql.indexOf(open[1], bodyStart));
}

const NEW_TABLES = ["inventory_count_line_evaluations", "inventory_count_line_decisions"];
const REPLACED = [
  "submit_inventory_count(uuid,uuid,jsonb,text)",
  "inventory_count_summary(uuid,boolean)",
  "get_inventory_count_location(uuid,uuid)",
  "tg_guard_inventory_location()",
  "list_inventory_count_history(uuid,uuid,uuid,boolean,timestamp with time zone,timestamp with time zone,integer,timestamp with time zone,uuid)",
  "get_inventory_count_session(uuid,uuid)",
];

// The security audit: every client-callable function that can change stock after 7G.4 (the
// postcheck's "stock entry point" rows, a transitive closure over function calls), and the
// guard each must apply before any stock changes.
const OWNER_ONLY =
  /has_org_role\(\s*_organization_id,\s*auth\.uid\(\),\s*ARRAY\['owner'\]::public\.org_role\[\]\s*\)/;
const STOCK_ENTRY_POINTS: Record<string, { guard: RegExp; why: string }> = {
  "adjust_inventory_location_quantity(uuid,uuid,uuid,numeric,text)": {
    guard: OWNER_ONLY,
    why: "owner adjustment",
  },
  "adjust_inventory_quantity(uuid,uuid,numeric,text)": {
    guard: OWNER_ONLY,
    why: "owner adjustment",
  },
  "move_inventory_stock(uuid,uuid,uuid,uuid,numeric,text,text)": {
    guard: /inventory_assert_admin\(_organization_id\)/,
    why: "owner/admin move (owner only until Phase 7G.1)",
  },
  "post_reviewed_invoice(uuid,uuid)": { guard: OWNER_ONLY, why: "owner posting" },
  "receive_invoice_inventory_item(uuid,text,text,text,numeric,text,text,numeric)": {
    guard: OWNER_ONLY,
    why: "owner receiving",
  },
  "remove_posted_financial_document(uuid,uuid,timestamp with time zone,text,text)": {
    guard: OWNER_ONLY,
    why: "owner removal",
  },
  "delete_invoice_permanently(uuid,uuid)": { guard: OWNER_ONLY, why: "owner deletion" },
  "stock_catalog_vendor_product(uuid,uuid,text,numeric)": {
    guard: /is_org_admin\(_organization_id, auth\.uid\(\)\)/,
    why: "creates an inventory item at quantity 0; never changes a quantity",
  },
  "decide_inventory_count_lines(uuid,uuid[],text,text,boolean,text,jsonb)": {
    guard: /auth\.uid\(\) IS NULL OR NOT public\.is_org_admin\(_organization_id, auth\.uid\(\)\)/,
    why: "owner/admin review; never one's own line except the flagged single-administrator exception",
  },
  "submit_inventory_count(uuid,uuid,jsonb,text)": {
    guard: /inventory_count_submit\([^;]*NULL, false\)/,
    why: "member count; may not hold, so any line needing review refuses the whole count",
  },
  "submit_inventory_count(uuid,uuid,jsonb,text,jsonb)": {
    guard: /inventory_count_submit\([^;]*true\)/,
    why: "member count; lines that trigger count-review-v1 are held, not applied",
  },
};

test("the migration is one transaction with a preflight and an in-migration postcheck", () => {
  const code = topLevel(migration);
  assert.equal((code.match(/^BEGIN;$/gm) ?? []).length, 1);
  assert.equal((code.match(/^COMMIT;$/gm) ?? []).length, 1);
  assert.ok(code.trimEnd().endsWith("COMMIT;"), "nothing may follow COMMIT");
  assert.match(migration, /Phase 7G\.4 count review objects already exist unexpectedly/);
  assert.match(
    migration,
    /Phase 7G\.4 postcheck: inventory, count, label, rule, receipt or removal data changed/,
  );
  assert.doesNotMatch(code, /\bDROP\s+(TABLE|COLUMN|INDEX|FUNCTION|POLICY|TRIGGER|CONSTRAINT)\b/i);
  assert.doesNotMatch(
    code,
    /CREATE\s+TEMP|\bTRUNCATE\b|ALTER TABLE (?!public\.inventory_count_line_(evaluations|decisions) ENABLE ROW LEVEL SECURITY)/i,
  );
  assert.doesNotMatch(
    code,
    /\b(INSERT INTO|UPDATE\s+public\.|DELETE FROM)\b/i,
    "the migration writes rows",
  );
  for (const table of NEW_TABLES) {
    assert.match(code, new RegExp(`CREATE TABLE public\\.${table} `));
    assert.match(code, new RegExp(`ALTER TABLE public\\.${table} ENABLE ROW LEVEL SECURITY;`));
  }
});

test("precheck and postcheck are generated and end with the exact fingerprint SELECT", () => {
  for (const name of ["precheck.sql", "postcheck.sql"]) {
    const text = release(name);
    assert.ok(text.endsWith(select), `${name} must end with the fingerprint SELECT`);
    assert.match(text, /Generated by supabase\/tests\/support\/phase7g4_release_generate\.mjs/);
    assert.doesNotMatch(text.replace(select, ""), /^\s*(BEGIN|COMMIT|ROLLBACK)\s*;/im);
    assert.doesNotMatch(text, /^\\/m, "no psql meta-commands");
    assert.match(text, /stock integrity: %/);
  }
  assert.match(
    release("precheck.sql"),
    /RAISE EXCEPTION 'precheck: Phase 7G\.4 objects already exist'/,
  );
  assert.match(
    release("precheck.sql"),
    /Counts: functions\n-- 249, tables 65, indexes 245, policies 66, triggers 98\./,
  );
  assert.match(
    release("postcheck.sql"),
    /functions 264, tables 67, indexes 260,\n-- policies 66, triggers 101\./,
  );
});

test("rollback restores the replaced functions and drops every 7G.4 object, only before any evaluation", () => {
  const text = release("rollback.sql");
  assert.equal((text.match(/^BEGIN;$/gm) ?? []).length, 1);
  assert.ok(text.trimEnd().endsWith("COMMIT;"));
  assert.match(text, /rollback: counts have been evaluated under 7G\.4/);
  assert.match(text, /rollback: Phase 7G\.4 is not applied/);
  const guard = text.indexOf("rollback: counts have been evaluated");
  for (const signature of REPLACED) {
    const name = signature.replace(/\(.*/, "");
    const at = text.indexOf(`CREATE OR REPLACE FUNCTION public.${name}(`);
    assert.ok(at > guard, `${name} is restored after the guard`);
    assert.ok(
      at < text.search(/^DROP FUNCTION /m),
      `${name} is restored before anything is dropped`,
    );
  }
  assert.ok(
    text.indexOf("DROP TABLE public.inventory_count_line_decisions;") <
      text.indexOf("DROP TABLE public.inventory_count_line_evaluations;"),
  );
  assert.ok(
    text.indexOf("DROP TABLE public.inventory_count_line_evaluations;") <
      text.indexOf("DROP FUNCTION public.tg_guard_inventory_count_review();"),
  );
  assert.equal((text.match(/^DROP FUNCTION /gm) ?? []).length, 15);
  // The restored 4-argument submit is the pre-7G.4 body (no review path).
  assert.doesNotMatch(
    functionBody(text, "submit_inventory_count"),
    /inventory_count_submit|review/i,
  );
});

test("the stock entry points in the postcheck are exactly the audited set", () => {
  const postcheck = release("postcheck.sql");
  const audited = [...postcheck.matchAll(/\('stock entry point', '([^']+)', '([^']+)'\)/g)].map(
    (m) => [m[1].replace(/^public\./, "").replace(/,\s+/g, ","), m[2]],
  );
  assert.deepEqual(audited.map(([sig]) => sig).sort(), Object.keys(STOCK_ENTRY_POINTS).sort());
  for (const [sig, access] of audited)
    assert.equal(access, "secdef=true authenticated=true anon=false", sig);
  const precheck = release("precheck.sql");
  const before = [...precheck.matchAll(/\('stock entry point', '([^']+)'/g)].length;
  assert.equal(
    before,
    9,
    "7G.4 adds exactly two entry points: the five-argument submit and decide",
  );
});

test("every stock entry point applies its guard before stock can change", () => {
  for (const [signature, { guard, why }] of Object.entries(STOCK_ENTRY_POINTS)) {
    const name = signature.replace(/\(.*/, "");
    const parameters =
      name === "submit_inventory_count"
        ? signature.includes("jsonb,text,jsonb")
          ? /_line_notes/
          : /_idempotency_key text\s*\)/
        : undefined;
    const body = functionBody(allMigrations, name, parameters);
    assert.ok(body, `no definition of ${signature}`);
    assert.match(body, guard, `${signature} (${why})`);
  }
  // The shared count path: membership first, and only that path writes count stock.
  const submit = functionBody(migration, "inventory_count_submit");
  assert.match(
    submit,
    /auth\.uid\(\) IS NULL OR NOT public\.is_org_member\(_organization_id, auth\.uid\(\)\)/,
  );
  assert.ok(
    submit.indexOf("is_org_member") < submit.indexOf("inventory_apply_balance_delta"),
    "membership is checked before any balance changes",
  );
  // Stocking a catalog product creates the item at quantity 0.
  const stock = functionBody(allMigrations, "stock_catalog_vendor_product");
  assert.match(stock, /_inventory_unit,\s*0,\s*_par_level/);
});
