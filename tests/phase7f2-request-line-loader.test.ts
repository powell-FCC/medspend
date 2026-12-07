// Phase 7F.2 corrections: the request-line loader boundary.
//
// The real loadRequestItems (src/lib/supply-requests.functions.ts) and the real "Request
// again" handler (src/lib/staff-workspace.functions.ts) are bundled with esbuild and run
// against an in-memory database that honours each query's selected columns and filters, and
// whose resolve_request_line_catalog_identities returns only the identities it is asked for.
// Their output then feeds the real cart and intent helpers, as the composer does for
// "Request again" and for editing a submitted request.
//
// B1: an exact line on one vendor's listing that requires a certification stores only the
// listing; its catalog product is the listing's catalog_product_id. Before the fix the loader
// never resolved it, so Request again dropped the line and the edit sheet refused it.
// B2: "vendor may vary" needs a proven catalog product. An unlinked organization product is
// exact (legacy) only, and a saved flexible line on one is kept and explained, never rewritten.
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = fileURLToPath(new URL("../", import.meta.url));
const work = mkdtempSync(join(tmpdir(), "request-line-loader-"));
after(() => rmSync(work, { recursive: true, force: true }));

// createServerFn keeps the handler so the test can call it with a fake context.
const stubs: Record<string, string> = {
  "@tanstack/react-start": `
    export const createServerFn = () => {
      const fn = {
        middleware: () => fn,
        inputValidator: (validate) => { fn.validate = validate; return fn; },
        validator: (validate) => { fn.validate = validate; return fn; },
        handler: (handle) => { fn.handle = handle; return fn; },
      };
      return fn;
    };`,
  "@/integrations/supabase/auth-middleware": `export const requireSupabaseAuth = {};`,
};
const entry = join(work, "entry.ts");
writeFileSync(
  entry,
  [
    `export { loadRequestItems } from ${JSON.stringify(join(root, "src/lib/supply-requests.functions.ts"))};`,
    `export { getStaffRequestAgainFn } from ${JSON.stringify(join(root, "src/lib/staff-workspace.functions.ts"))};`,
    `export * from ${JSON.stringify(join(root, "src/supply-requests/staff-request-cart.ts"))};`,
    `export * from ${JSON.stringify(join(root, "src/supply-requests/request-intent.ts"))};`,
    `export { VENDOR_FLEX_UNLINKED_REASON } from ${JSON.stringify(join(root, "src/supply-requests/staff-workspace.ts"))};`,
  ].join("\n"),
);
const bundlePath = join(work, "loader.mjs");
await build({
  entryPoints: [entry],
  bundle: true,
  format: "esm",
  platform: "node",
  outfile: bundlePath,
  logLevel: "silent",
  tsconfig: join(root, "tsconfig.json"),
  packages: "external",
  plugins: [
    {
      name: "loader-stubs",
      setup(pluginBuild) {
        pluginBuild.onResolve({ filter: /.*/ }, (args) =>
          args.path in stubs ? { path: args.path, namespace: "stub" } : undefined,
        );
        pluginBuild.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({
          contents: stubs[args.path],
          loader: "js",
        }));
      },
    },
  ],
});
// Externals (zod) resolve from the repo's node_modules.
const bundled = readFileSync(bundlePath, "utf8").replaceAll(
  /from "(zod)"/g,
  (_match, name: string) => `from ${JSON.stringify(import.meta.resolve(name))}`,
);
writeFileSync(bundlePath, bundled);
const m = await import(pathToFileURL(bundlePath).href);

// Values returned by the bundled (untyped) modules.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
type Loose = Record<string, any>;

// ---------------------------------------------------------------------------------------
// Fixture (organization A). Ids are readable on purpose.
const ORG = "00000000-0000-4000-8000-0000000000a1";
const USER = "00000000-0000-4000-8000-0000000000b1";
const REQUEST = "00000000-0000-4000-8000-0000000000c1";
const uuid = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const CP_SINGLE = uuid(301); // one listing, NSF certified
const CP_MULTI = uuid(302); // two listings, NSF certified, in concept K
const CONCEPT = uuid(901);
const L_SINGLE = uuid(401);
const L_MULTI_A = uuid(402);
const P_LINKED = uuid(601); // organization product linked to CP_MULTI
const P_UNLINKED = uuid(602); // organization product with no catalog link
const VP_LINKED = uuid(651);
const VP_UNLINKED = uuid(652);

