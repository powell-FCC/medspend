#!/usr/bin/env node
// Generates supabase/release/phase7f2/precheck.sql and postcheck.sql from fingerprint.sql and
// two disposable databases. Never reads .env files or talks to a hosted project.
//
//   --pre  <port>  Postgres on 127.0.0.1 with every migration before 7F.2 (main d0fd776).
//   --post <port>  The same with 20261204180000_phase7f2_requester_discovery.sql applied.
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
const release = join(root, "supabase/release/phase7f2");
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
const CHANGED_FUNCTIONS = {
  // Phase 7E budget reads: grants unchanged (authenticated, service_role).
  list_financial_commitments: "secdef=true authenticated=true anon=false service_role=true public=false",
  get_budget_purchasing_overview: "secdef=true authenticated=true anon=false service_role=true public=false",
  get_budget_lineage: "secdef=true authenticated=true anon=false service_role=true public=false",
  // Phase 6C.3 notification read: service_role only.
  notification_request_items: "secdef=true authenticated=false anon=false service_role=true public=false",
};
const NEW_FUNCTIONS = {
  search_requestable_products: "secdef=true authenticated=true anon=false service_role=false public=false",
  list_requestable_concept_products: "secdef=true authenticated=true anon=false service_role=false public=false",
  list_requestable_certification_types: "secdef=true authenticated=true anon=false service_role=false public=false",
  resolve_request_line_catalog_identities: "secdef=true authenticated=true anon=false service_role=false public=false",
  supply_request_item_display_label: "secdef=false authenticated=false anon=false service_role=false public=false",
  requester_assert_member: "secdef=false authenticated=false anon=false service_role=false public=false",
  requester_concept_member_rows: "secdef=false authenticated=false anon=false service_role=false public=false",
  requester_concept_members: "secdef=false authenticated=false anon=false service_role=false public=false",
  requester_product_rows: "secdef=false authenticated=false anon=false service_role=false public=false",
  requester_product_attributes: "secdef=false authenticated=false anon=false service_role=false public=false",
  requester_product_certifications: "secdef=false authenticated=false anon=false service_role=false public=false",
  requester_certification_filter: "secdef=false authenticated=false anon=false service_role=false public=false",
  requester_product_availability: "secdef=false authenticated=false anon=false service_role=false public=false",
  requester_product_concepts: "secdef=false authenticated=false anon=false service_role=false public=false",
};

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
  if (section === "function") return key in CHANGED_FUNCTIONS || key in NEW_FUNCTIONS;
  if (section === "overloads") return key in NEW_FUNCTIONS;
  if (section === "count") return key === "public functions";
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
  if (before === after && section === "function" && name in CHANGED_FUNCTIONS)
    problems.push(`${name} did not change`);
}
for (const [name, access] of Object.entries(CHANGED_FUNCTIONS)) {
  if (!post.get(`function\t${name}`)?.endsWith(access))
    problems.push(`${name} access changed: ${post.get(`function\t${name}`)}`);
  if (post.get(`overloads\t${name}`) !== "1") problems.push(`${name} has overloads`);
}
for (const [name, access] of Object.entries(NEW_FUNCTIONS)) {
  if (pre.get(`function\t${name}`) !== "absent") problems.push(`${name} exists before`);
  if (!post.get(`function\t${name}`)?.endsWith(access))
    problems.push(`${name} access: ${post.get(`function\t${name}`)}`);
  if (post.get(`overloads\t${name}`) !== "1") problems.push(`${name} has overloads`);
}
// Data rows: identical (the migration writes no row). The 7F.1A reference certification type
// is stamped now() when each disposable database is built, so it is only compared by
// phase7f2_release_check.sh, before and after the migration on one database.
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

const precheck = `-- Phase 7F.2 production PRECHECK. Run BEFORE 20261204180000_phase7f2_requester_discovery.sql.
--
-- Safe for the Supabase SQL Editor: no psql meta-commands, no transaction control, and no
-- writes (one read-only DO block of assertions, then one SELECT). Paste the whole file and run
-- it once. psql users can run the same file:
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -At -F ' | ' -f supabase/release/phase7f2/precheck.sql > phase7f2_pre.txt
--
-- Success: the result grid shows the fingerprint rows. Download them as CSV (phase7f2_pre.csv).
-- STOP: any error.
--
-- Pins production at main d0fd776 (Phase 7F.1B): the search, discovery, catalog, adoption,
-- invoice-matching, request, offer, budget, notification, Price Intelligence and role functions; every catalog table and
-- the identity, invoice, price and request tables (columns, RLS, policies,
-- grants, indexes, constraints, triggers); PostgreSQL 15+. Counts: functions ${preCounts.functions},
-- tables ${preCounts.tables}, indexes ${preCounts.indexes}, policies ${preCounts.policies}, triggers ${preCounts.triggers}.
-- Generated by supabase/tests/support/phase7f2_release_generate.mjs; do not edit by hand.

DO $phase7f2_precheck$
DECLARE
  _mismatch text;
BEGIN
  IF to_regprocedure('public.search_requestable_products(uuid, text, text[], integer)') IS NOT NULL THEN
    RAISE EXCEPTION 'precheck: Phase 7F.2 objects already exist';
  END IF;
  IF NOT has_schema_privilege(current_user, 'public', 'CREATE')
     OR NOT pg_has_role(current_user, (SELECT proowner FROM pg_proc WHERE oid = 'public.get_budget_lineage(uuid, uuid)'::regprocedure), 'USAGE') THEN
    RAISE EXCEPTION 'precheck: % cannot replace the label functions', current_user;
  END IF;

${assertion(pre, "precheck")}
END
$phase7f2_precheck$;

${select}`;

const postcheck = `-- Phase 7F.2 production POSTCHECK. Run AFTER 20261204180000_phase7f2_requester_discovery.sql.
--
-- Safe for the Supabase SQL Editor: no psql meta-commands, no transaction control, and no
-- writes (one read-only DO block of assertions, then one SELECT). Paste the whole file and run
-- it once. psql users:
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -At -F ' | ' -f supabase/release/phase7f2/postcheck.sql > phase7f2_post.txt
--
-- Success: the result grid shows the fingerprint rows. Download them as CSV (phase7f2_post.csv)
-- and compare with the precheck (README.md lists the only lines that may differ).
-- STOP: any error.
--
-- Counts after the migration: functions ${postCounts.functions}, tables ${postCounts.tables}, indexes ${postCounts.indexes},
-- policies ${postCounts.policies}, triggers ${postCounts.triggers}.
-- Generated by supabase/tests/support/phase7f2_release_generate.mjs; do not edit by hand.

DO $phase7f2_postcheck$
DECLARE
  _mismatch text;
BEGIN
${assertion(post, "postcheck")}
END
$phase7f2_postcheck$;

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
