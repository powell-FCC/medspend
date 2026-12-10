// Admin Order Prep: a compact, read-only ordering view of one request's lines, grouped by the
// vendor of each line's own stored listing. Presentation only. Nothing here writes, chooses a
// vendor, or turns free text into a SKU; copying a list never places an order.
import type { SupplyRequestStatus } from "./lifecycle.ts";
import type { SupplyRequestItemViewModel } from "./staff-dashboard.ts";
import type { RequestWorkflowProfile } from "./workflow-profiles.ts";

export type OrderPrepLineKind =
  // A verified vendor SKU: the vendor listing this line stores.
  | "listed"
  // Only an inventory item's SKU label: not a vendor SKU, and invoice posting may have changed
  // it since the request was made.
  | "unverified"
  // A product or product group with no vendor listing chosen yet.
  | "vendor_not_selected"
  // A known product with no vendor listing or SKU on file.
  | "no_sku"
  // Staff typed a description; no product identity at all.
  | "custom";

export type OrderPrepLine = {
  id: string;
  kind: OrderPrepLineKind;
  name: string;
  quantity: number;
  unit: string | null;
  packageDisplay: string | null;
  // packageDisplay is a verified catalog package (never guessed or converted).
  packageVerified: boolean;
  // The line's inventory item is archived.
  archived: boolean;
  manufacturer: string | null;
  vendorName: string | null;
  sku: string | null;
  listingUrl: string | null;
  // Why a line has no verified SKU, or what the requester allowed; null when nothing to say.
  note: string | null;
};

export type OrderPrepGroupKind = "vendor" | "unverified" | "needs_vendor" | "custom";

export type OrderPrepGroup = {
  key: string;
  kind: OrderPrepGroupKind;
  title: string;
  description: string | null;
  lines: OrderPrepLine[];
};

const VERIFIED_SOURCES = new Set(["organization_listing", "catalog_listing"]);

// Mirrors requestItemIsCustom (admin-request-inbox.ts), kept here so this module stays free of
// zod and server imports.
function isCustom(item: SupplyRequestItemViewModel): boolean {
  return ![
    item.inventoryItemId,
    item.vendorProductId,
    item.productId,
    item.catalogVendorProductId,
    item.catalogProductId,
    item.catalogConceptId,
  ].some(Boolean);
}

function clean(value: string | null | undefined): string | null {
  const trimmed = value?.trim();
  return trimmed ? trimmed : null;
}

function intentNote(item: SupplyRequestItemViewModel): string | null {
  switch (item.substitutionPolicy) {
    case "vendor_may_vary":
      return "Requester allows another vendor for this product.";
    case "approved_alternatives":
      return "Requester allows approved alternatives.";
    default:
      return null;
  }
}

export const INVENTORY_LABEL_NOTE =
  "Inventory label, not a verified vendor SKU. It may have changed after later invoices were processed; confirm it with the vendor.";

export function orderPrepLine(item: SupplyRequestItemViewModel): OrderPrepLine {
  const packageDisplay = clean(item.packageDisplay);
  const archived = Boolean(item.inventoryArchived);
  const base = {
    id: item.id,
    quantity: item.quantity,
    unit: clean(item.unit),
    packageDisplay,
    packageVerified: Boolean(item.packageVerified && packageDisplay),
    archived,
    manufacturer: clean(item.manufacturer),
  };
  const archivedNote = archived ? "Archived inventory item." : null;
  if (isCustom(item)) {
    return {
      ...base,
      kind: "custom",
      // The staff-entered description, exactly as written.
      name: clean(item.freeTextItem) ?? item.name,
      vendorName: null,
      sku: null,
      listingUrl: null,
      // The group says it once: no catalog product, vendor or SKU yet.
      note: null,
    };
  }
  const sku = clean(item.vendorSku);
  const vendorName = clean(item.vendorName);
  if (sku && vendorName && item.skuSource && VERIFIED_SOURCES.has(item.skuSource)) {
    return {
      ...base,
      kind: "listed",
      name: item.name,
      vendorName,
      sku,
      listingUrl: safeListingUrl(item.listingUrl),
      note: intentNote(item) ?? archivedNote,
    };
  }
  if (sku && item.skuSource === "inventory_label") {
    return {
      ...base,
      kind: "unverified",
      name: item.name,
      vendorName,
      sku,
      listingUrl: null,
      // The group explains inventory labels once (INVENTORY_LABEL_NOTE).
      note: archivedNote,
    };
  }
  const flexibleWithoutListing =
    !item.catalogVendorProductId &&
    !item.vendorProductId &&
    Boolean(item.catalogProductId || item.catalogConceptId);
  return {
    ...base,
    kind: flexibleWithoutListing ? "vendor_not_selected" : "no_sku",
    name: item.name,
    vendorName: null,
    sku: null,
    listingUrl: null,
    note: flexibleWithoutListing
      ? item.substitutionPolicy === "concept_only"
        ? `No product chosen${item.conceptName ? ` from ${item.conceptName}` : ""}. Choose a product and vendor.`
        : "No vendor listing chosen. Choose the vendor before ordering."
      : (archivedNote ?? "No vendor SKU on file."),
  };
}

const vendorKey = (name: string) => name.trim().toLowerCase();

