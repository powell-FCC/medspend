// Phase 7F.2: static checks of the migration and its release files.
import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync, readdirSync } from "node:fs";

const read = (path: string) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");
const release = (name: string) => read(`supabase/release/phase7f2/${name}`);
const MIGRATION = "20261204180000_phase7f2_requester_discovery.sql";
const migration = read(`supabase/migrations/${MIGRATION}`);
const fingerprint = release("fingerprint.sql");
const select = fingerprint.slice(fingerprint.indexOf("SELECT section, key, value FROM ("));
const code = migration.replace(/--[^\n]*/g, "");

const LABEL_FUNCTIONS = [
  "list_financial_commitments",
  "get_budget_purchasing_overview",
  "get_budget_lineage",
  "notification_request_items",
];
const NEW_FUNCTIONS = [
  "requester_product_attributes",
  "requester_product_certifications",
  "requester_certification_filter",
  "requester_product_availability",
  "requester_product_concepts",
  "requester_concept_members",
  "requester_product_rows",
  "requester_assert_member",
  "requester_concept_member_rows",
  "search_requestable_products",
  "list_requestable_concept_products",
  "list_requestable_certification_types",
  "resolve_request_line_catalog_identities",
  "supply_request_item_display_label",
];

// The body (between the dollar quotes) of the last definition of a function in some SQL.
function functionBody(sql: string, name: string): string {
  const pattern = new RegExp(`CREATE (?:OR REPLACE )?FUNCTION public\\.${name}\\(`, "g");
  const starts = [...sql.matchAll(pattern)].map((m) => m.index ?? -1);
  if (starts.length === 0) return "";
  const start = starts[starts.length - 1];
  const open = /\bAS (\$[a-z_]*\$)/.exec(sql.slice(start));
  assert.ok(open, `no body for ${name}`);
  const bodyStart = start + open.index + open[0].length;
  return sql.slice(bodyStart, sql.indexOf(open[1], bodyStart));
}

test("the migration is one read-only, additive transaction with a preflight", () => {
  assert.equal((code.match(/^BEGIN;$/gm) ?? []).length, 1);
  assert.equal((code.match(/^COMMIT;$/gm) ?? []).length, 1);
  assert.ok(code.trimEnd().endsWith("COMMIT;"), "nothing may follow COMMIT");
  assert.match(code, /Phase 7F\.2 is already applied/);
  assert.match(code, /Phase 7F\.2 expected the reviewed definitions of/);
  assert.doesNotMatch(code, /\bDROP\s+(TABLE|COLUMN|INDEX|FUNCTION|POLICY|TRIGGER|CONSTRAINT)\b/i);
  assert.doesNotMatch(code, /CREATE\s+(TEMP|TABLE|INDEX|POLICY|TRIGGER)|ALTER TABLE|\bTRUNCATE\b/i);
  assert.doesNotMatch(
    code,
    /\b(INSERT INTO|UPDATE\s+public\.|DELETE FROM)\b/i,
    "the migration writes rows",
  );
});

