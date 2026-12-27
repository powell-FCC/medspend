// Admin Order Prep: SKU access and order preparation.
//
// The real loadRequestItems and getAdminSupplyRequestDashboardFn are bundled with esbuild and
// run against an in-memory database that honours selected columns and filters and has no write
// methods at all. The real OrderPrepPanel, CopyButton and ReviewSku are rendered to static
// markup. The real clipboard helper runs against fake browser environments.
//
// Disappearing-SKU regression: a request line never stores its SKU text, only the listing it
// was made from. The admin screen resolved the SKU live and, with no listing, fell back to the
// linked inventory item's SKU label, which posting a later purchase invoice rewrites or clears
// (the post-order step). A label and a vendor listing SKU looked identical. Now each line says
// where its SKU came from; listing SKUs are the only verified ones, and they stay identical in
// every status and after invoice posting. That a referenced listing's SKU itself cannot be
// rewritten is enforced by the database (20261211120000_admin_order_prep_listing_guard.sql)
// and proven against real Postgres and PostgREST by
// supabase/tests/admin_order_prep_listing_guard_behavior.sql and
// supabase/tests/admin_order_prep_release_check.sh.
import assert from "node:assert/strict";
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";
import { copyTextToClipboard } from "../src/lib/clipboard.ts";
import {
  INVENTORY_LABEL_NOTE,
  defaultsToOrderPrep,
  formatVendorOrderList,
  groupOrderPrepLines,
  orderPrepCounts,
  orderPrepLine,
  orderPrepStatusNote,
  safeListingUrl,
} from "../src/supply-requests/order-prep.ts";
import {
  SUPPLY_REQUEST_STATUSES,
  type SupplyRequestStatus,
} from "../src/supply-requests/lifecycle.ts";
import type { SupplyRequestItemViewModel } from "../src/supply-requests/staff-dashboard.ts";

const root = fileURLToPath(new URL("../", import.meta.url));
const read = (path: string) => readFileSync(join(root, path), "utf8");
const cacheDir = join(root, `node_modules/.cache/admin-order-prep-test-${process.pid}`);
mkdirSync(cacheDir, { recursive: true });
after(() => rmSync(cacheDir, { recursive: true, force: true }));

function resolveSource(base: string) {
  for (const candidate of [`${base}.ts`, `${base}.tsx`, join(base, "index.ts"), base]) {
    if (existsSync(candidate)) return candidate;
  }
  throw new Error(`Cannot resolve ${base}`);
}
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
const entry = join(cacheDir, "entry.tsx");
writeFileSync(
  entry,
  `
  import { createElement } from "react";
  import { renderToStaticMarkup } from "react-dom/server";
  export { loadRequestItems, getAdminSupplyRequestDashboardFn } from "@/lib/supply-requests.functions";
  export { OrderPrepPanel } from "@/components/admin/supply-requests/OrderPrepPanel";
  export { CopyButton } from "@/components/admin/supply-requests/CopyButton";
  export { ReviewSku } from "@/components/admin/supply-requests/AdminRequestDetail";
  export function render(component, props) { return renderToStaticMarkup(createElement(component, props)); }
`,
);
const bundlePath = join(cacheDir, "bundle.cjs");
await build({
  entryPoints: [entry],
  bundle: true,
  format: "cjs",
  platform: "node",
  jsx: "automatic",
  packages: "external",
  outfile: bundlePath,
  logLevel: "silent",
  plugins: [
    {
      name: "alias-and-stubs",
      setup(pluginBuild) {
        pluginBuild.onResolve({ filter: /.*/ }, (args) => {
          if (args.path in stubs) return { path: args.path, namespace: "stub" };
          if (args.path.startsWith("@/"))
            return { path: resolveSource(join(root, "src", args.path.slice(2))) };
          return undefined;
        });
        pluginBuild.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({
          contents: stubs[args.path],
          loader: "js",
        }));
      },
    },
  ],
});
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const m = createRequire(import.meta.url)(bundlePath) as Record<string, any>;
const render = (component: unknown, props: Record<string, unknown>) =>
  m.render(component, props) as string;
const text = (html: string) =>
  html
    .replace(/<[^>]+>/g, " ")
    .replace(/&amp;/g, "&")
    .replace(/&quot;/g, '"')
    .replace(/\s+/g, " ");

// ---------------------------------------------------------------------------------------
// Fixture: organization A with one request, organization B with one request.
const uuid = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const ORG = uuid(1);
const OTHER_ORG = uuid(2);
const ADMIN = uuid(11);
const STAFF = uuid(12);
const OUTSIDER = uuid(13);
const REQUEST = uuid(21);
const OTHER_REQUEST = uuid(22);
const P_GAUZE = uuid(31);
const P_TAPE = uuid(32);
const P_NO_LISTING = uuid(33);
const VP_GAUZE = uuid(41); // Henry Schein org listing, adopted from L_GAUZE_ADOPTED
const VP_TAPE = uuid(42); // Medco org listing, not adopted
const L_WRAP = uuid(51); // global Henry Schein listing, with a public page
const L_GAUZE_ADOPTED = uuid(52);
const CP_MULTI = uuid(61);
const INV_GAUZE = uuid(71);
const INV_LABEL = uuid(72); // unlinked inventory item: SKU is only its label
const OTHER_VP = uuid(81);

