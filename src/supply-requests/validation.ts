import { z } from 'zod';

export const supplyRequestTypeSchema = z.enum(['reorder', 'low_stock', 'out_of_stock', 'new_item']);

// Phase 7F.2: lines may carry request intent. The database is the authority on every shape
// (replace_supply_request_items); this schema only rejects malformed input early.
export const substitutionPolicySchema = z.enum([
  'exact',
  'vendor_may_vary',
  'approved_alternatives',
  'concept_only',
]);

export const supplyRequestItemSchema = z.object({
  productId: z.string().uuid().optional().nullable(),
  inventoryItemId: z.string().uuid().optional().nullable(),
  vendorProductId: z.string().uuid().optional().nullable(),
  catalogVendorProductId: z.string().uuid().optional().nullable(),
  freeTextItem: z.string().trim().min(1).max(200).optional().nullable(),
  quantity: z.number().int().positive(),
  substitutionPolicy: substitutionPolicySchema.optional().nullable(),
  catalogProductId: z.string().uuid().optional().nullable(),
  catalogConceptId: z.string().uuid().optional().nullable(),
  requiredCertificationCodes: z.array(z.string().trim().min(1).max(100)).max(10).optional().nullable(),
}).refine((item) => {
  const hasStructuredIdentity = Boolean(
    item.productId
      || item.inventoryItemId
      || item.vendorProductId
      || item.catalogVendorProductId
      || item.catalogProductId
      || item.catalogConceptId,
  );
  return hasStructuredIdentity !== Boolean(item.freeTextItem);
}, {
  message: 'Each item must contain one structured identity or one custom item',
}).refine((item) => {
  const policy = item.substitutionPolicy ?? null;
  if (policy === null) {
    return !item.catalogProductId && !item.catalogConceptId && !item.requiredCertificationCodes?.length;
  }
  if (policy === 'concept_only') {
    return Boolean(item.catalogConceptId) && !item.productId && !item.inventoryItemId
      && !item.vendorProductId && !item.catalogVendorProductId && !item.catalogProductId;
  }
  if (policy === 'approved_alternatives' && !item.catalogConceptId) return false;
  if ((policy === 'exact' || policy === 'vendor_may_vary') && item.catalogConceptId) return false;
  if (policy !== 'exact' && (item.vendorProductId || item.catalogVendorProductId)) return false;
  return true;
}, {
  message: 'This item\'s flexibility does not match the product it names',
});

export const supplyRequestInputSchema = z.object({
  organizationId: z.string().uuid(),
  requestType: supplyRequestTypeSchema,
  productId: z.string().uuid().optional().nullable(),
  freeTextItem: z.string().optional().nullable(),
  quantity: z.number().int().positive().optional().nullable(),
  teamId: z.string().uuid().optional().nullable(),
  locationId: z.string().uuid().optional().nullable(),
  notes: z.string().optional().nullable(),
});

export const multiItemSupplyRequestInputSchema = z.object({
  organizationId: z.string().uuid(),
  requestType: supplyRequestTypeSchema,
  items: z.array(supplyRequestItemSchema).min(1).max(50),
  teamId: z.string().uuid().optional().nullable(),
  locationId: z.string().uuid().optional().nullable(),
  notes: z.string().max(5000).optional().nullable(),
});

// Phase 6C: the same request model, addressed to an existing submitted request.
export const updateSubmittedSupplyRequestInputSchema = multiItemSupplyRequestInputSchema.extend({
  requestId: z.string().uuid(),
});

// Phase 6C.2: cancellation names only the request. Ownership, organization and the
// cancellable window are decided by cancel_submitted_supply_request.
export const cancelSubmittedSupplyRequestInputSchema = z.object({
  organizationId: z.string().uuid(),
  requestId: z.string().uuid(),
});
