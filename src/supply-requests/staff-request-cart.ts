import type { UnifiedSupplyRequestSearchResult } from "../lib/supply-requests.functions";
import type { SupplyRequestItemViewModel } from "./staff-dashboard";
import {
  effectivePolicy,
  normalizeCertificationCodes,
  type ConceptRef,
  type IntentProductIdentity,
  type SubstitutionPolicy,
} from "./request-intent.ts";

// Phase 7F.2: a selection may also name an exact catalog product (grouped requester search),
// with the concepts and certifications the server reported for it. Legacy selections (Quick
// Picks, Saved, discovery) leave these unset and keep today's behaviour.
type CatalogSelectionFacts = {
  catalogProductId?: string | null;
  exactCatalogProductId?: string | null;
  concepts?: ConceptRef[];
  certificationCodes?: string[];
};

export type StaffProductSelection = CatalogSelectionFacts &
  Pick<
    UnifiedSupplyRequestSearchResult,
    | "productName"
    | "manufacturer"
    | "vendorName"
    | "vendorSku"
    | "packageDisplay"
    | "specification"
    | "inventoryItemId"
    | "productId"
    | "vendorProductId"
    | "catalogVendorProductId"
  >;

type StaffRequestCartItemBase = {
  key: string;
  name: string;
  quantity: number;
};

// Request intent carried by a line. substitutionPolicy null is legacy (read as exact).
export type StaffRequestIntent = {
  substitutionPolicy: SubstitutionPolicy | null;
  catalogConceptId: string | null;
  conceptName: string | null;
  requiredCertificationCodes: string[];
};

export const LEGACY_INTENT: StaffRequestIntent = {
  substitutionPolicy: null,
  catalogConceptId: null,
  conceptName: null,
  requiredCertificationCodes: [],
};

export type StructuredStaffRequestCartItem = StaffRequestCartItemBase &
  StaffProductSelection &
  StaffRequestIntent & {
    kind: "structured";
  };

export type CustomStaffRequestCartItem = StaffRequestCartItemBase & {
  kind: "custom";
  freeTextItem: string;
};

// A concept-only line: any approved product in the concept, no product named.
export type ConceptStaffRequestCartItem = StaffRequestCartItemBase & {
  kind: "concept";
  substitutionPolicy: "concept_only";
  catalogConceptId: string;
  conceptName: string;
  requiredCertificationCodes: string[];
};

export type StaffRequestCartItem =
  | StructuredStaffRequestCartItem
  | CustomStaffRequestCartItem
  | ConceptStaffRequestCartItem;

// The line payload. substitutionPolicy is ALWAYS present (null for legacy lines): the
// database refuses an edit of a request with flexible lines from a client that omits it.
export type StaffRequestSubmissionItem = {
  productId: string | null;
  inventoryItemId: string | null;
  vendorProductId: string | null;
  catalogVendorProductId: string | null;
  freeTextItem: string | null;
  quantity: number;
  substitutionPolicy: SubstitutionPolicy | null;
  catalogProductId: string | null;
  catalogConceptId: string | null;
  requiredCertificationCodes: string[] | null;
};

export function createStructuredCartItem(
  key: string,
  selection: StaffProductSelection,
  quantity: number,
  intent: StaffRequestIntent = intentForNewSelection(selection),
): StructuredStaffRequestCartItem {
  return {
    kind: "structured",
    key,
    name: selection.productName,
    quantity,
    ...intent,
    requiredCertificationCodes: normalizeCertificationCodes(intent.requiredCertificationCodes),
    catalogProductId: selection.catalogProductId ?? null,
    exactCatalogProductId: selection.exactCatalogProductId ?? selection.catalogProductId ?? null,
    concepts: selection.concepts ?? [],
    certificationCodes: selection.certificationCodes ?? [],
    productName: selection.productName,
    manufacturer: selection.manufacturer,
    vendorName: selection.vendorName,
    vendorSku: selection.vendorSku,
    packageDisplay: selection.packageDisplay,
    specification: selection.specification,
    inventoryItemId: selection.inventoryItemId,
    productId: selection.productId,
    vendorProductId: selection.vendorProductId,
    catalogVendorProductId: selection.catalogVendorProductId,
  };
}

// Safe default: an organization product keeps legacy behaviour; a catalog product with no
// organization product is "exact". Broader flexibility is always an explicit choice.
export function intentForNewSelection(selection: StaffProductSelection): StaffRequestIntent {
  const catalogOnly = Boolean(selection.catalogProductId) && !selection.productId;
  return { ...LEGACY_INTENT, substitutionPolicy: catalogOnly ? "exact" : null };
}

