// Admin Order Prep integration: the real admin inbox handler (getAdminSupplyRequestDashboardFn
// with loadRequestItems, bundled with esbuild) over supabase-js and signed JWTs, against a local
// Postgres behind a real PostgREST. Started twice by supabase/tests/admin_order_prep_release_check.sh:
//   MEDSPEND_AOP_PHASE=pre   before 20261211120000_admin_order_prep_listing_guard.sql: a staff
//                            request is submitted and approved through the real RPCs, and both
//                            findings are reproduced (an admin rewrites the requested listing SKU
//                            through PostgREST, then restores it; an admin cannot read the
//                            archived inventory item of the request).
//   MEDSPEND_AOP_PHASE=post  after the migration: every rewrite is refused, the approved request
//                            still shows its original verified SKU and order list through
//                            ordering and receiving, and the admin reads the archived item.
// Skipped by `npm test`.
import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import { existsSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath } from "node:url";
import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import { build } from "esbuild";
import {
  formatVendorOrderList,
  groupOrderPrepLines,
  orderPrepLine,
} from "../src/supply-requests/order-prep.ts";
import type { SupplyRequestItemViewModel } from "../src/supply-requests/staff-dashboard.ts";

const REST_URL = process.env.MEDSPEND_ITEST_REST_URL ?? "";
const JWT_SECRET = process.env.MEDSPEND_ITEST_JWT_SECRET ?? "";
const PHASE = process.env.MEDSPEND_AOP_PHASE ?? "";
const configured = Boolean(REST_URL && JWT_SECRET && (PHASE === "pre" || PHASE === "post"));
if (configured && !/^http:\/\/(127\.0\.0\.1|localhost):\d+$/.test(REST_URL)) {
  throw new Error(`Refusing to run integration tests against a non-local address: ${REST_URL}`);
}
const skip = configured ? false : "needs supabase/tests/admin_order_prep_release_check.sh";

const id = (suffix: string) => `a0a10000-0000-4000-8000-000000000${suffix}`;
const OWNER = id("001");
const ADMIN = id("002");
const STAFF = id("003");
const OUTSIDER = id("004");
const ORG = id("101");
const VP_GAUZE = id("421");
const CL_WRAP = id("321");
const CL_GAUZE = id("322");
const P_GAUZE = id("411");
const INV_ICE = id("431");
const NOTE = "Order Prep integration request";

const encode = (value: object) => Buffer.from(JSON.stringify(value)).toString("base64url");
function signToken(claims: Record<string, unknown>) {
  const body = `${encode({ alg: "HS256", typ: "JWT" })}.${encode({ ...claims, exp: Math.floor(Date.now() / 1000) + 3600 })}`;
  return `${body}.${createHmac("sha256", JWT_SECRET).update(body).digest("base64url")}`;
}
const stripRestPrefix: typeof fetch = (input, init) =>
  fetch(String(input instanceof Request ? input.url : input).replace("/rest/v1", ""), init);
function clientFor(claims: Record<string, unknown>): SupabaseClient {
  return createClient(REST_URL || "http://127.0.0.1:1", "local-publishable-key", {
    global: { headers: { Authorization: `Bearer ${signToken(claims)}` }, fetch: stripRestPrefix },
    auth: { storage: undefined, persistSession: false, autoRefreshToken: false },
  });
}
const as = (sub: string) => clientFor({ role: "authenticated", sub });
const owner = configured ? as(OWNER) : (null as never);
const admin = configured ? as(ADMIN) : (null as never);
const staff = configured ? as(STAFF) : (null as never);
const outsider = configured ? as(OUTSIDER) : (null as never);
const service = configured ? clientFor({ role: "service_role" }) : (null as never);

async function must<T>(promise: PromiseLike<{ data: T; error: { message: string } | null }>) {
  const { data, error } = await promise;
  if (error) throw new Error(error.message);
  return data;
}

