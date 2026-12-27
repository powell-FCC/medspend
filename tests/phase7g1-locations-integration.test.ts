// Phase 7G.1 API integration: the application's own server functions (validation, role check,
// argument names) against a real PostgREST and database, with signed user JWTs for every role.
// Started by supabase/tests/run_phase7g1_locations_integration.sh; skipped by a plain
// `npm test`. The scenarios run in order and build on each other.
import assert from "node:assert/strict";
import { createHmac, randomUUID } from "node:crypto";
import { mkdirSync, rmSync } from "node:fs";
import { createRequire } from "node:module";
import { join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath } from "node:url";
import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import { build } from "esbuild";
import type {
  LocationHome,
  LocationNode,
  StockSearchRow,
} from "../src/inventory/staff-locations.ts";
import { staffMessage } from "../src/inventory/staff-locations.ts";
import { buildCountSubmission, type CountPage } from "../src/inventory/count.ts";
import type { CountReviewQueue } from "../src/inventory/count-review.ts";

const REST_URL = process.env.MEDSPEND_ITEST_REST_URL ?? "";
const JWT_SECRET = process.env.MEDSPEND_ITEST_JWT_SECRET ?? "";
const configured = Boolean(REST_URL && JWT_SECRET);
if (configured && !/^http:\/\/(127\.0\.0\.1|localhost):\d+$/.test(REST_URL)) {
  throw new Error(`Refusing to run integration tests against a non-local address: ${REST_URL}`);
}
const skip = configured ? false : "needs supabase/tests/run_phase7g1_locations_integration.sh";