const vendorAlpha = { name: "Alpha Supply", active: true };
const tables: Record<string, Array<Record<string, unknown>>> = {
  organization_memberships: [
    {
      user_id: USER,
      organization_id: ORG,
      active: true,
      role: "staff",
      default_team_id: null,
      default_location_id: null,
    },
  ],
  supply_requests: [
    {
      id: REQUEST,
      organization_id: ORG,
      requested_by: USER,
      product_id: null,
      quantity: 1,
      free_text_item: null,
      notes: "",
      created_at: "2026-12-01T12:00:00Z",
      products: null,
    },
  ],
  products: [
    {
      id: P_LINKED,
      organization_id: ORG,
      name: "Momentum Creatine (house)",
      unit_of_measure: "each",
      manufacturer: "Momentum",
      pack_size: null,
      active: true,
      staff_requestable: true,
      catalog_product_id: CP_MULTI,
    },
    {
      id: P_UNLINKED,
      organization_id: ORG,
      // Same words as a catalog product on purpose: names must never link it.
      name: "Other Creatine 500 g",
      unit_of_measure: "roll",
      manufacturer: "Momentum",
      pack_size: null,
      active: true,
      staff_requestable: true,
      catalog_product_id: null,
    },
  ],
  vendor_products: [
    {
      id: VP_LINKED,
      organization_id: ORG,
      vendor_sku: "MC-1",
      package_size: null,
      vendor: vendorAlpha,
    },
    {
      id: VP_UNLINKED,
      organization_id: ORG,
      vendor_sku: "HOUSE-1",
      package_size: null,
      vendor: vendorAlpha,
    },
  ],
  catalog_vendor_products: [
    {
      id: L_SINGLE,
      catalog_product_id: CP_SINGLE,
      active: true,
      discontinued: false,
      vendor_sku: "OC-500",
      package_status: "unknown",
      package_quantity: null,
      package_unit: null,
      package_description: null,
      product: { name: "Other Creatine 500 g", manufacturer: "Momentum", active: true },
      vendor: vendorAlpha,
    },
    {
      id: L_MULTI_A,
      catalog_product_id: CP_MULTI,
      active: true,
      discontinued: false,
      vendor_sku: "MC-A",
      package_status: "unknown",
      package_quantity: null,
      package_unit: null,
      package_description: null,
      product: { name: "Momentum Creatine", manufacturer: "Momentum", active: true },
      vendor: vendorAlpha,
    },
  ],
  catalog_certification_types: [
    { code: "nsf_certified_for_sport", name: "NSF Certified for Sport" },
  ],
};
const catalogIdentities: Record<string, Record<string, unknown>> = {
  [CP_SINGLE]: {
    identity_type: "catalog_product",
    id: CP_SINGLE,
    display_name: "Other Creatine 500 g",
    brand_name: null,
    attributes: null,
    member_product_count: null,
    manufacturer: "Momentum",
    certification_codes: ["nsf_certified_for_sport"],
    availability: "requestable",
    concepts: [],
  },
  [CP_MULTI]: {
    identity_type: "catalog_product",
    id: CP_MULTI,
    display_name: "Momentum Creatine",
    brand_name: "Momentum",
    attributes: null,
    member_product_count: null,
    manufacturer: "Momentum",
    certification_codes: ["nsf_certified_for_sport"],
    availability: "requestable",
    concepts: [{ id: CONCEPT, name: "Creatine Monohydrate" }],
  },
  [CONCEPT]: {
    identity_type: "concept",
    id: CONCEPT,
    display_name: "Creatine Monohydrate",
    brand_name: null,
    attributes: null,
    member_product_count: 2,
    manufacturer: null,
    certification_codes: null,
    availability: "requestable",
    concepts: null,
  },
};

