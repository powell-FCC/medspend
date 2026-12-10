import { createServerFn } from "@tanstack/react-start";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/integrations/supabase/types";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";
import {
  SUPPLY_REQUEST_STATUSES,
  canRequesterCancelSupplyRequest,
  canRequesterEditSupplyRequest,
  requesterEditGuidance,
} from "@/supply-requests/lifecycle";
import type { SupplyRequestStatus } from "@/supply-requests/lifecycle";
import {
  cancelSubmittedSupplyRequestInputSchema,
  multiItemSupplyRequestInputSchema,
  updateSubmittedSupplyRequestInputSchema,
} from "@/supply-requests/validation";
import { adminRequestDecisionSchema, adminWorkflowActionSchema, trustedRequestPackage } from "@/supply-requests/admin-request-inbox";
import { parseReceiptSummaries, parseReceivingDestinations, type ReceiptSummary } from "@/supply-requests/receiving";
import { isSubstitutionPolicy, parseAvailability, requestLineFallbackName } from "@/supply-requests/request-intent";
import {
  adminQueueCardAction,
  parseCompoundAction,
  parseRequestWorkflowProfile,
  type RequestWorkflowProfile,
} from "@/supply-requests/workflow-profiles";
import { releaseCommitmentSchema, type RequestBudgetImpact } from "@/supply-requests/commitments";
import {
  STAFF_OPEN_REQUEST_LIMIT,
  STAFF_OPEN_STATUSES,
  STAFF_PAST_REQUEST_MAX,
  STAFF_PAST_REQUEST_PAGE_SIZE,
  STAFF_PAST_STATUSES,
  buildStaffRequestTimeline,
  isStaffOpenRequest,
  isStaffPastRequest,
  summarizeStaffRequests,
  translateStaffRequestStatus,
  type StaffDashboardViewModel,
  type StaffRequestViewModel,
  type StaffRequestDetailViewModel,
  type SupplyRequestItemViewModel,
  summarizeRequestItems,
} from "@/supply-requests/staff-dashboard";
import {
  buildAdminRequestDashboard,
  requestAgeInDays,
  translateAdminRequestStatus,
  translateAdminRequestType,
  type AdminSupplyRequestViewModel,
} from "@/supply-requests/admin-dashboard";

const statusEnum = z.enum(SUPPLY_REQUEST_STATUSES);

type RequestItemIdentityRow = {
  id: string;
  supply_request_id: string;
  product_id: string | null;
  inventory_item_id: string | null;
  vendor_product_id: string | null;
  catalog_vendor_product_id: string | null;
  free_text_item: string | null;
  quantity: number;
  unit: string | null;
  substitution_policy: string | null;
  catalog_product_id: string | null;
  catalog_concept_id: string | null;
  required_certification_codes: string[] | null;
  products: unknown;
};

// Phase 7F.2: names, certifications and availability of the catalog products and concepts
// that request lines point at (resolve_request_line_catalog_identities). Never prices.
const requestLineCatalogIdentitySchema = z.object({
  identity_type: z.enum(["catalog_product", "concept"]),
  id: z.string().uuid(),
  display_name: z.string(),
  brand_name: z.string().nullable(),
  manufacturer: z.string().nullable(),
  certification_codes: z.array(z.string()).nullable(),
  availability: z.string().nullable(),
  concepts: z.array(z.object({ id: z.string().uuid(), name: z.string() })).nullable(),
});
type RequestLineCatalogIdentity = z.infer<typeof requestLineCatalogIdentitySchema>;

type CatalogRequestIdentityRow = {
  id: string;
  catalog_product_id: string | null;
  vendor_sku: string;
  listing_url?: string | null;
  package_status: string;
  package_quantity: number | null;
  package_unit: string | null;
  package_description: string | null;
  vendor?: { name: string } | Array<{ name: string }>;
  product?: { name: string; manufacturer: string | null } | Array<{ name: string; manufacturer: string | null }>;
};

type VendorRequestIdentityRow = {
  id: string;
  vendor_sku: string;
  catalog_vendor_product_id?: string | null;
  package_size: string | null;
  vendor: { name: string } | Array<{ name: string }> | null;
};

type InventoryRequestIdentityRow = {
  id: string;
  name: string;
  unit: string;
  manufacturer: string | null;
  vendor_name: string | null;
  sku: string | null;
  active?: boolean;
};

export async function requireMembership(context: { supabase: any; userId: string }, organizationId: string) {
  const { data, error } = await context.supabase.from("organization_memberships")
    .select("organization_id, role, default_team_id, default_location_id").eq("user_id", context.userId)
    .eq("organization_id", organizationId).eq("active", true).maybeSingle();
  if (error) throw new Error(error.message);
  if (!data) throw new Error("Not a member of this organization");
  return data as { organization_id: string; role: "owner" | "admin" | "staff"; default_team_id: string | null; default_location_id: string | null };
}

async function requireAdmin(context: { supabase: any; userId: string }, organizationId: string) {
  const membership = await requireMembership(context, organizationId);
  if (!["owner", "admin"].includes(membership.role)) throw new Error("Forbidden: administrator access required");
  return membership;
}

// Phase 7C.0: the organization's request workflow profile (any active member may read it; no
// settings row means detailed). It decides presentation and which actions are offered only.
async function loadRequestWorkflowProfile(
  context: { supabase: SupabaseClient<Database> },
  organizationId: string,
): Promise<RequestWorkflowProfile> {
  const { data, error } = await context.supabase.rpc("get_request_workflow_profile", {
    _organization_id: organizationId,
  });
  if (error) throw new Error(error.message);
  return parseRequestWorkflowProfile(data);
}

async function requireRelatedRecord(
  context: { supabase: any }, table: "products" | "teams" | "locations",
  id: string | null | undefined, organizationId: string,
) {
  if (!id) return;
  let query = context.supabase.from(table).select("id").eq("id", id)
    .eq("organization_id", organizationId).eq("active", true);
  if (table === "products") query = query.eq("staff_requestable", true);
  const { data, error } = await query.maybeSingle();
  if (error) throw new Error(error.message);
  if (!data) throw new Error(`Selected ${table.slice(0, -1)} is unavailable for this organization`);
}

