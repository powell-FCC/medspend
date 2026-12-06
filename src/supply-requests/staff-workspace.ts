// Staff Workspace v2: requester-scoped quick picks (Frequent / Recent) and
// "Request again" availability. Pure logic only; the server functions in
// src/lib/staff-workspace.functions.ts load the rows.
//
// Availability mirrors the per-line rules of the canonical submission helper
// (replace_supply_request_items) as far as a staff member can see them. It only decides
// what to offer; submit_supply_request re-validates every line and stays authoritative.
// Organization vendor products are admin-only under RLS, so a vendor-product line is
// offered on the strength of its product and checked for real at submission.
import { trustedRequestPackage } from "./admin-request-inbox.ts";
import type { StaffProductSelection, StaffRequestIntent } from "./staff-request-cart.ts";
import { allowedPoliciesFor, normalizeCertificationCodes } from "./request-intent.ts";
import type { SupplyRequestItemViewModel } from "./staff-dashboard.ts";
import type { SupplyRequestStatus } from "./lifecycle.ts";

export type RequestLineIdentity = {
  productId: string | null;
  inventoryItemId: string | null;
  vendorProductId: string | null;
  catalogVendorProductId: string | null;
};

export type RequestHistoryLine = RequestLineIdentity & {
  requestId: string;
  requestedAt: string;
  freeTextItem: string | null;
  quantity: number;
  unit: string | null;
};

export type ProductAvailabilityRow = {
  id: string;
  name: string;
  unit_of_measure: string | null;
  manufacturer: string | null;
  pack_size: string | null;
  active: boolean;
  staff_requestable: boolean;
};

// Row-level security returns only active inventory, so presence means available.
export type InventoryAvailabilityRow = {
  id: string;
  name: string;
  unit: string | null;
  manufacturer: string | null;
  vendor_name: string | null;
  sku: string | null;
};

type OneOrMany<T> = T | T[] | null | undefined;

export type CatalogAvailabilityRow = {
  id: string;
  active: boolean;
  discontinued: boolean;
  vendor_sku: string;
  package_status: string;
  package_quantity: number | null;
  package_unit: string | null;
  package_description: string | null;
  product: OneOrMany<{ name: string; manufacturer: string | null; active: boolean }>;
  vendor: OneOrMany<{ name: string; active: boolean }>;
};

export type AvailabilityLookups = {
  products: ReadonlyMap<string, ProductAvailabilityRow>;
  inventory: ReadonlyMap<string, InventoryAvailabilityRow>;
  catalog: ReadonlyMap<string, CatalogAvailabilityRow>;
  specifications: ReadonlyMap<string, string>;
};

export type LineAvailability =
  | { status: "available" }
  | { status: "custom" }
  | { status: "unavailable"; reason: string };

export const UNAVAILABLE_REASON = "No longer available to request";
export const CERTIFICATION_UNMET_REASON =
  "No longer meets the required certification, so it was not copied";
// A saved "vendor may vary" line on a product with no catalog link: the saved request keeps
// it, but it is not carried into a new request (and never converted to another policy).
export const VENDOR_FLEX_UNLINKED_REASON =
  "Saved as “Same product, vendor may vary”, which needs a catalog-linked product, so it was not copied. Add it again to request this exact product";

// Bounds: quick picks look at a requester's recent history only, never the whole
// organization and never an unbounded history.
export const QUICK_PICK_HISTORY_REQUESTS = 40;
export const QUICK_PICK_LIMIT = 6;
export const FREQUENT_MIN_REQUESTS = 2;

// Requests that never went ahead are not evidence of need, so their lines are never
// suggested. "Request again" still works from them: it reads one request on demand.
export const QUICK_PICK_EXCLUDED_STATUSES = [
  "denied",
  "cancelled",
] as const satisfies readonly SupplyRequestStatus[];

function one<T>(value: OneOrMany<T>): T | null {
  if (Array.isArray(value)) return value[0] ?? null;
  return value ?? null;
}

export function hasStructuredIdentity(identity: RequestLineIdentity): boolean {
  return Boolean(
    identity.productId ||
    identity.inventoryItemId ||
    identity.vendorProductId ||
    identity.catalogVendorProductId,
  );
}

// The same identity key search_supply_request_products deduplicates on, so one product
// appears once in Frequent/Recent even when it was requested through different sources.
export function quickPickKey(identity: RequestLineIdentity): string | null {
  if (identity.productId) return `organization-product:${identity.productId}`;
  if (identity.catalogVendorProductId)
    return `catalog-vendor-product:${identity.catalogVendorProductId}`;
  if (identity.inventoryItemId) return `inventory:${identity.inventoryItemId}`;
  return null;
}

