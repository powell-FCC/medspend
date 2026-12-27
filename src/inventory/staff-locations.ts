// Phase 7G.1 Staff locations: shapes and pure rules shared by the Cabinets screens and tests.
// The database functions are the authority; these only decide what a screen offers and says.
// Staff wording (spec §17.2): no "Unassigned", "assign", "archive", "Min/Target", "session" or
// rule codes on these screens.

export const LOCATION_TYPES = [
  "room",
  "cabinet",
  "shelf",
  "bin",
  "cart",
  "bag",
  "fridge",
  "kit",
  "facility",
  "other",
] as const;
export type LocationType = (typeof LOCATION_TYPES)[number];

const TYPE_LABELS: Record<LocationType, string> = {
  room: "Room",
  cabinet: "Cabinet",
  shelf: "Shelf",
  bin: "Bin",
  cart: "Cart",
  bag: "Bag",
  fridge: "Fridge",
  kit: "Kit",
  facility: "Facility",
  other: "Location",
};
export const locationTypeLabel = (type: string) => TYPE_LABELS[type as LocationType] ?? "Location";
// "this cabinet", "this shelf", "this location"
export const thisLocation = (type: string) => `this ${locationTypeLabel(type).toLowerCase()}`;

export const MAX_LOCATION_DEPTH = 6;

export interface LocationNode {
  id: string;
  parentId: string | null;
  name: string;
  path: string;
  locationType: string;
  kind: "storage" | "unassigned";
  active: boolean;
  depth: number;
  childCount: number;
  assignedCount: number;
  stockedCount: number;
  underReviewCount: number;
  lastCountedAt: string | null;
  activeLabelCount: number;
}

export interface HomeItem {
  inventoryItemId: string;
  name: string;
  sku: string | null;
  manufacturer: string | null;
  unit: string;
  itemActive: boolean;
  quantity: string;
  version: number;
  assigned: boolean;
  underReview: boolean;
  recountRequested: boolean;
  neverCounted: boolean;
  unassignedQuantity: string;
  rule: {
    ruleId: string;
    minimum: string;
    target: string;
    enabled: boolean;
    updatedAt: string;
  } | null;
}

export interface HomeItemRequest {
  id: string;
  requestedName: string;
  status: "open" | "added" | "declined";
  createdAt: string;
  resolvedAt: string | null;
  requestedByMe: boolean;
  resolutionNote: string | null;
  resolvedItemName: string | null;
}

export interface LocationCapabilities {
  count: boolean;
  addItems: boolean;
  putAway: boolean;
  manageLocation: boolean;
  manageLabels: boolean;
  archiveToUnassigned: boolean;
  use: boolean;
  move: boolean;
}

export interface LocationHome {
  role: "owner" | "admin" | "staff";
  location: {
    id: string;
    name: string;
    description: string | null;
    path: string;
    breadcrumb: Array<{ id: string; name: string }>;
    parentId: string | null;
    locationType: string;
    kind: "storage" | "unassigned";
    active: boolean;
    archivedAt: string | null;
    parentActive: boolean;
    activeLabelCount: number;
    lastCountedAt: string | null;
  };
  children: Array<{
    id: string;
    name: string;
    locationType: string;
    active: boolean;
    itemCount: number;
  }>;
  items: HomeItem[];
  itemRequests: HomeItemRequest[];
  capabilities: LocationCapabilities;
}

export interface StockSearchRow {
  inventoryItemId: string;
  name: string;
  sku: string | null;
  manufacturer: string | null;
  unit: string;
  unassignedQuantity: string;
  assignedHere: boolean | null;
  lastReceiptUnit: string | null;
  locations: Array<{ locationId: string; path: string; quantity: string }>;
}

export interface LocationEvent {
  id: string;
  eventType: string;
  occurredAt: string;
  actorName: string | null;
  itemName: string | null;
}

// ---- Quantities -------------------------------------------------------------------------

// Everyday unit words read naturally ("12 rolls", "1 box"); unit codes ("EA", "BX") and
// "each" stay as stored.
export function unitFor(quantity: string | number, unit: string): string {
  const word = unit.trim();
  if (Number(quantity) === 1 || word === "each" || !/^[a-z]{3,}$/.test(word) || word.endsWith("s"))
    return word;
  return `${word}${/(x|ch|sh|z)$/.test(word) ? "es" : "s"}`;
}
export const quantityWithUnit = (quantity: string | number, unit: string) =>
  `${quantity} ${unitFor(quantity, unit)}`.trim();

