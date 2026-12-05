// Phase 7F.2 requester discovery: concept -> exact product -> variant. Reads the
// requester-safe RPCs (search_requestable_products, list_requestable_concept_products,
// list_requestable_certification_types) as the signed-in user; they check membership and
// catalog scope themselves and return no price, offer, purchase amount, account, quote,
// discount or shipping fact. Rows are parsed strictly, so an unexpected column (a price
// leak) fails loudly instead of reaching the UI.
import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import type { StaffDiscoveryProduct } from "./product-discovery.ts";
import { parseAvailability, type ConceptRef, type RequestAvailability } from "./request-intent.ts";

type Db = SupabaseClient;

const conceptRefSchema = z.object({ id: z.string().uuid(), name: z.string().min(1) }).strict();

// The V1 attribute keys a requester may see (the server allowlists the same keys).
export const REQUESTER_ATTRIBUTE_LABELS: Record<string, string> = {
  size: "Size",
  flavor: "Flavor",
  color: "Color",
  side: "Side",
  width: "Width",
  length: "Length",
  net_weight: "Net weight",
  servings: "Servings",
  count: "Count",
  model: "Model",
  body_region: "Body region",
};

export const PURCHASE_RESTRICTION_LABELS: Record<string, string> = {
  licensed_professional: "Licensed professional only",
  prescription: "Prescription required",
  restricted: "Restricted purchase",
};

export const requesterRowSchema = z
  .object({
    result_type: z.enum(["concept", "organization_product", "catalog_product", "inventory_item"]),
    result_key: z.string().min(1),
    group_key: z.string().min(1),
    rank: z.number().int(),
    catalog_concept_id: z.string().uuid().nullable(),
    catalog_product_id: z.string().uuid().nullable(),
    product_id: z.string().uuid().nullable(),
    inventory_item_id: z.string().uuid().nullable(),
    vendor_product_id: z.string().uuid().nullable(),
    catalog_vendor_product_id: z.string().uuid().nullable(),
    identity_source: z
      .enum(["inventory", "organization_catalog", "organization_product", "global_catalog"])
      .nullable(),
    display_name: z.string().min(1),
    brand_name: z.string().nullable(),
    manufacturer: z.string().nullable(),
    vendor_name: z.string().nullable(),
    variant_detail: z.string().nullable(),
    package_display: z.string().nullable(),
    package_status: z.enum(["verified", "source_only", "unknown"]).nullable(),
    pack_size: z.string().nullable(),
    unit: z.string().nullable(),
    attributes: z.record(z.union([z.string(), z.number()])),
    certification_codes: z.array(z.string()),
    availability: z.enum(["requestable", "limited", "unavailable"]),
    eligible_listing_count: z.number().int().nullable(),
    member_product_count: z.number().int().nullable(),
    concepts: z.array(conceptRefSchema),
    purchase_restriction: z.string().nullable(),
    reference_code: z.string().nullable(),
    is_saved: z.boolean(),
    approved_request_count: z.number().int().nonnegative(),
    last_approved_at: z.string().nullable(),
    purchase_count: z.number().int().nonnegative(),
    last_purchased_at: z.string().nullable(),
    match_tier: z.number().int().nullable(),
  })
  .strict();

export type RequesterRow = z.infer<typeof requesterRowSchema>;

export type RequesterProduct = StaffDiscoveryProduct & {
  groupKey: string;
  resultType: "organization_product" | "catalog_product" | "inventory_item";
  brandName: string | null;
  attributes: Record<string, string | number>;
  availability: RequestAvailability;
  purchaseRestriction: string | null;
};

export type RequesterConcept = {
  conceptId: string;
  name: string;
  memberProductCount: number;
  availability: RequestAvailability;
};

export type RequesterSearchResults = {
  concepts: RequesterConcept[];
  products: RequesterProduct[];
};

export type RequesterCertificationType = {
  code: string;
  name: string;
  issuingBody: string | null;
  description: string | null;
};