export function createConceptCartItem(
  key: string,
  concept: { id: string; name: string },
  quantity: number,
  requiredCertificationCodes: readonly string[] = [],
): ConceptStaffRequestCartItem {
  return {
    kind: "concept",
    key,
    name: concept.name,
    quantity,
    substitutionPolicy: "concept_only",
    catalogConceptId: concept.id,
    conceptName: concept.name,
    requiredCertificationCodes: normalizeCertificationCodes(requiredCertificationCodes),
  };
}

export function intentIdentityOf(item: StructuredStaffRequestCartItem): IntentProductIdentity {
  return {
    productId: item.productId,
    inventoryItemId: item.inventoryItemId,
    vendorProductId: item.vendorProductId,
    catalogVendorProductId: item.catalogVendorProductId,
    catalogProductId: item.catalogProductId ?? null,
    exactCatalogProductId: item.exactCatalogProductId ?? item.catalogProductId ?? null,
    concepts: item.concepts ?? [],
    certificationCodes: item.certificationCodes ?? [],
  };
}

// An explicit intent change on one line. Nothing else changes, and nothing is inferred.
export function changeCartItemIntent(
  items: StaffRequestCartItem[],
  key: string,
  intent: Partial<StaffRequestIntent>,
): StaffRequestCartItem[] {
  return items.map((item) => {
    if (item.key !== key) return item;
    if (item.kind === "structured") {
      return {
        ...item,
        ...intent,
        requiredCertificationCodes: normalizeCertificationCodes(
          intent.requiredCertificationCodes ?? item.requiredCertificationCodes,
        ),
      };
    }
    if (item.kind === "concept" && intent.requiredCertificationCodes) {
      return {
        ...item,
        requiredCertificationCodes: normalizeCertificationCodes(intent.requiredCertificationCodes),
      };
    }
    return item;
  });
}

export function createCustomCartItem(
  key: string,
  freeTextItem: string,
  quantity: number,
): CustomStaffRequestCartItem {
  const name = freeTextItem.trim();
  return {
    kind: "custom",
    key,
    name,
    freeTextItem: name,
    quantity,
  };
}

export function changeCartItemQuantity(
  items: StaffRequestCartItem[],
  key: string,
  delta: number,
): StaffRequestCartItem[] {
  return items.map((item) =>
    item.key === key ? { ...item, quantity: Math.max(1, item.quantity + delta) } : item,
  );
}

// The submission RPC accepts at most this many lines per request.
export const STAFF_CART_MAX_LINES = 50;

// Exact identity of a structured line. Two lines merge only when every identity field
// matches, so adding an item never silently swaps one source for another.
export function cartSelectionIdentityKey(
  selection: Pick<
    StaffProductSelection,
    | "productId"
    | "inventoryItemId"
    | "vendorProductId"
    | "catalogVendorProductId"
    | "catalogProductId"
  >,
): string {
  return [
    selection.productId,
    selection.inventoryItemId,
    selection.vendorProductId,
    selection.catalogVendorProductId,
    selection.catalogProductId ?? null,
  ]
    .map((value) => value ?? "")
    .join("|");
}

export function findCartLineForSelection(
  items: StaffRequestCartItem[],
  selection: Parameters<typeof cartSelectionIdentityKey>[0],
): StructuredStaffRequestCartItem | undefined {
  const identity = cartSelectionIdentityKey(selection);
  return items.find(
    (item): item is StructuredStaffRequestCartItem =>
      item.kind === "structured" && cartSelectionIdentityKey(item) === identity,
  );
}

// One-tap add: a product already in the cart gains quantity instead of a second line. The
// existing line keeps its intent; adding again never changes what flexibility was chosen.
export function addProductToCart(
  items: StaffRequestCartItem[],
  key: string,
  selection: StaffProductSelection,
  quantity = 1,
): StaffRequestCartItem[] {
  const existing = findCartLineForSelection(items, selection);
  if (existing) return changeCartItemQuantity(items, existing.key, quantity);
  if (items.length >= STAFF_CART_MAX_LINES) return items;
  return [...items, createStructuredCartItem(key, selection, quantity)];
}

export function addConceptToCart(
  items: StaffRequestCartItem[],
  key: string,
  concept: { id: string; name: string },
  quantity = 1,
): StaffRequestCartItem[] {
  const existing = items.find(
    (item): item is ConceptStaffRequestCartItem =>
      item.kind === "concept" && item.catalogConceptId === concept.id,
  );
  if (existing) return changeCartItemQuantity(items, existing.key, quantity);
  if (items.length >= STAFF_CART_MAX_LINES) return items;
  return [...items, createConceptCartItem(key, concept, quantity)];
}

