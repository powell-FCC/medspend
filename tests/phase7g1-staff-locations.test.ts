// Phase 7G.1: Staff Locations & Cabinet Setup. Pure helpers, the Staff vocabulary, and the
// Cabinets and Item requests screens rendered with fixed data. Database behavior is covered by
// supabase/tests/phase7g1_staff_locations_behavior.sql, phase7g1_race_check.sh,
// phase7g1_mutation_check.sh and run_phase7g1_locations_integration.sh.
import assert from "node:assert/strict";
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";
import {
  additionalStockPlan,
  approvalBlock,
  mayBeUnassignedStock,
  reviewErrorKind,
  staffCountReason,
  COUNT_REVIEW_RULES,
  type CountReviewQueueRow,
} from "../src/inventory/count-review.ts";
import type { ItemRequestRow } from "../src/inventory/item-requests.ts";
import { DEFAULT_PUBLIC_APP_ORIGIN, publicAppOrigin } from "../src/inventory/public-origin.ts";
import {
  buildLocationTree,
  cabinetActions,
  createLocationLabel,
  defaultChildType,
  descendantIds,
  itemChips,
  nextLocationName,
  parentChoices,
  putAwayLabel,
  quantityWithUnit,
  removeLocationLabel,
  staffMessage,
  stockDestinations,
  unitWarning,
  type HomeItem,
  type LocationHome,
  type LocationNode,
  type StockSearchRow,
} from "../src/inventory/staff-locations.ts";
import { inventoryWorkspaceAccess } from "../src/inventory/workspace.ts";

const root = fileURLToPath(new URL("../", import.meta.url));
const read = (path: string) => readFileSync(join(root, path), "utf8");

// ---- Fixtures ----------------------------------------------------------------------------

const node = (
  id: string,
  parentId: string | null,
  depth: number,
  overrides: Partial<LocationNode> = {},
): LocationNode => ({
  id,
  parentId,
  name: id,
  path: id,
  locationType: "cabinet",
  kind: "storage",
  active: true,
  depth,
  childCount: 0,
  assignedCount: 0,
  stockedCount: 0,
  underReviewCount: 0,
  lastCountedAt: null,
  activeLabelCount: 0,
  ...overrides,
});
const nodes = [
  node("Room", null, 1, { locationType: "room" }),
  node("Shelf 10", "Cabinet", 3, { path: "Room › Cabinet › Shelf 10" }),
  node("Shelf 2", "Cabinet", 3, { path: "Room › Cabinet › Shelf 2" }),
  node("Cabinet", "Room", 2, { path: "Room › Cabinet" }),
  node("Bag", null, 1, { locationType: "bag" }),
  node("Old", null, 1, { active: false }),
  node("Unassigned", null, 1, { kind: "unassigned", locationType: "other" }),
];

const item = (overrides: Partial<HomeItem> = {}): HomeItem => ({
  inventoryItemId: "tape",
  name: "Athletic Tape",
  sku: "TP-1",
  manufacturer: "Example Medical",
  unit: "roll",
  itemActive: true,
  quantity: "18",
  version: 4,
  assigned: true,
  underReview: false,
  recountRequested: false,
  neverCounted: false,
  unassignedQuantity: "0",
  rule: null,
  ...overrides,
});
const home = (overrides: Partial<LocationHome> = {}): LocationHome => ({
  role: "staff",
  location: {
    id: "Cabinet",
    name: "Cabinet A",
    description: null,
    path: "Room › Cabinet A",
    breadcrumb: [
      { id: "Room", name: "Room" },
      { id: "Cabinet", name: "Cabinet A" },
    ],
    parentId: "Room",
    locationType: "cabinet",
    kind: "storage",
    active: true,
    archivedAt: null,
    parentActive: true,
    activeLabelCount: 1,
    lastCountedAt: null,
  },
  children: [],
  items: [item()],
  itemRequests: [],
  capabilities: {
    count: true,
    addItems: true,
    putAway: true,
    manageLocation: true,
    manageLabels: true,
    archiveToUnassigned: false,
    use: false,
    move: false,
  },
  ...overrides,
});
const stock = (overrides: Partial<StockSearchRow> = {}): StockSearchRow => ({
  inventoryItemId: "tape",
  name: "Athletic Tape",
  sku: "TP-1",
  manufacturer: null,
  unit: "roll",
  unassignedQuantity: "28",
  assignedHere: false,
  lastReceiptUnit: null,
  locations: [],
  ...overrides,
});

// ---- Rendering ---------------------------------------------------------------------------