const henrySchein = { name: "Henry Schein" };
const tables: Record<string, Array<Record<string, unknown>>> = {
  organization_memberships: [
    {
      user_id: ADMIN,
      organization_id: ORG,
      active: true,
      role: "admin",
      default_team_id: null,
      default_location_id: null,
    },
    {
      user_id: STAFF,
      organization_id: ORG,
      active: true,
      role: "staff",
      default_team_id: null,
      default_location_id: null,
    },
    {
      user_id: OUTSIDER,
      organization_id: OTHER_ORG,
      active: true,
      role: "owner",
      default_team_id: null,
      default_location_id: null,
    },
  ],
  supply_requests: [
    {
      id: REQUEST,
      organization_id: ORG,
      request_type: "reorder",
      quantity: null,
      status: "submitted",
      notes: "For Saturday",
      free_text_item: null,
      requested_by: STAFF,
      product_id: null,
      created_at: "2026-12-01T12:00:00Z",
      updated_at: "2026-12-01T12:00:00Z",
      products: null,
      teams: null,
      locations: null,
    },
    {
      id: OTHER_REQUEST,
      organization_id: OTHER_ORG,
      request_type: "reorder",
      quantity: null,
      status: "approved",
      notes: null,
      free_text_item: null,
      requested_by: OUTSIDER,
      product_id: null,
      created_at: "2026-12-01T12:00:00Z",
      updated_at: "2026-12-01T12:00:00Z",
      products: null,
      teams: null,
      locations: null,
    },
  ],
  vendor_products: [
    {
      id: VP_GAUZE,
      organization_id: ORG,
      vendor_sku: "1127149",
      package_size: "200/Pk",
      catalog_vendor_product_id: L_GAUZE_ADOPTED,
      vendor: henrySchein,
    },
    {
      id: VP_TAPE,
      organization_id: ORG,
      vendor_sku: "MED-TAPE-15",
      package_size: null,
      catalog_vendor_product_id: null,
      vendor: { name: "Medco" },
    },
    {
      id: OTHER_VP,
      organization_id: OTHER_ORG,
      vendor_sku: "OTHER-ORG-SKU",
      package_size: null,
      catalog_vendor_product_id: null,
      vendor: { name: "Other Vendor" },
    },
  ],
  catalog_vendor_products: [
    {
      id: L_WRAP,
      catalog_product_id: uuid(62),
      vendor_sku: "5550001",
      listing_url: "https://www.henryschein.com/us-en/medical/p/wrap/5550001",
      package_status: "verified",
      package_quantity: 12,
      package_unit: "rolls",
      package_description: null,
      product: { name: "Elastic wrap 4 in", manufacturer: "Medline" },
      vendor: henrySchein,
    },
    {
      id: L_GAUZE_ADOPTED,
      catalog_product_id: uuid(63),
      vendor_sku: "1127149",
      listing_url: "https://www.henryschein.com/us-en/medical/p/gauze/1127149",
      package_status: "unknown",
      package_quantity: null,
      package_unit: null,
      package_description: null,
      product: { name: "Gauze sponges 4x4", manufacturer: "Dukal" },
      vendor: henrySchein,
    },
  ],
  inventory_items: [
    {
      id: INV_GAUZE,
      organization_id: ORG,
      name: "Gauze sponges 4x4",
      unit: "pack",
      manufacturer: "Dukal",
      vendor_name: "Henry Schein",
      sku: "1127149",
      active: true,
    },
    {
      id: INV_LABEL,
      organization_id: ORG,
      name: "Ice bags",
      unit: "box",
      manufacturer: null,
      vendor_name: "Henry Schein",
      sku: "ICE-77",
      active: true,
    },
  ],
  supply_request_updates: [],
};
const productEmbed = (name: string, unit: string | null) => ({
  name,
  unit_of_measure: unit,
  manufacturer: null,
  pack_size: null,
  catalog_product_id: null,
});
const LINES = [
  {
    key: "org-listing+inventory",
    product_id: P_GAUZE,
    inventory_item_id: INV_GAUZE,
    vendor_product_id: VP_GAUZE,
    quantity: 2,
    unit: "pack",
    products: productEmbed("Gauze sponges 4x4", "pack"),
  },
  { key: "catalog-listing", catalog_vendor_product_id: L_WRAP, quantity: 6, unit: "roll" },
  { key: "inventory-label", inventory_item_id: INV_LABEL, quantity: 3, unit: "box" },
  {
    key: "other-vendor",
    product_id: P_TAPE,
    vendor_product_id: VP_TAPE,
    quantity: 10,
    unit: "roll",
    products: productEmbed("Athletic tape\t1.5 in\nwhite", "roll"),
  },
  {
    key: "vendor-not-selected",
    catalog_product_id: CP_MULTI,
    substitution_policy: "vendor_may_vary",
    quantity: 1,
    unit: "each",
  },
  {
    key: "no-listing",
    product_id: P_NO_LISTING,
    quantity: 4,
    unit: "each",
    products: productEmbed("House cold pack", "each"),
  },
  {
    key: "custom",
    free_text_item: "Blue foam roller, 36 in (like the old one)",
    quantity: 1,
    unit: null,
  },
];
tables.supply_request_items = [
  ...LINES.map((line, index) => ({
    id: uuid(1000 + index),
    supply_request_id: REQUEST,
    organization_id: ORG,
    created_at: `2026-12-01T12:00:${String(index).padStart(2, "0")}Z`,
    product_id: line.product_id ?? null,
    inventory_item_id: line.inventory_item_id ?? null,
    vendor_product_id: line.vendor_product_id ?? null,
    catalog_vendor_product_id: line.catalog_vendor_product_id ?? null,
    free_text_item: line.free_text_item ?? null,
    quantity: line.quantity,
    unit: line.unit,
    substitution_policy: line.substitution_policy ?? null,
    catalog_product_id: line.catalog_product_id ?? null,
    catalog_concept_id: null,
    required_certification_codes: null,
    products: line.products ?? null,
  })),
  {
    id: uuid(2000),
    supply_request_id: OTHER_REQUEST,
    organization_id: OTHER_ORG,
    created_at: "2026-12-01T12:00:00Z",
    product_id: null,
    inventory_item_id: null,
    vendor_product_id: OTHER_VP,
    catalog_vendor_product_id: null,
    free_text_item: null,
    quantity: 1,
    unit: null,
    substitution_policy: null,
    catalog_product_id: null,
    catalog_concept_id: null,
    required_certification_codes: null,
    products: null,
  },
];
const lineIdOf = (key: string) => uuid(1000 + LINES.findIndex((line) => line.key === key));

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