export function addCustomItemToCart(
  items: StaffRequestCartItem[],
  key: string,
  freeTextItem: string,
  quantity = 1,
): StaffRequestCartItem[] {
  if (!freeTextItem.trim() || items.length >= STAFF_CART_MAX_LINES) return items;
  return [...items, createCustomCartItem(key, freeTextItem, quantity)];
}

export function describeItemCount(count: number): string {
  return `${count} ${count === 1 ? "item" : "items"}`;
}

export function describeCartCount(items: StaffRequestCartItem[]): string {
  return describeItemCount(items.length);
}

export function removeCartItem(items: StaffRequestCartItem[], key: string): StaffRequestCartItem[] {
  return items.filter((item) => item.key !== key);
}

const NO_INTENT = {
  substitutionPolicy: null,
  catalogProductId: null,
  catalogConceptId: null,
  requiredCertificationCodes: null,
} as const;

export function toSubmissionItem(item: StaffRequestCartItem): StaffRequestSubmissionItem {
  if (item.kind === "custom") {
    return {
      productId: null,
      inventoryItemId: null,
      vendorProductId: null,
      catalogVendorProductId: null,
      freeTextItem: item.freeTextItem,
      quantity: item.quantity,
      ...NO_INTENT,
    };
  }

  if (item.kind === "concept") {
    return {
      productId: null,
      inventoryItemId: null,
      vendorProductId: null,
      catalogVendorProductId: null,
      freeTextItem: null,
      quantity: item.quantity,
      substitutionPolicy: "concept_only",
      catalogProductId: null,
      catalogConceptId: item.catalogConceptId,
      requiredCertificationCodes: item.requiredCertificationCodes.length
        ? normalizeCertificationCodes(item.requiredCertificationCodes)
        : null,
    };
  }

  const certifications = normalizeCertificationCodes(item.requiredCertificationCodes);
  const policy = effectivePolicy(item.substitutionPolicy, certifications);
  const exactCatalogProductId = item.exactCatalogProductId ?? item.catalogProductId ?? null;
  // Without an organization product, a line names the catalog product itself when it was
  // chosen across vendors, or when the requester lets the vendor (or product) vary; a
  // single vendor listing otherwise keeps today's identity.
  const asCatalogProduct =
    !item.productId &&
    exactCatalogProductId !== null &&
    (item.catalogProductId != null ||
      policy === "vendor_may_vary" ||
      policy === "approved_alternatives");
  // A vendor-specific listing names a vendor, so it only travels with legacy or exact lines.
  const keepsListing = policy === null || policy === "exact";
  return {
    productId: asCatalogProduct ? null : item.productId,
    inventoryItemId: asCatalogProduct ? null : item.inventoryItemId,
    vendorProductId: asCatalogProduct || !keepsListing ? null : item.vendorProductId,
    catalogVendorProductId: asCatalogProduct || !keepsListing ? null : item.catalogVendorProductId,
    freeTextItem: null,
    quantity: item.quantity,
    substitutionPolicy: policy,
    catalogProductId: asCatalogProduct ? exactCatalogProductId : null,
    catalogConceptId: policy === "approved_alternatives" ? item.catalogConceptId : null,
    requiredCertificationCodes: policy !== null && certifications.length ? certifications : null,
  };
}

export function cartContainsCustomItem(items: StaffRequestCartItem[]) {
  return items.some((item) => item.kind === "custom");
}

export type StaffRequestProductDisplayLine = {
  kind: "specification" | "metadata";
  text: string;
};

export function getStaffRequestProductDisplayLines(
  product: Pick<
    UnifiedSupplyRequestSearchResult,
    "manufacturer" | "vendorName" | "vendorSku" | "packageDisplay" | "specification"
  >,
): StaffRequestProductDisplayLine[] {
  const lines: StaffRequestProductDisplayLine[] = [];
  const specification = product.specification?.trim();
  if (specification) lines.push({ kind: "specification", text: specification });

  const suppliers = [product.manufacturer, product.vendorName].filter(
    (value, index, values): value is string => !!value && values.indexOf(value) === index,
  );
  const packageDisplay = product.packageDisplay.trim();
  const metadata = [
    ...suppliers,
    product.vendorSku ? `SKU ${product.vendorSku}` : null,
    packageDisplay && packageDisplay.toLowerCase() !== "unknown" ? packageDisplay : null,
  ].filter((value): value is string => !!value);
  if (metadata.length > 0) lines.push({ kind: "metadata", text: metadata.join(" · ") });

  return lines;
}

export function resolveRequestContextId(
  membershipDefaultId: string | null | undefined,
  selectedId: string,
  availableOptions: ReadonlyArray<{ id: string }>,
): string | null {
  if (membershipDefaultId && availableOptions.some((option) => option.id === membershipDefaultId)) {
    return membershipDefaultId;
  }
  if (selectedId && availableOptions.some((option) => option.id === selectedId)) return selectedId;
  return availableOptions.length === 1 ? availableOptions[0]!.id : null;
}

