#!/usr/bin/env node
// Generates supabase/release/phase7g1/precheck.sql, postcheck.sql and rollback.sql from
// fingerprint.sql and two disposable databases. Never reads .env files or talks to a hosted
// project.
//
//   --pre  <port>[/<database>]  Postgres on 127.0.0.1 with every migration before 7G.1 (main 4ebd998).
//   --post <port>[/<database>]  The same with 20261214120000_phase7g1_staff_locations.sql applied.
//   --check        Do not write; exit 1 if the committed files differ from what would be written.
//
// precheck/postcheck are an assertion DO block followed by the exact fingerprint SELECT. The
// DO block compares every structural fingerprint row (functions, overloads, setting, tables,
// policies, grants, indexes, constraints, triggers, counts, stock entry points) with the
// reviewed value read from those databases and fails on any missing, extra or different row;
// it also requires every integrity row to read 0. Data rows (hashes, review state) are not
// asserted: they are compared precheck -> postcheck.
//
// rollback.sql restores the replaced functions, constraints and index to their exact pre-7G.1
// definitions (read from the pre database, so precheck passes again byte for byte) and drops
// every 7G.1 object. It refuses to run once anything was done under 7G.1 (README.md, "Rollback").
//
// Before writing, the generator proves that pre -> post changes exactly the documented objects.
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "../../..");
const release = join(root, "supabase/release/phase7g1");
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
  "create_inventory_location(uuid,text,text)": CLIENT,
  "decide_inventory_count_lines(uuid,uuid[],text,text,boolean,text,jsonb)": CLIENT,
  "get_inventory_count_location(uuid,uuid)": CLIENT,
  "get_inventory_overview(uuid,integer)": CLIENT,
  "issue_inventory_location_label(uuid,uuid)": CLIENT,
  "list_inventory_location_count_status(uuid)": CLIENT,
  "move_inventory_stock(uuid,uuid,uuid,uuid,numeric,text,text)": CLIENT,
  "preview_inventory_count(uuid,uuid,jsonb)": CLIENT,
  "replace_inventory_location_labels(uuid,uuid)": CLIENT,
  "resolve_inventory_count_label(text)": CLIENT,
  "revoke_inventory_location_labels(uuid,uuid)": CLIENT,
  "set_inventory_location_active(uuid,uuid,boolean)": CLIENT,
  "set_inventory_replenishment_rule(uuid,uuid,uuid,numeric,numeric,timestamp with time zone)":
    CLIENT,
  "set_inventory_replenishment_rule_enabled(uuid,uuid,boolean,timestamp with time zone)": CLIENT,
  "update_inventory_location(uuid,uuid,text,text)": CLIENT,
  "inventory_count_review_evaluate(uuid,uuid,uuid,numeric,numeric,timestamp with time zone)": null,
  "inventory_count_submit(uuid,uuid,jsonb,text,jsonb,boolean)": null,
  "inventory_countable_balances(uuid,uuid)": null,
};
const NEW_FUNCTIONS = {
  "approve_inventory_count_lines_as_additional(uuid,uuid[],text,boolean,text,jsonb)": CLIENT,
  "archive_inventory_location(uuid,uuid,uuid,text)": CLIENT,
  "assign_inventory_location_items(uuid,uuid,uuid[])": CLIENT,
  "create_inventory_location(uuid,text,text,uuid,text,text)": CLIENT,
  "get_inventory_location_home(uuid,uuid)": CLIENT,
  "list_inventory_additional_stock_approvals(uuid,integer,timestamp with time zone)": CLIENT,
  "list_inventory_count_gain_checks(uuid,uuid[])": CLIENT,
  "list_inventory_count_relocations(uuid,integer,timestamp with time zone)": CLIENT,
  "list_inventory_item_requests(uuid,text,integer,timestamp with time zone)": CLIENT,
  "list_inventory_location_events(uuid,uuid,integer,timestamp with time zone)": CLIENT,
  "list_inventory_location_tree(uuid,boolean)": CLIENT,
  "put_away_inventory_stock(uuid,uuid,uuid,numeric,text)": CLIENT,
  "reconcile_inventory_count_lines(uuid,uuid[],uuid[],text,boolean,text,jsonb)": CLIENT,
  "request_inventory_item(uuid,uuid,text,text,text)": CLIENT,
  "resolve_inventory_item_request(uuid,uuid,text,uuid,boolean,text,text)": CLIENT,
  "search_inventory_stock(uuid,text,uuid,boolean,integer,integer)": CLIENT,
  "set_inventory_location_parent(uuid,uuid,uuid)": CLIENT,
  "unassign_inventory_location_item(uuid,uuid,uuid,boolean)": CLIENT,
  "update_inventory_location_details(uuid,uuid,text,text,text)": CLIENT,
  "inventory_assert_admin(uuid)": null,
  "inventory_assert_member(uuid)": null,
  "inventory_assign_location_item(uuid,uuid,uuid,text,org_role)": null,
  "inventory_count_confirmation(uuid,uuid,uuid,numeric,jsonb,timestamp with time zone)": null,
  "inventory_count_entry_needed(uuid,uuid,uuid,timestamp with time zone)": null,
  "inventory_count_gain_recount(uuid,integer)": null,
  "inventory_count_gains_moved(uuid,uuid,jsonb,boolean)": null,
  "inventory_item_history(uuid,uuid,timestamp with time zone,timestamp with time zone)": null,
  "inventory_linkable_losses(uuid,uuid,uuid)": null,
  "inventory_location_event(uuid,uuid,text,uuid,jsonb,org_role)": null,
  "inventory_location_path(uuid,uuid)": null,
  "inventory_lock_location_tree(uuid)": null,
  "inventory_open_loss_places(uuid,uuid,uuid,timestamp with time zone)": null,
  "inventory_place_names(uuid,uuid[])": null,
  "inventory_recorded_elsewhere(uuid,uuid,uuid)": null,
  "inventory_transfer_internal(uuid,uuid,uuid,uuid,numeric,text,text,org_role)": null,
  "inventory_unassigned_left_at(uuid,uuid)": null,
  "inventory_unassigned_quantity(uuid,uuid)": null,
  "inventory_uncounted_receivers(uuid,uuid,uuid,timestamp with time zone,timestamp with time zone)":
    null,
  "tg_check_inventory_count_gain_decision()": null,
  "tg_guard_inventory_count_gain()": null,
  "tg_guard_inventory_count_relocation()": null,
  "tg_guard_inventory_item_request()": null,
  "tg_guard_inventory_location_event()": null,
  "tg_guard_inventory_location_item()": null,
  "tg_guard_inventory_location_tree()": null,
  "tg_record_removed_inventory_receipt()": null,
  "tg_stamp_inventory_balance_decrease()": null,
};
const NEW_TABLES = [
  "inventory_location_items",
  "inventory_location_events",
  "inventory_item_requests",
  "inventory_count_relocations",
];
// Structural rows of existing tables that 7G.1 changes, adds or drops.
const CHANGED_OBJECTS = {
  table: [
    "inventory_locations",
    "inventory_count_line_decisions",
    "inventory_count_line_evaluations",
    "inventory_location_balances",
  ],
  index: [
    "inventory_locations_org_name_uq",
    "inventory_locations_parent_idx",
    "inventory_locations_sibling_name_uq",
  ],
  constraint: [
    "inventory_count_line_decisions.inventory_count_line_decisions_additional_stock_check",
    "inventory_count_line_decisions.inventory_count_line_decisions_gain_evidence_check",
    "inventory_count_line_decisions.inventory_count_line_decisions_recorded_elsewhere_check",
    "inventory_count_line_decisions.inventory_count_line_decisions_unassigned_quantity_check",
    "inventory_count_line_evaluations.inventory_count_line_evaluations_confirmed_check",
    "inventory_count_line_evaluations.inventory_count_line_evaluations_rule_codes_check",
    "inventory_count_line_evaluations.inventory_count_line_evaluations_rule_u_version_check",
    "inventory_count_line_evaluations.inventory_count_line_evaluations_rule_version_check",
    "inventory_locations.inventory_locations_active_unstamped",
    "inventory_locations.inventory_locations_archived_by_fkey",
    "inventory_locations.inventory_locations_created_by_fkey",
    "inventory_locations.inventory_locations_location_type_check",
    "inventory_locations.inventory_locations_parent_fk",
    "inventory_locations.inventory_locations_parent_not_self",
    "inventory_locations.inventory_locations_unassigned_root",
    "inventory_transfers.inventory_transfers_source_check",
  ],
  trigger: [
    "inventory_adjustments.inventory_adjustments_receipt_removed",
    "inventory_adjustments.inventory_adjustments_unassigned_gain_guard",
    "inventory_count_line_decisions.inventory_count_line_decisions_unassigned_gain",
    "inventory_location_balances.inventory_location_balances_stamp_decrease",
    "inventory_locations.inventory_locations_tree_guard",
  ],
};
// Client-callable functions that can reach a stock table and were not in the 7G.4 set. The
// assignment and rule functions only ever create a zero balance row.
const NEW_STOCK_ENTRY_POINTS = [
  "approve_inventory_count_lines_as_additional(uuid,uuid[],text,boolean,text,jsonb)",
  "archive_inventory_location(uuid,uuid,uuid,text)",
  "assign_inventory_location_items(uuid,uuid,uuid[])",
  "put_away_inventory_stock(uuid,uuid,uuid,numeric,text)",
  "reconcile_inventory_count_lines(uuid,uuid[],uuid[],text,boolean,text,jsonb)",
  "resolve_inventory_item_request(uuid,uuid,text,uuid,boolean,text,text)",
  "set_inventory_replenishment_rule(uuid,uuid,uuid,numeric,numeric,timestamp with time zone)",
  "set_inventory_replenishment_rule_enabled(uuid,uuid,boolean,timestamp with time zone)",
];

