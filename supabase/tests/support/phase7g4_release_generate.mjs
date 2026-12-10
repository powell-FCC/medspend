#!/usr/bin/env node
// Generates supabase/release/phase7g4/precheck.sql, postcheck.sql and rollback.sql from
// fingerprint.sql and two disposable databases. Never reads .env files or talks to a hosted
// project.
//
//   --pre  <port>  Postgres on 127.0.0.1 with every migration before 7G.4 (main 1e3c59f).
//   --post <port>  The same with 20261208120000_phase7g4_inventory_count_review.sql applied.
//   --check        Do not write; exit 1 if the committed files differ from what would be written.
//
// precheck/postcheck are an assertion DO block followed by the exact fingerprint SELECT. The
// DO block compares every structural fingerprint row (functions, overloads, setting, tables,
// policies, grants, indexes, constraints, triggers, counts, stock entry points) with the
// reviewed value read from those databases and fails on any missing, extra or different row;
// it also requires every integrity row to read 0. Data rows (hashes, review state) are not
// asserted: they are compared precheck -> postcheck.
//
// rollback.sql restores the six replaced functions to their exact pre-7G.4 definitions (read
// from the pre database with pg_get_functiondef, so precheck passes again byte for byte) and
// drops every 7G.4 object. It refuses to run once any count has been evaluated: from then on
// the old functions would present held differences as applied corrections (README.md,
// "Rollback").
//
// Before writing, the generator proves that pre -> post changes exactly the documented objects.
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "../../..");
const release = join(root, "supabase/release/phase7g4");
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
  "stock entry point",
];
const CLIENT = "secdef=true authenticated=true anon=false service_role=true public=false";
const INTERNAL_DEFINER =
  "secdef=true authenticated=false anon=false service_role=false public=false";
const INTERNAL = "secdef=false authenticated=false anon=false service_role=false public=false";

// Replaced in place: same signature, same grants.
const CHANGED_FUNCTIONS = {
  "submit_inventory_count(uuid,uuid,jsonb,text)": CLIENT,
  "inventory_count_summary(uuid,boolean)": null,
  "get_inventory_count_location(uuid,uuid)": CLIENT,
  "tg_guard_inventory_location()": null,
  "list_inventory_count_history(uuid,uuid,uuid,boolean,timestamp with time zone,timestamp with time zone,integer,timestamp with time zone,uuid)":
    CLIENT,
  "get_inventory_count_session(uuid,uuid)": CLIENT,
};
const NEW_FUNCTIONS = {
  "submit_inventory_count(uuid,uuid,jsonb,text,jsonb)": CLIENT,
  "preview_inventory_count(uuid,uuid,jsonb)": CLIENT,
  "decide_inventory_count_lines(uuid,uuid[],text,text,boolean,text,jsonb)": CLIENT,
  "list_inventory_count_review_queue(uuid,uuid,integer,timestamp with time zone,uuid)": CLIENT,
  "get_inventory_count_review_summary(uuid)": CLIENT,
  "get_inventory_count_review_summaries(uuid,uuid[])": CLIENT,
  "list_inventory_count_review_history(uuid,boolean,integer,timestamp with time zone,uuid)": CLIENT,
  "list_my_inventory_count_reviews(uuid,integer)": CLIENT,
  "inventory_count_submit(uuid,uuid,jsonb,text,jsonb,boolean)": null,
  "inventory_count_review_evaluate(uuid,uuid,uuid,numeric,numeric,timestamp with time zone)": null,
  "inventory_count_decision_replay(uuid,text,text)": null,
  "inventory_count_line_state(text,text)": null,
  "inventory_count_line_applied(text,text)": null,
  "tg_guard_inventory_count_review()": null,
  "tg_check_inventory_count_decision()": null,
};
const NEW_TABLES = ["inventory_count_line_evaluations", "inventory_count_line_decisions"];
// Client-callable functions whose body can change stock that 7G.4 adds to the reviewed set.
const NEW_STOCK_ENTRY_POINTS = [
  "submit_inventory_count(uuid,uuid,jsonb,text,jsonb)",
  "decide_inventory_count_lines(uuid,uuid[],text,text,boolean,text,jsonb)",
];