const NSF = ["nsf_certified_for_sport"];
type Line = {
  key: string;
  product_id?: string;
  vendor_product_id?: string;
  catalog_vendor_product_id?: string;
  catalog_product_id?: string;
  catalog_concept_id?: string;
  free_text_item?: string;
  substitution_policy?: string;
  required_certification_codes?: string[];
};
const LINES: Line[] = [
  {
    key: "listing-exact-certified",
    catalog_vendor_product_id: L_SINGLE,
    substitution_policy: "exact",
    required_certification_codes: NSF,
  },
  { key: "listing-legacy", catalog_vendor_product_id: L_SINGLE },
  {
    key: "listing-exact-uncertified",
    catalog_vendor_product_id: L_SINGLE,
    substitution_policy: "exact",
  },
  {
    key: "catalog-only-exact",
    catalog_product_id: CP_MULTI,
    substitution_policy: "exact",
    required_certification_codes: NSF,
  },
  {
    key: "linked-org-exact-certified",
    product_id: P_LINKED,
    vendor_product_id: VP_LINKED,
    substitution_policy: "exact",
    required_certification_codes: NSF,
  },
  {
    key: "linked-org-vendor-may-vary",
    product_id: P_LINKED,
    substitution_policy: "vendor_may_vary",
  },
  {
    key: "catalog-vendor-may-vary",
    catalog_product_id: CP_MULTI,
    substitution_policy: "vendor_may_vary",
    required_certification_codes: NSF,
  },
  {
    key: "approved-alternatives",
    catalog_product_id: CP_MULTI,
    catalog_concept_id: CONCEPT,
    substitution_policy: "approved_alternatives",
  },
  {
    key: "concept-only",
    catalog_concept_id: CONCEPT,
    substitution_policy: "concept_only",
    required_certification_codes: NSF,
  },
  { key: "legacy-free-text", free_text_item: "Athletic tape 1.5 in" },
  { key: "unlinked-org-legacy", product_id: P_UNLINKED, vendor_product_id: VP_UNLINKED },
  {
    key: "unlinked-org-vendor-may-vary",
    product_id: P_UNLINKED,
    substitution_policy: "vendor_may_vary",
  },
];
const productEmbed = (id: string | undefined) => {
  const product = tables.products.find((row) => row.id === id);
  return product
    ? {
        name: product.name,
        unit_of_measure: product.unit_of_measure,
        manufacturer: product.manufacturer,
        pack_size: product.pack_size,
        catalog_product_id: product.catalog_product_id,
      }
    : null;
};
tables.supply_request_items = LINES.map((line, index) => ({
  id: uuid(1000 + index),
  supply_request_id: REQUEST,
  organization_id: ORG,
  created_at: `2026-12-01T12:00:${String(index).padStart(2, "0")}Z`,
  product_id: line.product_id ?? null,
  inventory_item_id: null,
  vendor_product_id: line.vendor_product_id ?? null,
  catalog_vendor_product_id: line.catalog_vendor_product_id ?? null,
  free_text_item: line.free_text_item ?? null,
  quantity: index + 1,
  unit: null,
  substitution_policy: line.substitution_policy ?? null,
  catalog_product_id: line.catalog_product_id ?? null,
  catalog_concept_id: line.catalog_concept_id ?? null,
  required_certification_codes: line.required_certification_codes ?? null,
  products: productEmbed(line.product_id),
}));
const lineIdOf = (key: string) => uuid(1000 + LINES.findIndex((line) => line.key === key));

// The top-level columns of a PostgREST select; embeds ("alias:table!fk(...)" or
// "table(...)") are returned under their alias as stored.
function selectedColumns(select: string): string[] {
  const columns: string[] = [];
  let depth = 0;
  let current = "";
  for (const char of select) {
    if (char === "(") depth += 1;
    if (char === ")") depth -= 1;
    if (char === "," && depth === 0) {
      columns.push(current);
      current = "";
    } else current += char;
  }
  columns.push(current);
  return columns.map((column) => column.trim().split("(")[0].split("!")[0].split(":")[0]);
}

function createDb() {
  const calls: Array<{ kind: "from" | "rpc"; name: string; args?: unknown; select?: string }> = [];
  function query(table: string) {
    const filters: Array<(row: Record<string, unknown>) => boolean> = [];
    let columns: string[] | null = null;
    const call: { kind: "from"; name: string; select?: string } = { kind: "from", name: table };
    calls.push(call);
    const run = () => {
      const rows = (tables[table] ?? []).filter((row) => filters.every((filter) => filter(row)));
      return rows.map((row) =>
        Object.fromEntries((columns ?? Object.keys(row)).map((column) => [column, row[column]])),
      );
    };
    const builder = {
      select(select: string) {
        call.select = select;
        columns = selectedColumns(select);
        return builder;
      },
      eq(column: string, value: unknown) {
        filters.push((row) => row[column] === value);
        return builder;
      },
      in(column: string, values: unknown[]) {
        filters.push((row) => values.includes(row[column]));
        return builder;
      },
      is(column: string, value: unknown) {
        filters.push((row) => row[column] === value);
        return builder;
      },
      order: () => builder,
      maybeSingle: async () => ({ data: run()[0] ?? null, error: null }),
      // Every await runs the query again, like a PostgREST builder.
      then(resolve: (value: unknown) => unknown, reject?: (reason: unknown) => unknown) {
        return Promise.resolve({ data: run(), error: null }).then(resolve, reject);
      },
    };
    return builder;
  }
  async function rpc(name: string, args: Record<string, unknown>) {
    calls.push({ kind: "rpc", name, args });
    if (name === "resolve_request_line_catalog_identities") {
      const ids = [
        ...((args._catalog_product_ids as string[]) ?? []),
        ...((args._concept_ids as string[]) ?? []),
      ];
      return {
        data: ids.flatMap((id) => (catalogIdentities[id] ? [catalogIdentities[id]] : [])),
        error: null,
      };
    }
    if (name === "get_supply_request_product_specifications") return { data: [], error: null };
    if (name === "get_supply_request_inventory_identities") return { data: [], error: null };
    throw new Error(`unexpected rpc ${name}`);
  }
  return { db: { from: query, rpc }, calls };
}