export const isPositive = (quantity: string) => Number(quantity) > 0;

// ---- Tree -------------------------------------------------------------------------------

export interface LocationBranch extends LocationNode {
  children: LocationBranch[];
}

const byName = (a: LocationNode, b: LocationNode) =>
  a.name.localeCompare(b.name, undefined, { sensitivity: "base", numeric: true });

// Storage locations as a tree, siblings in natural order (Shelf 2 before Shelf 10). A node
// whose parent is not listed (a removed parent) is shown at the top instead of vanishing.
export function buildLocationTree(nodes: LocationNode[]): LocationBranch[] {
  const branches = new Map<string, LocationBranch>(
    nodes.filter((n) => n.kind === "storage").map((n) => [n.id, { ...n, children: [] }]),
  );
  const roots: LocationBranch[] = [];
  for (const branch of branches.values()) {
    const parent = branch.parentId ? branches.get(branch.parentId) : undefined;
    (parent ? parent.children : roots).push(branch);
  }
  const sort = (list: LocationBranch[]) => {
    list.sort(byName);
    for (const branch of list) sort(branch.children);
  };
  sort(roots);
  return roots;
}

export function descendantIds(nodes: LocationNode[], id: string): Set<string> {
  const found = new Set<string>([id]);
  for (let size = 0; size !== found.size; ) {
    size = found.size;
    for (const node of nodes) if (node.parentId && found.has(node.parentId)) found.add(node.id);
  }
  return found;
}

// Where a location may be placed: active storage outside itself, within the depth limit.
export function parentChoices(nodes: LocationNode[], movingId: string | null): LocationNode[] {
  const inside = movingId ? descendantIds(nodes, movingId) : new Set<string>();
  const moving = nodes.find((n) => n.id === movingId);
  const height = moving
    ? Math.max(...nodes.filter((n) => inside.has(n.id)).map((n) => n.depth)) - moving.depth + 1
    : 1;
  return nodes.filter(
    (n) =>
      n.kind === "storage" &&
      n.active &&
      !inside.has(n.id) &&
      n.depth + height <= MAX_LOCATION_DEPTH,
  );
}

// Where stock may go. Only admins may send a removed location's stock back to "not put away".
export function stockDestinations(
  nodes: LocationNode[],
  options: { excludeSubtreeOf?: string; includeUnassigned?: boolean } = {},
): LocationNode[] {
  const excluded = options.excludeSubtreeOf
    ? descendantIds(nodes, options.excludeSubtreeOf)
    : new Set<string>();
  return nodes.filter(
    (n) =>
      !excluded.has(n.id) &&
      (n.kind === "storage" ? n.active : (options.includeUnassigned ?? false)),
  );
}

export const defaultChildType = (parentType: string | null): LocationType =>
  parentType === null || parentType === "facility"
    ? "room"
    : parentType === "room"
      ? "cabinet"
      : parentType === "cabinet" || parentType === "fridge"
        ? "shelf"
        : "bin";

// "Shelf 1" -> "Shelf 2", "Bin 09" -> "Bin 10"; a name without a number gives nothing.
export function nextLocationName(name: string): string {
  const match = /^(.*?)(\d+)$/.exec(name.trim());
  if (!match) return "";
  return `${match[1]}${String(Number(match[2]) + 1).padStart(match[2].length, "0")}`;
}

// ---- Cabinet Home ------------------------------------------------------------------------

export type ItemChip = { key: string; label: string; tone: "warn" | "alert" | "info" | "quiet" };