// Vendor groups first (most lines, then name), then lines to check, then lines needing a
// vendor, then custom items. Lines keep their request order inside each group.
export function groupOrderPrepLines(
  items: readonly SupplyRequestItemViewModel[],
): OrderPrepGroup[] {
  const vendors = new Map<string, OrderPrepGroup>();
  const unverified: OrderPrepLine[] = [];
  const needsVendor: OrderPrepLine[] = [];
  const custom: OrderPrepLine[] = [];
  for (const item of items) {
    const line = orderPrepLine(item);
    if (line.kind === "listed") {
      const key = vendorKey(line.vendorName!);
      const group = vendors.get(key) ?? {
        key: `vendor:${key}`,
        kind: "vendor" as const,
        title: line.vendorName!,
        description: null,
        lines: [],
      };
      group.lines.push(line);
      vendors.set(key, group);
    } else if (line.kind === "unverified") unverified.push(line);
    else if (line.kind === "custom") custom.push(line);
    else needsVendor.push(line);
  }
  const groups = Array.from(vendors.values()).sort(
    (a, b) => b.lines.length - a.lines.length || a.title.localeCompare(b.title),
  );
  if (unverified.length)
    groups.push({
      key: "unverified",
      kind: "unverified",
      title: "Check SKU before ordering",
      description: `${INVENTORY_LABEL_NOTE} Not included in vendor order lists.`,
      lines: unverified,
    });
  if (needsVendor.length)
    groups.push({
      key: "needs-vendor",
      kind: "needs_vendor",
      title: "Vendor or SKU not selected",
      description: "SportSpend has no verified vendor SKU for these lines.",
      lines: needsVendor,
    });
  if (custom.length)
    groups.push({
      key: "custom",
      kind: "custom",
      title: "Custom items",
      description: "Staff-entered descriptions. Find the product before ordering.",
      lines: custom,
    });
  return groups;
}

// Tabs and line breaks inside a value would break the columns of a pasted list.
const cell = (value: string) =>
  value
    .replace(/[\t\r\n]+/g, " ")
    .replace(/\s{2,}/g, " ")
    .trim();

export const ORDER_LIST_HEADER = ["SKU", "Product", "Package", "Quantity", "Unit"] as const;
export const PACKAGE_NOT_LISTED = "Package not listed";
export const UNIT_NOT_SPECIFIED = "Unit not specified";

// The package a line's quantity counts, as text: a verified catalog package as is; any other
// package text on file marked "(not verified)"; otherwise said explicitly. Never guessed,
// converted or multiplied into the quantity.
export function orderListPackage(line: OrderPrepLine): string {
  if (!line.packageDisplay) return PACKAGE_NOT_LISTED;
  return line.packageVerified ? line.packageDisplay : `${line.packageDisplay} (not verified)`;
}

// The requested unit exactly as stored; an explicit marker when there is none.
export function orderListUnit(line: OrderPrepLine): string {
  return line.unit ?? UNIT_NOT_SPECIFIED;
}

// One vendor's ordering list as tab-separated text: a header row, then one row per line with a
// verified SKU, in request order: SKU, product, package, quantity (as requested) and unit.
// Lines without a verified SKU are never included.
export function formatVendorOrderList(group: OrderPrepGroup): string {
  const rows = group.lines
    .filter((line) => line.kind === "listed" && line.sku)
    .map((line) =>
      [line.sku!, line.name, orderListPackage(line), String(line.quantity), orderListUnit(line)]
        .map(cell)
        .join("\t"),
    );
  return [ORDER_LIST_HEADER.join("\t"), ...rows].join("\n");
}

// Only an absolute http(s) URL the catalog stored; anything else is dropped, never repaired.
export function safeListingUrl(value: string | null | undefined): string | null {
  const trimmed = value?.trim();
  if (!trimmed) return null;
  try {
    const url = new URL(trimmed);
    return url.protocol === "https:" || url.protocol === "http:" ? url.href : null;
  } catch {
    return null;
  }
}

export type OrderPrepCounts = {
  total: number;
  listed: number;
  unverified: number;
  needsVendor: number;
  custom: number;
};

export function orderPrepCounts(groups: readonly OrderPrepGroup[]): OrderPrepCounts {
  const lines = groups.flatMap((group) => group.lines);
  return {
    total: lines.length,
    listed: lines.filter((line) => line.kind === "listed").length,
    unverified: lines.filter((line) => line.kind === "unverified").length,
    needsVendor: lines.filter(
      (line) => line.kind === "vendor_not_selected" || line.kind === "no_sku",
    ).length,
    custom: lines.filter((line) => line.kind === "custom").length,
  };
}

// What the request's status does and does not prove about purchasing. Approval is never
// presented as an order; "ordered" is an admin's mark, not a vendor confirmation.
export function orderPrepStatusNote(
  status: SupplyRequestStatus,
  profile: RequestWorkflowProfile,
): string {
  switch (status) {
    case "submitted":
    case "under_review":
      return "Not approved yet. Nothing has been ordered.";
    case "approved":
      return "Approved, not ordered. After you place the vendor order, use Mark Ordered.";
    case "ordered":
      return profile === "lean"
        ? "Approve & Order marked this request ordered in SportSpend. SportSpend does not record the vendor order itself."
        : "Marked ordered by an admin. SportSpend does not record the vendor order itself.";
    case "received":
      return "Received. SKUs shown are the requested listings, not a record of what was ordered.";
    case "completed":
      return "Completed. SKUs shown are the requested listings, not a record of what was ordered.";
    case "denied":
      return "Declined. Nothing should be ordered for this request.";
    case "cancelled":
      return "Cancelled by the requester. Nothing should be ordered for this request.";
  }
}

// Opens in Order Prep by default only while purchasing is the next step: an approved request,
// or (Lean, where approval also marks it ordered) an ordered one.
export function defaultsToOrderPrep(
  status: SupplyRequestStatus,
  profile: RequestWorkflowProfile,
): boolean {
  return status === "approved" || (status === "ordered" && profile === "lean");
}