const normalize = (signature) => signature.replace(/^public\./, "").replace(/,\s+/g, ",");
const fingerprintFile = readFileSync(join(release, "fingerprint.sql"), "utf8");
const select = fingerprintFile.slice(fingerprintFile.indexOf("SELECT section, key, value FROM ("));

function psql(port, sql) {
  return execFileSync(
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
      sql,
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
}
function fingerprintRows(port) {
  const rows = new Map();
  for (const line of psql(port, select).split("\n").filter(Boolean)) {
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

const findFunction = (rows, signature) =>
  [...rows.entries()].find(
    ([k]) => k.startsWith("function\t") && normalize(k.split("\t")[1]) === signature,
  );
const newTableObject = (section, name) =>
  ["table", "policies", "grants"].includes(section)
    ? NEW_TABLES.includes(name)
    : section === "index" || section === "constraint" || section === "trigger"
      ? NEW_TABLES.some((t) => name.startsWith(`${t}`))
      : false;

const expectedChange = (section, name) => {
  if (section === "function") {
    const sig = normalize(name);
    return sig in CHANGED_FUNCTIONS || sig in NEW_FUNCTIONS;
  }
  if (section === "overloads") return true; // every listed name is a 7G.4 name; checked below
  if (section === "count")
    return ["public functions", "public tables", "public indexes", "public triggers"].includes(
      name,
    );
  if (section === "stock entry point") return NEW_STOCK_ENTRY_POINTS.includes(normalize(name));
  return newTableObject(section, name);
};
const problems = [];
for (const key of new Set([...pre.keys(), ...post.keys()])) {
  const [section, name] = key.split("\t");
  if (!STRUCTURAL.includes(section)) continue;
  const before = pre.get(key) ?? "absent";
  const after = post.get(key) ?? "absent";
  if (before !== after && !expectedChange(section, name))
    problems.push(`unexpected change ${section} ${name}: ${before} -> ${after}`);
}
for (const [signature, access] of Object.entries(CHANGED_FUNCTIONS)) {
  const before = findFunction(pre, signature);
  const after = findFunction(post, signature);
  if (!before || !after) {
    problems.push(`${signature} missing before or after`);
    continue;
  }
  if (before[1] === after[1]) problems.push(`${signature} did not change`);
  const accessOf = (value) => value.slice(value.indexOf(" secdef="));
  if (accessOf(before[1]) !== accessOf(after[1]))
    problems.push(`${signature} access changed: ${after[1]}`);
  if (access && !after[1].endsWith(access)) problems.push(`${signature} access: ${after[1]}`);
}
for (const [signature, access] of Object.entries(NEW_FUNCTIONS)) {
  if (findFunction(pre, signature)) problems.push(`${signature} exists before`);
  const after = findFunction(post, signature);
  if (!after) problems.push(`${signature} missing after`);
  else if (access && !after[1].endsWith(access)) problems.push(`${signature} access: ${after[1]}`);
  else if (!access && /authenticated=true|anon=true|public=true/.test(after[1]))
    problems.push(`${signature} is client-callable: ${after[1]}`);
}
if (
  pre.get("overloads\tsubmit_inventory_count") !== "1" ||
  post.get("overloads\tsubmit_inventory_count") !== "2"
)
  problems.push("submit_inventory_count should go from 1 overload to 2");
for (const [key, value] of post) {
  const [section, name] = key.split("\t");
  if (section === "overloads" && name !== "submit_inventory_count" && value !== "1")
    problems.push(`${name} has ${value} overloads after`);
  if (section === "integrity" && value !== "0") problems.push(`integrity ${name} = ${value} after`);
  if (section === "review" && !["0", "none"].includes(value))
    problems.push(`review ${name} = ${value} after`);
}
for (const table of NEW_TABLES) {
  if (!post.get(`table\t${table}`)?.endsWith("rls=true")) problems.push(`${table} has no RLS`);
  if (post.get(`policies\t${table}`) !== "none") problems.push(`${table} has policies`);
  if (post.get(`grants\t${table}`) !== "service_role=SELECT")
    problems.push(`${table} grants: ${post.get(`grants\t${table}`)}`);
}
for (const [key, value] of pre) {
  const [section, name] = key.split("\t");
  if (section === "integrity" && value !== "0" && value !== "absent")
    problems.push(`integrity ${name} = ${value} before`);
  if (section === "rows" && post.get(key) !== value && !NEW_TABLES.some((t) => name.startsWith(t)))
    problems.push(`rows ${name} changed`);
}
const entryPoints = [...post.entries()].filter(([k]) => k.startsWith("stock entry point\t"));
for (const [key, value] of entryPoints)
  if (!value.startsWith("secdef=true"))
    problems.push(`stock entry point ${key.split("\t")[1]} is not SECURITY DEFINER`);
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
const structuralSelect = select.replace(/\nORDER BY ord, section, key;\s*$/, "");
const indent = (text, prefix) =>
  text
    .split("\n")
    .map((line) => `${prefix}${line}`)
    .join("\n");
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
${indent(structuralSelect, "        ")}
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
  END LOOP;

  -- Stock integrity: every integrity row must read 0 (or 'absent' before 7G.4 exists).
  FOR _mismatch IN
    SELECT key || ' = ' || value FROM (
${indent(structuralSelect, "      ")}
    ) current_state
    WHERE section = 'integrity' AND value NOT IN ('0', 'absent')
    ORDER BY 1
  LOOP
    RAISE EXCEPTION '${stage}: stock integrity: %', _mismatch;
  END LOOP;`;

const precheck = `-- Phase 7G.4 production PRECHECK. Run BEFORE 20261208120000_phase7g4_inventory_count_review.sql.
--
-- Safe for the Supabase SQL Editor: no psql meta-commands, no transaction control, and no
-- writes (one read-only DO block of assertions, then one SELECT). Paste the whole file and run
-- it once. psql users can run the same file:
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -At -F ' | ' -f supabase/release/phase7g4/precheck.sql > phase7g4_pre.txt
--
-- Success: the result grid shows the fingerprint rows. Download them as CSV (phase7g4_pre.csv).
-- STOP: any error.
--
-- Pins production at main 1e3c59f (Phase 7F.2): every inventory, count, transfer, receiving,
-- replenishment, location, removal and role function; the inventory, membership, receipt,
-- removal and invoice tables (columns, RLS, policies, grants, indexes, constraints,
-- triggers); every client-callable function that can change stock; stock integrity (no
-- negative balance, item totals equal their balances); PostgreSQL 15+. Counts: functions
-- ${preCounts.functions}, tables ${preCounts.tables}, indexes ${preCounts.indexes}, policies ${preCounts.policies}, triggers ${preCounts.triggers}.
-- Generated by supabase/tests/support/phase7g4_release_generate.mjs; do not edit by hand.

DO $phase7g4_precheck$
DECLARE
  _mismatch text;
BEGIN
  IF to_regclass('public.inventory_count_line_evaluations') IS NOT NULL
     OR to_regprocedure('public.submit_inventory_count(uuid, uuid, jsonb, text, jsonb)') IS NOT NULL THEN
    RAISE EXCEPTION 'precheck: Phase 7G.4 objects already exist';
  END IF;
  IF NOT has_schema_privilege(current_user, 'public', 'CREATE')
     OR NOT pg_has_role(current_user, (SELECT proowner FROM pg_proc WHERE oid = 'public.submit_inventory_count(uuid, uuid, jsonb, text)'::regprocedure), 'USAGE') THEN
    RAISE EXCEPTION 'precheck: % cannot replace the count functions', current_user;
  END IF;

${assertion(pre, "precheck")}
END
$phase7g4_precheck$;

${select}`;

const postcheck = `-- Phase 7G.4 production POSTCHECK. Run AFTER 20261208120000_phase7g4_inventory_count_review.sql.
--
-- Safe for the Supabase SQL Editor: no psql meta-commands, no transaction control, and no
-- writes (one read-only DO block of assertions, then one SELECT). Paste the whole file and run
-- it once. psql users:
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -At -F ' | ' -f supabase/release/phase7g4/postcheck.sql > phase7g4_post.txt
--
-- Success: the result grid shows the fingerprint rows. Download them as CSV (phase7g4_post.csv)
-- and compare with the precheck (README.md lists the only lines that may differ).
-- STOP: any error.
--
-- It also passes later, after real counts and reviews: structure must stay exactly as
-- reviewed and every integrity row must read 0; data and review rows are informational.
-- Counts after the migration: functions ${postCounts.functions}, tables ${postCounts.tables}, indexes ${postCounts.indexes},
-- policies ${postCounts.policies}, triggers ${postCounts.triggers}.
-- Generated by supabase/tests/support/phase7g4_release_generate.mjs; do not edit by hand.

DO $phase7g4_postcheck$
DECLARE
  _mismatch text;
BEGIN
${assertion(post, "postcheck")}
END
$phase7g4_postcheck$;

${select}`;

// Rollback: the exact pre-7G.4 definitions and comments of the replaced functions.
const restore = Object.keys(CHANGED_FUNCTIONS)
  .map((signature) => {
    const regproc = `public.${signature}`;
    const definition = psql(
      prePort,
      `SELECT pg_get_functiondef('${regproc}'::regprocedure)`,
    ).replace(/\n$/, "");
    const comment = psql(
      prePort,
      `SELECT obj_description('${regproc}'::regprocedure, 'pg_proc')`,
    ).replace(/\n$/, "");
    return `${definition};\nCOMMENT ON FUNCTION ${regproc} IS ${comment ? `$comment$${comment}$comment$` : "NULL"};`;
  })
  .join("\n\n");
const dropFunctions = (signatures) =>
  signatures.map((signature) => `DROP FUNCTION public.${signature};`).join("\n");
const clientNew = Object.keys(NEW_FUNCTIONS).filter((s) => NEW_FUNCTIONS[s]);
const internalNew = Object.keys(NEW_FUNCTIONS).filter(
  (s) => !NEW_FUNCTIONS[s] && !s.startsWith("tg_"),
);
const triggerNew = Object.keys(NEW_FUNCTIONS).filter((s) => s.startsWith("tg_"));
const rollback = `-- Phase 7G.4 ROLLBACK (database). Only for use BEFORE any count has been submitted under
-- 7G.4. Read README.md, "Rollback", first: once a count has been evaluated this file refuses
-- to run, and the only safe rollback is the application alone.
--
-- One transaction, like a migration: paste the whole file into the SQL Editor and run it once.
-- The Editor shows its "destructive operations" prompt (DROP TABLE / DROP FUNCTION); that is
-- expected. Then run precheck.sql: it must pass, proving every pre-7G.4 definition, grant and
-- count is back.
--
-- Order: the six replaced functions are restored first (so nothing calls a 7G.4 object), then
-- the new functions, then the two review tables (their triggers go with them), then the
-- trigger functions.
-- Generated by supabase/tests/support/phase7g4_release_generate.mjs from the reviewed pre-7G.4
-- database; do not edit by hand.

BEGIN;

DO $phase7g4_rollback$
BEGIN
  IF to_regclass('public.inventory_count_line_evaluations') IS NULL THEN
    RAISE EXCEPTION 'rollback: Phase 7G.4 is not applied';
  END IF;
  IF EXISTS (SELECT 1 FROM public.inventory_count_line_evaluations)
     OR EXISTS (SELECT 1 FROM public.inventory_count_line_decisions) THEN
    RAISE EXCEPTION 'rollback: counts have been evaluated under 7G.4; the database must not be rolled back (README.md, "Rollback")';
  END IF;
END
$phase7g4_rollback$;

${restore}

${dropFunctions(clientNew)}
${dropFunctions(internalNew)}
DROP TABLE public.inventory_count_line_decisions;
DROP TABLE public.inventory_count_line_evaluations;
${dropFunctions(triggerNew)}

COMMIT;
`;

let differs = false;
for (const [name, text] of [
  ["precheck.sql", precheck],
  ["postcheck.sql", postcheck],
  ["rollback.sql", rollback],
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
console.log(
  `stock entry points after: ${entryPoints.map(([k]) => normalize(k.split("\t")[1]).replace(/\(.*/, "")).join(", ")}`,
);
process.exit(differs ? 1 : 0);