export async function loadRequestItems(
  db: any,
  organizationId: string,
  requests: Array<{ id: string; product_id: string | null; free_text_item: string | null; quantity: number | null; products?: unknown }>,
) {
  const requestIds = requests.map((request) => request.id);
  const byRequest = new Map<string, SupplyRequestItemViewModel[]>();
  if (requestIds.length) {
    const { data, error } = await db.from("supply_request_items")
      .select("id,supply_request_id,product_id,inventory_item_id,vendor_product_id,catalog_vendor_product_id,free_text_item,quantity,unit,substitution_policy,catalog_product_id,catalog_concept_id,required_certification_codes,products(name,unit_of_measure,manufacturer,pack_size,catalog_product_id)")
      .eq("organization_id", organizationId).in("supply_request_id", requestIds)
      .order("created_at", { ascending: true });
    if (error) throw new Error(error.message);
    const requestItemRows = (data ?? []) as RequestItemIdentityRow[];

    const catalogVendorProductIds = Array.from(new Set(
      requestItemRows.flatMap((row) => row.catalog_vendor_product_id ? [row.catalog_vendor_product_id] : []),
    ));
    const inventoryItemIds = Array.from(new Set(
      requestItemRows.flatMap((row) => row.inventory_item_id ? [row.inventory_item_id] : []),
    ));
    const vendorProductIds = Array.from(new Set(
      requestItemRows.flatMap((row) => row.vendor_product_id ? [row.vendor_product_id] : []),
    ));
    // One read of the selected listings; Promise.resolve makes the query run once even when
    // it is awaited twice below.
    const catalogPromise: Promise<{ data: unknown; error: { message: string } | null }> =
      catalogVendorProductIds.length
        ? Promise.resolve(db.from("catalog_vendor_products")
          .select("id,catalog_product_id,vendor_sku,listing_url,package_status,package_quantity,package_unit,package_description,product:catalog_products!catalog_vendor_products_catalog_product_id_fkey(name,manufacturer),vendor:catalog_vendors!catalog_vendor_products_catalog_vendor_id_fkey(name)")
          .in("id", catalogVendorProductIds))
        : Promise.resolve({ data: [], error: null });
    // Only flexible lines (a stored policy) need catalog facts; legacy lines add no call.
    const flexibleRows = requestItemRows.filter((row) => row.substitution_policy !== null);
    const linkedCatalogProductId = (row: RequestItemIdentityRow) =>
      (row.products as { catalog_product_id?: string | null } | null)?.catalog_product_id ?? null;
    // A flexible line on one vendor's listing (an exact line with required certifications)
    // stores only the listing; its catalog product is the listing's own catalog_product_id, as
    // the 7F.1B writer resolves it. Never by name, and the listing itself is kept.
    const listingCatalogProductById = new Map<string, string>();
    if (
      flexibleRows.some(
        (row) =>
          row.catalog_vendor_product_id && !row.catalog_product_id && !linkedCatalogProductId(row),
      )
    ) {
      const listings = await catalogPromise;
      if (listings.error) throw new Error(listings.error.message);
      for (const listing of (listings.data ?? []) as CatalogRequestIdentityRow[]) {
        if (listing.catalog_product_id)
          listingCatalogProductById.set(listing.id, listing.catalog_product_id);
      }
    }
    const lineExactCatalogProductId = (row: RequestItemIdentityRow): string | null =>
      row.catalog_product_id ??
      linkedCatalogProductId(row) ??
      (row.substitution_policy !== null && row.catalog_vendor_product_id
        ? (listingCatalogProductById.get(row.catalog_vendor_product_id) ?? null)
        : null);
    const lineCatalogProductIds = Array.from(
      new Set(
        flexibleRows.flatMap((row) => {
          const id = lineExactCatalogProductId(row);
          return id ? [id] : [];
        }),
      ),
    );
    const lineConceptIds = Array.from(new Set(
      flexibleRows.flatMap((row) => row.catalog_concept_id ? [row.catalog_concept_id] : []),
    ));
    const requiredCodes = Array.from(new Set(
      flexibleRows.flatMap((row) => row.required_certification_codes ?? []),
    ));
    const [catalogResult, inventoryResult, vendorResult, identityResult, certificationResult] = await Promise.all([
      catalogPromise,
      // Staff cannot read inventory_items directly; this returns display fields only
      // (active items, plus archived ones for owners and, for requested items, admins).
      inventoryItemIds.length
        ? db.rpc("get_supply_request_inventory_identities", {
            _organization_id: organizationId,
            _inventory_item_ids: inventoryItemIds,
          })
        : Promise.resolve({ data: [], error: null }),
      vendorProductIds.length
        ? db.from("vendor_products")
          .select("id,vendor_sku,package_size,catalog_vendor_product_id,vendor:vendors!vendor_products_vendor_org_fk(name)")
          .eq("organization_id", organizationId)
          .in("id", vendorProductIds)
        : Promise.resolve({ data: [], error: null }),
      lineCatalogProductIds.length || lineConceptIds.length
        ? db.rpc("resolve_request_line_catalog_identities", {
            _organization_id: organizationId,
            _catalog_product_ids: lineCatalogProductIds,
            _concept_ids: lineConceptIds,
          })
        : Promise.resolve({ data: [], error: null }),
      requiredCodes.length
        ? db.from("catalog_certification_types").select("code,name").in("code", requiredCodes)
        : Promise.resolve({ data: [], error: null }),
    ]);
    if (certificationResult.error) throw new Error(certificationResult.error.message);
    const certificationNameByCode = new Map<string, string>(
      ((certificationResult.data ?? []) as Array<{ code: string; name: string }>).map((row) => [row.code, row.name]),
    );
    if (identityResult.error) throw new Error(identityResult.error.message);
    const lineIdentities = requestLineCatalogIdentitySchema.array().parse(identityResult.data ?? []);
    const catalogProductById = new Map<string, RequestLineCatalogIdentity>(
      lineIdentities.filter((row) => row.identity_type === "catalog_product").map((row) => [row.id, row]),
    );
    const conceptById = new Map<string, RequestLineCatalogIdentity>(
      lineIdentities.filter((row) => row.identity_type === "concept").map((row) => [row.id, row]),
    );
    if (catalogResult.error) throw new Error(catalogResult.error.message);
    if (inventoryResult.error) throw new Error(inventoryResult.error.message);
    if (vendorResult.error) throw new Error(vendorResult.error.message);
    const vendorById = new Map<string, VendorRequestIdentityRow>(
      ((vendorResult.data ?? []) as VendorRequestIdentityRow[]).map((row) => [row.id, row]),
    );
    const catalogById = new Map<string, CatalogRequestIdentityRow>(
      ((catalogResult.data ?? []) as CatalogRequestIdentityRow[]).map((row) => [row.id, row]),
    );
    const inventoryById = new Map<string, InventoryRequestIdentityRow>(
      ((inventoryResult.data ?? []) as InventoryRequestIdentityRow[]).map((row) => [row.id, row]),
    );
    // Admin Order Prep: the public product page of an organization listing comes only from the
    // global listing it was adopted from (a verified link), never from a SKU pattern or a name.
    const adoptedListingIds = Array.from(
      new Set(
        Array.from(vendorById.values()).flatMap((row) =>
          row.catalog_vendor_product_id && !catalogById.has(row.catalog_vendor_product_id)
            ? [row.catalog_vendor_product_id]
            : [],
        ),
      ),
    );
    type AdoptedListingRow = Pick<
      CatalogRequestIdentityRow,
      | "id"
      | "listing_url"
      | "package_status"
      | "package_quantity"
      | "package_unit"
      | "package_description"
    >;
    const adoptedListingById = new Map<string, AdoptedListingRow>();
    if (adoptedListingIds.length) {
      const adopted = await db
        .from("catalog_vendor_products")
        .select("id,listing_url,package_status,package_quantity,package_unit,package_description")
        .in("id", adoptedListingIds);
      if (adopted.error) throw new Error(adopted.error.message);
      for (const row of (adopted.data ?? []) as AdoptedListingRow[])
        adoptedListingById.set(row.id, row);
    }
    const adoptedListingOf = (id: string | null | undefined): AdoptedListingRow | null =>
      id ? (catalogById.get(id) ?? adoptedListingById.get(id) ?? null) : null;
    const verifiedPackageOf = (listing: AdoptedListingRow | null | undefined) =>
      listing?.package_status === "verified" ? trustedRequestPackage(listing) : null;

    for (const row of requestItemRows) {
      const product = row.products as { name: string; unit_of_measure: string | null; manufacturer: string | null; pack_size: string | null; catalog_product_id?: string | null } | null;
      const policy = isSubstitutionPolicy(row.substitution_policy) ? row.substitution_policy : null;
      const exactCatalogProductId = lineExactCatalogProductId(row);
      const exactCatalogProduct = policy && exactCatalogProductId
        ? catalogProductById.get(exactCatalogProductId)
        : undefined;
      const concept = row.catalog_concept_id ? conceptById.get(row.catalog_concept_id) : undefined;
      const catalogIdentity = row.catalog_vendor_product_id
        ? catalogById.get(row.catalog_vendor_product_id)
        : undefined;
      const catalogProduct = Array.isArray(catalogIdentity?.product)
        ? catalogIdentity.product[0] ?? null
        : catalogIdentity?.product ?? null;
      const inventory = row.inventory_item_id
        ? inventoryById.get(row.inventory_item_id)
        : undefined;
      const vendorProduct = row.vendor_product_id ? vendorById.get(row.vendor_product_id) : undefined;
      const vendor = Array.isArray(vendorProduct?.vendor) ? vendorProduct.vendor[0] : vendorProduct?.vendor;
      const catalogVendor = Array.isArray(catalogIdentity?.vendor) ? catalogIdentity.vendor[0] : catalogIdentity?.vendor;
      // A verified catalog package first (the line's own listing, or the one its organization
      // listing was adopted from); otherwise the package text on file, marked not verified.
      const verifiedPackage = catalogIdentity
        ? verifiedPackageOf(catalogIdentity)
        : verifiedPackageOf(adoptedListingOf(vendorProduct?.catalog_vendor_product_id));
      const unverifiedPackage = catalogIdentity
        ? trustedRequestPackage(catalogIdentity)
        : (vendorProduct?.package_size ?? product?.pack_size ?? null);
      const items = byRequest.get(row.supply_request_id) ?? [];
      items.push({
        id: row.id,
        productId: row.product_id,
        inventoryItemId: row.inventory_item_id,
        vendorProductId: row.vendor_product_id,
        catalogVendorProductId: row.catalog_vendor_product_id,
        name: product?.name
          ?? (row.catalog_product_id ? exactCatalogProduct?.display_name : undefined)
          ?? catalogProduct?.name
          ?? inventory?.name
          ?? row.free_text_item
          ?? (concept ? concept.display_name : undefined)
          ?? requestLineFallbackName(policy),
        quantity: row.quantity,
        unit: row.unit ?? product?.unit_of_measure ?? inventory?.unit ?? null,
        freeTextItem: row.free_text_item,
        substitutionPolicy: policy,
        catalogProductId: row.catalog_product_id,
        catalogConceptId: row.catalog_concept_id,
        conceptName: concept?.display_name ?? null,
        requiredCertificationCodes: row.required_certification_codes ?? [],
        requiredCertifications: (row.required_certification_codes ?? []).map((code) => ({
          code,
          name: certificationNameByCode.get(code) ?? code,
        })),
        exactCatalogProductId: policy ? exactCatalogProductId : null,
        concepts: exactCatalogProduct?.concepts ?? [],
        certificationCodes: exactCatalogProduct?.certification_codes ?? [],
        catalogAvailability: row.catalog_concept_id && policy === "concept_only"
          ? (concept ? parseAvailability(concept.availability) : "unavailable")
          : row.catalog_product_id
            ? (exactCatalogProduct ? parseAvailability(exactCatalogProduct.availability) : "unavailable")
            : null,
        manufacturer: product?.manufacturer ?? exactCatalogProduct?.manufacturer ?? catalogProduct?.manufacturer ?? inventory?.manufacturer ?? null,
        vendorName: vendor?.name ?? catalogVendor?.name ?? inventory?.vendor_name ?? null,
        vendorSku: vendorProduct?.vendor_sku ?? catalogIdentity?.vendor_sku ?? inventory?.sku ?? null,
        // Where vendorSku came from. A requested listing's SKU never changes (database guard,
        // 20261211120000); an inventory label is rewritten by later invoice posting.
        skuSource: vendorProduct?.vendor_sku
          ? "organization_listing"
          : catalogIdentity?.vendor_sku
            ? "catalog_listing"
            : inventory?.sku
              ? "inventory_label"
              : null,
        listingUrl: vendorProduct?.vendor_sku
          ? (adoptedListingOf(vendorProduct.catalog_vendor_product_id)?.listing_url ?? null)
          : catalogIdentity?.vendor_sku
            ? (catalogIdentity.listing_url ?? null)
            : null,
        packageDisplay: verifiedPackage ?? unverifiedPackage,
        packageVerified: verifiedPackage !== null,
        inventoryArchived: inventory?.active === false,
      });
      byRequest.set(row.supply_request_id, items);
    }
  }
  for (const request of requests) {
    if (byRequest.has(request.id)) continue;
    const product = request.products as { name: string; unit_of_measure: string | null } | null;
    if (request.product_id || request.free_text_item) {
      byRequest.set(request.id, [{
        id: `legacy:${request.id}`,
        productId: request.product_id,
        inventoryItemId: null,
        vendorProductId: null,
        catalogVendorProductId: null,
        name: product?.name ?? request.free_text_item ?? "Requested item",
        quantity: request.quantity ?? 1,
        unit: product?.unit_of_measure ?? null,
        freeTextItem: request.free_text_item,
      }]);
    } else byRequest.set(request.id, []);
  }
  return byRequest;
}

