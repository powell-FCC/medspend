// Phase 7G.1: what administrators see of Staff item requests ("Can't find it?") and of counts
// approved as genuinely additional stock (G1-D9 C6, G1-D11).
import type { RecordedElsewhere } from "@/inventory/count-review";

export interface ItemRequestRow {
  id: string;
  requestedName: string;
  details: string | null;
  status: "open" | "added" | "declined";
  inventoryLocationId: string | null;
  locationPath: string | null;
  requestedByName: string | null;
  createdAt: string;
  resolvedByName: string | null;
  resolvedAt: string | null;
  resolutionNote: string | null;
  resolvedInventoryItemId: string | null;
  resolvedItemName: string | null;
}

// Extra stock an administrator matched to missing stock: the same units, found at another place.
export interface CountRelocation {
  relocationId: string;
  reconciledAt: string;
  reconciledByName: string | null;
  quantity: string;
  itemName: string;
  unit: string;
  fromPath: string;
  toPath: string;
  reason: string | null;
}

export interface AdditionalStockApproval {
  countLineId: string;
  decidedAt: string;
  decidedByName: string | null;
  reason: string;
  appliedDelta: string;
  unassignedQuantity: string;
  recordedElsewhere: RecordedElsewhere[] | null;
  exceptionalSelfApproval: boolean;
  inventoryItemId: string;
  itemName: string;
  unit: string;
  inventoryLocationId: string;
  locationPath: string;
}