export function classifyLineAvailability(
  identity: RequestLineIdentity,
  lookups: AvailabilityLookups,
): LineAvailability {
  if (!hasStructuredIdentity(identity)) return { status: "custom" };
  const unavailable = { status: "unavailable", reason: UNAVAILABLE_REASON } as const;

  if (identity.inventoryItemId && !lookups.inventory.has(identity.inventoryItemId)) {
    return unavailable;
  }
  if (identity.productId) {
    const product = lookups.products.get(identity.productId);
    if (!product || !product.active || !product.staff_requestable) return unavailable;
  }
  if (identity.catalogVendorProductId) {
    const catalog = lookups.catalog.get(identity.catalogVendorProductId);
    if (!catalog || !catalog.active || catalog.discontinued) return unavailable;
    if (!one(catalog.product)?.active || !one(catalog.vendor)?.active) return unavailable;
  }
  // A vendor product line always carries its product (the submission helper derives
  // it), so the product check above covers it as far as staff visibility allows.
  if (identity.vendorProductId && !identity.productId) return unavailable;
  return { status: "available" };
}

export function describeRequestLine(
  identity: RequestLineIdentity & { unit?: string | null },
  lookups: AvailabilityLookups,
  fallbackName: string,
): StaffProductSelection & { unit: string | null } {
  const product = identity.productId ? lookups.products.get(identity.productId) : undefined;
  const inventory = identity.inventoryItemId
    ? lookups.inventory.get(identity.inventoryItemId)
    : undefined;
  const catalog = identity.catalogVendorProductId
    ? lookups.catalog.get(identity.catalogVendorProductId)
    : undefined;
  const catalogProduct = one(catalog?.product);
  const catalogVendor = one(catalog?.vendor);
  return {
    productName: product?.name ?? catalogProduct?.name ?? inventory?.name ?? fallbackName,
    manufacturer:
      product?.manufacturer ?? catalogProduct?.manufacturer ?? inventory?.manufacturer ?? null,
    vendorName: catalogVendor?.name ?? inventory?.vendor_name ?? null,
    vendorSku: catalog?.vendor_sku ?? inventory?.sku ?? null,
    packageDisplay: catalog ? (trustedRequestPackage(catalog) ?? "") : (product?.pack_size ?? ""),
    specification: identity.catalogVendorProductId
      ? (lookups.specifications.get(identity.catalogVendorProductId) ?? null)
      : null,
    unit: identity.unit ?? product?.unit_of_measure ?? inventory?.unit ?? null,
    productId: identity.productId,
    inventoryItemId: identity.inventoryItemId,
    vendorProductId: identity.vendorProductId,
    catalogVendorProductId: identity.catalogVendorProductId,
  };
}

export type StaffQuickPick = StaffProductSelection & {
  key: string;
  unit: string | null;
  requestCount: number;
  lastRequestedAt: string;
};

export type StaffQuickPicks = {
  frequent: StaffQuickPick[];
  recent: StaffQuickPick[];
};

// Frequent: products in at least two of the requester's recent requests, ranked by how
// many requests included them (not by quantity), then by recency.
// Recent: the requester's most recently requested products, each shown once, excluding
// anything already shown under Frequent.
// Custom (free-text) lines and products that are no longer requestable are never offered.
export function buildQuickPicks(
  lines: RequestHistoryLine[],
  lookups: AvailabilityLookups,
  limit = QUICK_PICK_LIMIT,
): StaffQuickPicks {
  const newestFirst = [...lines].sort((a, b) => b.requestedAt.localeCompare(a.requestedAt));
  const groups = new Map<
    string,
    { line: RequestHistoryLine; requestIds: Set<string>; lastRequestedAt: string }
  >();
  for (const line of newestFirst) {
    const key = quickPickKey(line);
    if (!key) continue;
    const group = groups.get(key);
    if (group) {
      group.requestIds.add(line.requestId);
      continue;
    }
    groups.set(key, {
      line,
      requestIds: new Set([line.requestId]),
      lastRequestedAt: line.requestedAt,
    });
  }

  const picks: StaffQuickPick[] = [];
  for (const [key, group] of groups) {
    if (classifyLineAvailability(group.line, lookups).status !== "available") continue;
    picks.push({
      ...describeRequestLine(group.line, lookups, "Requested item"),
      key,
      requestCount: group.requestIds.size,
      lastRequestedAt: group.lastRequestedAt,
    });
  }

  const byName = (a: StaffQuickPick, b: StaffQuickPick) =>
    a.productName.localeCompare(b.productName);
  const frequent = picks
    .filter((pick) => pick.requestCount >= FREQUENT_MIN_REQUESTS)
    .sort(
      (a, b) =>
        b.requestCount - a.requestCount ||
        b.lastRequestedAt.localeCompare(a.lastRequestedAt) ||
        byName(a, b),
    )
    .slice(0, limit);
  const shown = new Set(frequent.map((pick) => pick.key));
  const recent = picks
    .filter((pick) => !shown.has(pick.key))
    .sort((a, b) => b.lastRequestedAt.localeCompare(a.lastRequestedAt) || byName(a, b))
    .slice(0, limit);
  return { frequent, recent };
}