// Every line carries the substitutionPolicy key (null for legacy lines): the database refuses
// an edit of a request with flexible lines from a client that omits it (Phase 7F.1B guard).
export function toRequestLinePayload(items: z.infer<typeof multiItemSupplyRequestInputSchema>["items"]) {
  return items.map((item) => {
    const hasStructuredIdentity = Boolean(
      item.productId
        || item.inventoryItemId
        || item.vendorProductId
        || item.catalogVendorProductId
        || item.catalogProductId
        || item.catalogConceptId,
    );
    const certifications = item.requiredCertificationCodes?.length
      ? [...new Set(item.requiredCertificationCodes)].sort()
      : null;
    return {
      productId: item.productId ?? null,
      inventoryItemId: item.inventoryItemId ?? null,
      vendorProductId: item.vendorProductId ?? null,
      catalogVendorProductId: item.catalogVendorProductId ?? null,
      freeTextItem: hasStructuredIdentity ? null : item.freeTextItem?.trim(),
      quantity: item.quantity,
      substitutionPolicy: item.substitutionPolicy ?? null,
      catalogProductId: item.catalogProductId ?? null,
      catalogConceptId: item.catalogConceptId ?? null,
      requiredCertificationCodes: certifications,
    };
  });
}

// Staff submit: organization_id is DERIVED server-side from the caller's active membership.
export const submitSupplyRequestFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((d: unknown) =>
    multiItemSupplyRequestInputSchema.parse(d),
  )
  .handler(async ({ data, context }) => {
    await requireMembership(context, data.organizationId);
    const { data: requestId, error } = await (context.supabase as any).rpc("submit_supply_request", {
      _organization_id: data.organizationId,
      _request_type: data.requestType,
      _team_id: data.teamId ?? null,
      _location_id: data.locationId ?? null,
      _notes: data.notes?.trim() || null,
      _items: toRequestLinePayload(data.items),
    });
    if (error) throw new Error(error.message);
    return { id: requestId as string };
  });