export function itemChips(item: HomeItem): ItemChip[] {
  const chips: ItemChip[] = [];
  if (item.underReview)
    chips.push({ key: "review", label: "Waiting for an admin to check", tone: "warn" });
  else if (item.recountRequested)
    chips.push({ key: "recount", label: "Count again", tone: "alert" });
  if (item.rule?.enabled && Number(item.quantity) < Number(item.rule.minimum))
    chips.push({
      key: "low",
      label: `Below ${item.rule.minimum} (keep at least)`,
      tone: "alert",
    });
  if (isPositive(item.unassignedQuantity))
    chips.push({
      key: "waiting",
      label: `${quantityWithUnit(item.unassignedQuantity, item.unit)} not put away yet`,
      tone: "info",
    });
  if (item.neverCounted && !item.underReview && !isPositive(item.quantity))
    chips.push({ key: "uncounted", label: "Not yet counted", tone: "quiet" });
  if (!item.itemActive) chips.push({ key: "retired", label: "No longer used", tone: "quiet" });
  return chips;
}

export type CabinetActionId =
  | "count"
  | "add-items"
  | "put-away"
  | "add-inside"
  | "print-label"
  | "rename"
  | "move"
  | "remove"
  | "bring-back"
  | "admin-details"
  | "more";

export interface CabinetAction {
  id: CabinetActionId;
  label: string;
}

// The ordered action list behind the bottom bar. 7G.2 and 7G.3 add entries here behind their
// own capability; an action that is not available is absent, never disabled.
export function cabinetActions(home: LocationHome): {
  primary: CabinetAction[];
  more: CabinetAction[];
} {
  const can = home.capabilities;
  if (!home.location.active)
    return {
      primary:
        can.manageLocation && home.location.parentActive
          ? [{ id: "bring-back", label: "Bring back" }]
          : [],
      more: [],
    };
  const primary: CabinetAction[] = [];
  if (can.count && home.items.length > 0) primary.push({ id: "count", label: "Count" });
  if (can.putAway && home.items.some((item) => isPositive(item.unassignedQuantity)))
    primary.push({ id: "put-away", label: "Put away here" });
  if (can.addItems) primary.push({ id: "add-items", label: "Add items" });
  const more: CabinetAction[] = can.manageLocation
    ? [
        { id: "add-inside", label: "Add location inside" },
        { id: "print-label", label: "Print label" },
        { id: "rename", label: "Rename" },
        { id: "move", label: "Move" },
        { id: "remove", label: `Remove ${thisLocation(home.location.locationType).slice(5)}` },
      ]
    : [];
  if (home.role !== "staff") more.push({ id: "admin-details", label: "Open admin details" });
  return { primary, more };
}

export function lastCountedText(iso: string | null, now: Date = new Date()): string {
  if (!iso) return "Never counted";
  const days = Math.floor((now.getTime() - new Date(iso).getTime()) / 86_400_000);
  if (days <= 0) return "Last counted today";
  return days === 1 ? "Last counted yesterday" : `Last counted ${days} days ago`;
}

export function itemRequestText(request: HomeItemRequest): string {
  if (request.status === "open") return `Asked for ${request.requestedName} · waiting for an admin`;
  if (request.status === "added")
    return `Added · ${request.resolvedItemName ?? request.requestedName}`;
  return `Not added: ${request.requestedName}${request.resolutionNote ? ` · ${request.resolutionNote}` : ""}`;
}

// ---- Buttons that say exactly what they do (P5) --------------------------------------------

export const putAwayLabel = (quantity: string, unit: string, item: string, place: string) =>
  `Put ${quantityWithUnit(quantity, unit)} of ${item} in ${place}`;
// "Create Cabinet A", but "Create cabinet Blue" when the name doesn't say what it is.
export function createLocationLabel(type: string, name: string): string {
  const label = locationTypeLabel(type);
  const clean = name.trim();
  if (!clean) return `Create ${label.toLowerCase()}`;
  return clean.toLowerCase().includes(label.toLowerCase())
    ? `Create ${clean}`
    : `Create ${label.toLowerCase()} ${clean}`;
}
export const addItemsLabel = (count: number, place: string) =>
  `Add ${count} item${count === 1 ? "" : "s"} to ${place}`;
export const removeLocationLabel = (name: string, stockedItems: number) =>
  stockedItems > 0
    ? `Move ${stockedItems} item${stockedItems === 1 ? "" : "s"} and remove ${name}`
    : `Remove ${name}`;

