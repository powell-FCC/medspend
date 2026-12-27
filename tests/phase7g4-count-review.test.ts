// Phase 7G.4: inventory count review and reconciliation. Pure review helpers; structural
// checks of the migration, server functions, routes and release package; rendered count
// confirmation, success, review badges, the review queue card and the count session view.
// Database behavior is covered by supabase/tests/phase7g4_count_review_behavior.sql,
// phase7g4_mutation_check.sh, phase7g4_race_check.sh and run_phase7g4_count_review_integration.sh.
import assert from "node:assert/strict";
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import test, { after } from "node:test";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";
import {
  approvalPlan,
  COUNT_REVIEW_RULES,
  COUNT_REVIEW_RULE_VERSION,
  exceptionalReasonError,
  expectedVersions,
  reviewErrorKind,
  type CountReviewQueueRow,
} from "../src/inventory/count-review.ts";
import {
  buildCountNotes,
  predictedHolds,
  type CountItem,
  type CountPreview,
} from "../src/inventory/count.ts";
import { splitCountLines } from "../src/inventory/count-history.ts";
import type { CountSessionLine } from "../src/types/inventory-workspace.ts";

const root = fileURLToPath(new URL("../", import.meta.url));
const read = (path: string) => readFileSync(join(root, path), "utf8");
const migration = read("supabase/migrations/20261208120000_phase7g4_inventory_count_review.sql");

const queueRow = (overrides: Partial<CountReviewQueueRow> = {}): CountReviewQueueRow => ({
  countLineId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
  countSessionId: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
  inventoryItemId: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
  itemName: "Athletic Tape",
  sku: "TAPE-1",
  unit: "roll",
  itemArchivedNow: false,
  inventoryLocationId: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
  locationName: "Cabinet A",
  locationLabelSnapshot: "Cabinet A",
  systemQuantity: "20",
  countedQuantity: "14",
  difference: "-6",
  ruleVersion: "count-review-v1",
  ruleCodes: ["L1", "L2", "CL"],
  priorLoss: "0",
  priorGain: "0",
  counterNote: "Box crushed",
  countedBy: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
  countedByName: "Sam Staff",
  counterRole: "staff",
  submittedAt: "2026-12-07T15:00:00Z",
  isOwnSubmission: false,
  exceptionEligible: false,
  currentQuantity: "20",
  currentVersion: 7,
  projectedQuantity: "14",
  wouldGoBelowZero: false,
  recentMovements: [
    { kind: "transfer_in", reason: null, quantity: "20", at: "2026-12-01T10:00:00Z" },
  ],
  ...overrides,
});