// Phase 6C requester edit. Ownership, organization, the 'submitted'-only boundary, and
// line validation are enforced by the locked database RPC, not by this handler.
export const updateSubmittedSupplyRequestFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((d: unknown) => updateSubmittedSupplyRequestInputSchema.parse(d))
  .handler(async ({ data, context }) => {
    await requireMembership(context, data.organizationId);
    const { data: result, error } = await (context.supabase as any).rpc("update_submitted_supply_request", {
      _organization_id: data.organizationId,
      _request_id: data.requestId,
      _request_type: data.requestType,
      _team_id: data.teamId ?? null,
      _location_id: data.locationId ?? null,
      _notes: data.notes?.trim() || null,
      _items: toRequestLinePayload(data.items),
    });
    if (error) throw new Error(error.message);
    return result as { id: string; status: "submitted"; itemCount: number; updatedAt: string };
  });

// Phase 6C.2 requester cancellation. Ownership, organization, the 'submitted'-only
// window, the status change and its audit event all happen in one locked database RPC.
// The request, its lines and its note are kept.
export const cancelSubmittedSupplyRequestFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((d: unknown) => cancelSubmittedSupplyRequestInputSchema.parse(d))
  .handler(async ({ data, context }) => {
    await requireMembership(context, data.organizationId);
    const { data: result, error } = await context.supabase.rpc("cancel_submitted_supply_request", {
      _organization_id: data.organizationId,
      _request_id: data.requestId,
    });
    if (error) throw new Error(error.message);
    return result as unknown as {
      id: string;
      status: "cancelled";
      alreadyCancelled: boolean;
      cancelledAt: string | null;
      updatedAt: string;
    };
  });

export const listMyRequestsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((d: unknown) => z.object({ organizationId: z.string().uuid() }).parse(d))
  .handler(async ({ data, context }) => {
    await requireMembership(context, data.organizationId);
    const { data: rows, error } = await context.supabase
      .from("supply_requests")
      .select(
        "id, request_type, quantity, status, notes, free_text_item, product_id, ordered_at, received_at, created_at, updated_at, products(name)",
      )
      .eq("organization_id", data.organizationId)
      .eq("requested_by", context.userId)
      .order("created_at", { ascending: false });
    if (error) throw new Error(error.message);
    const ids = (rows ?? []).map((row) => row.id);
    const itemsByRequest = await loadRequestItems(context.supabase, data.organizationId, rows ?? []);
    const latestVisibleUpdates = new Map<string, { note: string; status: SupplyRequestStatus | null; createdAt: string }>();
    if (ids.length) {
      const { data: updates, error: updatesError } = await context.supabase.rpc("list_staff_supply_request_updates", {
        _organization_id: data.organizationId, _request_ids: ids,
      })
        .not("staff_visible_note", "is", null)
        .order("created_at", { ascending: false });
      if (updatesError) throw new Error(updatesError.message);
      for (const update of updates ?? []) {
        if (!latestVisibleUpdates.has(update.supply_request_id) && update.staff_visible_note) {
          latestVisibleUpdates.set(update.supply_request_id, {
            note: update.staff_visible_note,
            status: update.status_to as SupplyRequestStatus | null,
            createdAt: update.created_at,
          });
        }
      }
    }
    return (rows ?? []).map((r) => {
      const items = itemsByRequest.get(r.id) ?? [];
      const first = items[0];
      return ({
      id: r.id,
      requestType: r.request_type,
      quantity: items.length === 1 ? first?.quantity ?? r.quantity : null,
      status: r.status,
      notes: r.notes,
      itemCount: items.length,
      items,
      itemName: summarizeRequestItems(items) || (r.products as { name: string } | null)?.name || r.free_text_item || "—",
      orderedAt: r.ordered_at,
      receivedAt: r.received_at,
      createdAt: r.created_at,
      latestStaffVisibleNote: latestVisibleUpdates.get(r.id)?.note ?? null,
      latestStatusChange: r.status,
      latestUpdateAt: r.updated_at,
    }); });
  });

