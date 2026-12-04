// Phase 7F.1B: static checks of the migration and its release files.
import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const read = (path: string) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");
const release = (name: string) => read(`supabase/release/phase7f1b/${name}`);
const migration = read(
  "supabase/migrations/20261201120000_phase7f1b_vendor_offers_request_intent.sql",
);
const fingerprint = release("fingerprint.sql");
const select = fingerprint.slice(fingerprint.indexOf("SELECT section, key, value FROM ("));
const code = migration.replace(/--[^\n]*/g, "");
const writer = (sql: string) => {
  const start = sql.indexOf("CREATE OR REPLACE FUNCTION public.replace_supply_request_items(");
  assert.ok(start > 0, "replace_supply_request_items not found");
  return sql.slice(start, sql.indexOf("\n$$;", start));
};

test("the migration is one additive transaction with a preflight", () => {
  assert.equal((code.match(/^BEGIN;$/gm) ?? []).length, 1);
  assert.equal((code.match(/^COMMIT;$/gm) ?? []).length, 1);
  assert.ok(code.trimEnd().endsWith("COMMIT;"), "nothing may follow COMMIT");
  assert.match(code, /Phase 7F\.1B objects already exist unexpectedly/);
  assert.doesNotMatch(code, /\bDROP\s+(TABLE|COLUMN|INDEX|FUNCTION|POLICY|TRIGGER)\b/i);
  assert.deepEqual(
    [...code.matchAll(/DROP CONSTRAINT ([a-z_]+)/g)].map((m) => m[1]),
    ["supply_request_items_identity_check"],
  );
  assert.doesNotMatch(code, /CREATE\s+TEMP|\bTRUNCATE\b|CREATE POLICY/i);
});

test("the request-line writer is the Phase 7F.1A definition plus only marked additions", () => {
  const stripped = writer(migration)
    .replace(/^ *-- Phase 7F\.1B: begin\n[\s\S]*?^ *-- Phase 7F\.1B: end\n/gm, "")
    .replace(/^.*-- Phase 7F\.1B: lines with a policy were checked above\n/m, "")
    // The column and value lists gain a comma before their marked additions.
    .replace("      unit,\n    ) VALUES", "      unit\n    ) VALUES")
    .replace("      _unit,\n    );", "      _unit\n    );")
    .replace(/\n\n\n/g, "\n\n");
  const original = writer(
    read("supabase/migrations/20261125120000_phase7f1a_core_catalog_foundation.sql"),
  );
  const compact = (sql: string) => sql.replace(/\n\s*\n/g, "\n");
  assert.equal(compact(stripped), compact(original));
});

test("only request lines, offers and offer sources are ever written", () => {
  const written = [
    ...code.matchAll(/\b(?:INSERT INTO|UPDATE|DELETE FROM)\s+public\.([a-z_]+)/g),
  ].map((m) => m[1]);
  assert.deepEqual([...new Set(written)].sort(), [
    "supply_request_items",
    "supply_requests",
    "vendor_offer_sources",
    "vendor_offers",
  ]);
  assert.deepEqual([...code.matchAll(/ALTER TABLE public\.([a-z_]+)/g)].map((m) => m[1]).sort(), [
    "catalog_products",
    "supply_request_items",
    "vendor_offer_sources",
    "vendor_offers",
  ]);
  assert.deepEqual(
    [...code.matchAll(/CREATE OR REPLACE FUNCTION public\.([a-z_]+)\(/g)].map((m) => m[1]),
    ["replace_supply_request_items"],
  );
  // Purchase evidence is only read, through the Phase 6B.1 function (comments may name it).
  const statements = code.replace(/COMMENT ON [\s\S]*?';\n/g, "");
  assert.ok(!/inventory_price_history/.test(statements), "price history is used directly");
  assert.ok(!/FUNCTION public\.price_/.test(statements), "a price function is redefined");
});

test("offers are unreachable except through the guarded functions", () => {
  assert.match(
    code,
    /REVOKE ALL PRIVILEGES ON TABLE public\.vendor_offer_sources, public\.vendor_offers\s+FROM PUBLIC, anon, authenticated, service_role;/,
  );
  assert.doesNotMatch(code, /GRANT [^;]* ON (TABLE )?public\.vendor_offer/);
  assert.deepEqual(
    [...code.matchAll(/GRANT EXECUTE ON FUNCTION public\.([a-z_]+)\([^)]*\)\s+TO ([a-z_]+);/g)].map(
      (m) => `${m[1]}:${m[2]}`,
    ),
    [
      "record_vendor_offers:service_role",
      "withdraw_vendor_offers:service_role",
      "list_vendor_offers:authenticated",
      "get_product_offer_context:authenticated",
    ],
  );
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
    assert.equal((text.match(/^DO \$phase7f1b_(pre|post)check\$/gm) ?? []).length, 1);
    assert.doesNotMatch(text, /\b(INSERT|UPDATE|DELETE)\s+(INTO|FROM|public\.)/i, `${name} writes`);
  }
  assert.match(
    release("precheck.sql"),
    /functions 227,\n-- tables 63, indexes 233, policies 66, triggers 96/,
  );
  assert.match(
    release("postcheck.sql"),
    /functions 235, tables 65, indexes 245,\n-- policies 66, triggers 98/,
  );
});

test("the README separates the four facts and documents the release", () => {
  const readme = release("README.md");
  for (const phrase of [
    "**Historical price** | Actual posted purchase evidence",
    "**Vendor offer** | Commercial evidence from a current or source-specific vendor channel",
    "**Catalog identity** | Which product or listing something is",
    "**Request intent** | What level of substitution or discretion the requester permits",
    "227 → 235",
    "63 → 65",
    "233 → 245",
    "96 → 98",
    "Intent guard for older clients",
  ]) {
    assert.ok(readme.includes(phrase), `README is missing ${phrase}`);
  }
});