// Read-only database: from() offers select and filters only; any write method is absent, so a
// write attempt throws. Every call is recorded.
function createDb(userId = ADMIN) {
  const calls: Array<{ kind: string; name: string; select?: string; filters: string[] }> = [];
  function from(table: string) {
    const filters: Array<(row: Record<string, unknown>) => boolean> = [];
    let columns: string[] | null = null;
    const call = {
      kind: "from",
      name: table,
      select: undefined as string | undefined,
      filters: [] as string[],
    };
    calls.push(call);
    const run = () =>
      (tables[table] ?? [])
        .filter((row) => filters.every((filter) => filter(row)))
        .map((row) =>
          Object.fromEntries((columns ?? Object.keys(row)).map((column) => [column, row[column]])),
        );
    const builder = {
      select(select: string) {
        call.select = select;
        columns = selectedColumns(select);
        return builder;
      },
      eq(column: string, value: unknown) {
        call.filters.push(`eq:${column}`);
        filters.push((row) => row[column] === value);
        return builder;
      },
      in(column: string, values: unknown[]) {
        call.filters.push(`in:${column}`);
        filters.push((row) => values.includes(row[column]));
        return builder;
      },
      order: () => builder,
      maybeSingle: async () => ({ data: run()[0] ?? null, error: null }),
      then(resolve: (value: unknown) => unknown, reject?: (reason: unknown) => unknown) {
        return Promise.resolve({ data: run(), error: null }).then(resolve, reject);
      },
    };
    return builder;
  }
  async function rpc(name: string, args: Record<string, unknown>) {
    calls.push({ kind: "rpc", name, filters: [] });
    if (name === "get_supply_request_inventory_identities") {
      const ids = args._inventory_item_ids as string[];
      return {
        data: tables.inventory_items.filter(
          (row) => row.organization_id === args._organization_id && ids.includes(row.id as string),
        ),
        error: null,
      };
    }
    if (name === "resolve_request_line_catalog_identities") return { data: [], error: null };
    if (name === "get_request_workflow_profile") return { data: "lean", error: null };
    if (name === "list_organization_member_identities")
      return {
        data: [
          {
            user_id: STAFF,
            display_name: "Sam Staff",
            email: null,
            default_team_name: null,
            default_location_name: null,
          },
        ],
        error: null,
      };
    throw new Error(`unexpected rpc ${name}`);
  }
  return { db: { from, rpc }, calls, userId };
}

async function loadLines() {
  const { db, calls } = createDb();
  const byRequest = await m.loadRequestItems(
    db,
    ORG,
    tables.supply_requests.filter((row) => row.organization_id === ORG),
  );
  const items = byRequest.get(REQUEST) as SupplyRequestItemViewModel[];
  return { items, calls, byKey: (key: string) => items.find((item) => item.id === lineIdOf(key))! };
}