// Bundle the UI before any rendering test is registered.
const cacheDir = join(root, "node_modules/.cache/phase7g4-review-test");
mkdirSync(cacheDir, { recursive: true });
after(() => rmSync(cacheDir, { recursive: true, force: true }));
const stubs: Record<string, string> = {
  "@/components/ui/dialog": `
    import { createElement } from "react";
    const pass = (tag) => ({ children, className }) => createElement(tag, { className }, children);
    export const Dialog = ({ open, children }) => (open ? createElement("div", { role: "dialog" }, children) : null);
    export const DialogContent = pass("div"), DialogHeader = pass("div"), DialogFooter = pass("div"),
      DialogTitle = pass("h2"), DialogDescription = pass("p");`,
  "@/components/ui/checkbox": `
    import { createElement } from "react";
    export const Checkbox = (props) => createElement("input", { type: "checkbox", "aria-label": props["aria-label"] });`,
  "@/components/ui/switch": `
    import { createElement } from "react";
    export const Switch = () => createElement("input", { type: "checkbox" });`,
  "@/lib/inventory-review.functions": `
    export const decideCountLinesFn = null, getCountReviewSummaryFn = null,
      listCountReviewHistoryFn = null, listCountReviewQueueFn = null;`,
  "@tanstack/react-start": `export const useServerFn = (fn) => fn;`,
  "@/lib/inventory-locations.functions": `
    export const approveAdditionalStockFn = null, listAdditionalStockApprovalsFn = null,
      listCountRelocationsFn = null, listLocationTreeFn = null, settleCountLinesFn = null;`,
  "@/lib/inventory-workspace.functions": `export const getWorkspaceItemBalancesFn = null;`,
};
function resolveSource(base: string) {
  for (const candidate of [`${base}.ts`, `${base}.tsx`, join(base, "index.ts"), base]) {
    if (existsSync(candidate)) return candidate;
  }
  throw new Error(`Cannot resolve ${base}`);
}
const entry = join(cacheDir, "entry.tsx");
writeFileSync(
  entry,
  `
  export { renderToStaticMarkup } from "react-dom/server";
  export { createElement } from "react";
  export * from "@/components/count/InventoryCountForm";
  export { QueueCard } from "@/components/inventory/workspace/CountReviewTab";
  export { CountSessionView } from "@/components/inventory/workspace/CountSessionView";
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
      name: "review-stubs",
      setup(pluginBuild) {
        pluginBuild.onResolve({ filter: /.*/ }, (args) => {
          if (args.path in stubs) return { path: args.path, namespace: "stub" };
          if (args.path.startsWith("@/"))
            return { path: resolveSource(join(root, "src", args.path.slice(2))) };
          return undefined;
        });
        pluginBuild.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({
          contents: stubs[args.path],
          loader: "jsx",
          resolveDir: root,
        }));
      },
    },
  ],
});
const ui = createRequire(import.meta.url)(bundlePath);
const render = (component: unknown, props: Record<string, unknown>) =>
  ui.renderToStaticMarkup(ui.createElement(component, props)) as string;
const noop = () => {};

test("the UI explains exactly the count-review-v2 rules the database fires", () => {
  assert.equal(COUNT_REVIEW_RULE_VERSION, "count-review-v2");
  // Phase 7G.1 adds U and M and changes no threshold; the seven v1 rules keep their codes.
  const v2 = read("supabase/migrations/20261214120000_phase7g1_staff_locations.sql");
  assert.match(v2, /count-review-v2/);
  assert.match(v2, /'U'/);
  assert.match(v2, /_codes \|\| 'M'::text/);
  assert.deepEqual(Object.keys(COUNT_REVIEW_RULES).sort(), [
    "CG",
    "CL",
    "G",
    "L1",
    "L2",
    "M",
    "O",
    "U",
    "Z",
  ]);
  for (const code of Object.keys(COUNT_REVIEW_RULES).filter((code) => !["M", "U"].includes(code)))
    assert.match(
      migration,
      new RegExp(`_codes := _codes \\|\\| '${code}'::text`),
      `${code} is fired`,
    );
  // The thresholds as approved (R3).
  assert.match(migration, /IF _loss >= 3 THEN _codes := _codes \|\| 'L1'/);
  assert.match(migration, /IF _loss >= 2 AND _loss >= 0\.25 \* _system_quantity THEN/);
  assert.match(migration, /IF _counted_quantity = 0 AND _system_quantity >= 2 THEN/);
  assert.match(migration, /IF _gain >= 3 THEN/);
  assert.match(migration, /IF _system_quantity = 0 AND _counted_quantity > 0 THEN/);
  assert.match(migration, /window_start := _submitted_at - interval '30 days'/);
});

test("approval plans: normal, the single-administrator exception, and every refusal", () => {
  assert.deepEqual(approvalPlan([queueRow()]), { kind: "normal" });
  assert.equal(approvalPlan([]).kind, "blocked");
  const own = queueRow({ isOwnSubmission: true });
  assert.match((approvalPlan([own]) as { reason: string }).reason, /Another administrator/);
  const eligible = queueRow({ isOwnSubmission: true, exceptionEligible: true });
  assert.deepEqual(approvalPlan([eligible]), { kind: "exceptional" });
  assert.match(
    (approvalPlan([eligible, queueRow({ countLineId: "x" })]) as { reason: string }).reason,
    /separately/,
  );
  const negative = queueRow({ wouldGoBelowZero: true, projectedQuantity: "-2" });
  assert.match((approvalPlan([negative]) as { reason: string }).reason, /Recount needed/);
  assert.equal(exceptionalReasonError("too short"), "Explain why in at least 10 characters.");
  assert.equal(exceptionalReasonError("  counted it twice  "), null);
  assert.match(exceptionalReasonError("x".repeat(501)) ?? "", /at most 500/);
  assert.deepEqual(expectedVersions([queueRow()]), { "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa": 7 });
  assert.equal(reviewErrorKind("These counts are no longer awaiting review: x"), "already_decided");
  assert.equal(
    reviewErrorKind("Stock of X at Y changed since you opened the review."),
    "stock_changed",
  );
  assert.equal(reviewErrorKind("Recount needed: X at Y now has 2"), "recount_needed");
});

test("counter notes: trimmed, blanks dropped, only for counted items, at most 500 characters", () => {
  const items = [{ inventoryItemId: "a" }, { inventoryItemId: "b" }] as CountItem[];
  assert.deepEqual(buildCountNotes(items, { a: "  crushed box ", b: "   ", c: "not counted" }), {
    a: "crushed box",
  });
  assert.equal(buildCountNotes(items, { a: "x".repeat(600) }).a.length, 500);
  const preview: CountPreview = {
    ruleVersion: "count-review-v1",
    stale: false,
    heldCount: 1,
    items: [
      { inventoryItemId: "a", predictedOutcome: "held", ruleCodes: ["L1"] },
      { inventoryItemId: "b", predictedOutcome: "auto_applied", ruleCodes: [] },
    ],
  };
  assert.deepEqual([...predictedHolds(preview)], ["a"]);
  assert.deepEqual([...predictedHolds(null)], []);
});

test("session lines: a held difference is neither a correction nor 'no change'", () => {
  const line = (delta: number, observedDelta?: number) =>
    ({ inventoryItemId: `${delta}-${observedDelta}`, delta, observedDelta }) as CountSessionLine;
  const split = splitCountLines([line(-6, -6), line(0, -6), line(0, 0), line(2)]);
  assert.equal(split.changed.length, 2);
  assert.equal(split.notApplied.length, 1);
  assert.equal(split.unchanged.length, 1);
});

test("the migration keeps the deployed 4-argument count, adds the 5-argument one, and is additive", () => {
  assert.match(
    migration,
    /CREATE OR REPLACE FUNCTION public\.submit_inventory_count\(\s*_organization_id uuid,\s*_inventory_location_id uuid,\s*_lines jsonb,\s*_idempotency_key text\s*\)/,
  );
  assert.match(
    migration,
    /CREATE FUNCTION public\.submit_inventory_count\(\s*_organization_id uuid,\s*_inventory_location_id uuid,\s*_lines jsonb,\s*_idempotency_key text,\s*_line_notes jsonb\s*\)/,
  );
  assert.match(
    migration,
    /inventory_count_submit\(_organization_id, _inventory_location_id, _lines, _idempotency_key, NULL, false\)/,
  );
  assert.doesNotMatch(migration, /^\s*DROP\s+(TABLE|FUNCTION|COLUMN)/im, "nothing is dropped");
  assert.doesNotMatch(
    migration,
    /ALTER TABLE public\.inventory_(items|adjustments|location_balances|count_lines|count_sessions)\b/,
  );
  for (const internal of [
    "inventory_count_submit",
    "inventory_count_review_evaluate",
    "inventory_count_decision_replay",
  ])
    assert.match(
      migration,
      new RegExp(
        `REVOKE ALL ON FUNCTION public\\.${internal}\\([^)]*\\)\\s*FROM PUBLIC, anon, authenticated`,
      ),
      `${internal} is internal`,
    );
  assert.match(
    migration,
    /ALTER TABLE public\.inventory_count_line_evaluations ENABLE ROW LEVEL SECURITY/,
  );
  assert.match(
    migration,
    /ALTER TABLE public\.inventory_count_line_decisions ENABLE ROW LEVEL SECURITY/,
  );
});

test("server functions: the 7G.4 count call, preview, and admin-checked review calls", () => {
  const count = read("src/lib/inventory-count.functions.ts");
  assert.match(count, /_line_notes: data\.lineNotes/);
  assert.match(count, /rpc\("preview_inventory_count"/);
  assert.match(count, /rpc\("list_my_inventory_count_reviews"/);
  const review = read("src/lib/inventory-review.functions.ts");
  const handlers = review.split("= createServerFn(").slice(1);
  assert.equal(handlers.length, 4);
  for (const handler of handlers) {
    assert.match(handler, /\.middleware\(\[requireSupabaseAuth\]\)/);
    assert.match(
      handler,
      /assertInventoryAdmin\(context\.supabase, context\.userId, data\.organizationId\);\s*const \{ data: \w+, error \} = await context\.supabase\.rpc/,
    );
  }
  assert.match(review, /_expected_versions: data\.expectedVersions/);
  assert.doesNotMatch(review, /\.from\("inventory_/, "no direct table reads");
  assert.match(
    read("src/routes/_authenticated/inventory.index.tsx"),
    /"counts",\s*"review",\s*"requests",\s*"activity"/,
  );
});

const tape = {
  inventoryItemId: "11111111-1111-4111-8111-111111111111",
  name: "Athletic Tape",
  sku: "TAPE-1",
  manufacturer: null,
  unit: "roll",
  quantity: "20",
  version: 4,
  archived: false,
} satisfies CountItem;

test("confirmation: predicted holds are named, explained and take an optional note", () => {
  const review = {
    changed: [{ item: tape, counted: "14", delta: "-6" }],
    unchanged: 2,
    errors: {},
    complete: true,
  };
  const html = render(ui.CountConfirmation, {
    review,
    total: 3,
    saving: false,
    onConfirm: noop,
    onCancel: noop,
    preview: {
      ruleVersion: "count-review-v1",
      stale: false,
      heldCount: 1,
      items: [
        { inventoryItemId: tape.inventoryItemId, predictedOutcome: "held", ruleCodes: ["L1", "Z"] },
      ],
    },
    notes: { [tape.inventoryItemId]: "crushed" },
    onNoteChange: noop,
  });
  assert.match(html, /1 difference will wait for an admin to check/);
  assert.match(html, /An admin will check this: [a-z0-9 ]+; [a-z0-9 ]+</);
  assert.match(html, /<textarea[^>]*maxLength="500"[^>]*>crushed<\/textarea>/);
  assert.match(html, /Save and ask an admin/);
  const plain = render(ui.CountConfirmation, {
    review,
    total: 3,
    saving: false,
    onConfirm: noop,
    onCancel: noop,
  });
  assert.doesNotMatch(plain, /ask an admin|textarea/, "no prediction, no hold wording");
  assert.match(plain, />Save count</);
});

test("success: applied and sent-for-review are separate, and held items are listed", () => {
  const html = render(ui.CountSuccess, {
    summary: {
      sessionId: "s",
      locationId: "l",
      locationName: "Cabinet A",
      submittedAt: "2026-12-07T15:00:00Z",
      lineCount: 4,
      changedCount: 1,
      heldCount: 1,
      heldItems: [
        {
          inventoryItemId: tape.inventoryItemId,
          name: "Athletic Tape",
          unit: "roll",
          systemQuantity: "20",
          countedQuantity: "14",
          difference: "-6",
          ruleCodes: ["L1"],
        },
      ],
      replayed: false,
    },
    onDone: noop,
  });
  assert.match(html, /Updated<\/dt><dd[^>]*>1</);
  assert.match(html, /Waiting<\/dt><dd[^>]*>1</);
  assert.match(html, /Waiting for an admin to check/);
  assert.match(html, /20 → 14/);
});

test("count rows show Waiting for an admin and Count again; nothing for other items", () => {
  const row = (reviewState: CountItem["reviewState"]) =>
    render(ui.CountItemRow, { item: { ...tape, reviewState }, value: "20", onChange: noop });
  assert.match(row("pending"), /data-review-state="pending"[^>]*>.*Waiting for an admin to check/);
  assert.match(row("recount_requested"), /Count again/);
  assert.doesNotMatch(row(null), /data-review-state/);
});

test("queue card: observation vs system, rules, note, projection, and the right action", () => {
  const html = render(ui.QueueCard, {
    row: queueRow(),
    selected: false,
    busy: false,
    onSelect: noop,
    onApprove: noop,
    onReject: noop,
  });
  for (const text of [
    "System at count",
    ">20<",
    "Counted",
    ">14<",
    "−6 roll",
    "Loss of 3 or more",
    "Counter&#x27;s note: “Box crushed”",
    "Stock here 20 → 14",
    "Recent movements here",
    ">Approve<",
    "Request recount",
  ])
    assert.ok(html.includes(text), `shows ${text}`);
  const own = render(ui.QueueCard, {
    row: queueRow({ isOwnSubmission: true }),
    selected: false,
    busy: false,
    onSelect: noop,
    onApprove: noop,
    onReject: noop,
  });
  assert.match(own, /Another administrator must approve your own count/);
  assert.doesNotMatch(own, />Approve</);
  const solo = render(ui.QueueCard, {
    row: queueRow({ isOwnSubmission: true, exceptionEligible: true }),
    selected: false,
    busy: false,
    onSelect: noop,
    onApprove: noop,
    onReject: noop,
  });
  assert.match(solo, /Approve as only administrator/);
  const negative = render(ui.QueueCard, {
    row: queueRow({ wouldGoBelowZero: true, projectedQuantity: "-4" }),
    selected: false,
    busy: false,
    onSelect: noop,
    onApprove: noop,
    onReject: noop,
  });
  assert.match(negative, /Would go below zero: request a recount/);
  assert.match(negative, /<button[^>]*disabled=""[^>]*>Approve</);
});

test("session view: held differences are listed apart, with their review state", () => {
  const base = {
    sku: null,
    unit: "roll",
    previousQuantity: 20,
    countedQuantity: 14,
    itemArchivedNow: false,
  };
  const html = render(ui.CountSessionView, {
    session: {
      sessionId: "s",
      submittedAt: "2026-12-07T15:00:00Z",
      locationId: "l",
      locationName: "Cabinet A",
      locationActive: true,
      countedBy: "u",
      countedByName: "Sam Staff",
      lineCount: 2,
      changedCount: 1,
      correctionSummary: [],
      lines: [
        {
          ...base,
          inventoryItemId: "a",
          name: "Approved Tape",
          delta: -6,
          observedDelta: -6,
          reviewState: "approved",
          reviewDecidedByName: "Ada Admin",
        },
        {
          ...base,
          inventoryItemId: "b",
          name: "Pending Gauze",
          delta: 0,
          observedDelta: -6,
          reviewState: "pending",
        },
      ],
    },
  });
  assert.match(html, /Differences not applied/);
  assert.match(html, /Pending Gauze[\s\S]*Waiting for review/);
  assert.match(html, /Approved Tape[\s\S]*Approved[\s\S]*by Ada Admin/);
  assert.doesNotMatch(html, /No change/);
});