const normalize = (signature) => signature.replace(/^public\./, "").replace(/,\s+/g, ",");
const fingerprintFile = readFileSync(join(release, "fingerprint.sql"), "utf8");
const select = fingerprintFile.slice(fingerprintFile.indexOf("SELECT section, key, value FROM ("));

function psql(target, sql) {
  const [port, database = "postgres"] = target.split("/");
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
      database,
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
  if (section === "overloads") return true; // every listed name is a 7G.1 name; checked below
  if (section === "count")
    return ["public functions", "public tables", "public indexes", "public triggers"].includes(
      name,
    );
  if (section === "stock entry point") return NEW_STOCK_ENTRY_POINTS.includes(normalize(name));
  return CHANGED_OBJECTS[section]?.includes(name) || newTableObject(section, name);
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
for (const [section, names] of Object.entries(CHANGED_OBJECTS))
  for (const name of names)
    if (pre.get(`${section}\t${name}`) === post.get(`${section}\t${name}`))
      problems.push(`${section} ${name} did not change`);
const OVERLOADS_AFTER = { create_inventory_location: "2", submit_inventory_count: "2" };
if (pre.get("overloads\tcreate_inventory_location") !== "1")
  problems.push("create_inventory_location should go from 1 overload to 2");
for (const [key, value] of post) {
  const [section, name] = key.split("\t");
  if (section === "overloads" && value !== (OVERLOADS_AFTER[name] ?? "1"))
    problems.push(`${name} has ${value} overloads after`);
  if (section === "integrity" && value !== "0") problems.push(`integrity ${name} = ${value} after`);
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

  -- Stock integrity: every integrity row must read 0 (or 'absent' before 7G.1 exists).
  FOR _mismatch IN
    SELECT key || ' = ' || value FROM (
${indent(structuralSelect, "      ")}
    ) current_state
    WHERE section = 'integrity' AND value NOT IN ('0', 'absent')
    ORDER BY 1
  LOOP
    RAISE EXCEPTION '${stage}: stock integrity: %', _mismatch;
  END LOOP;`;

const precheck = `-- Phase 7G.1 production PRECHECK. Run BEFORE 20261214120000_phase7g1_staff_locations.sql.
--
-- Safe for the Supabase SQL Editor: no psql meta-commands, no transaction control, and no
-- writes (one read-only DO block of assertions, then one SELECT). Paste the whole file and run
-- it once. psql users can run the same file:
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -At -F ' | ' -f supabase/release/phase7g1/precheck.sql > phase7g1_pre.txt
--
-- Success: the result grid shows the fingerprint rows. Download them as CSV (phase7g1_pre.csv).
-- STOP: any error.
--
-- Pins production at main 4ebd998 (7G.4, Admin Order Prep): every inventory, count, transfer, receiving,
-- replenishment, location, removal and role function; the inventory, membership, receipt,
-- removal and invoice tables (columns, RLS, policies, grants, indexes, constraints,
-- triggers); every client-callable function that can change stock; stock integrity (no
-- negative balance, item totals equal their balances); PostgreSQL 15+. Counts: functions
-- ${preCounts.functions}, tables ${preCounts.tables}, indexes ${preCounts.indexes}, policies ${preCounts.policies}, triggers ${preCounts.triggers}.
-- Generated by supabase/tests/support/phase7g1_release_generate.mjs; do not edit by hand.

DO $phase7g1_precheck$
DECLARE
  _mismatch text;
BEGIN
  IF to_regclass('public.inventory_location_items') IS NOT NULL
     OR to_regprocedure('public.put_away_inventory_stock(uuid, uuid, uuid, numeric, text)') IS NOT NULL THEN
    RAISE EXCEPTION 'precheck: Phase 7G.1 objects already exist';
  END IF;
  IF NOT has_schema_privilege(current_user, 'public', 'CREATE')
     OR NOT pg_has_role(current_user, (SELECT proowner FROM pg_proc WHERE oid = 'public.submit_inventory_count(uuid, uuid, jsonb, text)'::regprocedure), 'USAGE') THEN
    RAISE EXCEPTION 'precheck: % cannot replace the inventory functions', current_user;
  END IF;

${assertion(pre, "precheck")}
END
$phase7g1_precheck$;

${select}`;

const postcheck = `-- Phase 7G.1 production POSTCHECK. Run AFTER 20261214120000_phase7g1_staff_locations.sql.
--
-- Safe for the Supabase SQL Editor: no psql meta-commands, no transaction control, and no
-- writes (one read-only DO block of assertions, then one SELECT). Paste the whole file and run
-- it once. psql users:
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -At -F ' | ' -f supabase/release/phase7g1/postcheck.sql > phase7g1_post.txt
--
-- Success: the result grid shows the fingerprint rows. Download them as CSV (phase7g1_post.csv)
-- and compare with the precheck (README.md lists the only lines that may differ).
-- STOP: any error.
--
-- It also passes later, after real use: structure must stay exactly as
-- reviewed and every integrity row must read 0; data, review and setup rows are informational.
-- Counts after the migration: functions ${postCounts.functions}, tables ${postCounts.tables}, indexes ${postCounts.indexes},
-- policies ${postCounts.policies}, triggers ${postCounts.triggers}.
-- Generated by supabase/tests/support/phase7g1_release_generate.mjs; do not edit by hand.

DO $phase7g1_postcheck$
DECLARE
  _mismatch text;
BEGIN
${assertion(post, "postcheck")}
END
$phase7g1_postcheck$;

${select}`;

// Rollback: the exact pre-7G.1 definitions and comments of the replaced functions.
const one = (sql) => psql(prePort, sql).replace(/\n$/, "");
const restore = Object.keys(CHANGED_FUNCTIONS)
  .map((signature) => {
    const regproc = `public.${signature}`;
    const definition = one(`SELECT pg_get_functiondef('${regproc}'::regprocedure)`);
    const comment = one(`SELECT obj_description('${regproc}'::regprocedure, 'pg_proc')`);
    return `${definition};\nCOMMENT ON FUNCTION ${regproc} IS ${comment ? `$comment$${comment}$comment$` : "NULL"};`;
  })
  .join("\n\n");
const restoreCheck = (table, name) =>
  `ALTER TABLE public.${table} DROP CONSTRAINT ${name};\nALTER TABLE public.${table} ADD CONSTRAINT ${name} ${one(`SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = '${name}'`)};`;
const dropFunctions = (signatures) =>
  signatures.map((signature) => `DROP FUNCTION public.${signature};`).join("\n");
const rollback = `-- Phase 7G.1 ROLLBACK (database). Only for use BEFORE anything has been done under 7G.1. Read
-- README.md, "Rollback", first: once a location was set up, a count submitted or stock put away
-- under 7G.1 this file refuses to run, and the only safe rollback is the application alone.
--
-- One transaction, like a migration: paste the whole file into the SQL Editor and run it once.
-- The Editor shows its "destructive operations" prompt (DROP TABLE / DROP FUNCTION); that is
-- expected. Then run precheck.sql: it must pass, proving every pre-7G.1 definition, grant and
-- count is back.
-- Generated by supabase/tests/support/phase7g1_release_generate.mjs from the reviewed pre-7G.1
-- database; do not edit by hand.

BEGIN;

DO $phase7g1_rollback$
BEGIN
  IF to_regclass('public.inventory_location_items') IS NULL THEN
    RAISE EXCEPTION 'rollback: Phase 7G.1 is not applied';
  END IF;
  LOCK TABLE public.inventory_locations, public.inventory_location_items, public.inventory_location_events,
    public.inventory_item_requests, public.inventory_location_balances, public.inventory_transfers,
    public.inventory_adjustments, public.inventory_count_line_evaluations,
    public.inventory_count_line_decisions, public.inventory_count_relocations IN ACCESS EXCLUSIVE MODE;
  IF EXISTS (SELECT 1 FROM public.inventory_location_events)
     OR EXISTS (SELECT 1 FROM public.inventory_item_requests)
     OR EXISTS (SELECT 1 FROM public.inventory_locations
                WHERE parent_id IS NOT NULL OR location_type <> 'other' OR created_by IS NOT NULL
                   OR archived_at IS NOT NULL OR archived_by IS NOT NULL)
     OR EXISTS (SELECT 1 FROM public.inventory_transfers WHERE source IN ('put_away', 'archive_resolution'))
     OR EXISTS (SELECT 1 FROM public.inventory_count_line_evaluations WHERE rule_version <> 'count-review-v1')
     OR EXISTS (SELECT 1 FROM public.inventory_count_line_decisions
                WHERE unassigned_quantity IS NOT NULL OR additional_stock_acknowledged)
     OR EXISTS (SELECT 1 FROM public.inventory_count_relocations) THEN
    RAISE EXCEPTION 'rollback: 7G.1 has been used; the database must not be rolled back (README.md, "Rollback")';
  END IF;
  -- The zero balance rows the migration added for rules, if still untouched.
  DELETE FROM public.inventory_location_balances balance
  USING public.inventory_location_items added
  WHERE added.source = 'rule' AND added.inventory_item_id = balance.inventory_item_id
    AND added.inventory_location_id = balance.inventory_location_id
    AND balance.quantity = 0 AND balance.version = 1;
  SET CONSTRAINTS ALL IMMEDIATE;
END
$phase7g1_rollback$;

DROP TRIGGER inventory_locations_tree_guard ON public.inventory_locations;
DROP TRIGGER inventory_adjustments_receipt_removed ON public.inventory_adjustments;
DROP TRIGGER inventory_adjustments_unassigned_gain_guard ON public.inventory_adjustments;
DROP TRIGGER inventory_count_line_decisions_unassigned_gain ON public.inventory_count_line_decisions;
DROP TRIGGER inventory_location_balances_stamp_decrease ON public.inventory_location_balances;

${restore}

${dropFunctions(Object.keys(NEW_FUNCTIONS).filter((s) => !s.startsWith("tg_")))}
DROP TABLE public.inventory_count_relocations;
DROP TABLE public.inventory_item_requests;
DROP TABLE public.inventory_location_events;
DROP TABLE public.inventory_location_items;
${dropFunctions(Object.keys(NEW_FUNCTIONS).filter((s) => s.startsWith("tg_")))}

DROP INDEX public.inventory_locations_sibling_name_uq;
ALTER TABLE public.inventory_locations
  DROP COLUMN parent_id, DROP COLUMN location_type, DROP COLUMN created_by, DROP COLUMN archived_at, DROP COLUMN archived_by;
${one("SELECT pg_get_indexdef('public.inventory_locations_org_name_uq'::regclass)")};
ALTER TABLE public.inventory_location_balances DROP COLUMN last_decreased_at;
ALTER TABLE public.inventory_count_line_decisions
  DROP COLUMN unassigned_quantity, DROP COLUMN additional_stock_acknowledged, DROP COLUMN recorded_elsewhere;
ALTER TABLE public.inventory_count_line_evaluations DROP CONSTRAINT inventory_count_line_evaluations_rule_u_version_check;
ALTER TABLE public.inventory_count_line_evaluations DROP CONSTRAINT inventory_count_line_evaluations_confirmed_check, DROP COLUMN quantity_confirmed;
${restoreCheck("inventory_count_line_evaluations", "inventory_count_line_evaluations_rule_codes_check")}
${restoreCheck("inventory_count_line_evaluations", "inventory_count_line_evaluations_rule_version_check")}
${restoreCheck("inventory_transfers", "inventory_transfers_source_check")}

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