async function loadItems() {
  const { db, calls } = createDb();
  const byRequest = await m.loadRequestItems(db, ORG, tables.supply_requests);
  const items = byRequest.get(REQUEST) as Array<Loose>;
  return { items, byKey: (key: string) => items.find((item) => item.id === lineIdOf(key))!, calls };
}

async function requestAgain() {
  const { db } = createDb();
  const result = await m.getStaffRequestAgainFn.handle({
    data: { organizationId: ORG, requestId: REQUEST },
    context: { supabase: db, userId: USER },
  });
  return {
    result,
    byKey: (key: string) =>
      (result.lines as Array<Loose>).find((line) => line.lineId === lineIdOf(key))!,
  };
}

// The composer's options sheet for a cart line: the choice it starts on, what it offers,
// whether it can save unchanged, and what it explains.
function sheetFor(item: Loose) {
  const identity = m.intentIdentityOf(item);
  const policy = m.sheetPolicyFor(identity, item.substitutionPolicy);
  return {
    identity,
    policy,
    allowed: m.allowedPoliciesFor(identity),
    problem: m.intentProblem(
      identity,
      policy,
      policy === "approved_alternatives" ? item.catalogConceptId : null,
      item.requiredCertificationCodes,
    ),
    requirable: m.requirableCertifications(identity),
    notice: m.savedPolicyNotice(identity, item.substitutionPolicy),
  };
}

// Saving the sheet unchanged, as the composer does (effectivePolicy restores "exact" while
// certifications are required).
function savedUnchanged(item: Loose) {
  const sheet = sheetFor(item);
  return m.changeCartItemIntent([item], item.key, {
    substitutionPolicy: m.sheetSavePolicy(item.substitutionPolicy, sheet.policy),
    catalogConceptId: item.catalogConceptId ?? null,
    conceptName: item.conceptName ?? null,
    requiredCertificationCodes: item.requiredCertificationCodes,
  })[0];
}

function submissionOf(row: Record<string, unknown>) {
  return {
    productId: row.product_id,
    inventoryItemId: row.inventory_item_id,
    vendorProductId: row.vendor_product_id,
    catalogVendorProductId: row.catalog_vendor_product_id,
    freeTextItem: row.free_text_item,
    quantity: row.quantity,
    substitutionPolicy: row.substitution_policy,
    catalogProductId: row.catalog_product_id,
    catalogConceptId: row.catalog_concept_id,
    requiredCertificationCodes: row.required_certification_codes,
  };
}
const storedRow = (key: string) =>
  tables.supply_request_items.find((row) => row.id === lineIdOf(key))!;

// ---------------------------------------------------------------------------------------
test("B1: the loader resolves a certified single-listing line through the listing's catalog product", async () => {
  const { byKey, calls } = await loadItems();
  const line = byKey("listing-exact-certified");
  assert.equal(line.catalogVendorProductId, L_SINGLE, "the listing is kept");
  assert.equal(line.catalogProductId, null, "the stored identity is not rewritten");
  assert.equal(line.productId, null);
  assert.equal(line.exactCatalogProductId, CP_SINGLE);
  assert.deepEqual(line.certificationCodes, NSF);
  assert.equal(line.substitutionPolicy, "exact");
  assert.deepEqual(line.requiredCertificationCodes, NSF);
  assert.equal(line.vendorSku, "OC-500");
  const resolve = calls.find((call) => call.name === "resolve_request_line_catalog_identities");
  assert.ok(
    (resolve?.args as { _catalog_product_ids: string[] })._catalog_product_ids.includes(CP_SINGLE),
    "the listing's catalog product is resolved",
  );
  // Never by name: the unlinked organization product shares the catalog product's name.
  assert.equal(byKey("unlinked-org-vendor-may-vary").exactCatalogProductId, null);
  assert.equal(byKey("unlinked-org-legacy").exactCatalogProductId, null);
});