// Phase 6C edit mode: rebuild cart lines from the stored request lines. Structured lines
// resubmit their stored identity tuple, which the server re-validates with the same
// rules as the original submission; nothing is inferred from display text.
// Phase 7F.2: the stored intent (policy, catalog product, concept, certifications) travels
// with the line, so an edit never silently drops or broadens it.
export function cartItemFromRequestItem(item: SupplyRequestItemViewModel): StaffRequestCartItem {
  const requiredCertificationCodes = normalizeCertificationCodes(item.requiredCertificationCodes);
  if (item.substitutionPolicy === "concept_only" && item.catalogConceptId) {
    return createConceptCartItem(
      item.id,
      { id: item.catalogConceptId, name: item.conceptName ?? item.name },
      item.quantity,
      requiredCertificationCodes,
    );
  }
  const hasStructuredIdentity = Boolean(
    item.productId ||
    item.inventoryItemId ||
    item.vendorProductId ||
    item.catalogVendorProductId ||
    item.catalogProductId,
  );
  if (!hasStructuredIdentity) {
    return createCustomCartItem(item.id, item.freeTextItem ?? item.name, item.quantity);
  }
  return createStructuredCartItem(
    item.id,
    {
      productName: item.name,
      manufacturer: item.manufacturer ?? null,
      vendorName: item.vendorName ?? null,
      vendorSku: item.vendorSku ?? null,
      packageDisplay: item.packageDisplay ?? "",
      specification: null,
      inventoryItemId: item.inventoryItemId,
      productId: item.productId,
      vendorProductId: item.vendorProductId,
      catalogVendorProductId: item.catalogVendorProductId,
      catalogProductId: item.catalogProductId ?? null,
      exactCatalogProductId: item.exactCatalogProductId ?? item.catalogProductId ?? null,
      concepts: item.concepts ?? [],
      certificationCodes: item.certificationCodes ?? [],
    },
    item.quantity,
    {
      substitutionPolicy: item.substitutionPolicy ?? null,
      catalogConceptId: item.catalogConceptId ?? null,
      conceptName: item.conceptName ?? null,
      requiredCertificationCodes,
    },
  );
}

export type StaffRequestType = "reorder" | "low_stock" | "out_of_stock" | "new_item";

export function resolveStaffRequestType(
  explicitType: StaffRequestType | null | undefined,
  items: StaffRequestCartItem[],
): StaffRequestType {
  return explicitType ?? (cartContainsCustomItem(items) ? "new_item" : "reorder");
}

// Low/out-of-stock reports are explicit choices and survive edits; reorder/new_item is
// re-derived from the edited cart exactly as at creation.
export function editRequestTypeIntent(
  originalType: StaffRequestType,
): StaffRequestType | undefined {
  return originalType === "low_stock" || originalType === "out_of_stock" ? originalType : undefined;
}

export function describeSubmission(
  items: StaffRequestCartItem[],
  context: { teamName?: string | null; locationName?: string | null } = {},
) {
  const count = items.length;
  return {
    title: "Submit this request?",
    body: `${count} ${count === 1 ? "item" : "items"} will be sent for review.`,
    context: [context.teamName, context.locationName].filter(Boolean).join(" · ") || null,
  };
}

export function resolveEditRequestContextId(
  requestContextId: string | null | undefined,
  selectedId: string,
  membershipDefaultId: string | null | undefined,
  availableOptions: ReadonlyArray<{ id: string }>,
): string | null {
  if (selectedId && availableOptions.some((option) => option.id === selectedId)) return selectedId;
  if (requestContextId && availableOptions.some((option) => option.id === requestContextId)) {
    return requestContextId;
  }
  return resolveRequestContextId(membershipDefaultId, "", availableOptions);
}

// Phase 6C.2: a request can never be saved with zero items. When an edit removes the
// last line, the composer offers cancellation instead of a save it cannot make.
export type EditCompletion = "save" | "cancel_only";

export function editCompletion(items: StaffRequestCartItem[]): EditCompletion {
  return items.length > 0 ? "save" : "cancel_only";
}

export const EMPTY_EDIT_STATE = {
  title: "No items left in this request.",
  body: "A request can't be saved without items. Add an item to keep this request, or cancel it if you no longer need anything.",
} as const;

export const CANCEL_REQUEST_CONFIRMATION = {
  title: "Cancel this request?",
  body: "This request will no longer be reviewed or fulfilled. It will remain in your request history.",
  confirm: "Cancel request",
  keep: "Keep request",
} as const;