// Staff Workspace v2: every open request (bounded) plus one page of past requests.
// Requester-owned and organization-scoped; items and staff-safe updates load in one
// batched query each, never per row.
export const getStaffDashboardFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((d: unknown) =>
    z
      .object({
        organizationId: z.string().uuid(),
        pastLimit: z
          .number()
          .int()
          .min(1)
          .max(STAFF_PAST_REQUEST_MAX)
          .default(STAFF_PAST_REQUEST_PAGE_SIZE),
      })
      .parse(d),
  )
  .handler(async ({ data, context }) => {
    await requireMembership(context, data.organizationId);
    const columns =
      "id,product_id,quantity,status,free_text_item,created_at,updated_at,products(name,unit_of_measure)";
    const [workflowProfile, openResult, pastResult] = await Promise.all([
      loadRequestWorkflowProfile(context, data.organizationId),
      context.supabase
        .from("supply_requests")
        .select(columns)
        .eq("organization_id", data.organizationId)
        .eq("requested_by", context.userId)
        .in("status", [...STAFF_OPEN_STATUSES])
        .order("created_at", { ascending: false })
        .limit(STAFF_OPEN_REQUEST_LIMIT),
      context.supabase
        .from("supply_requests")
        .select(columns)
        .eq("organization_id", data.organizationId)
        .eq("requested_by", context.userId)
        .in("status", [...STAFF_PAST_STATUSES])
        .order("created_at", { ascending: false })
        .limit(data.pastLimit + 1),
    ]);
    if (openResult.error) throw new Error(openResult.error.message);
    if (pastResult.error) throw new Error(pastResult.error.message);
    const hasMorePastRequests = (pastResult.data ?? []).length > data.pastLimit;
    const rows = [...(openResult.data ?? []), ...(pastResult.data ?? []).slice(0, data.pastLimit)];
    const ids = rows.map((row) => row.id);
    const itemsByRequest = await loadRequestItems(context.supabase, data.organizationId, rows);
    const latestMessages = new Map<string, { message: string; createdAt: string }>();
    if (ids.length) {
      const { data: updates, error: updatesError } = await context.supabase
        .rpc("list_staff_supply_request_updates", {
          _organization_id: data.organizationId,
          _request_ids: ids,
        })
        .not("staff_visible_note", "is", null)
        .order("created_at", { ascending: false });
      if (updatesError) throw new Error(updatesError.message);
      for (const update of updates ?? []) {
        if (!latestMessages.has(update.supply_request_id) && update.staff_visible_note) {
          latestMessages.set(update.supply_request_id, {
            message: update.staff_visible_note,
            createdAt: update.created_at,
          });
        }
      }
    }

    const requests: StaffRequestViewModel[] = rows.map((row) => {
      const status = translateStaffRequestStatus(row.status as SupplyRequestStatus, workflowProfile);
      const product = row.products as { name: string; unit_of_measure: string | null } | null;
      const message = latestMessages.get(row.id);
      const items = itemsByRequest.get(row.id) ?? [];
      const first = items[0];
      return {
        id: row.id,
        itemCount: items.length,
        items,
        itemName:
          summarizeRequestItems(items) || product?.name || row.free_text_item || "Requested item",
        quantity: items.length === 1 ? (first?.quantity ?? row.quantity) : null,
        unit: items.length === 1 ? (first?.unit ?? product?.unit_of_measure ?? null) : null,
        statusLabel: status.label,
        statusDescription: status.description,
        statusGroup: status.group,
        submittedAt: row.created_at,
        lastUpdatedAt:
          message && message.createdAt > row.updated_at ? message.createdAt : row.updated_at,
        staffMessage: message?.message ?? null,
      };
    });
    const openRequests = requests.filter(isStaffOpenRequest);
    const pastRequests = requests.filter(isStaffPastRequest);

    return {
      summary: summarizeStaffRequests(requests),
      openRequests,
      pastRequests,
      hasMorePastRequests,
    } satisfies StaffDashboardViewModel;
  });

export const getStaffRequestDetailFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((d: unknown) =>
    z.object({ organizationId: z.string().uuid(), requestId: z.string().uuid() }).parse(d),
  )
  .handler(async ({ data, context }) => {
    await requireMembership(context, data.organizationId);
    const { data: row, error } = await context.supabase
      .from("supply_requests")
      .select("id,request_type,team_id,location_id,notes,product_id,quantity,status,free_text_item,created_at,updated_at,products(name,unit_of_measure)")
      .eq("id", data.requestId)
      .eq("organization_id", data.organizationId)
      .eq("requested_by", context.userId)
      .maybeSingle();
    if (error) throw new Error(error.message);
    if (!row) throw new Error("Request not found");

    const [workflowProfile, receipts, { data: updates, error: updatesError }] = await Promise.all([
      loadRequestWorkflowProfile(context, data.organizationId),
      loadReceipts(context, data.organizationId, [row.id]),
      context.supabase
        .rpc("list_staff_supply_request_updates", {
          _organization_id: data.organizationId, _request_ids: [row.id],
        })
        .order("created_at", { ascending: true }).order("status_to", { ascending: true }),
    ]);
    if (updatesError) throw new Error(updatesError.message);

    const visibleUpdates = updates ?? [];
    const latestMessage = [...visibleUpdates].reverse().find((update) => update.staff_visible_note);
    const product = row.products as { name: string; unit_of_measure: string | null } | null;
    const items = (await loadRequestItems(context.supabase, data.organizationId, [row])).get(row.id) ?? [];
    const first = items[0];
    const lifecycleStatus = row.status as SupplyRequestStatus;
    const status = translateStaffRequestStatus(lifecycleStatus, workflowProfile);
    const detail: StaffRequestDetailViewModel = {
      id: row.id,
      lifecycleStatus,
      canEdit: canRequesterEditSupplyRequest(lifecycleStatus),
      canCancel: canRequesterCancelSupplyRequest(lifecycleStatus),
      editGuidance: requesterEditGuidance(lifecycleStatus),
      requestType: row.request_type,
      teamId: row.team_id,
      locationId: row.location_id,
      notes: row.notes,
      itemCount: items.length,
      items,
      itemName: summarizeRequestItems(items) || product?.name || row.free_text_item || "Requested item",
      quantity: items.length === 1 ? first?.quantity ?? row.quantity : null,
      unit: items.length === 1 ? first?.unit ?? product?.unit_of_measure ?? null : null,
      statusLabel: status.label,
      statusDescription: status.description,
      statusGroup: status.group,
      submittedAt: row.created_at,
      lastUpdatedAt: row.updated_at,
      staffMessage: latestMessage?.staff_visible_note ?? null,
      timeline: buildStaffRequestTimeline(
        row.created_at,
        visibleUpdates.map((update) => ({
          status_to: update.status_to as SupplyRequestStatus | null,
          staff_visible_note: update.staff_visible_note,
          event_kind: update.event_kind,
          created_at: update.created_at,
          compound_action: parseCompoundAction(update.compound_action),
          receiving_destination: receipts.get(update.id)?.destinationName ?? null,
          receiving_destination_kind: receipts.get(update.id)?.destinationKind ?? null,
        })),
        workflowProfile,
      ),
    };
    return detail;
  });