test("legacy lines keep their shape and add no catalog-identity call", async () => {
  const legacyOnly = tables.supply_request_items.filter((row) => row.substitution_policy === null);
  const saved = tables.supply_request_items;
  tables.supply_request_items = legacyOnly;
  try {
    const { items, calls } = await loadItems();
    assert.equal(items.length, 3);
    assert.ok(items.every((item) => item.exactCatalogProductId === null));
    assert.ok(!calls.some((call) => call.name === "resolve_request_line_catalog_identities"));
    assert.equal(calls.filter((call) => call.name === "catalog_vendor_products").length, 1);
  } finally {
    tables.supply_request_items = saved;
  }
});

test("Request again: every line type is copied with its identity and intent, or explained", async () => {
  const { byKey } = await requestAgain();
  const available = (key: string) => {
    const line = byKey(key);
    assert.deepEqual(line.availability, { status: "available" }, `${key} is copied`);
    return line;
  };

  const certified = available("listing-exact-certified");
  assert.equal(certified.selection.catalogVendorProductId, L_SINGLE);
  assert.equal(certified.selection.productId, null);
  assert.equal(certified.selection.catalogProductId, null);
  assert.equal(certified.selection.exactCatalogProductId, CP_SINGLE);
  assert.equal(certified.selection.vendorName, "Alpha Supply");
  assert.deepEqual(certified.intent, {
    substitutionPolicy: "exact",
    catalogConceptId: null,
    conceptName: null,
    requiredCertificationCodes: NSF,
  });

  for (const key of ["listing-legacy", "unlinked-org-legacy"]) {
    const line = available(key);
    assert.equal(line.intent, null, `${key} stays legacy`);
  }
  assert.equal(available("listing-exact-uncertified").selection.exactCatalogProductId, CP_SINGLE);
  assert.equal(available("catalog-only-exact").selection.catalogProductId, CP_MULTI);
  assert.equal(available("linked-org-exact-certified").selection.productId, P_LINKED);
  assert.equal(
    available("linked-org-vendor-may-vary").intent.substitutionPolicy,
    "vendor_may_vary",
  );
  assert.equal(available("catalog-vendor-may-vary").intent.substitutionPolicy, "vendor_may_vary");
  assert.equal(available("approved-alternatives").intent.catalogConceptId, CONCEPT);
  assert.deepEqual(available("concept-only").concept, {
    id: CONCEPT,
    name: "Creatine Monohydrate",
  });
  assert.deepEqual(byKey("legacy-free-text").availability, { status: "custom" });
  assert.equal(byKey("legacy-free-text").freeTextItem, "Athletic tape 1.5 in");

  // B2: a saved flexible line on an unlinked product is explained, not copied or converted.
  const unlinked = byKey("unlinked-org-vendor-may-vary");
  assert.deepEqual(unlinked.availability, {
    status: "unavailable",
    reason: m.VENDOR_FLEX_UNLINKED_REASON,
  });
  assert.equal(unlinked.selection, null);
});

test("Request again: copied lines open in the sheet without a problem and submit the same identity", async () => {
  const { result } = await requestAgain();
  for (const line of result.lines as Array<Loose>) {
    if (!line.selection) continue;
    const item = m.createStructuredCartItem(
      `again-${line.lineId}`,
      line.selection,
      line.quantity,
      line.intent ?? m.LEGACY_INTENT,
    );
    const sheet = sheetFor(item);
    assert.equal(sheet.problem, null, `${line.name}: the sheet refuses the copied line`);
    assert.equal(sheet.notice, null);
    const stored = storedRow(LINES.find((entry) => lineIdOf(entry.key) === line.lineId)!.key);
    const submitted = m.toSubmissionItem(savedUnchanged(item));
    assert.deepEqual(
      { ...submitted, quantity: stored.quantity },
      submissionOf(stored),
      `${line.name}: identity or intent changed`,
    );
  }
});