export type RequestAgainLine = {
  lineId: string;
  name: string;
  quantity: number;
  availability: LineAvailability;
  // Present only for an available structured line: the stored identity, re-submitted
  // as-is and re-validated by the canonical submission RPC.
  selection: (StaffProductSelection & { unit: string | null }) | null;
  freeTextItem: string | null;
  // Phase 7F.2: the stored intent, copied unchanged with the line (never broadened, never
  // dropped, never turned into free text). Null on legacy lines.
  intent: StaffRequestIntent | null;
  // Present only for an available concept-only line.
  concept: { id: string; name: string } | null;
};

// A flexible line (stored policy) is judged on its catalog facts, read fresh from the
// server: the exact catalog product or concept must still be requestable, and a product
// that must hold certifications must still hold every one. Nothing is substituted.
function classifyFlexibleLine(
  item: SupplyRequestItemViewModel,
  lookups: AvailabilityLookups,
): LineAvailability {
  const unavailable = { status: "unavailable", reason: UNAVAILABLE_REASON } as const;
  const catalogOnly = Boolean(item.catalogProductId) && !item.productId;
  if (
    item.substitutionPolicy === "vendor_may_vary" &&
    !allowedPoliciesFor({
      productId: item.productId,
      inventoryItemId: item.inventoryItemId,
      vendorProductId: item.vendorProductId,
      catalogVendorProductId: item.catalogVendorProductId,
      catalogProductId: item.catalogProductId ?? null,
      exactCatalogProductId: item.exactCatalogProductId ?? item.catalogProductId ?? null,
      concepts: item.concepts ?? [],
      certificationCodes: item.certificationCodes ?? [],
    }).includes("vendor_may_vary")
  ) {
    return { status: "unavailable", reason: VENDOR_FLEX_UNLINKED_REASON };
  }
  if (item.substitutionPolicy === "concept_only" || catalogOnly) {
    if (item.catalogAvailability !== "requestable" && item.catalogAvailability !== "limited") {
      return unavailable;
    }
  } else {
    const legacy = classifyLineAvailability(item, lookups);
    if (legacy.status !== "available") return legacy;
  }
  const required = normalizeCertificationCodes(item.requiredCertificationCodes);
  if (item.substitutionPolicy !== "concept_only" && required.length > 0) {
    const held = item.certificationCodes ?? [];
    if (!required.every((code) => held.includes(code))) {
      return { status: "unavailable", reason: CERTIFICATION_UNMET_REASON };
    }
  }
  if (
    item.substitutionPolicy === "approved_alternatives" &&
    !(item.concepts ?? []).some((concept) => concept.id === item.catalogConceptId)
  ) {
    return unavailable;
  }
  return { status: "available" };
}

export function buildRequestAgainLines(
  items: SupplyRequestItemViewModel[],
  lookups: AvailabilityLookups,
): RequestAgainLine[] {
  return items.map((item) => {
    const policy = item.substitutionPolicy ?? null;
    if (policy === null) {
      const availability = classifyLineAvailability(item, lookups);
      return {
        lineId: item.id,
        name: item.name,
        quantity: item.quantity,
        availability,
        selection:
          availability.status === "available"
            ? describeRequestLine(item, lookups, item.name)
            : null,
        freeTextItem:
          availability.status === "custom" ? (item.freeTextItem ?? item.name).trim() : null,
        intent: null,
        concept: null,
      };
    }
    const availability = classifyFlexibleLine(item, lookups);
    const available = availability.status === "available";
    const intent: StaffRequestIntent = {
      substitutionPolicy: policy,
      catalogConceptId: item.catalogConceptId ?? null,
      conceptName: item.conceptName ?? null,
      requiredCertificationCodes: normalizeCertificationCodes(item.requiredCertificationCodes),
    };
    const catalogOnly = Boolean(item.catalogProductId) && !item.productId;
    return {
      lineId: item.id,
      name: item.name,
      quantity: item.quantity,
      availability,
      selection:
        available && policy !== "concept_only"
          ? {
              ...(catalogOnly
                ? {
                    productName: item.name,
                    manufacturer: item.manufacturer ?? null,
                    vendorName: null,
                    vendorSku: null,
                    packageDisplay: "",
                    specification: null,
                    unit: item.unit,
                    productId: null,
                    inventoryItemId: null,
                    vendorProductId: null,
                    catalogVendorProductId: null,
                  }
                : describeRequestLine(item, lookups, item.name)),
              catalogProductId: item.catalogProductId ?? null,
              exactCatalogProductId: item.exactCatalogProductId ?? item.catalogProductId ?? null,
              concepts: item.concepts ?? [],
              certificationCodes: item.certificationCodes ?? [],
            }
          : null,
      freeTextItem: null,
      intent,
      concept:
        available && policy === "concept_only" && item.catalogConceptId
          ? { id: item.catalogConceptId, name: item.conceptName ?? item.name }
          : null,
    };
  });
}