export const listOrgRequestsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((d: unknown) => z.object({ organizationId: z.string().uuid() }).parse(d))
  .handler(async ({ data, context }) => {
    await requireAdmin(context, data.organizationId);
    const { data: rows, error } = await context.supabase
      .from("supply_requests")
      .select(
        "id, request_type, product_id, quantity, status, notes, free_text_item, requested_by, ordered_at, received_at, created_at, products(name,unit_of_measure)",
      )
      .eq("organization_id", data.organizationId)
      .order("created_at", { ascending: false });
    if (error) throw new Error(error.message);
    const itemsByRequest = await loadRequestItems(context.supabase, data.organizationId, rows ?? []);
    const ids = Array.from(new Set((rows ?? []).map((r) => r.requested_by)));
    const profileMap: Record<string, { full_name: string | null; email: string | null }> = {};
    if (ids.length) {
      const { data: p } = await context.supabase.from("profiles").select("id, full_name, email").in("id", ids);
      for (const x of p ?? []) profileMap[x.id] = { full_name: x.full_name, email: x.email };
    }
    return (rows ?? []).map((r) => {
      const items = itemsByRequest.get(r.id) ?? [];
      const first = items[0];
      return ({
      id: r.id,
      requestType: r.request_type,
      quantity: items.length === 1 ? first?.quantity ?? r.quantity : null,
      status: r.status,
      notes: r.notes,
      itemCount: items.length,
      items,
      itemName: summarizeRequestItems(items) || (r.products as { name: string } | null)?.name || r.free_text_item || "—",
      requestedBy:
        profileMap[r.requested_by]?.full_name ?? profileMap[r.requested_by]?.email ?? "—",
      orderedAt: r.ordered_at,
      receivedAt: r.received_at,
      createdAt: r.created_at,
    }); });
  });

export const getAdminSupplyRequestDashboardFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((d: unknown) => z.object({ organizationId: z.string().uuid() }).parse(d))
  .handler(async ({ data, context }) => {
    await requireAdmin(context, data.organizationId);
    const { data: rows, error } = await context.supabase
      .from("supply_requests")
      .select(
        "id,request_type,quantity,status,notes,free_text_item,requested_by,product_id,created_at,updated_at,products(name,unit_of_measure),teams(name),locations(name)",
      )
      .eq("organization_id", data.organizationId)
      .order("created_at", { ascending: false });
    if (error) throw new Error(error.message);

    const requestIds = (rows ?? []).map((row) => row.id);
    const itemsByRequest = await loadRequestItems(context.supabase, data.organizationId, rows ?? []);
    const requesterIds = Array.from(new Set((rows ?? []).map((row) => row.requested_by)));
    const [workflowProfile, identitiesResult, updatesResult] = await Promise.all([
      loadRequestWorkflowProfile(context, data.organizationId),
      requesterIds.length
        ? context.supabase.rpc("list_organization_member_identities", { _organization_id: data.organizationId })
        : Promise.resolve({ data: [], error: null }),
      requestIds.length
        ? context.supabase.from("supply_request_updates")
          .select("supply_request_id,internal_note,staff_visible_note,created_at")
          .eq("organization_id", data.organizationId)
          .in("supply_request_id", requestIds)
          .order("created_at", { ascending: false })
        : Promise.resolve({ data: [], error: null }),
    ]);
    if (identitiesResult.error) throw new Error(identitiesResult.error.message);
    if (updatesResult.error) throw new Error(updatesResult.error.message);

    const identities = new Map(
      (identitiesResult.data ?? []).map((identity) => [identity.user_id, identity]),
    );
    const updateInfo = new Map<string, {
      latestStaffMessage: string | null;
      latestInternalNote: string | null;
      latestUpdateAt: string | null;
    }>();
    for (const update of updatesResult.data ?? []) {
      const current = updateInfo.get(update.supply_request_id) ?? {
        latestStaffMessage: null,
        latestInternalNote: null,
        latestUpdateAt: null,
      };
      if (!current.latestUpdateAt) current.latestUpdateAt = update.created_at;
      if (!current.latestStaffMessage && update.staff_visible_note) {
        current.latestStaffMessage = update.staff_visible_note;
      }
      if (!current.latestInternalNote && update.internal_note) {
        current.latestInternalNote = update.internal_note;
      }
      updateInfo.set(update.supply_request_id, current);
    }

    const now = new Date();
    const requests: AdminSupplyRequestViewModel[] = (rows ?? []).map((row) => {
      const lifecycleStatus = row.status as SupplyRequestStatus;
      const translation = translateAdminRequestStatus(lifecycleStatus);
      const product = row.products as { name: string; unit_of_measure: string | null } | null;
      const team = row.teams as { name: string } | null;
      const location = row.locations as { name: string } | null;
      const updates = updateInfo.get(row.id);
      const requesterIdentity = identities.get(row.requested_by);
      const items = itemsByRequest.get(row.id) ?? [];
      const first = items[0];
      return {
        id: row.id,
        itemCount: items.length,
        items,
        itemName: summarizeRequestItems(items) || product?.name || row.free_text_item || "Requested item",
        quantity: items.length === 1 ? first?.quantity ?? row.quantity : null,
        unit: items.length === 1 ? first?.unit ?? product?.unit_of_measure ?? null : null,
        requesterName: requesterIdentity?.display_name ?? "Staff member",
        requesterEmail: requesterIdentity?.email ?? null,
        team: team?.name ?? requesterIdentity?.default_team_name ?? null,
        location: location?.name ?? requesterIdentity?.default_location_name ?? null,
        requestTypeLabel: translateAdminRequestType(row.request_type),
        queueGroup: translation.queueGroup,
        statusLabel: translation.statusLabel,
        // Phase 7C.0: the card's action follows the organization's profile (same source as the drawer).
        nextAction: adminQueueCardAction(workflowProfile, lifecycleStatus),
        lifecycleStatus,
        submittedAt: row.created_at,
        updatedAt: row.updated_at,
        ageInDays: requestAgeInDays(row.created_at, now),
        staffNote: row.notes,
        latestStaffMessage: updates?.latestStaffMessage ?? null,
        latestInternalNote: updates?.latestInternalNote ?? null,
        latestUpdateAt: updates?.latestUpdateAt ?? row.updated_at,
        hasExistingProduct: items.some((item) => Boolean(
          item.productId
            || item.inventoryItemId
            || item.vendorProductId
            || item.catalogVendorProductId,
        )),
        isNewItem: items.some((item) => !(
          item.productId
          || item.inventoryItemId
          || item.vendorProductId
          || item.catalogVendorProductId
        )),
      };
    });
    return { ...buildAdminRequestDashboard(requests), workflowProfile };
  });

export const decideSupplyRequestFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .validator((value: unknown) => adminRequestDecisionSchema.parse(value))
  .handler(async ({ data, context }) => {
    await requireAdmin(context, data.organizationId);
    const { data: result, error } = await context.supabase.rpc("decide_supply_request", {
      _organization_id: data.organizationId,
      _request_id: data.id,
      _decision: data.decision,
      _expected_updated_at: data.expectedUpdatedAt,
      ...(data.staffVisibleNote ? { _staff_visible_note: data.staffVisibleNote } : {}),
      ...(data.internalNote ? { _internal_note: data.internalNote } : {}),
    });
    if (error) throw new Error(error.message);
    return result;
  });