const cacheDir = join(root, "node_modules/.cache/phase7g1-staff-locations-test");
mkdirSync(cacheDir, { recursive: true });
after(() => rmSync(cacheDir, { recursive: true, force: true }));
const functionNames = (path: string) =>
  [...read(path).matchAll(/^export const (\w+Fn)\b/gm)].map((match) => match[1]);
const stubbed = (path: string) =>
  `export const ${functionNames(path)
    .map((name) => `${name} = null`)
    .join(", ")};`;
const stubs: Record<string, string> = {
  "@/components/ui/dialog": `
    import { createElement } from "react";
    const pass = (tag) => ({ children, className }) => createElement(tag, { className }, children);
    export const Dialog = ({ open, children }) => (open ? createElement("div", { role: "dialog" }, children) : null);
    export const DialogContent = pass("div"), DialogHeader = pass("div"), DialogFooter = pass("div"),
      DialogTitle = pass("h2"), DialogDescription = pass("p");`,
  "@tanstack/react-start": `export const useServerFn = (fn) => fn;`,
  "@tanstack/react-router": `
    import { createElement } from "react";
    export const Link = ({ to, params, className, children }) =>
      createElement("a", { href: to.replace("$locationId", params?.locationId ?? ""), className }, children);
    export const useNavigate = () => () => {};`,
  "@/lib/inventory-locations.functions": stubbed("src/lib/inventory-locations.functions.ts"),
  "@/lib/inventory-count.functions": stubbed("src/lib/inventory-count.functions.ts"),
  "@/lib/inventory-replenishment.functions": stubbed(
    "src/lib/inventory-replenishment.functions.ts",
  ),
  "@/lib/inventory-review.functions": stubbed("src/lib/inventory-review.functions.ts"),
  "@/lib/inventory-workspace.functions": stubbed("src/lib/inventory-workspace.functions.ts"),
};
function resolveSource(base: string) {
  for (const candidate of [`${base}.ts`, `${base}.tsx`, join(base, "index.ts"), base])
    if (existsSync(candidate)) return candidate;
  throw new Error(`Cannot resolve ${base}`);
}
const entry = join(cacheDir, "entry.tsx");
writeFileSync(
  entry,
  `
  export { renderToStaticMarkup } from "react-dom/server";
  export { createElement } from "react";
  export { CabinetHomeView, addedNotice } from "@/components/cabinets/CabinetHome";
  export { LocationTree, SearchResults } from "@/components/cabinets/CabinetsBrowse";
  export { WaitingItems } from "@/components/cabinets/PutAwayPage";
  export * from "@/components/cabinets/item-forms";
  export * from "@/components/cabinets/location-forms";
  export { ItemRequestsView, ResolveRequestForm } from "@/components/inventory/workspace/ItemRequestsTab";
  export { GainNotice, QueueCard } from "@/components/inventory/workspace/CountReviewTab";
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
      name: "stubs",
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
const textOf = (html: string) =>
  html
    .replace(/<[^>]+>/g, " ")
    .replace(/&#x27;/g, "'")
    .replace(/&quot;/g, '"')
    .replace(/\s+/g, " ")
    .trim();
const buttons = (html: string) =>
  [...html.matchAll(/<button\b([^>]*)>([\s\S]*?)<\/button>/g)].map(([, attributes, body]) => ({
    text: textOf(body),
    label: /aria-label="([^"]*)"/.exec(attributes)?.[1] ?? null,
    disabled: /\bdisabled=""/.test(attributes),
  }));
const noop = () => {};
const never = async () => {};
const search = {
  query: "",
  setQuery: noop,
  rows: [stock(), stock({ inventoryItemId: "wrap", name: "Elastic Wrap", assignedHere: true })],
  loading: false,
  error: null,
};

// Every Staff form and screen, for the checks that apply to all of them.
const staffScreens = (): Record<string, string> => ({
  home: render(ui.CabinetHomeView, {
    home: home({
      children: [
        { id: "Shelf 2", name: "Shelf 2", locationType: "shelf", active: true, itemCount: 1 },
      ],
      items: [
        item({ underReview: true, unassignedQuantity: "28" }),
        item({
          inventoryItemId: "low",
          quantity: "1",
          recountRequested: true,
          rule: { ruleId: "r", minimum: "4", target: "8", enabled: true, updatedAt: "x" },
        }),
        item({ inventoryItemId: "old", itemActive: false, neverCounted: true, quantity: "0" }),
      ],
      itemRequests: [
        {
          id: "q",
          requestedName: "Leukotape",
          status: "declined",
          createdAt: "2026-12-01T00:00:00Z",
          resolvedAt: "2026-12-02T00:00:00Z",
          requestedByMe: true,
          resolutionNote: "Use tape",
          resolvedItemName: null,
        },
      ],
    }),
    onAction: noop,
    onItem: noop,
  }),
  empty: render(ui.CabinetHomeView, { home: home({ items: [] }), onAction: noop, onItem: noop }),
  tree: render(ui.LocationTree, { nodes }),
  results: render(ui.SearchResults, {
    query: "tape",
    locations: [nodes[3]],
    items: [
      stock({ locations: [{ locationId: "Cabinet", path: "Room › Cabinet", quantity: "2" }] }),
    ],
    loading: false,
    onAskAdmin: noop,
  }),
  waiting: render(ui.WaitingItems, { rows: [stock()], onChoose: noop }),
  addItems: render(ui.AddItemsForm, {
    place: "Cabinet A",
    search,
    onAdd: never,
    onAskAdmin: noop,
  }),
  ask: render(ui.ItemRequestForm, {
    initialName: "zinc oxide",
    place: "Room › Cabinet A",
    onSend: never,
    onDone: noop,
  }),
  putAway: render(ui.PutAwayForm, {
    item: stock({ lastReceiptUnit: "CS" }),
    nodes,
    initialLocationId: "Cabinet",
    onPutAway: never,
  }),
  levels: render(ui.KeepLevelsForm, {
    item: item({
      rule: { ruleId: "r", minimum: "4", target: "12", enabled: true, updatedAt: "x" },
    }),
    place: "Cabinet A",
    onSave: never,
    onTurnOff: never,
  }),
  details: render(ui.ItemDetails, {
    home: home(),
    item: item({ unassignedQuantity: "28" }),
    elsewhere: [{ locationId: "Bag", path: "Bag", quantity: "2" }],
    onPutAway: noop,
    onSaveLevels: never,
    onTurnOffLevels: never,
    onRemove: never,
  }),
  addLocation: render(ui.AddLocationForm, {
    nodes,
    parentId: "Room",
    onCreate: async () => ({ locationId: "x", path: "x" }),
    onPrint: never,
    onOpen: noop,
    onDone: noop,
  }),
  created: render(ui.AddLocationForm, {
    nodes,
    parentId: null,
    onCreate: async () => ({ locationId: "x", path: "x" }),
    onPrint: never,
    onOpen: noop,
    onDone: noop,
    initialCreated: { id: "n", name: "Cabinet C", path: "Room › Cabinet C" },
  }),
  rename: render(ui.RenameLocationForm, { location: home().location, onSave: never }),
  move: render(ui.MoveLocationForm, { location: home().location, nodes, onMove: never }),
  remove: render(ui.RemoveLocationForm, { home: home(), nodes, onRemove: never }),
});

// ---- Pure helpers --------------------------------------------------------------------------

test("the tree nests siblings in natural order and keeps a location whose parent is hidden", () => {
  const tree = buildLocationTree(nodes);
  assert.deepEqual(
    tree.map((branch) => branch.name),
    ["Bag", "Old", "Room"],
    "Unassigned is not a place",
  );
  assert.deepEqual(
    tree[2].children[0].children.map((branch) => branch.name),
    ["Shelf 2", "Shelf 10"],
  );
  assert.deepEqual(
    buildLocationTree([node("Lost", "gone", 2)]).map((branch) => branch.name),
    ["Lost"],
  );
});

test("a location can go inside any active place except itself, its contents or past 6 levels", () => {
  const names = (list: LocationNode[]) => list.map((entry) => entry.name).sort();
  assert.deepEqual([...descendantIds(nodes, "Room")].sort(), [
    "Cabinet",
    "Room",
    "Shelf 10",
    "Shelf 2",
  ]);
  assert.deepEqual(names(parentChoices(nodes, "Cabinet")), ["Bag", "Room"]);
  assert.deepEqual(names(parentChoices(nodes, null)), [
    "Bag",
    "Cabinet",
    "Room",
    "Shelf 10",
    "Shelf 2",
  ]);
  const chain = ["1", "2", "3", "4", "5", "6"].map((id, index) =>
    node(id, index === 0 ? null : String(index), index + 1),
  );
  assert.deepEqual(names(parentChoices(chain, null)), ["1", "2", "3", "4", "5"]);
  // "Room" is three levels tall, so it fits under level 3 and no deeper.
  assert.deepEqual(
    names(parentChoices([...nodes, ...chain], "Room")).filter((name) => /^\d$/.test(name)),
    ["1", "2", "3"],
  );
});

test("stock only goes back to Unassigned when the caller allows it", () => {
  const names = (options?: Parameters<typeof stockDestinations>[1]) =>
    stockDestinations(nodes, options).map((entry) => entry.name);
  assert.ok(!names().includes("Unassigned"));
  assert.ok(!names().includes("Old"), "removed locations take no stock");
  assert.ok(names({ includeUnassigned: true }).includes("Unassigned"));
  assert.deepEqual(names({ excludeSubtreeOf: "Room" }), ["Bag"]);
});

test("units, names and defaults read naturally", () => {
  assert.equal(quantityWithUnit("1", "roll"), "1 roll");
  assert.equal(quantityWithUnit("12", "roll"), "12 rolls");
  assert.equal(quantityWithUnit("0", "box"), "0 boxes");
  assert.equal(quantityWithUnit("3", "EA"), "3 EA");
  assert.equal(quantityWithUnit("3", "each"), "3 each");
  assert.equal(quantityWithUnit("2", "gloves"), "2 gloves");
  assert.equal(nextLocationName("Shelf 1"), "Shelf 2");
  assert.equal(nextLocationName("Bin 09"), "Bin 10");
  assert.equal(nextLocationName("Travel Bag"), "");
  assert.equal(defaultChildType(null), "room");
  assert.equal(defaultChildType("room"), "cabinet");
  assert.equal(defaultChildType("cabinet"), "shelf");
  assert.equal(defaultChildType("shelf"), "bin");
});

test("write buttons say how many, of what, and where", () => {
  assert.equal(
    putAwayLabel("12", "roll", "Athletic Tape", "Cabinet A"),
    "Put 12 rolls of Athletic Tape in Cabinet A",
  );
  assert.equal(createLocationLabel("cabinet", "Cabinet A"), "Create Cabinet A");
  assert.equal(createLocationLabel("cabinet", "Blue"), "Create cabinet Blue");
  assert.equal(createLocationLabel("cabinet", " "), "Create cabinet");
  assert.equal(removeLocationLabel("Cabinet A", 2), "Move 2 items and remove Cabinet A");
  assert.equal(removeLocationLabel("Cabinet A", 0), "Remove Cabinet A");
});

test("a different delivery unit is pointed out before anything is typed", () => {
  assert.equal(unitWarning(stock()), null);
  assert.equal(unitWarning(stock({ lastReceiptUnit: "ROLL" })), null);
  assert.equal(
    unitWarning(stock({ lastReceiptUnit: "CS" })),
    "Last delivered as CS; kept here in rolls. Enter rolls.",
  );
});

test("item chips show one review state and only what needs attention", () => {
  const labels = (overrides: Partial<HomeItem>) =>
    itemChips(item(overrides)).map((chip) => chip.label);
  assert.deepEqual(labels({}), []);
  assert.deepEqual(labels({ underReview: true, recountRequested: true, neverCounted: true }), [
    "Waiting for an admin to check",
  ]);
  assert.deepEqual(labels({ recountRequested: true }), ["Count again"]);
  assert.deepEqual(labels({ unassignedQuantity: "1" }), ["1 roll not put away yet"]);
  const rule = { ruleId: "r", minimum: "18", target: "24", enabled: true, updatedAt: "x" };
  assert.deepEqual(labels({ rule }), [], "at the minimum is enough");
  assert.deepEqual(labels({ rule, quantity: "17.5" }), ["Below 18 (keep at least)"]);
  assert.deepEqual(labels({ rule: { ...rule, enabled: false }, quantity: "0" }), []);
});

test("actions that are not available are absent, for every role and state", () => {
  const ids = (value: LocationHome) => {
    const { primary, more } = cabinetActions(value);
    return [primary.map((action) => action.id), more.map((action) => action.id)];
  };
  const manage = ["add-inside", "print-label", "rename", "move", "remove"];
  assert.deepEqual(ids(home()), [["count", "add-items"], manage]);
  assert.deepEqual(ids(home({ items: [] })), [["add-items"], manage]);
  assert.deepEqual(ids(home({ items: [item({ unassignedQuantity: "3" })] }))[0], [
    "count",
    "put-away",
    "add-items",
  ]);
  assert.deepEqual(ids(home({ role: "admin" }))[1], [...manage, "admin-details"]);
  const removed = { ...home().location, active: false };
  assert.deepEqual(ids(home({ location: removed })), [["bring-back"], []]);
  assert.deepEqual(ids(home({ location: { ...removed, parentActive: false } })), [[], []]);
});

test("database refusals reach Staff in Staff words", () => {
  const say = (message: string) => staffMessage(new Error(message), "fallback");
  assert.equal(
    say("Unassigned has only 28 roll of Athletic Tape; it cannot go below zero"),
    "Only 28 rolls of Athletic Tape left to put away. Someone may have moved some.",
  );
  assert.match(say("Failed to fetch"), /Nothing was lost/);
  assert.match(say(""), /Check your connection/);
  assert.match(say("Forbidden: owner access required"), /don't have access/);
  assert.match(say("Locations can be nested at most 6 levels deep"), /Use at most 6/);
  assert.equal(say("Shelf 2 is archived."), "Shelf 2 was removed.");
  assert.equal(say("Target must be greater than zero"), "Fill up to must be greater than zero");
  assert.match(say("Target must be at least the Minimum"), /at least the keep at least number/);
  // Every refusal the migration can raise loses the Admin words.
  const migration = read("supabase/migrations/20261214120000_phase7g1_staff_locations.sql");
  const raised = [...migration.matchAll(/RAISE EXCEPTION '((?:[^']|'')+)'/g)]
    .map((match) => match[1].replace(/''/g, "'").replace(/%/g, "Cabinet A"))
    .filter((message) => !/^Phase 7G\.1|Forbidden/.test(message));
  assert.ok(raised.length > 25, `only ${raised.length} refusals found`);
  for (const message of raised)
    assert.doesNotMatch(
      say(message),
      /\bUnassigned\b|\barchiv(e|ed|ing)\b|replenishment|\bMinimum\b|\bTarget\b|not put away yet \w+ (is|loc)/i,
      message,
    );
});

test("a label always carries the public address", () => {
  assert.equal(publicAppOrigin(undefined), DEFAULT_PUBLIC_APP_ORIGIN);
  assert.equal(publicAppOrigin("http://localhost:3000"), DEFAULT_PUBLIC_APP_ORIGIN);
  assert.equal(publicAppOrigin("nonsense"), DEFAULT_PUBLIC_APP_ORIGIN);
  assert.equal(publicAppOrigin("https://club.example.org/path?x=1"), "https://club.example.org");
  for (const file of [
    "src/components/cabinets/useCabinets.ts",
    "src/components/inventory/workspace/LocationDetailPage.tsx",
  ]) {
    assert.match(read(file), /publicAppOrigin\(\)/, file);
    assert.doesNotMatch(read(file), /window\.location\.origin/, file);
  }
});

test("who may do what in the Admin workspace", () => {
  assert.deepEqual(inventoryWorkspaceAccess("owner"), {
    canRead: true,
    canOperate: true,
    canManage: true,
  });
  assert.deepEqual(inventoryWorkspaceAccess("admin"), {
    canRead: true,
    canOperate: true,
    canManage: false,
  });
  for (const role of ["staff", undefined])
    assert.deepEqual(inventoryWorkspaceAccess(role), {
      canRead: false,
      canOperate: false,
      canManage: false,
    });
});

// ---- Staff screens --------------------------------------------------------------------------

test("Staff screens use no Admin vocabulary and show nothing commercial", () => {
  const forbidden =
    /\b(unassigned|replenish\w*|archiv\w*|par level|reconcil\w*|variance|ledger|adjustment|balance|vendor|supplier|price|cost|budget|invoice|purchase order|procurement)\b|\$\d/i;
  for (const [name, html] of Object.entries(staffScreens())) {
    assert.doesNotMatch(textOf(html), forbidden, name);
    for (const [, label] of html.matchAll(/(?:aria-label|placeholder)="([^"]*)"/g))
      assert.doesNotMatch(label, forbidden, `${name}: ${label}`);
  }
});

test("the reads behind Staff screens return no commercial fields", () => {
  const migration = read("supabase/migrations/20261214120000_phase7g1_staff_locations.sql");
  for (const name of [
    "list_inventory_location_tree",
    "get_inventory_location_home",
    "search_inventory_stock",
    "list_inventory_location_events",
  ]) {
    const start = migration.indexOf(`CREATE FUNCTION public.${name}(`);
    assert.ok(start > 0, name);
    const body = migration.slice(start, migration.indexOf("$function$;", start));
    assert.doesNotMatch(body, /price|cost|vendor|supplier|budget|email/i, name);
    assert.match(body, /inventory_assert_member\(_organization_id\)/, name);
  }
});

test("every Staff input is 16 px or larger and every control is at least 44 px tall", () => {
  const tall =
    /\b(min-h-(1[1-9]|[2-9]\d)|h-(1[1-9]|[2-9]\d)|size-(1[1-9]|[2-9]\d))\b|min-h-\[(4[4-9]|[5-9]\d)px\]/;
  for (const [name, html] of Object.entries(staffScreens())) {
    for (const [tag, kind] of html.matchAll(/<(button|a|input|textarea|select)\b[^>]*>/g)) {
      if (/type="(checkbox|radio)"/.test(tag)) continue; // the whole label row is the target
      if (/aria-expanded=/.test(tag)) continue; // stretches to its row, which is min-h-14
      const className = /class="([^"]*)"/.exec(tag)?.[1] ?? "";
      if (kind === "textarea") {
        assert.match(className, /\btext-base\b/, `${name}: ${tag}`);
        continue;
      }
      assert.match(className, tall, `${name}: ${tag}`);
      if (kind === "input") assert.match(className, /\btext-(base|lg)\b/, `${name}: ${tag}`);
    }
  }
});

test("Cabinet Home leads with where it is and what is inside", () => {
  const html = staffScreens().home;
  const text = textOf(html);
  assert.ok(text.indexOf("Cabinet A") < text.indexOf("Athletic Tape"));
  assert.match(text, /Waiting for an admin to check 28 rolls not put away yet 18 rolls/);
  assert.match(text, /Count again Below 4 \(keep at least\) 1 roll/);
  assert.match(text, /No longer used 0 rolls/);
  assert.match(text, /Not added: Leukotape · Use tape/);
  assert.match(html, /href="\/inventory\/l\/Room"/);
  assert.match(textOf(staffScreens().empty), /Nothing here yet/);
});

test("the locations list lines up siblings with and without something inside", () => {
  const html = staffScreens().tree;
  assert.match(textOf(html), /Bag Bag · 0 items/);
  assert.match(textOf(html), /Room Room · 1 inside/);
  assert.doesNotMatch(html, /\bw-4 shrink-0"/, "a location without an arrow keeps its room");
  assert.match(html, /<span class="w-11 shrink-0">/);
});

test("adding items says what it does and what comes next", () => {
  const html = staffScreens().addItems;
  assert.match(textOf(html), /Can't find it\? Ask an admin to add it/);
  assert.match(textOf(html), /Already here/);
  assert.ok(buttons(html).some((b) => b.text === "Choose items to add" && b.disabled));
  assert.equal(
    ui.addedNotice([stock(), stock({ unassignedQuantity: "0" })], "Cabinet A"),
    "2 items added to Cabinet A. Put away what was delivered, then count.",
  );
  assert.equal(
    ui.addedNotice([stock({ unassignedQuantity: "0" })], "Cabinet A"),
    "1 item added to Cabinet A. Count to record how many.",
  );
});

test("asking for an item is not a purchase request", () => {
  const text = textOf(staffScreens().ask);
  assert.match(text, /To order more of something, use Request/);
  assert.match(text, /Ask an admin to add "zinc oxide"/);
});

test("put away starts at everything waiting and warns about the delivery unit", () => {
  const html = staffScreens().putAway;
  assert.match(html, /value="28"/);
  assert.match(textOf(html), /Last delivered as CS; kept here in rolls/);
  assert.ok(buttons(html).some((b) => b.text === "Put 28 rolls of Athletic Tape in Cabinet"));
  const undecided = render(ui.PutAwayForm, {
    item: stock(),
    nodes,
    initialLocationId: null,
    onPutAway: never,
  });
  assert.ok(buttons(undecided).some((b) => b.text === "Choose where it goes" && b.disabled));
  assert.doesNotMatch(textOf(undecided), /\bOld\b/, "a removed location is not offered");
});

test("removing a cabinet names what moves, and is refused while something is inside or waiting", () => {
  const text = textOf(staffScreens().remove);
  assert.match(text, /These items move out first Athletic Tape 18 rolls/);
  assert.match(text, /History is kept\. You can bring it back/);
  assert.ok(
    buttons(staffScreens().remove).some(
      (b) => b.text === "Move 1 item and remove Cabinet A" && b.disabled,
    ),
    "a destination is needed first",
  );
  const refused = (overrides: Partial<LocationHome>) =>
    buttons(render(ui.RemoveLocationForm, { home: home(overrides), nodes, onRemove: never }));
  assert.deepEqual(
    refused({
      children: [
        { id: "Shelf 2", name: "Shelf 2", locationType: "shelf", active: true, itemCount: 0 },
      ],
    }),
    [],
  );
  assert.deepEqual(refused({ items: [item({ underReview: true })] }), []);
});

test("taking an item off the list is refused while there is stock or a keep-at-least setting", () => {
  const panel = (overrides: Partial<HomeItem>) =>
    textOf(
      render(ui.ItemDetails, {
        home: home(),
        item: item(overrides),
        elsewhere: [],
        onPutAway: noop,
        onSaveLevels: never,
        onTurnOffLevels: never,
        onRemove: never,
        initialPanel: "remove",
      }),
    );
  assert.doesNotMatch(panel({}), /Remove Athletic Tape from Cabinet A/);
  const rule = { ruleId: "r", minimum: "1", target: "2", enabled: true, updatedAt: "x" };
  assert.match(panel({ quantity: "0", rule }), /[Tt]urn off keep at least/);
  assert.match(panel({ quantity: "0" }), /Remove Athletic Tape from Cabinet A/);
});

// ---- Admin ---------------------------------------------------------------------------------

const check = (
  unassignedQuantity: string,
  recountPlaces: string | null = null,
  recountHere = recountPlaces !== null,
) => ({
  countLineId: "line",
  unassignedQuantity,
  recountPlaces,
  recountHere,
});
const queueRow = (overrides: Partial<CountReviewQueueRow> = {}) =>
  ({
    countLineId: "line",
    countSessionId: "session",
    inventoryItemId: "tape",
    itemName: "Athletic Tape",
    sku: "TP-1",
    unit: "roll",
    itemArchivedNow: false,
    inventoryLocationId: "Cabinet",
    locationName: "Cabinet A",
    locationLabelSnapshot: "Cabinet A",
    systemQuantity: "0",
    countedQuantity: "3",
    difference: "3",
    ruleVersion: "count-review-v2",
    ruleCodes: ["G", "O", "U"],
    priorLoss: "0",
    priorGain: "0",
    counterNote: null,
    countedBy: "s",
    countedByName: "Sam Staff",
    counterRole: "staff",
    submittedAt: "2026-12-20T15:00:00Z",
    isOwnSubmission: false,
    exceptionEligible: false,
    currentQuantity: "0",
    currentVersion: 1,
    projectedQuantity: "3",
    wouldGoBelowZero: false,
    recentMovements: [],
    gainCheck: check("10"),
    ...overrides,
  }) as CountReviewQueueRow;

test("a gain with stock in Unassigned may be approved as additional, never one's own", () => {
  assert.ok(mayBeUnassignedStock(queueRow()));
  assert.deepEqual(additionalStockPlan(queueRow()), { allowed: true, exceptional: false });
  // Whatever rule held it: the warning follows the stock, not the rule code.
  assert.deepEqual(additionalStockPlan(queueRow({ ruleCodes: ["G"] })), {
    allowed: true,
    exceptional: false,
  });
  assert.deepEqual(additionalStockPlan(queueRow({ gainCheck: check("0") })), { allowed: false });
  assert.deepEqual(additionalStockPlan(queueRow({ isOwnSubmission: true })), { allowed: false });
  assert.deepEqual(
    additionalStockPlan(queueRow({ isOwnSubmission: true, exceptionEligible: true })),
    { allowed: true, exceptional: true },
  );
  assert.equal(reviewErrorKind("10 box of Gauze is still in Unassigned"), "recount_needed");
  assert.ok(COUNT_REVIEW_RULES.U);
  assert.doesNotMatch(staffCountReason("U"), /Unassigned/);
});

test("a gain whose stock moved after the count is never approvable, not even as additional", () => {
  const stale = { gainCheck: check("10", "Room › Cabinet A and Kit") };
  for (const row of [
    queueRow(stale),
    queueRow({ ...stale, isOwnSubmission: true, exceptionEligible: true }),
  ]) {
    assert.deepEqual(additionalStockPlan(row), { allowed: false });
    assert.match(approvalBlock(row) ?? "", /Recount it/);
  }
  // The count stands, but another place has to be counted first: nothing to recount here.
  const elsewhere = queueRow({ gainCheck: check("0", "Kit", false) });
  assert.match(approvalBlock(elsewhere) ?? "", /Count the other place first/);
  assert.deepEqual(additionalStockPlan(elsewhere), { allowed: false });
  assert.match(render(ui.GainNotice, { row: elsewhere }), /Count Kit first, then approve this/);
  assert.equal(
    reviewErrorKind(
      "Stock of X moved or changed after this count, so approving it could count the same stock twice. Recount Kit; the new count replaces this one.",
    ),
    "recount_needed",
  );
});

test("what Approve selected leaves out", () => {
  assert.equal(approvalBlock(queueRow({ gainCheck: check("0") })), null);
  assert.equal(approvalBlock(queueRow({ difference: "-3", gainCheck: undefined })), null);
  assert.ok(approvalBlock(queueRow()));
  assert.ok(approvalBlock(queueRow({ gainCheck: check("0"), isOwnSubmission: true })));
  assert.ok(
    approvalBlock(queueRow({ difference: "-3", gainCheck: undefined, wouldGoBelowZero: true })),
  );
  const tab = read("src/components/inventory/workspace/CountReviewTab.tsx");
  assert.match(tab, /ready = chosen\.filter\(\(row\) => approvalBlock\(row\) === null\)/);
  assert.match(tab, /onClick=\{\(\) => approveRows\(ready\)\}/);
});

test("a held gain that may be a delivery leads with a recount", () => {
  const card = (row: CountReviewQueueRow, onApproveAdditional?: () => void) =>
    render(ui.QueueCard, {
      row,
      selected: false,
      busy: false,
      onSelect: noop,
      onApprove: noop,
      onReject: noop,
      onApproveAdditional,
    });
  const solid = (html: string, text: string) =>
    new RegExp(`<button[^>]*class="[^"]*\\bbg-primary\\b[^"]*"[^>]*>${text}<`).test(html);
  const disabled = (html: string, text: string) =>
    new RegExp(`<button[^>]*disabled=""[^>]*>${text}<`).test(html);
  for (const ruleCodes of [["G", "U"], ["G"]] as CountReviewQueueRow["ruleCodes"][]) {
    const held = card(queueRow({ ruleCodes }), noop);
    assert.match(textOf(held), /10 rolls still in Unassigned\./);
    assert.match(textOf(held), /Request recount Approve as additional stock…/);
    assert.ok(solid(held, "Request recount") && disabled(held, "Approve"));
  }
  const stale = card(queueRow({ gainCheck: check("10", "Room › Cabinet A and Kit") }), undefined);
  assert.match(textOf(stale), /Recount Room › Cabinet A and Kit\./);
  assert.match(textOf(stale), /Cannot be approved: recount needed/);
  assert.doesNotMatch(textOf(stale), /Approve as additional|still in Unassigned/);
  assert.ok(solid(stale, "Request recount") && disabled(stale, "Approve"));
  const ordinary = card(queueRow({ gainCheck: check("0") }));
  assert.ok(solid(ordinary, "Approve") && !disabled(ordinary, "Approve"));
  assert.doesNotMatch(textOf(ordinary), /additional stock|still in Unassigned|Recount /);
});

test("a blocked invoice removal says not to record a move that did not happen", () => {
  assert.match(
    read("src/lib/invoice-history.functions.ts"),
    /back to Unassigned\/i\.test\(error\.message\)\) throw new Error\(`\$\{error\.message\} \$\{RECEIVED_STOCK_PUT_AWAY\}`\)/,
  );
});

const request = (overrides: Partial<ItemRequestRow> = {}): ItemRequestRow => ({
  id: "q",
  requestedName: "Leukotape",
  details: "Wide roll",
  status: "open",
  inventoryLocationId: "Cabinet",
  locationPath: "Room › Cabinet A",
  requestedByName: "Sam Staff",
  createdAt: "2026-12-20T15:00:00Z",
  resolvedByName: null,
  resolvedAt: null,
  resolutionNote: null,
  resolvedInventoryItemId: null,
  resolvedItemName: null,
  ...overrides,
});

test("Admins answer an item request by linking an item or declining it, and buy nothing", () => {
  const html = render(ui.ItemRequestsView, {
    open: [request()],
    resolved: [
      request({
        id: "r",
        requestedName: "Ice machine",
        status: "declined",
        resolutionNote: "Facilities own it",
        resolvedByName: "Ann Admin",
        resolvedAt: "2026-12-21T15:00:00Z",
      }),
    ],
    isOwner: false,
    onLink: noop,
    onDecline: noop,
  });
  assert.match(textOf(html), /These are not purchase requests/);
  assert.match(textOf(html), /Leukotape .*Room › Cabinet A/);
  assert.match(textOf(html), /Ice machine .*Facilities own it/);
  assert.deepEqual(
    buttons(html).map((b) => b.text),
    ["Link an item", "Decline"],
  );
  const form = (outcome: string) =>
    render(ui.ResolveRequestForm, {
      row: request(),
      outcome,
      search,
      onCancel: noop,
      onResolve: never,
    });
  assert.ok(
    buttons(form("added")).some((b) => b.text === "Mark added" && b.disabled),
    "an item must be chosen first",
  );
  assert.ok(
    buttons(form("declined")).some((b) => b.disabled),
    "a reason is required",
  );
});

test("Cabinets code never reaches purchasing, invoices or the catalog", () => {
  const files = [
    ...readdirSync(join(root, "src/components/cabinets")).map(
      (name) => `src/components/cabinets/${name}`,
    ),
    "src/inventory/staff-locations.ts",
    "src/lib/inventory-locations.functions.ts",
  ];
  for (const file of files)
    for (const [, source] of read(file).matchAll(/from "([^"]+)"/g))
      assert.doesNotMatch(source, /supply-request|invoice|budget|catalog|vendor|order/i, file);
});