test("B1: the certified single-listing line keeps its identity across Request again", async () => {
  const { byKey } = await requestAgain();
  const line = byKey("listing-exact-certified");
  const item = m.createStructuredCartItem("again", line.selection, line.quantity, line.intent);
  const sheet = sheetFor(item);
  assert.deepEqual(sheet.requirable, NSF, "the certification is recognized");
  assert.equal(sheet.policy, null, "shown as Exact product only");
  assert.ok(
    sheet.allowed.includes("vendor_may_vary"),
    "a proven listing may still let the vendor vary",
  );
  const submitted = m.toSubmissionItem(savedUnchanged(item));
  assert.equal(submitted.catalogVendorProductId, L_SINGLE);
  assert.equal(submitted.catalogProductId, null);
  assert.equal(submitted.substitutionPolicy, "exact");
  assert.deepEqual(submitted.requiredCertificationCodes, NSF);
});

test("edit mode: every saved line opens with its stored intent and saves unchanged", async () => {
  const { items } = await loadItems();
  for (const view of items) {
    const item = m.cartItemFromRequestItem(view);
    const key = LINES.find((entry) => lineIdOf(entry.key) === view.id)!.key;
    const stored = storedRow(key);
    if (item.kind === "structured") {
      const sheet = sheetFor(item);
      if (key === "unlinked-org-vendor-may-vary") {
        // B2: kept as saved, explained, and Save needs an explicit choice.
        assert.equal(item.substitutionPolicy, "vendor_may_vary");
        assert.equal(sheet.policy, "vendor_may_vary");
        assert.equal(sheet.problem, "policy_not_allowed");
        assert.equal(sheet.notice, m.VENDOR_FLEX_UNLINKED_NOTICE);
        assert.deepEqual(sheet.allowed, [null]);
        // Untouched, the saved record keeps its intent (the 7F.1B writer still accepts it).
        assert.deepEqual(m.toSubmissionItem(item), submissionOf(stored));
        continue;
      }
      assert.equal(sheet.problem, null, `${key}: the sheet refuses the saved line`);
      assert.equal(sheet.notice, null, `${key}: unexpected notice`);
      for (const code of stored.required_certification_codes ?? []) {
        assert.ok(sheet.requirable.includes(code), `${key}: certification not recognized`);
      }
      assert.deepEqual(m.toSubmissionItem(savedUnchanged(item)), submissionOf(stored), key);
    } else {
      assert.deepEqual(m.toSubmissionItem(item), submissionOf(stored), key);
    }
  }
});

test("B1 edit mode: the certified single-listing line recognizes NSF and saves an intentional change", async () => {
  const { byKey } = await loadItems();
  const item = m.cartItemFromRequestItem(byKey("listing-exact-certified"));
  const sheet = sheetFor(item);
  assert.equal(sheet.problem, null);
  assert.deepEqual(sheet.requirable, NSF);
  assert.deepEqual(sheet.allowed, [null, "vendor_may_vary"]);
  // Intentional change: drop the certification requirement. The listing and "exact" stay.
  const changed = m.changeCartItemIntent([item], item.key, {
    substitutionPolicy: m.sheetSavePolicy(item.substitutionPolicy, sheet.policy),
    requiredCertificationCodes: [],
  })[0];
  const submitted = m.toSubmissionItem(changed);
  assert.equal(submitted.catalogVendorProductId, L_SINGLE);
  assert.equal(submitted.catalogProductId, null);
  assert.equal(submitted.substitutionPolicy, "exact");
  assert.equal(submitted.requiredCertificationCodes, null);
});

test("B2: edit mode offers vendor flexibility for linked products only", async () => {
  const { byKey } = await loadItems();
  const offered = (key: string) => sheetFor(m.cartItemFromRequestItem(byKey(key))).allowed;
  assert.ok(offered("linked-org-exact-certified").includes("vendor_may_vary"));
  assert.ok(offered("linked-org-vendor-may-vary").includes("vendor_may_vary"));
  assert.ok(offered("catalog-only-exact").includes("vendor_may_vary"));
  assert.deepEqual(offered("unlinked-org-legacy"), [null]);
  // Choosing Exact product only on the saved flexible line is accepted (explicit action).
  const item = m.cartItemFromRequestItem(byKey("unlinked-org-vendor-may-vary"));
  assert.equal(m.intentProblem(m.intentIdentityOf(item), null, null, []), null);
  const chosen = m.toSubmissionItem(
    m.changeCartItemIntent([item], item.key, { substitutionPolicy: null })[0],
  );
  assert.equal(chosen.productId, P_UNLINKED);
  assert.equal(chosen.substitutionPolicy, null);
  assert.equal(chosen.freeTextItem, null);
});