// Phase 7C.0 workflow actions. The database enforces the organization's profile, the request
// row lock, the reviewed-version check (Approve & Order) and safe retries; these only forward.
export const approveAndOrderSupplyRequestFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => adminWorkflowActionSchema.parse(value))
  .handler(async ({ data, context }) => {
    await requireAdmin(context, data.organizationId);
    if (!data.expectedUpdatedAt) throw new Error("Refresh the request and review the latest details before approving it.");
    const { data: result, error } = await context.supabase.rpc("approve_and_order_supply_request", {
      _organization_id: data.organizationId,
      _request_id: data.id,
      _expected_updated_at: data.expectedUpdatedAt,
      ...(data.staffVisibleNote ? { _staff_visible_note: data.staffVisibleNote } : {}),
      ...(data.internalNote ? { _internal_note: data.internalNote } : {}),
    });
    if (error) throw new Error(error.message);
    return result;
  });

export const receiveSupplyRequestFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => adminWorkflowActionSchema.parse(value))
  .handler(async ({ data, context }) => {
    await requireAdmin(context, data.organizationId);
    // Phase 7C: a receipt always names its destination; the database refuses one without.
    if (!data.inventoryLocationId) throw new Error("Choose where this delivery was received.");
    const { data: result, error } = await context.supabase.rpc("receive_supply_request", {
      _organization_id: data.organizationId,
      _request_id: data.id,
      _inventory_location_id: data.inventoryLocationId,
      ...(data.staffVisibleNote ? { _staff_visible_note: data.staffVisibleNote } : {}),
      ...(data.internalNote ? { _internal_note: data.internalNote } : {}),
    });
    if (error) throw new Error(error.message);
    return result;
  });

export const receiveAndCompleteSupplyRequestFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => adminWorkflowActionSchema.parse(value))
  .handler(async ({ data, context }) => {
    await requireAdmin(context, data.organizationId);
    const { data: result, error } = await context.supabase.rpc("receive_and_complete_supply_request", {
      _organization_id: data.organizationId,
      _request_id: data.id,
      ...(data.inventoryLocationId ? { _inventory_location_id: data.inventoryLocationId } : {}),
      ...(data.staffVisibleNote ? { _staff_visible_note: data.staffVisibleNote } : {}),
      ...(data.internalNote ? { _internal_note: data.internalNote } : {}),
    });
    if (error) throw new Error(error.message);
    return result;
  });

// Phase 7C: the receiving picker's options (owners and admins; active locations, Unassigned
// included). The database function checks authority itself.
export const listReceivingDestinationsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => z.object({ organizationId: z.string().uuid() }).parse(value))
  .handler(async ({ data, context }) => {
    await requireAdmin(context, data.organizationId);
    const { data: rows, error } = await context.supabase.rpc("list_receiving_destinations", {
      _organization_id: data.organizationId,
    });
    if (error) throw new Error(error.message);
    return parseReceivingDestinations(rows);
  });

// Phase 7C: receipts (destination name snapshots) of requests the caller may see.
async function loadReceipts(
  context: { supabase: SupabaseClient<Database> },
  organizationId: string,
  requestIds: string[],
): Promise<Map<string, ReceiptSummary>> {
  if (requestIds.length === 0) return new Map();
  const { data: rows, error } = await context.supabase.rpc("list_supply_request_receipts", {
    _organization_id: organizationId,
    _request_ids: requestIds,
  });
  if (error) throw new Error(error.message);
  return new Map(parseReceiptSummaries(rows).map((receipt) => [receipt.supplyRequestUpdateId, receipt]));
}

export const getSupplyRequestBudgetImpactFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => z.object({
    organizationId: z.string().uuid(),
    requestId: z.string().uuid(),
  }).parse(value))
  .handler(async ({ data, context }) => {
    await requireAdmin(context, data.organizationId);
    const { data: rows, error } = await context.supabase.rpc("get_supply_request_budget_impact", {
      _organization_id: data.organizationId,
      _request_id: data.requestId,
    });
    if (error) throw new Error(error.message);
    const row = rows?.[0];
    if (!row) throw new Error("Request budget impact is unavailable. Refresh and try again.");
    return {
      requestId: row.request_id,
      requestStatus: row.request_status,
      estimatedAmount: Number(row.estimated_amount),
      pricingStatus: row.pricing_status,
      totalItemCount: row.total_item_count,
      pricedItemCount: row.priced_item_count,
      commitmentStatus: row.commitment_status,
      commitmentReleaseReason: row.commitment_release_reason,
      budgetId: row.budget_id,
      budgetName: row.budget_name,
      budgetAmount: row.budget_amount === null ? null : Number(row.budget_amount),
      actualSpend: row.actual_spend === null ? null : Number(row.actual_spend),
      committedSpend: row.committed_spend === null ? null : Number(row.committed_spend),
      availableAmount: row.available_amount === null ? null : Number(row.available_amount),
      projectedAvailableAfterApproval: row.projected_available_after_approval === null
        ? null
        : Number(row.projected_available_after_approval),
    } as RequestBudgetImpact;
  });

export const releaseSupplyRequestCommitmentFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => releaseCommitmentSchema.parse(value))
  .handler(async ({ data, context }) => {
    await requireAdmin(context, data.organizationId);
    const { data: result, error } = await context.supabase.rpc("release_supply_request_commitment", {
      _organization_id: data.organizationId,
      _request_id: data.requestId,
      _release_kind: data.releaseKind,
      _release_reason: data.releaseReason,
    });
    if (error) throw new Error(error.message);
    return result;
  });

export const updateRequestStatusFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((d: unknown) =>
    z
      .object({
        organizationId: z.string().uuid(),
        id: z.string().uuid(),
        status: statusEnum,
        internalNote: z.string().optional().nullable(),
        staffVisibleNote: z.string().optional().nullable(),
      })
      .parse(d),
  )
  .handler(async ({ data, context }) => {
    await requireAdmin(context, data.organizationId);
    const internalNote = data.internalNote?.trim();
    const staffVisibleNote = data.staffVisibleNote?.trim();
    const { data: result, error } = await context.supabase.rpc("transition_supply_request", {
      _organization_id: data.organizationId,
      _request_id: data.id,
      _status: data.status,
      ...(internalNote ? { _internal_note: internalNote } : {}),
      ...(staffVisibleNote ? { _staff_visible_note: staffVisibleNote } : {}),
    });
    if (error) throw new Error(error.message);
    return result;
  });

