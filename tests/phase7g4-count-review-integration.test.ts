// Phase 7G.4 API integration: count review through a real PostgREST with signed user JWTs,
// exactly as the application calls it — the 7G.4 application's 5-argument count, the deployed
// application's 4-argument count, preview, the review queue and decisions, and every role:
// owner, admin, staff, another organization's owner, a removed member, a non-member, anon,
// and a single-administrator organization. Started by
// supabase/tests/run_phase7g4_count_review_integration.sh; skipped by a plain `npm test`.
import assert from "node:assert/strict";
import { createHmac, randomUUID } from "node:crypto";
import test from "node:test";
import { createClient } from "@supabase/supabase-js";

const REST_URL = process.env.MEDSPEND_ITEST_REST_URL ?? "";
const JWT_SECRET = process.env.MEDSPEND_ITEST_JWT_SECRET ?? "";
const configured = Boolean(REST_URL && JWT_SECRET);
if (configured && !/^http:\/\/(127\.0\.0\.1|localhost):\d+$/.test(REST_URL)) {
  throw new Error(`Refusing to run integration tests against a non-local address: ${REST_URL}`);
}
const skip = configured ? false : "needs supabase/tests/run_phase7g4_count_review_integration.sh";

const id = (n: number) => `74471000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const ORG = id(101);
const OTHER_ORG = id(102);
const SOLO_ORG = id(103);

const encode = (value: object) => Buffer.from(JSON.stringify(value)).toString("base64url");
function signToken(claims: Record<string, unknown>) {
  const body = `${encode({ alg: "HS256", typ: "JWT" })}.${encode({ ...claims, exp: Math.floor(Date.now() / 1000) + 3600 })}`;
  return `${body}.${createHmac("sha256", JWT_SECRET).update(body).digest("base64url")}`;
}
function clientFor(claims: Record<string, unknown>) {
  return createClient(REST_URL, "local-publishable-key", {
    global: {
      headers: { Authorization: `Bearer ${signToken(claims)}` },
      fetch: (input, init) => fetch(String(input).replace("/rest/v1", ""), init),
    },
    auth: { storage: undefined, persistSession: false, autoRefreshToken: false },
  });
}
type Client = ReturnType<typeof clientFor>;
const user = (n: number): Client =>
  configured ? clientFor({ role: "authenticated", sub: id(n) }) : (null as never);
const owner = user(1);
const admin = user(2);
const staff = user(3);
const otherOwner = user(4);
const removed = user(5);
const soloOwner = user(6);
const soloStaff = user(7);
const stranger = user(999);
const anon: Client = configured ? clientFor({ role: "anon" }) : (null as never);

type Page = {
  location: { pendingReviewCount: number };
  items: Array<{
    inventoryItemId: string;
    quantity: string;
    version: number;
    reviewState: string | null;
    underReview: boolean;
  }>;
};
type Summary = {
  sessionId: string;
  changedCount: number;
  heldCount: number;
  differenceCount: number;
  replayed: boolean;
  heldItems: Array<{ inventoryItemId: string; ruleCodes: string[]; difference: string }>;
};
type QueueRow = {
  countLineId: string;
  countSessionId: string;
  inventoryLocationId: string;
  counterNote: string | null;
  ruleCodes: string[];
  isOwnSubmission: boolean;
  exceptionEligible: boolean;
  currentVersion: number;
};

async function locationNamed(client: Client, organization: string, name: string) {
  const { data, error } = await client
    .from("inventory_locations")
    .select("id")
    .eq("organization_id", organization)
    .eq("name", name)
    .single();
  assert.equal(error, null);
  return data!.id as string;
}
async function page(client: Client, organization: string, location: string) {
  const { data, error } = await client.rpc("get_inventory_count_location", {
    _organization_id: organization,
    _inventory_location_id: location,
  });
  assert.equal(error, null);
  return data as unknown as Page;
}
const linesFor = (current: Page, counted: string) =>
  current.items.map((item) => ({
    inventoryItemId: item.inventoryItemId,
    observedVersion: item.version,
    countedQuantity: counted,
  }));
// The 7G.4 application's call.
async function count(
  client: Client,
  organization: string,
  location: string,
  counted: string,
  key = randomUUID(),
  notes: Record<string, string> = {},
) {
  const current = await page(client, organization, location);
  return client.rpc("submit_inventory_count", {
    _organization_id: organization,
    _inventory_location_id: location,
    _lines: linesFor(current, counted),
    _idempotency_key: key,
    _line_notes: notes,
  });
}
async function queue(client: Client, organization: string) {
  const { data, error } = await client.rpc("list_inventory_count_review_queue", {
    _organization_id: organization,
  });
  assert.equal(error, null);
  return data as unknown as { rows: QueueRow[]; otherAdministratorCount: number };
}
const decide = (
  client: Client,
  organization: string,
  lines: string[],
  decision: "approve" | "reject",
  options: {
    reason?: string;
    exceptional?: boolean;
    key?: string;
    expected?: Record<string, number>;
  } = {},
) =>
  client.rpc("decide_inventory_count_lines", {
    _organization_id: organization,
    _count_line_ids: lines,
    _decision: decision,
    _reason: options.reason ?? null,
    _exceptional: options.exceptional ?? false,
    _request_key: options.key ?? randomUUID(),
    _expected_versions: options.expected ?? null,
  });

test(
  "the deployed application's 4-argument count still saves automatic counts and refuses holds",
  { skip },
  async () => {
    const location = await locationNamed(owner, ORG, "Old App Shelf");
    const first = await page(staff, ORG, location);
    const auto = await staff.rpc("submit_inventory_count", {
      _organization_id: ORG,
      _inventory_location_id: location,
      _lines: linesFor(first, "19"),
      _idempotency_key: randomUUID(),
    });
    assert.equal(auto.error, null);
    assert.equal((auto.data as unknown as Summary).changedCount, 1);

    const second = await page(staff, ORG, location);
    const held = await staff.rpc("submit_inventory_count", {
      _organization_id: ORG,
      _inventory_location_id: location,
      _lines: linesFor(second, "12"),
      _idempotency_key: randomUUID(),
    });
    assert.equal(held.error?.code, "55000");
    assert.match(held.error?.message ?? "", /cannot send them for review.*Nothing was saved/);
    const after = await page(staff, ORG, location);
    assert.equal(after.items[0].quantity, "19", "nothing saved");
    assert.equal(after.items[0].version, second.items[0].version, "version unchanged");
  },
);

test(
  "staff counts: held for review with a note, retried idempotently, visible as their own",
  { skip },
  async () => {
    const location = await locationNamed(owner, ORG, "Review Shelf");
    const current = await page(staff, ORG, location);
    const item = current.items[0].inventoryItemId;

    const preview = await staff.rpc("preview_inventory_count", {
      _organization_id: ORG,
      _inventory_location_id: location,
      _lines: linesFor(current, "14"),
    });
    assert.equal(preview.error, null);
    assert.deepEqual(
      (
        preview.data as unknown as {
          items: Array<{ predictedOutcome: string; ruleCodes: string[] }>;
        }
      ).items[0],
      { inventoryItemId: item, predictedOutcome: "held", ruleCodes: ["L1", "L2", "CL"] },
    );

    const key = randomUUID();
    const saved = await count(staff, ORG, location, "14", key, {
      [item]: "Two boxes were crushed",
    });
    assert.equal(saved.error, null);
    const summary = saved.data as unknown as Summary;
    assert.equal(summary.heldCount, 1);
    assert.equal(summary.changedCount, 0);
    assert.equal(summary.differenceCount, 1);
    assert.deepEqual(summary.heldItems[0].ruleCodes, ["L1", "L2", "CL"]);

    const retry = await staff.rpc("submit_inventory_count", {
      _organization_id: ORG,
      _inventory_location_id: location,
      _lines: linesFor(current, "14"),
      _idempotency_key: key,
      _line_notes: {},
    });
    assert.equal(retry.error, null);
    assert.equal((retry.data as unknown as Summary).replayed, true);
    assert.equal((retry.data as unknown as Summary).sessionId, summary.sessionId);

    const after = await page(staff, ORG, location);
    assert.equal(after.items[0].quantity, "20", "the held difference is not applied");
    assert.equal(after.items[0].reviewState, "pending");
    assert.equal(after.location.pendingReviewCount, 1);

    const mine = await staff.rpc("list_my_inventory_count_reviews", { _organization_id: ORG });
    assert.equal(mine.error, null);
    const rows = mine.data as unknown as Array<Record<string, unknown>>;
    assert.equal(rows[0].state, "pending");
    assert.ok(
      !("countedBy" in rows[0]) && !("decidedBy" in rows[0]),
      "no reviewer or counter identity for staff",
    );

    for (const [client, name] of [
      [staff, "staff"],
      [otherOwner, "another organization's owner"],
      [stranger, "a non-member"],
      [removed, "a removed member"],
    ] as const) {
      const refused = await client.rpc("list_inventory_count_review_queue", {
        _organization_id: ORG,
      });
      assert.match(
        refused.error?.message ?? "",
        /owner or admin access required/,
        `${name} cannot read the queue`,
      );
    }
  },
);

test("an admin approves from the queue; the counter sees it approved", { skip }, async () => {
  const location = await locationNamed(owner, ORG, "Review Shelf");
  const { rows, otherAdministratorCount } = await queue(admin, ORG);
  assert.equal(otherAdministratorCount, 1);
  const row = rows.find((candidate) => candidate.inventoryLocationId === location)!;
  assert.equal(row.counterNote, "Two boxes were crushed");
  assert.equal(row.isOwnSubmission, false);

  const refused = await decide(staff, ORG, [row.countLineId], "approve");
  assert.match(refused.error?.message ?? "", /owner or admin access required/);
  const foreign = await decide(otherOwner, ORG, [row.countLineId], "approve");
  assert.match(foreign.error?.message ?? "", /owner or admin access required/);
  const crossTenant = await decide(otherOwner, OTHER_ORG, [row.countLineId], "approve");
  assert.match(crossTenant.error?.message ?? "", /not awaiting review/);
  const stale = await decide(admin, ORG, [row.countLineId], "approve", {
    expected: { [row.countLineId]: row.currentVersion - 1 },
  });
  assert.match(stale.error?.message ?? "", /changed since you opened the review/);

  const key = randomUUID();
  const approved = await decide(admin, ORG, [row.countLineId], "approve", {
    key,
    expected: { [row.countLineId]: row.currentVersion },
  });
  assert.equal(approved.error, null);
  const result = approved.data as unknown as { lines: Array<Record<string, string>> };
  assert.equal(result.lines[0].balanceAfter, "14");
  const replay = await decide(admin, ORG, [row.countLineId], "approve", { key });
  assert.equal((replay.data as unknown as { replayed: boolean }).replayed, true);
  const twice = await decide(owner, ORG, [row.countLineId], "approve");
  assert.match(twice.error?.message ?? "", /no longer awaiting review.*already approved/);

  const after = await page(staff, ORG, location);
  assert.equal(after.items[0].quantity, "14");
  assert.equal(after.items[0].reviewState, null);
  const mine = await staff.rpc("list_my_inventory_count_reviews", { _organization_id: ORG });
  assert.equal((mine.data as unknown as Array<{ state: string }>)[0].state, "approved");
});

test(
  "an owner rejects; the item asks for a recount; the note reaches the counter",
  { skip },
  async () => {
    const location = await locationNamed(owner, ORG, "Reject Shelf");
    const saved = await count(staff, ORG, location, "30");
    assert.equal((saved.data as unknown as Summary).heldCount, 1);
    const row = (await queue(owner, ORG)).rows.find(
      (candidate) => candidate.inventoryLocationId === location,
    )!;
    assert.deepEqual(row.ruleCodes, ["G", "CG"]);
    const rejected = await decide(owner, ORG, [row.countLineId], "reject", {
      reason: "Count the back row too",
    });
    assert.equal(rejected.error, null);
    const after = await page(staff, ORG, location);
    assert.equal(after.items[0].quantity, "20");
    assert.equal(after.items[0].reviewState, "recount_requested");
    const mine = await staff.rpc("list_my_inventory_count_reviews", { _organization_id: ORG });
    const rejectedRow = (
      mine.data as unknown as Array<{ state: string; reviewNote: string | null }>
    )[0];
    assert.deepEqual(
      [rejectedRow.state, rejectedRow.reviewNote],
      ["rejected", "Count the back row too"],
    );
  },
);

test("an admin's own count needs another administrator", { skip }, async () => {
  const location = await locationNamed(owner, ORG, "Admin Shelf");
  await count(admin, ORG, location, "10");
  const row = (await queue(admin, ORG)).rows.find(
    (candidate) => candidate.inventoryLocationId === location,
  )!;
  assert.equal(row.isOwnSubmission, true);
  assert.equal(row.exceptionEligible, false);
  const self = await decide(admin, ORG, [row.countLineId], "approve");
  assert.match(self.error?.message ?? "", /Another administrator must approve your own count/);
  const exceptional = await decide(admin, ORG, [row.countLineId], "approve", {
    exceptional: true,
    reason: "Nobody else around",
  });
  assert.match(
    exceptional.error?.message ?? "",
    /only when you are the organization's only administrator/,
  );
  const byOwner = await decide(owner, ORG, [row.countLineId], "approve");
  assert.equal(byOwner.error, null);
});

test(
  "the only administrator approves their own count exceptionally, with a reason",
  { skip },
  async () => {
    const location = await locationNamed(soloOwner, SOLO_ORG, "Solo Shelf");
    await count(soloOwner, SOLO_ORG, location, "15");
    const { rows, otherAdministratorCount } = await queue(soloOwner, SOLO_ORG);
    assert.equal(otherAdministratorCount, 0);
    assert.equal(rows[0].exceptionEligible, true);
    const short = await decide(soloOwner, SOLO_ORG, [rows[0].countLineId], "approve", {
      exceptional: true,
      reason: "short",
    });
    assert.match(short.error?.message ?? "", /at least 10 characters/);
    const ok = await decide(soloOwner, SOLO_ORG, [rows[0].countLineId], "approve", {
      exceptional: true,
      reason: "Recounted twice, box empty",
    });
    assert.equal(ok.error, null);
    const history = await soloOwner.rpc("list_inventory_count_review_history", {
      _organization_id: SOLO_ORG,
      _exceptional_only: true,
    });
    assert.equal((history.data as unknown as Array<{ exceptional: boolean }>)[0].exceptional, true);
    const staffQueue = await soloStaff.rpc("list_inventory_count_review_queue", {
      _organization_id: SOLO_ORG,
    });
    assert.match(staffQueue.error?.message ?? "", /owner or admin access required/);
  },
);

test("review tables and internal functions are closed to every client role", { skip }, async () => {
  for (const client of [owner, admin, staff, anon]) {
    for (const table of ["inventory_count_line_evaluations", "inventory_count_line_decisions"]) {
      const read = await client.from(table).select("id").limit(1);
      assert.ok(read.error, `${table} is not readable`);
      const write = await client.from(table).delete().neq("id", randomUUID());
      assert.ok(write.error, `${table} is not writable`);
    }
    const internal = await client.rpc("inventory_count_review_evaluate", {
      _organization_id: ORG,
      _inventory_item_id: randomUUID(),
      _inventory_location_id: randomUUID(),
      _system_quantity: 1,
      _counted_quantity: 1,
      _submitted_at: new Date().toISOString(),
    });
    assert.ok(internal.error, "the rule function is not callable");
  }
  const location = await locationNamed(owner, ORG, "Preview Shelf");
  const anonCount = await count(anon, ORG, location, "20").catch((error: Error) => ({ error }));
  assert.ok(anonCount.error, "anon cannot count");
  const anonDecide = await decide(anon, ORG, [randomUUID()], "reject");
  assert.ok(anonDecide.error, "anon cannot decide");
  const removedCount = await removed.rpc("submit_inventory_count", {
    _organization_id: ORG,
    _inventory_location_id: location,
    _lines: [],
    _idempotency_key: randomUUID(),
    _line_notes: {},
  });
  assert.match(removedCount.error?.message ?? "", /organization membership required/);
  const removedMine = await removed.rpc("list_my_inventory_count_reviews", {
    _organization_id: ORG,
  });
  assert.match(removedMine.error?.message ?? "", /organization membership required/);
});