export function unitWarning(row: Pick<StockSearchRow, "unit" | "lastReceiptUnit">): string | null {
  const received = row.lastReceiptUnit?.trim();
  if (!received || received.toLowerCase() === row.unit.trim().toLowerCase()) return null;
  const unit = unitFor(2, row.unit);
  return `Last delivered as ${received}; kept here in ${unit}. Enter ${unit}.`;
}

// ---- Setup history ------------------------------------------------------------------------

const EVENT_TEXT: Record<string, string> = {
  created: "Created",
  renamed: "Renamed",
  type_changed: "Changed the type",
  moved: "Moved",
  archived: "Removed",
  restored: "Brought back",
  product_assigned: "Added",
  product_unassigned: "Took off the list",
  label_issued: "Printed a label",
  labels_revoked: "Turned off old labels",
  labels_replaced: "Replaced the labels",
  rule_set: "Set keep at least / fill up to",
  rule_enabled: "Turned on keep at least / fill up to",
  rule_disabled: "Turned off keep at least / fill up to",
  stock_put_away: "Put away",
  archive_resolution: "Moved stock",
  receipt_removed: "Removed an invoice delivery of",
  item_requested: "Asked for an item",
  item_request_resolved: "Answered an item request",
};

export function eventText(event: Pick<LocationEvent, "eventType" | "itemName">): string {
  const text = EVENT_TEXT[event.eventType] ?? "Changed";
  return event.itemName ? `${text}: ${event.itemName}` : text;
}

// ---- Messages -----------------------------------------------------------------------------

// Database refusals in Staff words. Anything already plain passes through.
export function staffMessage(cause: unknown, fallback: string): string {
  const message = cause instanceof Error ? cause.message : typeof cause === "string" ? cause : "";
  if (!message || /fetch|network|load failed/i.test(message))
    return "Couldn't reach SportSpend. Check your connection and try again. Nothing was lost.";
  if (/Forbidden/.test(message)) return "You don't have access to do that here.";
  const short = /^Unassigned has only (\S+) (.+?) of (.+?); it cannot go below zero/.exec(message);
  if (short)
    return `Only ${quantityWithUnit(short[1], short[2])} of ${short[3]} left to put away. Someone may have moved some.`;
  const held = /^(.+?) still has (\S+) (.+?) of (.+?)\. Move or count it out first/.exec(message);
  if (held)
    return `${held[1]} still has ${quantityWithUnit(held[2], held[3])} of ${held[4]}. Count it as 0 if none is left, or ask an admin to move it.`;
  if (/setting here\. Ask an admin to remove it/.test(message))
    return "Turn off keep at least / fill up to for this item first.";
  if (/changed since you opened it|already has a replenishment rule/.test(message))
    return "Someone changed this while you had it open. Close it, check the numbers and try again.";
  if (/^Review the counts awaiting approval at (.+?) before archiving/.test(message))
    return "A count here is waiting for an admin to check. It can be removed after that.";
  if (/nested at most 6 levels/.test(message)) return "That is too many levels. Use at most 6.";
  if (/Target must be at least/.test(message))
    return "Fill up to must be at least the keep at least number.";
  if (/\bUnassigned\b/.test(message)) return "That can't be done here. Choose a cabinet or shelf.";
  if (/^Move all stock out of/.test(message)) return "There is still stock here.";
  if (/request key/.test(message))
    return "This may already have been saved. Close this and check the numbers before trying again.";
  return (
    message
      .replace(/before archiving it/g, "before removing it")
      .replace(/\bis archived\b/g, "was removed")
      .replace(/^Choose archive or restore$/, "")
      .replace(/^Restore (.+) before issuing a QR label for it$/, "Bring back $1 first.")
      .replace(/ Review it first\.$/, " You can do this after that.")
      .replace(/\breplenishment rule\b/gi, "keep at least / fill up to setting")
      .replace(/\bMinimum\b/g, "Keep at least")
      .replace(/\bTarget\b/g, "Fill up to") || fallback
  );
}

export function newRequestKey(prefix: string): string {
  return typeof crypto !== "undefined" && "randomUUID" in crypto
    ? `${prefix}-${crypto.randomUUID()}`
    : `${prefix}-${Date.now()}-${Math.random().toString(36).slice(2)}`;
}

export const cabinetsQueryKey = (organizationId: string) => ["cabinets", organizationId];