export const listRequestUpdatesFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((d: unknown) => z.object({ requestId: z.string().uuid() }).parse(d))
  .handler(async ({ data, context }) => {
    const { data: request, error: requestError } = await context.supabase.from("supply_requests")
      .select("organization_id,requested_by").eq("id", data.requestId).single();
    if (requestError) throw new Error(requestError.message);
    const membership = await requireMembership(context, request.organization_id);
    const isAdmin = membership.role === "owner" || membership.role === "admin";
    if (!isAdmin && request.requested_by !== context.userId) throw new Error("Forbidden");
    // Phase 7C: the receipt's destination (name snapshot) belongs on the received row.
    const receipts = await loadReceipts(context, request.organization_id, [data.requestId]);
    const receiptFields = (id: string) => ({
      receivingDestination: receipts.get(id)?.destinationName ?? null,
      receivingDestinationKind: receipts.get(id)?.destinationKind ?? null,
    });
    if (!isAdmin) {
      const { data: rows, error } = await context.supabase.rpc("list_staff_supply_request_updates", {
        _organization_id: request.organization_id, _request_ids: [data.requestId],
      });
      if (error) throw new Error(error.message);
      return (rows ?? []).map((row) => ({
        id: row.id, statusFrom: row.status_from, statusTo: row.status_to,
        staffVisibleNote: row.staff_visible_note, eventKind: row.event_kind, createdAt: row.created_at,
        compoundAction: parseCompoundAction(row.compound_action),
        ...receiptFields(row.id),
      }));
    }
    const query = context.supabase.from("supply_request_updates")
      .select("id,status_from,status_to,internal_note,staff_visible_note,event_kind,created_at,compound_action")
      .eq("organization_id", request.organization_id).eq("supply_request_id", data.requestId)
      .order("created_at", { ascending: true }).order("status_to", { ascending: true });
    const { data: rows, error } = await query;
    if (error) throw new Error(error.message);
    return (rows ?? []).map((row) => ({
      id: row.id,
      statusFrom: row.status_from,
      statusTo: row.status_to,
      staffVisibleNote: row.staff_visible_note,
      internalNote: isAdmin ? row.internal_note : undefined,
      eventKind: row.event_kind,
      createdAt: row.created_at,
      compoundAction: parseCompoundAction(row.compound_action),
      ...receiptFields(row.id),
    }));
  });

const unifiedSupplyRequestSearchResultSchema = z.object({
  result_key: z.string().min(1),
  identity_source: z.enum([
    "inventory",
    "organization_catalog",
    "organization_product",
    "global_catalog",
  ]),
  product_name: z.string().min(1),
  manufacturer: z.string().nullable(),
  vendor_name: z.string().nullable(),
  vendor_sku: z.string().nullable(),
  package_display: z.string(),
  package_status: z.enum(["verified", "source_only", "unknown"]),
  inventory_item_id: z.string().uuid().nullable(),
  product_id: z.string().uuid().nullable(),
  vendor_product_id: z.string().uuid().nullable(),
  catalog_vendor_product_id: z.string().uuid().nullable(),
}).strict();

const supplyRequestProductSpecificationSchema = z.object({
  catalog_vendor_product_id: z.string().uuid(),
  specification: z.string().min(1),
}).strict();

export type UnifiedSupplyRequestSearchResult = {
  resultId: string;
  identitySource: z.infer<typeof unifiedSupplyRequestSearchResultSchema>["identity_source"];
  productName: string;
  manufacturer: string | null;
  vendorName: string | null;
  vendorSku: string | null;
  packageDisplay: string;
  packageStatus: z.infer<typeof unifiedSupplyRequestSearchResultSchema>["package_status"];
  specification: string | null;
  inventoryItemId: string | null;
  productId: string | null;
  vendorProductId: string | null;
  catalogVendorProductId: string | null;
};

export const searchSupplyRequestProductsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .validator((d: unknown) => z.object({
    organizationId: z.string().uuid(),
    q: z.string().trim().max(120),
    limit: z.number().int().min(1).max(50).default(20),
  }).parse(d))
  .handler(async ({ data, context }) => {
    await requireMembership(context, data.organizationId);
    if (!data.q) return [] as UnifiedSupplyRequestSearchResult[];
    const { data: rows, error } = await context.supabase.rpc(
      "search_supply_request_products",
      {
        _organization_id: data.organizationId,
        _query: data.q,
        _limit: data.limit,
      },
    );
    if (error) throw new Error(error.message);
    const searchRows = unifiedSupplyRequestSearchResultSchema.array().parse(rows ?? []);
    const catalogVendorProductIds = [
      ...new Set(
        searchRows.flatMap((row) =>
          row.catalog_vendor_product_id ? [row.catalog_vendor_product_id] : [],
        ),
      ),
    ];
    const specificationsByCatalogVendorProductId = new Map<string, string>();
    if (catalogVendorProductIds.length > 0) {
      const { data: specificationRows, error: specificationError } = await context.supabase.rpc(
        "get_supply_request_product_specifications",
        {
          _organization_id: data.organizationId,
          _catalog_vendor_product_ids: catalogVendorProductIds,
        },
      );
      if (specificationError) throw new Error(specificationError.message);
      for (const row of supplyRequestProductSpecificationSchema.array().parse(
        specificationRows ?? [],
      )) {
        specificationsByCatalogVendorProductId.set(
          row.catalog_vendor_product_id,
          row.specification,
        );
      }
    }
    return searchRows.map((row) => ({
      resultId: row.result_key,
      identitySource: row.identity_source,
      productName: row.product_name,
      manufacturer: row.manufacturer,
      vendorName: row.vendor_name,
      vendorSku: row.vendor_sku,
      packageDisplay: row.package_display,
      packageStatus: row.package_status,
      specification: row.catalog_vendor_product_id
        ? (specificationsByCatalogVendorProductId.get(row.catalog_vendor_product_id) ?? null)
        : null,
      inventoryItemId: row.inventory_item_id,
      productId: row.product_id,
      vendorProductId: row.vendor_product_id,
      catalogVendorProductId: row.catalog_vendor_product_id,
    }));
  });

export const searchProductsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((d: unknown) =>
    z.object({ organizationId: z.string().uuid(), q: z.string().max(80) }).parse(d),
  )
  .handler(async ({ data, context }) => {
    if (!data.q.trim()) return [] as { id: string; name: string; unit: string | null }[];
    const db = context.supabase as any;
    const term = data.q.trim().replaceAll(",", "");
    const { data: aliases, error: aliasError } = await db
      .from("product_aliases")
      .select("product_id, alias")
      .eq("organization_id", data.organizationId)
      .ilike("normalized_alias", `%${term}%`)
      .limit(20);
    if (aliasError) throw new Error(aliasError.message);
    const aliasProductIds = (aliases ?? []).map((row: any) => row.product_id);
    const search = ["name", "normalized_name", "manufacturer", "description", "vendor_item_number", "internal_item_code"]
      .map((column) => `${column}.ilike.%${term}%`);
    if (aliasProductIds.length) search.push(`id.in.(${aliasProductIds.join(",")})`);
    const { data: rows, error } = await db
      .from("products")
      .select("id, name, unit_of_measure")
      .eq("organization_id", data.organizationId)
      .eq("active", true)
      .eq("staff_requestable", true)
      .or(search.join(","))
      .limit(20);
    if (error) throw new Error(error.message);
    return (rows ?? []).map((row: any) => ({ id: row.id, name: row.name, unit: row.unit_of_measure }));
  });