// What posting a later purchase invoice does to inventory_items (7E post_invoice): the item
// takes the invoice line's SKU, or carries none when another item of that vendor holds it.
function postInvoiceRewritingInventoryLabels(sku: string | null) {
  for (const row of tables.inventory_items) row.sku = sku;
}
const snapshot = () => JSON.parse(JSON.stringify(tables)) as typeof tables;

// ---------------------------------------------------------------------------------------
// Root cause and regression

test("each line reports where its SKU came from; only stored listings are verified", async () => {
  const { byKey } = await loadLines();
  assert.deepEqual(
    [
      byKey("org-listing+inventory"),
      byKey("catalog-listing"),
      byKey("inventory-label"),
      byKey("other-vendor"),
    ].map((item) => [item.vendorSku, item.vendorName, item.skuSource]),
    [
      ["1127149", "Henry Schein", "organization_listing"],
      ["5550001", "Henry Schein", "catalog_listing"],
      ["ICE-77", "Henry Schein", "inventory_label"],
      ["MED-TAPE-15", "Medco", "organization_listing"],
    ],
  );
  for (const key of ["vendor-not-selected", "no-listing", "custom"]) {
    assert.equal(byKey(key).vendorSku, null, key);
    assert.equal(byKey(key).skuSource, null, key);
  }
  assert.equal(orderPrepLine(byKey("inventory-label")).kind, "unverified");
  assert.equal(orderPrepLine(byKey("org-listing+inventory")).kind, "listed");
});

const HENRY_SCHEIN_LIST =
  "SKU\tProduct\tPackage\tQuantity\tUnit\n1127149\tGauze sponges 4x4\t200/Pk (not verified)\t2\tpack\n5550001\tElastic wrap 4 in\t12 rolls\t6\troll";

// Fails on the code before this change: there the inventory label carried no source, so the
// line was neither listed nor marked as a label, and the order list had no package column.
test("REGRESSION: an approved request keeps its verified SKUs and order list through every status and invoice posting", async () => {
  const before = snapshot();
  try {
    const baseline = await loadLines();
    const baselineGroups = groupOrderPrepLines(baseline.items);
    const baselineHenrySchein = formatVendorOrderList(baselineGroups[0]);
    assert.equal(baselineHenrySchein, HENRY_SCHEIN_LIST);
    for (const status of [
      "submitted",
      "under_review",
      "approved",
      "ordered",
      "received",
      "completed",
    ] as const) {
      tables.supply_requests.find((row) => row.id === REQUEST)!.status = status;
      // Receiving is followed by the vendor's invoice being posted, which rewrites the label.
      if (status === "received") postInvoiceRewritingInventoryLabels(null);
      if (status === "completed") postInvoiceRewritingInventoryLabels("SOMETHING-ELSE");
      const { items, byKey } = await loadLines();
      for (const key of ["org-listing+inventory", "catalog-listing", "other-vendor"]) {
        const now = byKey(key);
        const then = baseline.byKey(key);
        assert.equal(now.vendorSku, then.vendorSku, `${key} in ${status}`);
        assert.equal(now.vendorName, then.vendorName, `${key} in ${status}`);
        assert.equal(now.skuSource, then.skuSource, `${key} in ${status}`);
      }
      assert.equal(
        formatVendorOrderList(groupOrderPrepLines(items)[0]),
        baselineHenrySchein,
        status,
      );
      // The org listing wins over the (rewritten) inventory label on the same line.
      assert.equal(byKey("org-listing+inventory").vendorSku, "1127149");
      // The label is never presented as verified, whatever it now says, and never listed: it is
      // marked as an inventory label, or as missing once posting cleared it.
      const label = byKey("inventory-label");
      const labelLine = orderPrepLine(label);
      if (label.vendorSku) {
        assert.equal(label.skuSource, "inventory_label", status);
        assert.equal(labelLine.kind, "unverified", status);
      } else assert.equal(labelLine.kind, "no_sku", status);
      // Custom text is kept verbatim in every status.
      assert.equal(
        orderPrepLine(byKey("custom")).name,
        "Blue foam roller, 36 in (like the old one)",
      );
    }
  } finally {
    for (const key of Object.keys(tables)) tables[key] = before[key];
  }
});

test("a cleared inventory label shows as a missing SKU, never as an empty valid one", async () => {
  const before = snapshot();
  try {
    postInvoiceRewritingInventoryLabels(null);
    const { byKey } = await loadLines();
    const line = orderPrepLine(byKey("inventory-label"));
    assert.equal(line.sku, null);
    assert.equal(line.kind, "no_sku");
    const html = render(m.ReviewSku, { item: byKey("inventory-label") });
    assert.match(text(html), /No verified vendor SKU/);
    assert.doesNotMatch(html, /Copy SKU/);
  } finally {
    for (const key of Object.keys(tables)) tables[key] = before[key];
  }
});