test("exactly the reviewed functions are created or replaced", () => {
  assert.deepEqual(
    [...code.matchAll(/CREATE FUNCTION public\.([a-z_]+)\(/g)].map((m) => m[1]),
    NEW_FUNCTIONS,
  );
  assert.deepEqual(
    [...code.matchAll(/CREATE OR REPLACE FUNCTION public\.([a-z_]+)\(/g)].map((m) => m[1]),
    LABEL_FUNCTIONS,
  );
});

test("each label function is its deployed definition plus only the display-label fallback", () => {
  const earlier = readdirSync(new URL("../supabase/migrations/", import.meta.url))
    .filter((file) => file.endsWith(".sql") && file < MIGRATION)
    .sort()
    .map((file) => read(`supabase/migrations/${file}`))
    .join("\n");
  for (const name of LABEL_FUNCTIONS) {
    const before = functionBody(earlier, name);
    const after = functionBody(migration, name);
    assert.ok(before.length > 200, `${name}: deployed definition not found`);
    assert.equal(
      (after.match(/public\.supply_request_item_display_label\((item|i)\)/g) ?? []).length,
      1,
      `${name}: exactly one label fallback`,
    );
    const reverted = after.replace(/, public\.supply_request_item_display_label\((item|i)\)/, "");
    assert.equal(reverted, before, `${name} changed beyond the label fallback`);
  }
});

test("only signed-in users may call the requester reads; every helper is internal", () => {
  assert.deepEqual(
    [
      ...code.matchAll(/GRANT EXECUTE ON FUNCTION public\.([a-z_]+)\([^)]*\)\s+TO ([a-z_, ]+);/g),
    ].map((m) => `${m[1]}:${m[2]}`),
    [
      "search_requestable_products:authenticated",
      "list_requestable_concept_products:authenticated",
      "list_requestable_certification_types:authenticated",
      "resolve_request_line_catalog_identities:authenticated",
    ],
  );
  for (const name of NEW_FUNCTIONS) {
    assert.match(
      code,
      new RegExp(
        `REVOKE ALL ON FUNCTION public\\.${name}\\([^)]*\\) FROM PUBLIC, anon, authenticated, service_role;`,
      ),
      `${name} keeps default privileges`,
    );
  }
  // Exactly the four public reads are SECURITY DEFINER, and each checks membership first.
  const definers = [...code.matchAll(/CREATE FUNCTION public\.([a-z_]+)\([\s\S]*?\nAS \$\$/g)]
    .filter((m) => /SECURITY DEFINER/.test(m[0]))
    .map((m) => m[1]);
  assert.deepEqual(definers, [
    "search_requestable_products",
    "list_requestable_concept_products",
    "list_requestable_certification_types",
    "resolve_request_line_catalog_identities",
  ]);
  for (const name of definers) {
    assert.match(
      functionBody(migration, name),
      /^\s*(DECLARE[\s\S]*?)?BEGIN\s+PERFORM public\.requester_assert_member\(_organization_id\);/,
      `${name} does not check membership first`,
    );
  }
});

test("no requester read touches prices, offers or purchase evidence", () => {
  const reads = NEW_FUNCTIONS.map((name) => functionBody(migration, name)).join("\n");
  for (const forbidden of [
    /vendor_offer/,
    /source_catalog_price/,
    /inventory_price_history/,
    /unit_price/,
    /\bprice_/,
    /currency/,
    /invoice/,
    /commitment/,
  ]) {
    assert.doesNotMatch(reads, forbidden, `a requester read references ${forbidden}`);
  }
  // Concepts come only from explicit links, never from product names.
  assert.doesNotMatch(reads, /INSERT INTO public\.catalog_/);
});

test("precheck and postcheck end with the exact fingerprint SELECT and never write", () => {
  for (const name of ["precheck.sql", "postcheck.sql"]) {
    const text = release(name);
    assert.ok(text.endsWith(select), `${name} does not end with the fingerprint`);
    assert.doesNotMatch(text, /^\\/m, `${name} has a psql meta-command`);
    assert.doesNotMatch(
      text,
      /^\s*(BEGIN|COMMIT|ROLLBACK)\s*;/im,
      `${name} has transaction control`,
    );
    assert.equal((text.match(/^DO \$phase7f2_(pre|post)check\$/gm) ?? []).length, 1);
    assert.doesNotMatch(text, /\b(INSERT|UPDATE|DELETE)\s+(INTO|FROM|public\.)/i, `${name} writes`);
  }
  assert.match(
    release("precheck.sql"),
    /Counts: functions 235,\n-- tables 65, indexes 245, policies 66, triggers 98/,
  );
  assert.match(
    release("postcheck.sql"),
    /functions 249, tables 65, indexes 245,\n-- policies 66, triggers 98/,
  );
});

test("the README documents scope, counts, release steps and what is deferred", () => {
  const readme = release("README.md");
  for (const phrase of [
    "235 → 249",
    "No table, column, index, policy, trigger or row changes",
    "Exact product only",
    "Same product, vendor may vary",
    "Preferred product, alternatives allowed",
    "Concept only",
    "re-checked at fulfillment",
    "7F.6",
    "phase7f2_release_check.sh",
    "phase7f2_mutation_check.sh",
    "phase7f2_benchmark.sh",
    "Rollback",
  ]) {
    assert.ok(readme.includes(phrase), `README is missing ${phrase}`);
  }
});