// One exact product as the cart sees it. A product sold through one listing keeps that
// listing's identity (today's request); one sold by several vendors is the catalog product.
export function toRequesterProduct(
  row: RequesterRow,
  specifications: ReadonlyMap<string, string> = new Map(),
): RequesterProduct {
  if (row.result_type === "concept") throw new Error("A concept is not a product");
  const multiListing = (row.eligible_listing_count ?? 0) > 1 || !row.catalog_vendor_product_id;
  const catalogOnly = row.result_type === "catalog_product" && multiListing;
  const concepts: ConceptRef[] = row.concepts;
  return {
    resultId: row.result_key,
    groupKey: row.group_key,
    resultType: row.result_type,
    identitySource: row.identity_source ?? "global_catalog",
    productName: row.display_name,
    brandName: row.brand_name,
    manufacturer: row.manufacturer,
    vendorName: catalogOnly ? null : row.vendor_name,
    vendorSku: catalogOnly ? null : row.reference_code,
    packageDisplay: row.package_display ?? "",
    packageStatus: row.package_status ?? "unknown",
    specification: row.catalog_vendor_product_id
      ? (specifications.get(row.catalog_vendor_product_id) ?? null)
      : null,
    variantDetail: row.variant_detail,
    unit: row.unit,
    packSize: row.pack_size,
    inventoryItemId: catalogOnly ? null : row.inventory_item_id,
    productId: row.product_id,
    vendorProductId: catalogOnly ? null : row.vendor_product_id,
    catalogVendorProductId: catalogOnly ? null : row.catalog_vendor_product_id,
    catalogProductId: catalogOnly ? row.catalog_product_id : null,
    exactCatalogProductId: row.catalog_product_id,
    concepts,
    certificationCodes: row.certification_codes,
    attributes: row.attributes,
    availability: parseAvailability(row.availability),
    purchaseRestriction: row.purchase_restriction,
    isSaved: row.is_saved,
    approvedRequestCount: row.approved_request_count,
    lastApprovedAt: row.last_approved_at,
    purchaseCount: row.purchase_count,
    lastPurchasedAt: row.last_purchased_at,
    matchTier: row.match_tier,
  };
}

export function splitRequesterRows(
  rows: RequesterRow[],
  specifications: ReadonlyMap<string, string> = new Map(),
): RequesterSearchResults {
  const concepts: RequesterConcept[] = [];
  const products: RequesterProduct[] = [];
  const seen = new Set<string>();
  for (const row of [...rows].sort((a, b) => a.rank - b.rank)) {
    // One row per exact product, whatever the server sends.
    if (seen.has(row.group_key)) continue;
    seen.add(row.group_key);
    if (row.result_type === "concept") {
      if (!row.catalog_concept_id) continue;
      concepts.push({
        conceptId: row.catalog_concept_id,
        name: row.display_name,
        memberProductCount: row.member_product_count ?? 0,
        availability: parseAvailability(row.availability),
      });
    } else {
      products.push(toRequesterProduct(row, specifications));
    }
  }
  return { concepts, products };
}

export function describeAttributes(attributes: Record<string, string | number>): string[] {
  return Object.entries(attributes)
    .filter(([key]) => key in REQUESTER_ATTRIBUTE_LABELS)
    .map(([key, value]) => `${REQUESTER_ATTRIBUTE_LABELS[key]}: ${value}`);
}

async function loadSpecifications(db: Db, organizationId: string, rows: RequesterRow[]) {
  const ids = [
    ...new Set(
      rows.flatMap((row) => (row.catalog_vendor_product_id ? [row.catalog_vendor_product_id] : [])),
    ),
  ].slice(0, 50);
  const specifications = new Map<string, string>();
  if (ids.length === 0) return specifications;
  const { data, error } = await db.rpc("get_supply_request_product_specifications", {
    _organization_id: organizationId,
    _catalog_vendor_product_ids: ids,
  });
  if (error) throw new Error(error.message);
  for (const row of z
    .array(
      z
        .object({ catalog_vendor_product_id: z.string().uuid(), specification: z.string() })
        .strict(),
    )
    .parse(data ?? [])) {
    specifications.set(row.catalog_vendor_product_id, row.specification);
  }
  return specifications;
}

export async function searchRequestableProducts(
  db: Db,
  organizationId: string,
  query: string,
  certificationCodes: string[] = [],
  limit = 20,
): Promise<RequesterSearchResults> {
  const { data, error } = await db.rpc("search_requestable_products", {
    _organization_id: organizationId,
    _query: query,
    _certification_codes: certificationCodes.length ? certificationCodes : null,
    _limit: limit,
  });
  if (error) throw new Error(error.message);
  const rows = requesterRowSchema.array().parse(data ?? []);
  return splitRequesterRows(rows, await loadSpecifications(db, organizationId, rows));
}

export async function listRequestableConceptProducts(
  db: Db,
  organizationId: string,
  conceptId: string,
  certificationCodes: string[] = [],
): Promise<RequesterProduct[]> {
  const { data, error } = await db.rpc("list_requestable_concept_products", {
    _organization_id: organizationId,
    _concept_id: conceptId,
    _certification_codes: certificationCodes.length ? certificationCodes : null,
    _limit: 50,
  });
  if (error) throw new Error(error.message);
  const rows = requesterRowSchema.array().parse(data ?? []);
  return splitRequesterRows(rows, await loadSpecifications(db, organizationId, rows)).products;
}

export async function listRequestableCertificationTypes(
  db: Db,
  organizationId: string,
): Promise<RequesterCertificationType[]> {
  const { data, error } = await db.rpc("list_requestable_certification_types", {
    _organization_id: organizationId,
  });
  if (error) throw new Error(error.message);
  return z
    .array(
      z
        .object({
          code: z.string().min(1),
          name: z.string().min(1),
          issuing_body: z.string().nullable(),
          description: z.string().nullable(),
        })
        .strict(),
    )
    .parse(data ?? [])
    .map((row) => ({
      code: row.code,
      name: row.name,
      issuingBody: row.issuing_body,
      description: row.description,
    }));
}
