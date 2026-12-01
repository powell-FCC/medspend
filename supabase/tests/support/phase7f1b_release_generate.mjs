#!/usr/bin/env node
// Generates supabase/release/phase7f1b/precheck.sql and postcheck.sql from fingerprint.sql and
// two disposable databases. Never reads .env files or talks to a hosted project.
//
//   --pre  <port>  Postgres on 127.0.0.1 with every migration before 7F.1B (main 0ec94af).
//   --post <port>  The same with 20261201120000_phase7f1b_vendor_offers_request_intent.sql applied.
//   --check        Do not write; exit 1 if the committed files differ from what would be written.
//
// Both files are an assertion DO block followed by the exact fingerprint SELECT. The DO block
// compares every structural fingerprint row (functions, overloads, setting, tables, policies,
// grants, indexes, constraints, triggers, counts) with the reviewed value read from those
// databases, and fails on any missing, extra or different row. Data rows (hashes, catalog
// shape, catalog scope) are not asserted: they are compared precheck -> postcheck by hand.
// Before writing, the generator proves that pre -> post changes exactly the documented objects.
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "../../..");
const release = join(root, "supabase/release/phase7f1b");
const args = process.argv.slice(2);
const option = (name) => {
  const index = args.indexOf(name);
  if (index < 0 || !args[index + 1]) throw new Error(`missing ${name} <port>`);
  return args[index + 1];
};
const prePort = option("--pre");
const postPort = option("--post");
const checkOnly = args.includes("--check");

const STRUCTURAL = [
  "function",
  "overloads",
  "setting",
  "table",
  "policies",
  "grants",
  "index",
  "constraint",
  "trigger",
  "count",
];
const CHANGED_FUNCTIONS = ["replace_supply_request_items"];
const NEW_FUNCTIONS = {
  record_vendor_offers: "secdef=true authenticated=false anon=false service_role=true public=false",
  withdraw_vendor_offers:
    "secdef=true authenticated=false anon=false service_role=true public=false",
  list_vendor_offers: "secdef=true authenticated=true anon=false service_role=false public=false",
  get_product_offer_context:
    "secdef=true authenticated=true anon=false service_role=false public=false",
  vendor_offer_rows: "secdef=false authenticated=false anon=false service_role=false public=false",
  vendor_offer_target:
    "secdef=false authenticated=false anon=false service_role=false public=false",
  organization_can_request_catalog_product:
    "secdef=false authenticated=false anon=false service_role=false public=false",
  tg_guard_vendor_offer_evidence:
    "secdef=false authenticated=false anon=false service_role=false public=false",
};
const ALTERED_TABLES = ["supply_request_items"];
const NEW_TABLES = ["vendor_offer_sources", "vendor_offers"];
const NEW_INDEXES_ON_EXISTING = [
  "supply_request_items_catalog_concept_idx",
  "supply_request_items_catalog_product_idx",
];
const NEW_CONSTRAINTS_ON_EXISTING = [
  "catalog_products.catalog_products_attributes_no_price",
  "supply_request_items.supply_request_items_catalog_concept_fk",
  "supply_request_items.supply_request_items_catalog_product_fk",
  "supply_request_items.supply_request_items_certification_codes_check",
];
const CHANGED_CONSTRAINTS = ["supply_request_items.supply_request_items_identity_check"];

const fingerprintFile = readFileSync(join(release, "fingerprint.sql"), "utf8");
const select = fingerprintFile.slice(fingerprintFile.indexOf("SELECT section, key, value FROM ("));