const id = (n: number) => `77771000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const ORG = id(101);
const OTHER_ORG = id(102);
const TAPE = id(201);
const WRAP = id(202);
const GAUZE = id(203);
const GLOVES = id(204);
const SPLINTS = id(211);

const encode = (value: object) => Buffer.from(JSON.stringify(value)).toString("base64url");
function clientFor(claims: Record<string, unknown>): SupabaseClient {
  const body = `${encode({ alg: "HS256", typ: "JWT" })}.${encode({ ...claims, exp: Math.floor(Date.now() / 1000) + 3600 })}`;
  const token = `${body}.${createHmac("sha256", JWT_SECRET).update(body).digest("base64url")}`;
  return createClient(REST_URL || "http://127.0.0.1:1", "local-publishable-key", {
    global: {
      headers: { Authorization: `Bearer ${token}` },
      fetch: (input, init) => fetch(String(input).replace("/rest/v1", ""), init),
    },
    auth: { storage: undefined, persistSession: false, autoRefreshToken: false },
  });
}
const user = (n: number) => ({
  userId: id(n),
  supabase: clientFor({ role: "authenticated", sub: id(n) }),
});
type User = ReturnType<typeof user>;
const owner = user(1);
const admin = user(2);
const staff = user(3);
const otherOwner = user(4);
const removed = user(5);
const stranger = user(999);
const anon: User = { userId: id(999), supabase: clientFor({ role: "anon" }) };

// The real server-function modules, with only TanStack Start's transport replaced: a call runs
// the function's own validator and handler with the signed client as its context.
const root = fileURLToPath(new URL("../", import.meta.url));
const work = join(root, "node_modules/.cache/phase7g1-integration");
type ServerFn = (as: User, data: Record<string, unknown>) => Promise<never>;
let fns: Record<string, ServerFn> = {};
if (configured) {
  mkdirSync(work, { recursive: true });
  after(() => rmSync(work, { recursive: true, force: true }));
  const stubs: Record<string, string> = {
    "@tanstack/react-start": `
      export const createServerFn = () => {
        let validate = (value) => value;
        const builder = {
          middleware: () => builder,
          inputValidator: (next) => ((validate = next), builder),
          handler: (run) => async (context, data) => run({ data: validate(data), context }),
        };
        return builder;
      };`,
    "@/integrations/supabase/auth-middleware": "export const requireSupabaseAuth = null;",
  };
  await build({
    stdin: {
      contents: `
        export * from "@/lib/inventory-locations.functions";
        export * from "@/lib/inventory-count.functions";
        export * from "@/lib/inventory-replenishment.functions";
        export * from "@/lib/inventory-review.functions";
        export { moveInventoryStockFn, adjustInventoryQuantityFn } from "@/lib/inventory.functions";`,
      resolveDir: root,
      loader: "ts",
    },
    bundle: true,
    format: "cjs",
    platform: "node",
    packages: "external",
    outfile: join(work, "fns.cjs"),
    logLevel: "silent",
    tsconfig: join(root, "tsconfig.json"),
    plugins: [
      {
        name: "stubs",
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
  fns = createRequire(import.meta.url)(join(work, "fns.cjs"));
}
const call = async <T>(name: string, as: User, data: Record<string, unknown>): Promise<T> => {
  assert.ok(fns[name], `${name} exists`);
  return (await fns[name](as, { organizationId: ORG, ...data })) as T;
};
const home = (locationId: string, as = staff) =>
  call<LocationHome>("getLocationHomeFn", as, { locationId });
const itemIn = async (locationId: string, itemId: string) =>
  (await home(locationId)).items.find((item) => item.inventoryItemId === itemId);

const place: Record<string, string> = {};
const create = async (as: User, name: string, type: string, parent: string | null = null) => {
  const result = await call<{ locationId: string; path: string }>("createLocationFn", as, {
    name,
    locationType: type,
    parentId: parent,
    requestKey: randomUUID(),
  });
  place[name] = result.locationId;
  return result;
};

test(
  "staff build a room, cabinet and shelves; a retry creates nothing twice",
  { skip },
  async () => {
    await create(staff, "First Team ATR", "room");
    await create(staff, "Cabinet A", "cabinet", place["First Team ATR"]);
    const shelf = await create(staff, "Shelf 1", "shelf", place["Cabinet A"]);
    assert.equal(shelf.path, "First Team ATR › Cabinet A › Shelf 1");
    await create(admin, "Cabinet B", "cabinet", place["First Team ATR"]);
    await create(owner, "Travel Bag", "bag");

    const input = { name: "Shelf 2", locationType: "shelf", parentId: place["Cabinet A"] };
    const requestKey = randomUUID();
    const first = await call<{ locationId: string }>("createLocationFn", staff, {
      ...input,
      requestKey,
    });
    const retry = await call<{ locationId: string; replayed: boolean }>("createLocationFn", staff, {
      ...input,
      requestKey,
    });
    assert.equal(retry.locationId, first.locationId);
    assert.equal(retry.replayed, true);
    place["Shelf 2"] = first.locationId;

    await assert.rejects(
      create(staff, "shelf 1", "shelf", place["Cabinet A"]),
      /already exists here/,
    );
    const tree = await call<LocationNode[]>("listLocationTreeFn", staff, {});
    assert.deepEqual(
      tree
        .filter((node) => node.kind === "storage")
        .map((node) => node.path)
        .sort(),
      [
        "First Team ATR",
        "First Team ATR › Cabinet A",
        "First Team ATR › Cabinet A › Shelf 1",
        "First Team ATR › Cabinet A › Shelf 2",
        "First Team ATR › Cabinet B",
        "Travel Bag",
      ],
    );
  },
);

test("nobody outside the organization sees or changes a location", { skip }, async () => {
  for (const [as, name] of [
    [otherOwner, "another organization's owner"],
    [removed, "a removed member"],
    [stranger, "a non-member"],
    [anon, "anon"],
  ] as const) {
    for (const [fn, data] of [
      ["listLocationTreeFn", {}],
      ["getLocationHomeFn", { locationId: place["Cabinet A"] }],
      ["searchStockFn", {}],
      ["createLocationFn", { name: "X", locationType: "bin", parentId: null, requestKey: "k" }],
      [
        "putAwayStockFn",
        {
          inventoryItemId: TAPE,
          toLocationId: place["Cabinet A"],
          quantity: "1",
          requestKey: "k",
        },
      ],
      ["requestItemFn", { locationId: null, requestedName: "X", details: "", requestKey: "k" }],
    ] as const)
      await assert.rejects(call(fn, as, data), Error, `${name}: ${fn}`);
  }
  // Their own organization's functions never accept this organization's location or item.
  await assert.rejects(
    call("getLocationHomeFn", otherOwner, {
      organizationId: OTHER_ORG,
      locationId: place["Cabinet A"],
    }),
    /not found/,
  );
  await assert.rejects(
    call("addLocationItemsFn", staff, {
      locationId: place["Cabinet A"],
      inventoryItemIds: [id(299)],
    }),
    /not in your inventory/,
  );
});

test(
  "contents: assigned items appear at 0, and no commercial field reaches Staff",
  { skip },
  async () => {
    await call("addLocationItemsFn", staff, {
      locationId: place["Cabinet A"],
      inventoryItemIds: [TAPE, WRAP, GAUZE, SPLINTS],
    });
    const again = await call<{ assigned: string[]; alreadyAssigned: string[] }>(
      "addLocationItemsFn",
      staff,
      { locationId: place["Cabinet A"], inventoryItemIds: [TAPE] },
    );
    assert.deepEqual([again.assigned.length, again.alreadyAssigned.length], [0, 1]);
    const contents = await home(place["Cabinet A"]);
    assert.equal(contents.items.length, 4);
    const tape = contents.items.find((item) => item.inventoryItemId === TAPE)!;
    assert.deepEqual([tape.quantity, tape.unassignedQuantity, tape.assigned], ["0", "48", true]);
    assert.equal(contents.location.path, "First Team ATR › Cabinet A");
    assert.equal(contents.role, "staff");
    assert.equal(contents.capabilities.archiveToUnassigned, false);
    assert.equal(contents.capabilities.use, false, "Use arrives in 7G.2");
    const search = await call<StockSearchRow[]>("searchStockFn", staff, { query: "tape" });
    assert.equal(search[0].inventoryItemId, TAPE);
    for (const payload of [contents, search])
      assert.doesNotMatch(
        JSON.stringify(payload),
        /vendor|price|cost|budget|invoice(?!s)|Hidden Vendor/i,
      );
  },
);

test("put away: exact, once, and never more than is waiting", { skip }, async () => {
  const input = {
    inventoryItemId: TAPE,
    toLocationId: place["Cabinet A"],
    quantity: "20",
    requestKey: randomUUID(),
  };
  const first = await call<Record<string, unknown>>("putAwayStockFn", staff, input);
  assert.equal(first.locationQuantity, "20");
  assert.equal(first.unassignedQuantity, "28");
  const retry = await call<Record<string, unknown>>("putAwayStockFn", staff, input);
  assert.equal(retry.replayed, true);
  assert.equal((await itemIn(place["Cabinet A"], TAPE))?.quantity, "20", "moved once");

  const tooMany = await call("putAwayStockFn", staff, {
    ...input,
    quantity: "500",
    requestKey: randomUUID(),
  }).then(
    () => null,
    (error: Error) => error,
  );
  assert.ok(tooMany);
  assert.match(staffMessage(tooMany, ""), /^Only 28 rolls of .+ left to put away/);
  await assert.rejects(
    call("putAwayStockFn", staff, { ...input, quantity: "0", requestKey: randomUUID() }),
    /greater than zero/,
  );
});

test(
  "roles: staff cannot move stock, adjust, or turn labels off; admins cannot adjust",
  { skip },
  async () => {
    const label = await call<{ token: string }>("issueLocationLabelFn", staff, {
      locationId: place["Cabinet A"],
    });
    const resolved = await call<Record<string, unknown>>("resolveCountLabelFn", staff, {
      token: label.token,
    });
    assert.deepEqual([resolved.status, resolved.locationId], ["available", place["Cabinet A"]]);
    const outsider = await call<Record<string, unknown>>("resolveCountLabelFn", otherOwner, {
      token: label.token,
    });
    assert.equal(outsider.status, "unavailable");
    assert.equal(outsider.locationName, undefined, "nothing is revealed to an outsider");

    await assert.rejects(
      call("revokeLocationLabelsFn", staff, { locationId: place["Cabinet A"] }),
      /owner or admin access required/,
    );
    const move = {
      inventoryItemId: TAPE,
      fromInventoryLocationId: place["Cabinet A"],
      toInventoryLocationId: place["Cabinet B"],
      quantity: 2,
      requestKey: randomUUID(),
    };
    await assert.rejects(
      call("moveInventoryStockFn", staff, move),
      /owner or admin access required/,
    );
    await call("moveInventoryStockFn", admin, move);
    assert.equal((await itemIn(place["Cabinet B"], TAPE))?.quantity, "2");
    // The database refuses too, when the application's own check is skipped.
    const direct = await staff.supabase.rpc("move_inventory_stock", {
      _organization_id: ORG,
      _inventory_item_id: TAPE,
      _from_inventory_location_id: place["Cabinet A"],
      _to_inventory_location_id: place["Cabinet B"],
      _quantity: 1,
      _idempotency_key: randomUUID(),
    });
    assert.match(direct.error?.message ?? "", /owner or admin access required/);
    for (const as of [staff, admin]) {
      const adjust = await as.supabase.rpc("adjust_inventory_location_quantity", {
        _organization_id: ORG,
        _inventory_item_id: TAPE,
        _inventory_location_id: place["Cabinet A"],
        _quantity_delta: 5,
        _reason: "correction",
      });
      assert.ok(adjust.error, "only owners adjust quantities");
    }
  },
);

test(
  "a gain with stock still waiting is held as U; additional stock needs an admin and a reason",
  { skip },
  async () => {
    const cabinet = place["Cabinet A"];
    const page = await call<{
      items: Array<{ inventoryItemId: string; quantity: string; version: number }>;
    }>("getCountLocationFn", staff, { locationId: cabinet });
    assert.equal(page.items.length, 4, "assigned items at 0 are counted too");
    const lines = page.items.map((item) => ({
      inventoryItemId: item.inventoryItemId,
      observedVersion: item.version,
      countedQuantity: item.inventoryItemId === WRAP ? "2" : item.quantity,
    }));
    const saved = await call<{
      heldCount: number;
      heldItems: Array<{ inventoryItemId: string; ruleCodes: string[] }>;
    }>("submitCountFn", staff, { locationId: cabinet, lines, requestKey: randomUUID(), notes: {} });
    assert.equal(saved.heldCount, 1);
    assert.equal(saved.heldItems[0].inventoryItemId, WRAP);
    assert.ok(saved.heldItems[0].ruleCodes.includes("U"));
    const held = await itemIn(cabinet, WRAP);
    assert.deepEqual([held?.quantity, held?.underReview], ["0", true]);

    const { rows } = await call<{
      rows: Array<{ countLineId: string; inventoryItemId: string; currentVersion: number }>;
    }>("listCountReviewQueueFn", admin, {});
    const row = rows.find((candidate) => candidate.inventoryItemId === WRAP)!;
    const decision = {
      countLineIds: [row.countLineId],
      reason: "",
      exceptional: false,
      expectedVersions: { [row.countLineId]: row.currentVersion },
    };
    await assert.rejects(
      call("decideCountLinesFn", admin, {
        ...decision,
        decision: "approve",
        requestKey: randomUUID(),
      }),
      /still in Unassigned/,
    );
    const additional = { ...decision, reason: "Donated by the academy, not the delivery" };
    await assert.rejects(
      call("approveAdditionalStockFn", staff, { ...additional, requestKey: randomUUID() }),
      /owner or admin access required/,
    );
    await assert.rejects(
      call("approveAdditionalStockFn", admin, {
        ...additional,
        reason: "short",
        requestKey: randomUUID(),
      }),
      Error,
    );
    await call("approveAdditionalStockFn", admin, { ...additional, requestKey: randomUUID() });
    assert.deepEqual(
      [(await itemIn(cabinet, WRAP))?.quantity, (await itemIn(cabinet, WRAP))?.unassignedQuantity],
      ["2", "24"],
      "the cabinet gains; Unassigned is untouched",
    );
    const log = await call<Array<Record<string, unknown>>>(
      "listAdditionalStockApprovalsFn",
      admin,
      {},
    );
    assert.equal(log[0].reason, additional.reason);
    assert.equal(log[0].locationPath, "First Team ATR › Cabinet A");
    await assert.rejects(call("listAdditionalStockApprovalsFn", staff, {}), /owner or admin/);
  },
);

// 8 units exist: 5 listed on the counted shelf, 3 in Unassigned, all 8 really on the shelf.
test(
  "stock moved after a count: every indirect path needs a recount, and the total stays 8",
  { skip },
  async () => {
    const paths: Record<string, (item: string, shelf: string, other: string) => Promise<unknown>> =
      {
        "staff remove the other shelf": (_item, shelf, other) =>
          call("removeLocationFn", staff, {
            locationId: other,
            destinationId: shelf,
            requestKey: randomUUID(),
          }),
        "an admin moves it on": (item, shelf, other) =>
          call("moveInventoryStockFn", admin, {
            inventoryItemId: item,
            fromInventoryLocationId: other,
            toInventoryLocationId: shelf,
            quantity: 3,
            requestKey: randomUUID(),
          }),
        "it stays on the other shelf": async () => undefined,
      };
    for (const [n, [label, finish]] of Object.entries(paths).entries()) {
      const added = await owner.supabase
        .from("inventory_items")
        .insert({ organization_id: ORG, name: `Late ${n}`, unit: "each", quantity: 0 })
        .select("id")
        .single();
      assert.equal(added.error, null, label);
      const item = added.data!.id as string;
      const received = await owner.supabase.rpc("adjust_inventory_quantity", {
        _organization_id: ORG,
        _inventory_item_id: item,
        _adjustment_amount: 8,
        _reason: "Correction",
      });
      assert.equal(received.error, null, label);
      const shelf = (await create(staff, `Late shelf ${n}`, "shelf")).locationId;
      const other = (await create(staff, `Late kit ${n}`, "kit")).locationId;
      const put = (toLocationId: string, quantity: string) =>
        call("putAwayStockFn", staff, {
          inventoryItemId: item,
          toLocationId,
          quantity,
          requestKey: randomUUID(),
        });
      const total = async () =>
        (await owner.supabase.from("inventory_items").select("quantity").eq("id", item).single())
          .data!.quantity;
      await put(shelf, "5");
      const open = () => call<CountPage>("getCountLocationFn", staff, { locationId: shelf });
      const save = (page: CountPage) =>
        call<{ heldCount: number }>("submitCountFn", staff, {
          locationId: shelf,
          lines: buildCountSubmission(page.items, { [item]: "8" }),
          requestKey: randomUUID(),
        });
      const opened = await open();
      assert.equal((await save(opened)).heldCount, 1, label);
      const row = async () =>
        (await call<CountReviewQueue>("listCountReviewQueueFn", admin, {})).rows.find(
          (candidate) => candidate.inventoryItemId === item,
        )!;
      assert.deepEqual(
        [(await row()).gainCheck?.unassignedQuantity, (await row()).gainCheck?.recountPlaces],
        ["3", null],
        label,
      );

      await put(other, "3");
      await finish(item, shelf, other);
      const stale = await row();
      const places = n === 2 ? `Late shelf ${n} and Late kit ${n}` : `Late shelf ${n}`;
      assert.equal(stale.gainCheck?.recountPlaces, places, label);
      const decision = {
        countLineIds: [stale.countLineId],
        reason: "Really is additional stock",
        exceptional: false,
        expectedVersions: { [stale.countLineId]: stale.currentVersion },
      };
      const refused = new RegExp(`Recount ${places}; the new count replaces this one`);
      await assert.rejects(
        call("decideCountLinesFn", admin, {
          ...decision,
          decision: "approve",
          requestKey: randomUUID(),
        }),
        refused,
        label,
      );
      await assert.rejects(
        call("approveAdditionalStockFn", admin, { ...decision, requestKey: randomUUID() }),
        refused,
        label,
      );
      assert.equal(await total(), 8, label);
      assert.equal((await itemIn(shelf, item))?.quantity, n === 2 ? "5" : "8", label);
      if (n !== 2) continue;

      // Counting only this shelf again finds the same stock again: the other one comes first.
      assert.equal((await save(await open())).heldCount, 1, label);
      const again = await row();
      assert.equal(again.gainCheck?.recountPlaces, `Late kit ${n}`);
      assert.equal(again.gainCheck?.recountHere, false);
      await assert.rejects(
        call("decideCountLinesFn", admin, {
          countLineIds: [again.countLineId],
          decision: "approve",
          expectedVersions: { [again.countLineId]: again.currentVersion },
          requestKey: randomUUID(),
        }),
        new RegExp(`Recount Late kit ${n} first`),
      );
      // Stock put away while the count page was open: the save is refused, whatever its size.
      const more = await owner.supabase.rpc("adjust_inventory_quantity", {
        _organization_id: ORG,
        _inventory_item_id: item,
        _adjustment_amount: 1,
        _reason: "Correction",
      });
      assert.equal(more.error, null);
      const page = await open();
      await put(other, "1");
      await assert.rejects(save(page), /Inventory changed while you were counting/);
      assert.equal(await total(), 9, label);
    }
  },
);

// 15 units exist: 5 listed on A, 10 on B, all 15 really on A.
test(
  "the same stock counted at two places: never one-sided, settled together, the total stays 15",
  { skip },
  async () => {
    const added = await owner.supabase
      .from("inventory_items")
      .insert({ organization_id: ORG, name: "Swap", unit: "each", quantity: 0 })
      .select("id")
      .single();
    assert.equal(added.error, null);
    const item = added.data!.id as string;
    const received = await owner.supabase.rpc("adjust_inventory_quantity", {
      _organization_id: ORG,
      _inventory_item_id: item,
      _adjustment_amount: 15,
      _reason: "Correction",
    });
    assert.equal(received.error, null);
    const a = (await create(staff, "Swap A", "shelf")).locationId;
    const b = (await create(staff, "Swap B", "shelf")).locationId;
    for (const [toLocationId, quantity] of [
      [b, "10"],
      [a, "5"],
    ])
      await call("putAwayStockFn", staff, {
        inventoryItemId: item,
        toLocationId,
        quantity,
        requestKey: randomUUID(),
      });
    const total = async () =>
      (await owner.supabase.from("inventory_items").select("quantity").eq("id", item).single())
        .data!.quantity;
    const open = (locationId: string) =>
      call<CountPage>("getCountLocationFn", staff, { locationId });
    const save = async (locationId: string, counted: string) => {
      const page = await open(locationId);
      return call<{ heldCount: number }>("submitCountFn", staff, {
        locationId,
        lines: buildCountSubmission(page.items, { [item]: counted }),
        requestKey: randomUUID(),
      });
    };
    const rowAt = async (locationId: string) =>
      (await call<CountReviewQueue>("listCountReviewQueueFn", admin, {})).rows.find(
        (row) => row.inventoryItemId === item && row.inventoryLocationId === locationId,
      )!;
    assert.equal((await open(b)).items[0].needsEntry, false, "an ordinary item is prefilled");
    assert.equal((await save(a, "15")).heldCount, 1);
    assert.equal((await open(b)).items[0].needsEntry, true, "B may hold the same stock");
    assert.equal((await save(b, "0")).heldCount, 1);

    const gain = await rowAt(a);
    const loss = await rowAt(b);
    assert.deepEqual(
      gain.gainCheck?.openLosses.map((open) => [open.path, open.state, open.missing]),
      [["Swap B", "waiting", "10"]],
    );
    const versions = {
      [gain.countLineId]: gain.currentVersion,
      [loss.countLineId]: loss.currentVersion,
    };
    const alone = {
      countLineIds: [gain.countLineId],
      reason: "Really is additional stock",
      exceptional: false,
      expectedVersions: versions,
    };
    const refused = /counted short at Swap B, and that is not settled/;
    await assert.rejects(
      call("decideCountLinesFn", admin, {
        ...alone,
        decision: "approve",
        requestKey: randomUUID(),
      }),
      refused,
    );
    await assert.rejects(
      call("approveAdditionalStockFn", admin, { ...alone, requestKey: randomUUID() }),
      refused,
    );
    const settle = {
      gainLineIds: [gain.countLineId],
      lossLineIds: [loss.countLineId],
      reason: "",
      expectedVersions: versions,
      requestKey: randomUUID(),
    };
    for (const as of [staff, otherOwner, removed, anon])
      await assert.rejects(call("settleCountLinesFn", as, settle), Error);
    assert.equal(await total(), 15);
    await call("settleCountLinesFn", admin, settle);
    await call("settleCountLinesFn", admin, settle);
    assert.equal(await total(), 15);
    assert.deepEqual(
      [(await itemIn(a, item))?.quantity, (await itemIn(b, item))?.quantity],
      ["15", "0"],
    );
    const settled = await call<Array<Record<string, unknown>>>("listCountRelocationsFn", admin, {});
    assert.deepEqual(
      settled.map((row) => [row.itemName, row.quantity, row.fromPath, row.toPath]),
      [["Swap", "10", "Swap B", "Swap A"]],
      "a repeated request settles once",
    );
    await assert.rejects(call("listCountRelocationsFn", staff, {}), /owner or admin/);
  },
);

test(
  "keep at least / fill up to is open to staff, and a stale save is refused",
  { skip },
  async () => {
    const cabinet = place["Cabinet A"];
    const rule = {
      inventoryItemId: TAPE,
      locationId: cabinet,
      minimumQuantity: 6,
      targetQuantity: 24,
      expectedUpdatedAt: null,
    };
    const saved = await call<{ ruleId: string; updatedAt: string }>(
      "setReplenishmentRuleFn",
      staff,
      rule,
    );
    assert.equal((await itemIn(cabinet, TAPE))?.rule?.target, "24");
    const stale = await call("setReplenishmentRuleFn", staff, rule).then(
      () => null,
      (error: Error) => error,
    );
    assert.ok(stale);
    assert.match(staffMessage(stale, ""), /^Someone changed this while you had it open/);
    // Listed with an enabled rule and stock: it stays until both are cleared.
    await assert.rejects(
      call("removeLocationItemFn", staff, { locationId: cabinet, inventoryItemId: TAPE }),
      /still has/,
    );
    await call("setReplenishmentRuleEnabledFn", staff, {
      ruleId: saved.ruleId,
      enabled: false,
      expectedUpdatedAt: saved.updatedAt,
    });
    assert.equal((await itemIn(cabinet, TAPE))?.rule?.enabled, false);
    await call("removeLocationItemFn", staff, { locationId: cabinet, inventoryItemId: SPLINTS });
    assert.equal(await itemIn(cabinet, SPLINTS), undefined);
  },
);

test(
  "can't find it: asked once, answered by an admin, shown where it was asked",
  { skip },
  async () => {
    const cabinet = place["Cabinet B"];
    const ask = (requestKey: string, requestedName = "Kinesiology tape") =>
      call<{ duplicate: boolean; requestedByMe?: boolean }>("requestItemFn", staff, {
        locationId: cabinet,
        requestedName,
        details: "blue, 2 inch",
        requestKey,
      });
    assert.equal((await ask(randomUUID())).duplicate, false);
    const twice = await ask(randomUUID(), "  kinesiology   TAPE ");
    assert.deepEqual([twice.duplicate, twice.requestedByMe], [true, true]);
    await ask(randomUUID(), "Ice machine");
    await assert.rejects(call("listItemRequestsFn", staff, {}), /owner or admin/);

    const open = await call<Array<{ id: string; requestedName: string; locationPath: string }>>(
      "listItemRequestsFn",
      admin,
      { status: "open" },
    );
    assert.equal(open.length, 2);
    const tape = open.find((row) => row.requestedName === "Kinesiology tape")!;
    assert.equal(tape.locationPath, "First Team ATR › Cabinet B");
    const resolve = (requestId: string, data: Record<string, unknown>) =>
      call("resolveItemRequestFn", admin, {
        requestId,
        inventoryItemId: null,
        addToLocation: false,
        note: "",
        requestKey: randomUUID(),
        ...data,
      });
    const ice = open.find((row) => row.requestedName === "Ice machine")!;
    await assert.rejects(
      resolve(ice.id, { outcome: "declined" }),
      Error,
      "a decline needs a reason",
    );
    await resolve(ice.id, { outcome: "declined", note: "Facilities own it" });
    await resolve(tape.id, { outcome: "added", inventoryItemId: GLOVES, addToLocation: true });
    const contents = await home(cabinet);
    assert.ok(contents.items.some((item) => item.inventoryItemId === GLOVES));
    assert.deepEqual(contents.itemRequests.map((row) => row.status).sort(), ["added", "declined"]);
  },
);

test(
  "remove and bring back: stock goes where chosen, only admins may send it to Unassigned",
  { skip },
  async () => {
    const shelf = place["Shelf 1"];
    await call("putAwayStockFn", staff, {
      inventoryItemId: GAUZE,
      toLocationId: shelf,
      quantity: "3.5",
      requestKey: randomUUID(),
    });
    const remove = (as: User, locationId: string, destinationId: string | null) =>
      call("removeLocationFn", as, { locationId, destinationId, requestKey: randomUUID() });
    await assert.rejects(remove(staff, place["Cabinet A"], null), /locations inside Cabinet A/);
    await assert.rejects(remove(staff, shelf, null), /still holds stock/);
    const tree = await call<LocationNode[]>("listLocationTreeFn", staff, {});
    const unassigned = tree.find((node) => node.kind === "unassigned")!.id;
    await assert.rejects(remove(staff, shelf, unassigned), /Choose a cabinet, shelf/);
    await remove(staff, shelf, place["Shelf 2"]);
    assert.equal((await itemIn(place["Shelf 2"], GAUZE))?.quantity, "3.5");
    assert.equal((await home(shelf)).location.active, false);
    await call("bringBackLocationFn", staff, { locationId: shelf });
    assert.equal((await home(shelf)).location.active, true);
    await remove(admin, place["Shelf 2"], unassigned);

    await call("moveLocationFn", staff, { locationId: shelf, parentId: place["Cabinet B"] });
    assert.equal((await home(shelf)).location.path, "First Team ATR › Cabinet B › Shelf 1");
    await assert.rejects(
      call("moveLocationFn", staff, { locationId: place["Cabinet B"], parentId: shelf }),
      /inside itself/,
    );
    await call("updateLocationFn", staff, {
      locationId: shelf,
      name: "Top shelf",
      description: null,
      locationType: "shelf",
    });
    const events = await call<Array<{ eventType: string }>>("listLocationEventsFn", staff, {
      locationId: shelf,
    });
    assert.deepEqual(
      events.slice(0, 4).map((event) => event.eventType),
      ["renamed", "moved", "restored", "archived"],
    );
  },
);

test("the deployed application keeps working on the new database", { skip }, async () => {
  const created = await owner.supabase.rpc("create_inventory_location", {
    _organization_id: ORG,
    _name: "Old App Closet",
  });
  assert.equal(created.error, null, "the three-argument create still resolves");
  assert.match(String(created.data), /^[0-9a-f-]{36}$/);
  const label = await owner.supabase.rpc("issue_inventory_location_label", {
    _organization_id: ORG,
    _inventory_location_id: created.data,
  });
  assert.equal(label.error, null);
  const archived = await owner.supabase.rpc("set_inventory_location_active", {
    _organization_id: ORG,
    _inventory_location_id: created.data,
    _active: false,
  });
  assert.equal(archived.error, null);
});

test(
  "the new tables and internal functions are closed to every client role",
  { skip },
  async () => {
    for (const as of [owner, admin, staff, anon]) {
      for (const table of [
        "inventory_location_items",
        "inventory_location_events",
        "inventory_item_requests",
        "inventory_count_relocations",
      ]) {
        const read = await as.supabase.from(table).select("*").limit(1);
        assert.ok(read.error, `${table} is not readable`);
        const write = await as.supabase.from(table).delete().neq("organization_id", randomUUID());
        assert.ok(write.error, `${table} is not writable`);
      }
      const internal = await as.supabase.rpc("inventory_transfer_internal", {});
      assert.ok(internal.error, "the transfer function is not callable");
    }
  },
);