test("loading request lines reads only, inside the organization, and exposes no prices", async () => {
  const { items, calls } = await loadLines();
  assert.ok(calls.every((call) => call.kind === "from" || call.kind === "rpc"));
  // Organization-scoped tables are always filtered by organization.
  for (const call of calls.filter(
    (entry) => entry.name === "supply_request_items" || entry.name === "vendor_products",
  ))
    assert.ok(call.filters.includes("eq:organization_id"), call.name);
  // The other organization's listing is never returned.
  assert.ok(items.every((item) => item.vendorSku !== "OTHER-ORG-SKU"));
  const selects = calls.map((call) => call.select ?? "").join(" ");
  assert.doesNotMatch(selects, /price|cost|amount|offer/i);
  assert.doesNotMatch(JSON.stringify(items), /price|cost|amount/i);
});

test("vendor links come only from the line's own catalog listing or the listing it was adopted from", async () => {
  const { byKey } = await loadLines();
  assert.equal(
    byKey("catalog-listing").listingUrl,
    "https://www.henryschein.com/us-en/medical/p/wrap/5550001",
  );
  assert.equal(
    byKey("org-listing+inventory").listingUrl,
    "https://www.henryschein.com/us-en/medical/p/gauze/1127149",
  );
  // No adoption, no link: never built from a SKU pattern.
  assert.equal(byKey("other-vendor").listingUrl, null);
  assert.equal(byKey("inventory-label").listingUrl, null);
  assert.equal(safeListingUrl("javascript:alert(1)"), null);
  assert.equal(safeListingUrl("www.henryschein.com/p/1"), null);
  assert.equal(safeListingUrl(" https://example.com/p/1 "), "https://example.com/p/1");
});

// ---------------------------------------------------------------------------------------
// Grouping, list format, custom and missing SKUs

test("groups by verified vendor first, then lines to check, lines needing a vendor, and custom items", async () => {
  const { items } = await loadLines();
  const groups = groupOrderPrepLines(items);
  assert.deepEqual(
    groups.map((group) => [group.kind, group.title, group.lines.map((line) => line.name)]),
    [
      ["vendor", "Henry Schein", ["Gauze sponges 4x4", "Elastic wrap 4 in"]],
      ["vendor", "Medco", ["Athletic tape\t1.5 in\nwhite"]],
      ["unverified", "Check SKU before ordering", ["Ice bags"]],
      [
        "needs_vendor",
        "Vendor or SKU not selected",
        [
          items.find((item) => item.id === lineIdOf("vendor-not-selected"))!.name,
          "House cold pack",
        ],
      ],
      ["custom", "Custom items", ["Blue foam roller, 36 in (like the old one)"]],
    ],
  );
  // The inventory label says Henry Schein, but it is never grouped (or listed) under it.
  assert.ok(groups[0].lines.every((line) => line.kind === "listed"));
  assert.deepEqual(orderPrepCounts(groups), {
    total: 7,
    listed: 3,
    unverified: 1,
    needsVendor: 2,
    custom: 1,
  });
  const notSelected = groups[3].lines[0];
  assert.equal(notSelected.kind, "vendor_not_selected");
  assert.match(notSelected.note!, /No vendor listing chosen/);
  assert.equal(groups[3].lines[1].kind, "no_sku");
});

test("vendor order lists are exact tab-separated SKU, product, package, quantity and unit rows", async () => {
  const { items } = await loadLines();
  const [henrySchein, medco, unverified] = groupOrderPrepLines(items);
  // A verified catalog package as is; an invoice's package size marked not verified.
  assert.equal(formatVendorOrderList(henrySchein), HENRY_SCHEIN_LIST);
  // Tabs and line breaks inside a product name never break the columns; no package is said.
  assert.equal(
    formatVendorOrderList(medco),
    "SKU\tProduct\tPackage\tQuantity\tUnit\nMED-TAPE-15\tAthletic tape 1.5 in white\tPackage not listed\t10\troll",
  );
  // Unverified, unselected and custom lines are never in a list.
  assert.equal(formatVendorOrderList(unverified), "SKU\tProduct\tPackage\tQuantity\tUnit");
  for (const row of formatVendorOrderList(henrySchein).split("\n"))
    assert.equal(row.split("\t").length, 5);
});

test("order lists say an unknown unit explicitly and use the adopted listing's verified package", async () => {
  const before = snapshot();
  try {
    // The line was requested without a unit; the requested quantity is never converted.
    tables.supply_request_items.find((row) => row.id === lineIdOf("catalog-listing"))!.unit = null;
    // The global listing the organization listing was adopted from now has a verified package.
    Object.assign(tables.catalog_vendor_products.find((row) => row.id === L_GAUZE_ADOPTED)!, {
      package_status: "verified",
      package_quantity: 200,
      package_unit: "each",
    });
    const { items, byKey } = await loadLines();
    assert.equal(byKey("org-listing+inventory").packageVerified, true);
    assert.equal(byKey("catalog-listing").packageVerified, true);
    assert.equal(byKey("other-vendor").packageVerified, false);
    assert.equal(
      formatVendorOrderList(groupOrderPrepLines(items)[0]),
      "SKU\tProduct\tPackage\tQuantity\tUnit\n1127149\tGauze sponges 4x4\t200 each\t2\tpack\n5550001\tElastic wrap 4 in\t12 rolls\t6\tUnit not specified",
    );
    const html = render(m.OrderPrepPanel, { items, status: "approved", workflowProfile: "lean" });
    assert.match(text(html), /6 unit not specified/);
  } finally {
    for (const key of Object.keys(tables)) tables[key] = before[key];
  }
});