function fingerprintRows(port) {
  const out = execFileSync(
    "psql",
    [
      "-X",
      "-q",
      "-v",
      "ON_ERROR_STOP=1",
      "-U",
      "postgres",
      "-d",
      "postgres",
      "-At",
      "-F",
      "\t",
      "-c",
      select,
    ],
    {
      encoding: "utf8",
      maxBuffer: 64 * 1024 * 1024,
      env: {
        ...process.env,
        PGPASSWORD: "postgres",
        PGHOST: "127.0.0.1",
        PGPORT: port,
        PGOPTIONS: "-c client_min_messages=warning -c default_transaction_read_only=on",
      },
    },
  );
  const rows = new Map();
  for (const line of out.split("\n").filter(Boolean)) {
    const [section, key, value] = line.split("\t");
    rows.set(`${section}\t${key}`, value);
  }
  return rows;
}
const pre = fingerprintRows(prePort);
const post = fingerprintRows(postPort);
const structural = (rows) =>
  [...rows.entries()]
    .filter(([k]) => STRUCTURAL.includes(k.split("\t")[0]))
    .filter(([, v]) => v !== "absent")
    .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0));

// Prove pre -> post changes exactly the documented objects.
const expectedChange = (section, key) => {
  if (section === "function") return CHANGED_FUNCTIONS.includes(key) || key in NEW_FUNCTIONS;
  if (section === "overloads") return key in NEW_FUNCTIONS;
  if (section === "table") return ALTERED_TABLES.includes(key) || NEW_TABLES.includes(key);
  if (section === "policies" || section === "grants") return NEW_TABLES.includes(key);
  if (section === "index")
    return NEW_INDEXES_ON_EXISTING.includes(key) || NEW_TABLES.some((t) => key.startsWith(`${t}_`));
  if (section === "constraint" || section === "trigger")
    return (
      NEW_CONSTRAINTS_ON_EXISTING.includes(key) ||
      CHANGED_CONSTRAINTS.includes(key) ||
      NEW_TABLES.some((t) => key.startsWith(`${t}.`))
    );
  if (section === "count") return key !== "public policies";
  return false;
};
const problems = [];
for (const key of new Set([...pre.keys(), ...post.keys()])) {
  const [section, name] = key.split("\t");
  if (!STRUCTURAL.includes(section)) continue;
  const before = pre.get(key) ?? "absent";
  const after = post.get(key) ?? "absent";
  if (before !== after && !expectedChange(section, name))
    problems.push(`unexpected change ${section} ${name}: ${before} -> ${after}`);
  if (before === after && section === "function" && CHANGED_FUNCTIONS.includes(name))
    problems.push(`${name} did not change`);
}
for (const name of CHANGED_FUNCTIONS)
  if (
    !post
      .get(`function\t${name}`)
      ?.endsWith("secdef=true authenticated=false anon=false service_role=true public=false")
  )
    problems.push(`${name} access changed: ${post.get(`function\t${name}`)}`);
for (const [name, access] of Object.entries(NEW_FUNCTIONS)) {
  if (pre.get(`function\t${name}`) !== "absent") problems.push(`${name} exists before`);
  if (!post.get(`function\t${name}`)?.endsWith(access))
    problems.push(`${name} access: ${post.get(`function\t${name}`)}`);
  if (post.get(`overloads\t${name}`) !== "1") problems.push(`${name} has overloads`);
}
for (const name of CHANGED_CONSTRAINTS)
  if (pre.get(`constraint\t${name}`) === post.get(`constraint\t${name}`))
    problems.push(`${name} did not change`);
for (const name of NEW_TABLES) {
  if (pre.get(`table\t${name}`) !== "absent") problems.push(`${name} exists before the migration`);
  if (!post.get(`table\t${name}`)?.endsWith("rls=true")) problems.push(`${name} has no RLS`);
  if (post.get(`grants\t${name}`) !== "none")
    problems.push(`${name} grants: ${post.get(`grants\t${name}`)}`);
  if (post.get(`policies\t${name}`) !== "none")
    problems.push(`${name} policies: ${post.get(`policies\t${name}`)}`);
}
for (const name of [...NEW_INDEXES_ON_EXISTING])
  if (!post.has(`index\t${name}`)) problems.push(`index ${name} missing`);