// The real handler, with createServerFn reduced to its handler (as the unit tests do).
const root = fileURLToPath(new URL("../", import.meta.url));
const cacheDir = join(root, `node_modules/.cache/admin-order-prep-itest-${process.pid}`);
// eslint-disable-next-line @typescript-eslint/no-explicit-any
let m: Record<string, any> = {};
if (configured) {
  mkdirSync(cacheDir, { recursive: true });
  after(() => rmSync(cacheDir, { recursive: true, force: true }));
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
  const resolveSource = (base: string) => {
    for (const candidate of [`${base}.ts`, `${base}.tsx`, join(base, "index.ts"), base])
      if (existsSync(candidate)) return candidate;
    throw new Error(`Cannot resolve ${base}`);
  };
  const entry = join(cacheDir, "entry.ts");
  writeFileSync(
    entry,
    `export { getAdminSupplyRequestDashboardFn } from "@/lib/supply-requests.functions";`,
  );
  const bundlePath = join(cacheDir, "bundle.cjs");
  await build({
    entryPoints: [entry],
    bundle: true,
    format: "cjs",
    platform: "node",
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
  m = createRequire(import.meta.url)(bundlePath);
}

type Request = { id: string; lifecycleStatus: string; items: SupplyRequestItemViewModel[] };
async function inbox(client: SupabaseClient, userId: string): Promise<Request> {
  const dashboard = await m.getAdminSupplyRequestDashboardFn.handle({
    data: { organizationId: ORG },
    context: { supabase: client, userId },
  });
  const all = Object.values(dashboard.queues).flat() as Request[];
  const requestId = (await requestRow()).id;
  const found = all.find((request) => request.id === requestId);
  assert.ok(found, "the request is in the admin inbox");
  return found;
}
async function requestRow() {
  const rows = await must(
    service.from("supply_requests").select("id,status,updated_at").eq("notes", NOTE),
  );
  assert.equal(rows.length, 1);
  return rows[0] as { id: string; status: string; updated_at: string };
}
const byName = (request: Request, name: string) => {
  const item = request.items.find((line) => line.name === name);
  assert.ok(item, `line ${name}`);
  return item;
};
const listingSku = async () =>
  (await must(service.from("vendor_products").select("vendor_sku").eq("id", VP_GAUZE).single()))
    .vendor_sku as string;
const HENRY_SCHEIN_LIST =
  "SKU\tProduct\tPackage\tQuantity\tUnit\n1127149\tGauze sponges 4x4\t200/Pk (not verified)\t2\tpack\n555-0001\tElastic wrap 4 in\t12 rolls\t6\tUnit not specified";

test(
  "pre-guard: a staff request is approved, and both findings reproduce",
  { skip: skip || PHASE !== "pre" },
  async () => {
    await must(
      staff.rpc("submit_supply_request", {
        _organization_id: ORG,
        _request_type: "reorder",
        _team_id: null,
        _location_id: null,
        _notes: NOTE,
        _items: [
          { productId: P_GAUZE, vendorProductId: VP_GAUZE, quantity: 2 },
          { catalogVendorProductId: CL_WRAP, quantity: 6 },
          { inventoryItemId: INV_ICE, quantity: 3 },
          { freeTextItem: "Blue foam roller, 36 in", quantity: 1 },
        ],
      }),
    );
    await must(
      admin.rpc("decide_supply_request", {
        _organization_id: ORG,
        _request_id: (await requestRow()).id,
        _decision: "approved",
        _staff_visible_note: null,
        _internal_note: null,
        _expected_updated_at: (await requestRow()).updated_at,
      }),
    );
    assert.equal((await requestRow()).status, "approved");
    // The inventory item is archived after the request (an owner's inventory decision).
    await must(service.from("inventory_items").update({ active: false }).eq("id", INV_ICE));

    const approved = await inbox(admin, ADMIN);
    assert.equal(formatVendorOrderList(groupOrderPrepLines(approved.items)[0]), HENRY_SCHEIN_LIST);

    // F1 reproduced: an admin rewrites the requested listing's SKU through PostgREST, and the
    // approved request now shows the new SKU as verified.
    const patched = await must(
      admin
        .from("vendor_products")
        .update({ vendor_sku: "9999999" })
        .eq("id", VP_GAUZE)
        .select("id"),
    );
    assert.equal(patched.length, 1);
    const rewritten = await inbox(admin, ADMIN);
    const line = orderPrepLine(byName(rewritten, "Gauze sponges 4x4"));
    assert.equal(line.kind, "listed");
    assert.equal(line.sku, "9999999");
    await must(admin.from("vendor_products").update({ vendor_sku: "1127149" }).eq("id", VP_GAUZE));
    assert.equal(await listingSku(), "1127149");

    // F2 reproduced: the non-owner admin cannot read the archived item; the owner can.
    const adminIce = (await inbox(admin, ADMIN)).items.find(
      (item) => item.inventoryItemId === INV_ICE,
    )!;
    assert.notEqual(adminIce.name, "Ice bags");
    assert.equal(adminIce.vendorSku, null);
    const ownerIce = (await inbox(owner, OWNER)).items.find(
      (item) => item.inventoryItemId === INV_ICE,
    )!;
    assert.equal(ownerIce.name, "Ice bags");
  },
);

test(
  "post-guard: requested SKUs cannot be rewritten by anyone, through PostgREST or as service role",
  { skip: skip || PHASE !== "post" },
  async () => {
    for (const [who, client] of [
      ["admin", admin],
      ["owner", owner],
      ["service role", service],
    ] as const) {
      const { error } = await client
        .from("vendor_products")
        .update({ vendor_sku: "9999999" })
        .eq("id", VP_GAUZE);
      assert.ok(error, `${who} rewrite refused`);
      assert.match(error.message, /is on a supply request; its SKU cannot change/, who);
      const vendorMove = await client
        .from("vendor_products")
        .update({ vendor_sku: "1127149 " })
        .eq("id", VP_GAUZE);
      assert.ok(vendorMove.error, `${who} whitespace change refused`);
    }
    for (const [who, client] of [
      ["staff", staff],
      ["another organization", outsider],
    ] as const) {
      const rows = await must(
        client
          .from("vendor_products")
          .update({ vendor_sku: "9999999" })
          .eq("id", VP_GAUZE)
          .select("id"),
      );
      assert.deepEqual(rows, [], who);
    }
    const catalogRewrite = await service
      .from("catalog_vendor_products")
      .update({ vendor_sku: "555-0002" })
      .eq("id", CL_WRAP);
    assert.match(catalogRewrite.error?.message ?? "", /is on a supply request/);
    const catalogPackage = await service
      .from("catalog_vendor_products")
      .update({ package_quantity: 24 })
      .eq("id", CL_WRAP);
    assert.match(catalogPackage.error?.message ?? "", /verified package cannot change/);
    const deleted = await service.from("vendor_products").delete().eq("id", VP_GAUZE);
    assert.match(deleted.error?.message ?? "", /foreign key/);
    assert.equal(await listingSku(), "1127149");
  },
);

test(
  "post-guard: the approved request keeps its verified SKU and order list through ordering and receiving",
  { skip: skip || PHASE !== "post" },
  async () => {
    // Adopting the same-SKU global listing is still allowed; the requested SKU is unchanged and
    // the line gains the global listing's page and verified package.
    await must(
      owner.rpc("adopt_catalog_vendor_product", {
        _organization_id: ORG,
        _catalog_vendor_product_id: CL_GAUZE,
      }),
    );
    const expected =
      "SKU\tProduct\tPackage\tQuantity\tUnit\n1127149\tGauze sponges 4x4\t200 each\t2\tpack\n555-0001\tElastic wrap 4 in\t12 rolls\t6\tUnit not specified";
    for (const status of ["approved", "ordered", "received"]) {
      const current = await requestRow();
      if (current.status !== status && status === "received") {
        await must(
          admin.rpc("receive_supply_request", {
            _organization_id: ORG,
            _request_id: current.id,
            _staff_visible_note: null,
            _internal_note: null,
            _inventory_location_id: (
              await must(
                service
                  .from("inventory_locations")
                  .select("id")
                  .eq("organization_id", ORG)
                  .eq("kind", "unassigned")
                  .single(),
              )
            ).id,
          }),
        );
      } else if (current.status !== status) {
        await must(
          admin.rpc("transition_supply_request", {
            _organization_id: ORG,
            _request_id: current.id,
            _status: status,
            _internal_note: null,
            _staff_visible_note: null,
          }),
        );
      }
      for (const [client, userId] of [
        [admin, ADMIN],
        [owner, OWNER],
      ] as const) {
        const request = await inbox(client, userId);
        assert.equal(request.lifecycleStatus, status);
        const gauze = orderPrepLine(byName(request, "Gauze sponges 4x4"));
        assert.equal(gauze.kind, "listed");
        assert.equal(gauze.sku, "1127149");
        assert.equal(gauze.listingUrl, "https://www.henryschein.com/us-en/medical/p/1127149");
        assert.equal(formatVendorOrderList(groupOrderPrepLines(request.items)[0]), expected);
      }
    }
  },
);

test(
  "post-guard: the admin reads the request's archived inventory item; staff and other organizations do not",
  { skip: skip || PHASE !== "post" },
  async () => {
    for (const [client, userId] of [
      [admin, ADMIN],
      [owner, OWNER],
    ] as const) {
      const ice = byName(await inbox(client, userId), "Ice bags");
      assert.equal(ice.inventoryArchived, true);
      assert.equal(ice.vendorSku, "ICE-77");
      const line = orderPrepLine(ice);
      assert.equal(line.kind, "unverified");
      assert.equal(line.note, "Archived inventory item.");
    }
    // Staff: never the archived item, and no admin inbox.
    assert.deepEqual(
      await must(
        staff.rpc("get_supply_request_inventory_identities", {
          _organization_id: ORG,
          _inventory_item_ids: [INV_ICE],
        }),
      ),
      [],
    );
    await assert.rejects(inbox(staff, STAFF), /Forbidden: administrator access required/);
    // Another organization: refused.
    const other = await outsider.rpc("get_supply_request_inventory_identities", {
      _organization_id: ORG,
      _inventory_item_ids: [INV_ICE],
    });
    assert.match(other.error?.message ?? "", /organization membership required/);
    await assert.rejects(inbox(outsider, OUTSIDER), /Not a member of this organization/);
    // The admin still cannot read archived items no request names (a direct read is active-only).
    const direct = await must(admin.from("inventory_items").select("id").eq("id", INV_ICE));
    assert.deepEqual(direct, []);
  },
);