test("an archived inventory item stays readable on its request and is marked archived", async () => {
  const before = snapshot();
  try {
    tables.inventory_items.find((row) => row.id === INV_LABEL)!.active = false;
    const { byKey } = await loadLines();
    const item = byKey("inventory-label");
    assert.equal(item.inventoryArchived, true);
    assert.equal(item.name, "Ice bags");
    const line = orderPrepLine(item);
    assert.equal(line.kind, "unverified");
    assert.equal(line.note, "Archived inventory item.");
    assert.match(text(render(m.ReviewSku, { item })), /Archived inventory item/);
    assert.equal(byKey("catalog-listing").inventoryArchived, false);
  } finally {
    for (const key of Object.keys(tables)) tables[key] = before[key];
  }
});

test("a custom item keeps the staff description and is never given a SKU or vendor", () => {
  const item: SupplyRequestItemViewModel = {
    id: "x",
    productId: null,
    inventoryItemId: null,
    vendorProductId: null,
    catalogVendorProductId: null,
    name: "1234567",
    freeTextItem: "1234567",
    quantity: 2,
    unit: "box",
  };
  const line = orderPrepLine(item);
  // Free text that looks like a SKU is still only a description.
  assert.equal(line.kind, "custom");
  assert.equal(line.sku, null);
  assert.equal(line.vendorName, null);
  assert.equal(line.name, "1234567");
});

test("a SKU without its listing's vendor is not treated as verified", () => {
  const item: SupplyRequestItemViewModel = {
    id: "y",
    productId: "p",
    inventoryItemId: null,
    vendorProductId: "v",
    catalogVendorProductId: null,
    name: "Tape",
    quantity: 1,
    unit: null,
    vendorSku: "T-1",
    vendorName: null,
    skuSource: "organization_listing",
  };
  assert.notEqual(orderPrepLine(item).kind, "listed");
});

// ---------------------------------------------------------------------------------------
// Approval versus ordering

test("status notes never present approval as an order", () => {
  for (const status of SUPPLY_REQUEST_STATUSES) {
    for (const profile of ["lean", "standard", "detailed"] as const) {
      const note = orderPrepStatusNote(status as SupplyRequestStatus, profile);
      assert.ok(note.length > 0);
      if (status === "approved") assert.match(note, /not ordered/);
      if (status === "ordered") assert.match(note, /does not record the vendor order/);
    }
  }
  assert.match(
    orderPrepStatusNote("ordered", "lean"),
    /Approve & Order marked this request ordered/,
  );
  assert.equal(defaultsToOrderPrep("approved", "detailed"), true);
  assert.equal(defaultsToOrderPrep("ordered", "lean"), true);
  assert.equal(defaultsToOrderPrep("ordered", "detailed"), false);
  assert.equal(defaultsToOrderPrep("submitted", "lean"), false);
  assert.equal(defaultsToOrderPrep("completed", "lean"), false);
});

// ---------------------------------------------------------------------------------------
// Rendering, accessibility and mobile

test("Order Prep renders every SKU with a copy control in every lifecycle status", async () => {
  const { items } = await loadLines();
  for (const status of ["submitted", "approved", "ordered", "received", "completed"] as const) {
    const html = render(m.OrderPrepPanel, { items, status, workflowProfile: "lean" });
    const plain = text(html);
    for (const sku of ["1127149", "5550001", "MED-TAPE-15", "ICE-77"]) {
      assert.match(html, new RegExp(`data-copy-text="${sku}"`), `${sku} in ${status}`);
      assert.match(html, new RegExp(`aria-label="Copy SKU ${sku} for `), `${sku} in ${status}`);
    }
    assert.equal((html.match(/data-testid="order-prep-line"/g) ?? []).length, 7);
    assert.equal((html.match(/Copy order list/g) ?? []).length, 2);
    assert.match(plain, /Custom · no SKU/);
    assert.match(plain, /No verified SKU/);
    assert.match(plain, /3 of 7 lines have a verified vendor SKU/);
    assert.match(plain, /does not place an order/);
    // No commercial prices anywhere in Order Prep.
    assert.doesNotMatch(plain, /\$\s?\d/);
  }
});