for (const name of NEW_CONSTRAINTS_ON_EXISTING)
  if (!post.has(`constraint\t${name}`)) problems.push(`constraint ${name} missing`);
// Data rows: identical (the migration writes no row). The 7F.1A reference certification type
// is stamped now() when each disposable database is built, so it is only compared by
// phase7f1b_release_check.sh, before and after the migration on one database.
for (const key of new Set([...pre.keys(), ...post.keys()])) {
  const [section, name] = key.split("\t");
  if (name === "catalog_certification_types hash") continue;
  if (section === "rows" && pre.get(key) !== post.get(key)) problems.push(`rows ${name} changed`);
}
if (problems.length) {
  console.error(problems.join("\n"));
  process.exit(1);
}

const counts = (rows) =>
  Object.fromEntries(
    ["functions", "tables", "indexes", "policies", "triggers"].map((kind) => [
      kind,
      rows.get(`count\tpublic ${kind}`),
    ]),
  );
const preCounts = counts(pre);
const postCounts = counts(post);
const quote = (text) => text.replaceAll("'", "''");
const expectedValues = (rows) =>
  structural(rows)
    .map(([key, value], i, all) => {
      const [section, name] = key.split("\t");
      return `      ('${quote(section)}', '${quote(name)}', '${quote(value)}')${i < all.length - 1 ? "," : ""}`;
    })
    .join("\n");
