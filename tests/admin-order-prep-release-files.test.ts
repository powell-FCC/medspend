// Admin Order Prep listing guard: static checks of the migration and its release files. The
// behavior is proven on real Postgres by supabase/tests/admin_order_prep_listing_guard_behavior.sql
// and supabase/tests/admin_order_prep_release_check.sh.
import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync, readdirSync } from "node:fs";

const read = (path: string) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");
const release = (name: string) => read(`supabase/release/admin_order_prep/${name}`);
const MIGRATION = "20261211120000_admin_order_prep_listing_guard.sql";
const migration = read(`supabase/migrations/${MIGRATION}`);
const code = migration.replace(/--[^\n]*/g, "");
const fingerprint = release("fingerprint.sql");
const select = fingerprint.slice(fingerprint.indexOf("SELECT section, key, value FROM ("));
const topLevel = (sql: string) =>
  sql.replace(/--[^\n]*/g, "").replace(/(\$[a-z_]*\$)[\s\S]*?\1/g, "$$body$$");

test("the guard migration is the newest, after the client-TRUNCATE release", () => {
  const migrations = readdirSync(new URL("../supabase/migrations/", import.meta.url))
    .filter((name) => name.endsWith(".sql"))
    .sort();
  assert.equal(migrations.at(-1), MIGRATION);
  assert.equal(migrations.at(-2), "20261210120000_security_revoke_client_truncate.sql");
});

test("the migration only adds triggers and replaces one function, and writes no row", () => {
  const statements = topLevel(migration)
    .split(";")
    .map((s) => s.trim().replace(/\s+/g, " "))
    .filter(Boolean);
  for (const statement of statements)
    assert.match(
      statement,
      /^(BEGIN|COMMIT|DO \$body\$|CREATE OR REPLACE FUNCTION public\.(tg_guard_requested_vendor_listing|tg_guard_requested_catalog_listing|tg_lock_requested_listing|get_supply_request_inventory_identities)\(|REVOKE ALL ON FUNCTION public\.tg_[a-z_]+\(\) FROM PUBLIC, anon, authenticated|DROP TRIGGER IF EXISTS [a-z_]+ ON public\.(vendor_products|catalog_vendor_products|supply_request_items)|CREATE TRIGGER [a-z_]+ BEFORE)/,
      statement.slice(0, 80),
    );
  assert.doesNotMatch(
    code,
    /\b(?:INSERT INTO|UPDATE public\.[a-z_]+ SET|DELETE FROM|ALTER TABLE|CREATE TABLE|GRANT )/i,
  );
  assert.doesNotMatch(code, /CREATE\s+TEMP/i);
  // No request-line SKU snapshot column.
  assert.doesNotMatch(code, /ADD COLUMN/i);
});

test("the guard covers SKU, vendor and catalog link of a requested listing, for every role", () => {
  const vendorGuard = code.slice(
    code.indexOf("FUNCTION public.tg_guard_requested_vendor_listing"),
    code.indexOf("FUNCTION public.tg_guard_requested_catalog_listing"),
  );
  for (const column of ["vendor_sku", "vendor_id", "catalog_vendor_product_id"])
    assert.match(
      vendorGuard,
      new RegExp(`NEW\\.${column} IS (NOT )?DISTINCT FROM OLD\\.${column}`),
    );
  assert.match(
    vendorGuard,
    /line\.vendor_product_id = OLD\.id AND line\.organization_id = OLD\.organization_id/,
  );
  assert.match(vendorGuard, /lower\(btrim\(_catalog_sku\)\) <> lower\(btrim\(OLD\.vendor_sku\)\)/);
  assert.match(vendorGuard, /ERRCODE = '55000'/);
  assert.match(vendorGuard, /transaction_isolation/);
  assert.doesNotMatch(vendorGuard, /40001/);
  // No role exemption: not current_user, auth.role() or session_replication_role.
  assert.doesNotMatch(code, /current_user|auth\.role\(\)|session_replication_role|service_role/);
  assert.match(
    code,
    /CREATE TRIGGER vendor_products_guard_requested_listing\s+BEFORE UPDATE OF vendor_sku, vendor_id, catalog_vendor_product_id ON public\.vendor_products/,
  );
  assert.match(
    code,
    /CREATE TRIGGER catalog_vendor_products_guard_requested_listing\s+BEFORE UPDATE ON public\.catalog_vendor_products/,
  );
  assert.match(
    code,
    /CREATE TRIGGER supply_request_items_lock_requested_listing\s+BEFORE INSERT OR UPDATE OF vendor_product_id, catalog_vendor_product_id, organization_id/,
  );
  // The catalog guard also covers listings reached through an adopted organization listing.
  assert.match(code, /WHERE listing\.catalog_vendor_product_id = OLD\.id\) THEN/);
  assert.match(code, /OLD\.package_status <> 'verified'/);
});

test("archived inventory identities widen to admins only for items their requests reference", () => {
  const fn = code.slice(code.indexOf("FUNCTION public.get_supply_request_inventory_identities"));
  assert.match(
    fn,
    /item\.active\s+OR public\.has_org_role\(_organization_id, auth\.uid\(\), ARRAY\['owner'\]::public\.org_role\[\]\)/,
  );
  assert.match(
    fn,
    /public\.is_org_admin\(_organization_id, auth\.uid\(\)\)\s+AND EXISTS \(\s+SELECT 1 FROM public\.supply_request_items line\s+WHERE line\.organization_id = _organization_id AND line\.inventory_item_id = item\.id/,
  );
  assert.match(fn, /WHERE item\.organization_id = _organization_id/);
  assert.match(fn, /NOT public\.is_org_member\(_organization_id, auth\.uid\(\)\)/);
});

test("precheck and postcheck end with the exact fingerprint; all three are generated", () => {
  for (const name of ["precheck.sql", "postcheck.sql"]) {
    const file = release(name);
    assert.ok(file.endsWith(select), `${name} ends with the fingerprint`);
    assert.match(
      file,
      /Generated by supabase\/tests\/support\/admin_order_prep_release_generate\.sh/,
    );
    assert.doesNotMatch(
      topLevel(file),
      /\b(?:BEGIN|COMMIT|INSERT|UPDATE|DELETE|CREATE|DROP|ALTER)\b/,
    );
  }
  assert.match(release("precheck.sql"), /precheck: already applied/);
  assert.match(release("precheck.sql"), /client-TRUNCATE security release is not applied/);
  const rollback = release("rollback.sql");
  assert.match(rollback, /^BEGIN;$/m);
  assert.match(rollback, /^COMMIT;\s*$/m);
  assert.match(rollback, /DROP TRIGGER IF EXISTS vendor_products_guard_requested_listing/);
  assert.match(
    rollback,
    /CREATE OR REPLACE FUNCTION public\.get_supply_request_inventory_identities/,
  );
  assert.match(
    rollback,
    /item\.active OR public\.has_org_role\(_organization_id, auth\.uid\(\), ARRAY\['owner'\]::public\.org_role\[\]\)\)/,
  );
  assert.match(rollback, /RE-OPENS the finding/);
});

test("the README documents order, checks, compatibility and rollback limits", () => {
  const readme = release("README.md");
  for (const phrase of [
    MIGRATION,
    "precheck.sql",
    "postcheck.sql",
    "rollback.sql",
    "Expected differences",
    "Old application",
    "READ COMMITTED",
    "Rollback",
    "adds no column",
  ])
    assert.ok(readme.includes(phrase), phrase);
});