test("copy controls are real buttons, keyboard reachable, announced, and touch-sized on mobile", async () => {
  const { items } = await loadLines();
  const html = render(m.OrderPrepPanel, { items, status: "approved", workflowProfile: "detailed" });
  const buttons = html.match(/<button[^>]*>/g) ?? [];
  assert.ok(buttons.length >= 6);
  for (const button of buttons) {
    assert.match(button, /type="button"/);
    assert.match(button, /aria-label="/);
    assert.match(button, /min-h-11 min-w-11/);
    assert.match(button, /focus-visible:ring-2/);
    assert.doesNotMatch(button, /tabindex="-1"/);
  }
  assert.match(html, /role="status" aria-live="polite"/);
  // The SKU text itself is selectable with one tap if the clipboard is unavailable.
  assert.match(html, /<code[^>]*select-all[^>]*>1127149<\/code>/);
  // Vendor pages open safely in a new tab and say so.
  assert.match(
    html,
    /href="https:\/\/www\.henryschein\.com\/us-en\/medical\/p\/wrap\/5550001" target="_blank" rel="noopener noreferrer"/,
  );
  assert.match(text(html), /opens in a new tab/);
  // The vendor page link is an icon with a 44px target on mobile and an accessible name.
  assert.match(
    html,
    /<a href="https:[^"]+" target="_blank" rel="noopener noreferrer" class="[^"]*min-h-11 min-w-11[^"]*sm:min-h-8/,
  );
  // The order list button says what it copies.
  assert.match(html, /tab-separated SKU, product, package, quantity and unit/);
});

test("Order Prep rows are compact: one line per product on desktop, details inline, no repeated notes", async () => {
  const { items } = await loadLines();
  const html = render(m.OrderPrepPanel, { items, status: "approved", workflowProfile: "lean" });
  const rows = html.match(/<li data-testid="order-prep-line"[\s\S]*?<\/li>/g) ?? [];
  assert.equal(rows.length, 7);
  for (const row of rows) {
    // Mobile: SKU and quantity share the first line, the product wraps below. Desktop: one
    // three-column row with no vertical padding beyond the 32px controls.
    assert.match(
      row,
      /class="grid grid-cols-\[minmax\(0,1fr\)_auto\] items-center gap-x-3 px-3 py-1 text-sm sm:grid-cols-\[12rem_minmax\(0,1fr\)_auto\]"/,
    );
    // Reading order is SKU, product, quantity (CSS order only lifts the quantity on mobile).
    assert.ok(row.indexOf("<p ") < row.indexOf('data-testid="order-prep-qty"'));
    assert.match(row, /class="order-1 whitespace-nowrap text-right sm:order-none"/);
    // Name, manufacturer, package and note share one paragraph; at most one note line.
    assert.equal((row.match(/<p /g) ?? []).length, 1);
    assert.ok((row.match(/data-testid="order-prep-note"/g) ?? []).length <= 1);
  }
  const plain = text(html);
  // The inventory-label explanation is said once, by its group, not on every row.
  assert.equal(plain.split(INVENTORY_LABEL_NOTE).length - 1, 1);
  assert.match(plain, /may have changed after later invoices were processed/);
  assert.match(plain, /Ice bags · last invoiced from Henry Schein/);
  assert.match(plain, /Gauze sponges 4x4 · Dukal · Pkg 200\/Pk \(not verified\)/);
  assert.match(plain, /Elastic wrap 4 in · Medline · Pkg 12 rolls/);
  assert.doesNotMatch(plain, /Custom request: no catalog product/);
});