const structuralSelect = select
  .replace(/\nORDER BY ord, section, key;\s*$/, "")
  .replace(/^SELECT section, key, value FROM \(/, "SELECT section, key, value FROM (");
const assertion = (
  rows,
  stage,
) => `  -- Every structural fingerprint row exactly as reviewed: nothing missing, extra or different.
  FOR _mismatch IN
    WITH expected(section, key, value) AS (VALUES
${expectedValues(rows)}
    ),
    actual AS (
      SELECT * FROM (
${structuralSelect
  .split("\n")
  .map((line) => `        ${line}`)
  .join("\n")}
      ) current_state
      WHERE section IN (${STRUCTURAL.map((s) => `'${s}'`).join(", ")}) AND value <> 'absent'
    )
    SELECT coalesce(e.section, a.section) || ' ' || coalesce(e.key, a.key) || ': expected '
      || coalesce(e.value, '(none)') || ', found ' || coalesce(a.value, '(none)')
    FROM expected e FULL JOIN actual a ON a.section = e.section AND a.key = e.key
    WHERE e.value IS DISTINCT FROM a.value
    ORDER BY 1
  LOOP
    RAISE EXCEPTION '${stage}: differs from the reviewed state: %', _mismatch;
  END LOOP;`;

const precheck = `-- Phase 7F.1B production PRECHECK. Run BEFORE 20261201120000_phase7f1b_vendor_offers_request_intent.sql.
--
-- Safe for the Supabase SQL Editor: no psql meta-commands, no transaction control, and no
-- writes (one read-only DO block of assertions, then one SELECT). Paste the whole file and run
-- it once. psql users can run the same file:
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -At -F ' | ' -f supabase/release/phase7f1b/precheck.sql > phase7f1b_pre.txt
--
-- Success: the result grid shows the fingerprint rows. Download them as CSV (phase7f1b_pre.csv).
-- STOP: any error.
--
-- Pins production at main 0ec94af (Phase 7F.1A): the search, discovery, catalog, adoption,
-- invoice-matching, request, Price Intelligence and role functions; every catalog table and
-- the identity, invoice, price and request tables (columns, RLS, policies,
-- grants, indexes, constraints, triggers); PostgreSQL 15+. Counts: functions ${preCounts.functions},
-- tables ${preCounts.tables}, indexes ${preCounts.indexes}, policies ${preCounts.policies}, triggers ${preCounts.triggers}.
-- Generated by supabase/tests/support/phase7f1b_release_generate.mjs; do not edit by hand.

DO $phase7f1b_precheck$
DECLARE
  _mismatch text;
BEGIN
  IF to_regclass('public.vendor_offers') IS NOT NULL OR to_regclass('public.vendor_offer_sources') IS NOT NULL
     OR to_regprocedure('public.record_vendor_offers(uuid, jsonb, jsonb, uuid)') IS NOT NULL THEN
    RAISE EXCEPTION 'precheck: Phase 7F.1B objects already exist';
  END IF;
  IF NOT has_schema_privilege(current_user, 'public', 'CREATE')
     OR NOT pg_has_role(current_user, (SELECT relowner FROM pg_class WHERE oid = 'public.supply_request_items'::regclass), 'USAGE') THEN
    RAISE EXCEPTION 'precheck: % cannot alter the request tables', current_user;
  END IF;

${assertion(pre, "precheck")}

  -- The migration refuses price-like attributes, so an existing one stops the release.
  IF EXISTS (SELECT 1 FROM public.catalog_products WHERE attributes ?| ARRAY[
    'price', 'prices', 'pricing', 'cost', 'msrp', 'list_price', 'unit_price', 'account_price',
    'wholesale_price', 'retail_price', 'promotional_price', 'subscription_price',
    'quote_price', 'discount', 'discounts', 'offer', 'offers']) THEN
    RAISE EXCEPTION 'precheck: a global product has a price attribute';
  END IF;
END
$phase7f1b_precheck$;

${select}`;

const postcheck = `-- Phase 7F.1B production POSTCHECK. Run AFTER 20261201120000_phase7f1b_vendor_offers_request_intent.sql.
--
-- Safe for the Supabase SQL Editor: no psql meta-commands, no transaction control, and no
-- writes (one read-only DO block of assertions, then one SELECT). Paste the whole file and run
-- it once. psql users:
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -At -F ' | ' -f supabase/release/phase7f1b/postcheck.sql > phase7f1b_post.txt
--
-- Success: the result grid shows the fingerprint rows. Download them as CSV (phase7f1b_post.csv)
-- and compare with the precheck (README.md lists the only lines that may differ).
-- STOP: any error.
--
-- Counts after the migration: functions ${postCounts.functions}, tables ${postCounts.tables}, indexes ${postCounts.indexes},
-- policies ${postCounts.policies}, triggers ${postCounts.triggers}.
-- Generated by supabase/tests/support/phase7f1b_release_generate.mjs; do not edit by hand.

DO $phase7f1b_postcheck$
DECLARE
  _mismatch text;
BEGIN
${assertion(post, "postcheck")}

  -- Nothing was backfilled or seeded.
  IF EXISTS (SELECT 1 FROM public.vendor_offer_sources) OR EXISTS (SELECT 1 FROM public.vendor_offers)
     OR EXISTS (SELECT 1 FROM public.supply_request_items
                WHERE substitution_policy IS NOT NULL OR catalog_product_id IS NOT NULL
                   OR catalog_concept_id IS NOT NULL OR required_certification_codes IS NOT NULL) THEN
    RAISE EXCEPTION 'postcheck: offers or request intent were written unexpectedly';
  END IF;
END
$phase7f1b_postcheck$;

${select}`;

let differs = false;
for (const [name, text] of [
  ["precheck.sql", precheck],
  ["postcheck.sql", postcheck],
]) {
  let current = "";
  try {
    current = readFileSync(join(release, name), "utf8");
  } catch {
    current = "";
  }
  if (checkOnly) {
    if (current !== text) {
      differs = true;
      console.error(`${name} differs from the generated file`);
    } else console.log(`${name} matches the generated file`);
  } else if (current !== text) {
    writeFileSync(join(release, name), text);
    console.log(`wrote ${name}`);
  } else console.log(`${name} unchanged`);
}
console.log(`counts pre ${JSON.stringify(preCounts)} post ${JSON.stringify(postCounts)}`);
process.exit(differs ? 1 : 0);