test("a copy failure message floats below its button and never moves the row", () => {
  const copy = read("src/components/admin/supply-requests/CopyButton.tsx");
  assert.match(copy, /className="relative inline-flex items-center"/);
  assert.match(copy, /"absolute top-full z-10 mt-1 whitespace-nowrap/);
  assert.match(copy, /messageAlign === "end" \? "right-0" : "left-0"/);
  const panel = read("src/components/admin/supply-requests/OrderPrepPanel.tsx");
  assert.match(panel, /messageAlign="end"/);
  // No clipping container around rows, so the floating message stays visible.
  assert.doesNotMatch(panel, /overflow-hidden/);
});

test("the review list shows a copyable SKU beside each verified SKU and marks labels unverified", async () => {
  const { byKey } = await loadLines();
  const verified = render(m.ReviewSku, { item: byKey("catalog-listing") });
  assert.match(verified, /data-copy-text="5550001"/);
  assert.doesNotMatch(text(verified), /not verified/);
  const label = render(m.ReviewSku, { item: byKey("inventory-label") });
  assert.match(text(label), /Inventory label ICE-77/);
  assert.match(text(label), /\(not verified; may have changed after later invoices\)/);
  const missing = render(m.ReviewSku, { item: byKey("no-listing") });
  assert.match(text(missing), /No verified vendor SKU/);
});

test("the drawer keeps review and approval and adds Order Prep as a second view", () => {
  const detail = read("src/components/admin/supply-requests/AdminRequestDetail.tsx");
  assert.match(detail, /aria-pressed=\{view === value\}/);
  assert.match(detail, /\["review", "Review"\],\s+\["order-prep", "Order prep"\]/);
  assert.match(detail, /hidden=\{itemsView !== "review"\}/);
  assert.match(detail, /defaultsToOrderPrep\(request\.lifecycleStatus, workflowProfile\)/);
  // The decision footer and its actions are unchanged and outside the item view switch.
  assert.match(detail, /action\?\.label/);
  assert.match(detail, /Decline Request/);
  // Copy controls never submit the decision form.
  const copy = read("src/components/admin/supply-requests/CopyButton.tsx");
  assert.match(copy, /type="button"/);
  assert.doesNotMatch(copy, /useServerFn|supabase|fetch\(/);
  const panel = read("src/components/admin/supply-requests/OrderPrepPanel.tsx").replace(
    /\/\/.*$/gm,
    "",
  );
  assert.doesNotMatch(panel, /useServerFn|supabase|fetch\(|formatUSD|price/i);
});

// ---------------------------------------------------------------------------------------
// Clipboard

test("copies the exact text with the Clipboard API", async () => {
  const written: string[] = [];
  const ok = await copyTextToClipboard(" 1127149\t", {
    isSecureContext: true,
    navigator: { clipboard: { writeText: async (value: string) => void written.push(value) } },
  });
  assert.equal(ok, true);
  assert.deepEqual(written, [" 1127149\t"]);
});

function fakeDocument(copyResult: boolean) {
  const events: string[] = [];
  const children: unknown[] = [];
  const host = {
    appendChild: (node: unknown) => {
      children.push(node);
      events.push("append");
    },
    removeChild: () => {
      children.pop();
      events.push("remove");
    },
  };
  const button = { parentElement: host, focus: () => events.push("refocus") };
  let selected = "";
  const doc = {
    body: host,
    activeElement: button,
    createElement: () => {
      const area = {
        value: "",
        style: {} as Record<string, string>,
        setAttribute: () => {},
        select: () => {
          selected = area.value;
        },
        setSelectionRange: () => {},
      };
      return area;
    },
    execCommand: (command: string) => {
      events.push(command + ":" + selected);
      return copyResult;
    },
  };
  return { doc: doc as unknown as Document, events, children };
}

test("falls back to a temporary textarea when the Clipboard API is unavailable or refused", async () => {
  const insecure = fakeDocument(true);
  assert.equal(
    await copyTextToClipboard("5550001", {
      isSecureContext: false,
      navigator: {
        clipboard: { writeText: async () => assert.fail("not in an insecure context") },
      },
      document: insecure.doc,
    }),
    true,
  );
  assert.deepEqual(insecure.events, ["append", "copy:5550001", "remove", "refocus"]);
  assert.equal(insecure.children.length, 0);

  const refused = fakeDocument(true);
  assert.equal(
    await copyTextToClipboard("ICE-77", {
      isSecureContext: true,
      navigator: {
        clipboard: {
          writeText: async () => {
            throw new Error("NotAllowedError");
          },
        },
      },
      document: refused.doc,
    }),
    true,
  );
  assert.ok(refused.events.includes("copy:ICE-77"));

  const failing = fakeDocument(false);
  assert.equal(await copyTextToClipboard("X", { document: failing.doc }), false);
  assert.equal(await copyTextToClipboard("X", {}), false);
});

// ---------------------------------------------------------------------------------------
// Authorization and tenant scope

test("only an active Owner or Admin of the organization can load the admin request inbox", async () => {
  const handle = (userId: string, organizationId = ORG) => {
    const { db } = createDb(userId);
    return m.getAdminSupplyRequestDashboardFn.handle({
      data: { organizationId },
      context: { supabase: db, userId },
    });
  };
  await assert.rejects(handle(STAFF), /Forbidden: administrator access required/);
  await assert.rejects(handle(OUTSIDER), /Not a member of this organization/);
  const dashboard = await handle(ADMIN);
  const all = Object.values(dashboard.queues).flat() as Array<{
    id: string;
    items: SupplyRequestItemViewModel[];
  }>;
  assert.deepEqual(
    all.map((request) => request.id),
    [REQUEST],
  );
  assert.equal(all[0].items.length, 7);
  assert.ok(all[0].items.every((item) => item.vendorSku !== "OTHER-ORG-SKU"));
});

test("Order Prep adds no server function or staff route; its one migration is the listing guard", () => {
  const route = read("src/routes/_authenticated/supply-requests.tsx");
  assert.doesNotMatch(route, /order-prep|OrderPrep/);
  const staffFiles = [
    "src/routes/_authenticated/staff/index.tsx",
    "src/routes/_authenticated/staff/requests.tsx",
  ]
    .filter((path) => existsSync(join(root, path)))
    .map(read)
    .join("\n");
  assert.doesNotMatch(staffFiles, /OrderPrep|order-prep/);
  // The only database change is the listing guard, right after the released security migration.
  const migrations = readdirSync(join(root, "supabase/migrations"))
    .filter((name) => name.endsWith(".sql"))
    .sort();
  const guard = migrations.indexOf("20261211120000_admin_order_prep_listing_guard.sql");
  assert.equal(migrations[guard - 1], "20261210120000_security_revoke_client_truncate.sql");
  assert.deepEqual(
    migrations.filter((name) => /order_prep/.test(name)),
    ["20261211120000_admin_order_prep_listing_guard.sql"],
  );
});
