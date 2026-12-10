import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/integrations/supabase/types";
import type { InventoryLocationBalance, InventoryStatus } from "@/types/inventory";
import type {
  CountSessionLine,
  ActivityCursor,
  CountFreshness,
  CountFreshnessRow,
  CountFreshnessState,
  CountPolicy,
  ActivityFilters,
  ActivityPage,
  AdjustmentFilters,
  AdjustmentHistoryRow,
  CountCorrectionUnit,
  CountHistoryFilters,
  CountHistoryPage,
  CountSessionDetail,
  InventoryOverview,
  InventoryWorkspaceStatusFilter,
  TransferHistoryRow,
  WorkspaceItem,
  WorkspaceLocation,
  WorkspaceLocationDetail,
  WorkspacePage,
  WorkspaceStockRow,
} from "@/types/inventory-workspace";

// Phase 7B.1 Inventory workspace reads behind the server functions. Every call goes through
// an owner+admin SECURITY DEFINER function that checks the caller's role itself; nothing here
// reads inventory tables directly, so admins never need raw-table access. Lists page by
// keyset, so no answer depends on the API row cap.

type Db = SupabaseClient<Database>;
type Cursor = { name: string; id: string } | null;
type LocationRow =
  Database["public"]["Functions"]["list_inventory_workspace_locations"]["Returns"][number];

export const WORKSPACE_LOCATION_PAGE = 200;

const toLocation = (row: LocationRow): WorkspaceLocation => ({
  id: row.inventory_location_id,
  name: row.name,
  description: row.description ?? null,
  kind: row.kind === "unassigned" ? "unassigned" : "storage",
  active: row.active,
  stockedItemCount: row.stocked_item_count,
  countableItemCount: row.countable_item_count ?? null,
  lastCountedAt: row.last_counted_at ?? null,
  lastCountedByName: row.last_counted_by_name ?? null,
  activeLabelCount: row.active_label_count ?? null,
  lastLabelIssuedAt: row.last_label_issued_at ?? null,
});

const nullableNumber = (value: unknown) =>
  value === null || value === undefined ? null : Number(value);

// Every location of the organization, page by page. Organizations have dozens of locations,
// not thousands, but the loop keeps the answer complete either way.
export async function listAllWorkspaceLocations(
  db: Db,
  organizationId: string,
  status: InventoryWorkspaceStatusFilter,
  pageSize = WORKSPACE_LOCATION_PAGE,
): Promise<WorkspaceLocation[]> {
  const locations: WorkspaceLocation[] = [];
  let after: LocationRow | undefined;
  for (;;) {
    const { data, error } = await db.rpc("list_inventory_workspace_locations", {
      _organization_id: organizationId,
      _status: status,
      _limit: pageSize,
      ...(after
        ? {
            _after_sort_group: after.sort_group,
            _after_name: after.sort_name,
            _after_id: after.inventory_location_id,
          }
        : {}),
    });
    if (error) throw new Error(error.message);
    const rows = data ?? [];
    locations.push(...rows.map(toLocation));
    if (rows.length < pageSize) return locations;
    after = rows[rows.length - 1];
  }
}

export async function getWorkspaceLocation(
  db: Db,
  organizationId: string,
  locationId: string,
): Promise<WorkspaceLocationDetail> {
  const { data, error } = await db.rpc("get_inventory_workspace_location", {
    _organization_id: organizationId,
    _inventory_location_id: locationId,
  });
  if (error) throw new Error(error.message);
  const row = data as Record<string, unknown>;
  return {
    id: row.id as string,
    name: row.name as string,
    description: (row.description as string | null) ?? null,
    kind: row.kind === "unassigned" ? "unassigned" : "storage",
    active: row.active as boolean,
    stockedItemCount: Number(row.stockedItemCount),
    archivedStockedItemCount: Number(row.archivedStockedItemCount),
    countableItemCount: nullableNumber(row.countableItemCount),
    lastCountedAt: (row.lastCountedAt as string | null) ?? null,
    lastCountedByName: (row.lastCountedByName as string | null) ?? null,
    activeLabelCount: nullableNumber(row.activeLabelCount),
    lastLabelIssuedAt: (row.lastLabelIssuedAt as string | null) ?? null,
  };
}

export async function listWorkspaceLocationStockPage(
  db: Db,
  input: { organizationId: string; locationId: string; cursor: Cursor; limit: number },
): Promise<WorkspacePage<WorkspaceStockRow>> {
  const { data, error } = await db.rpc("list_inventory_workspace_location_stock", {
    _organization_id: input.organizationId,
    _inventory_location_id: input.locationId,
    _limit: input.limit,
    ...(input.cursor ? { _after_name: input.cursor.name, _after_id: input.cursor.id } : {}),
  });
  if (error) throw new Error(error.message);
  const page = data ?? [];
  const last = page[page.length - 1];
  return {
    rows: page.map((row) => ({
      inventoryItemId: row.inventory_item_id,
      name: row.name,
      sku: row.sku ?? null,
      unit: row.unit,
      quantity: Number(row.quantity),
      itemActive: row.item_active,
      organizationQuantity: Number(row.organization_quantity),
      organizationParLevel: nullableNumber(row.organization_par_level),
      organizationStockStatus: row.organization_stock_status as InventoryStatus,
      lastCountedAt: row.last_counted_at ?? null,
    })),
    nextCursor:
      page.length === input.limit && last
        ? { name: last.sort_name, id: last.inventory_item_id }
        : null,
  };
}

export async function listWorkspaceItemsPage(
  db: Db,
  input: {
    organizationId: string;
    search: string;
    category: string;
    status: InventoryWorkspaceStatusFilter;
    lowStock: boolean;
    cursor: Cursor;
    limit: number;
  },
): Promise<WorkspacePage<WorkspaceItem>> {
  const { data, error } = await db.rpc("list_inventory_workspace_items", {
    _organization_id: input.organizationId,
    _search: input.search.trim(),
    _category: input.category,
    _status: input.status,
    _stock_status: input.lowStock ? "low" : "all",
    _limit: input.limit,
    ...(input.cursor ? { _after_name: input.cursor.name, _after_id: input.cursor.id } : {}),
  });
  if (error) throw new Error(error.message);
  const page = data ?? [];
  const last = page[page.length - 1];
  return {
    rows: page.map((row) => ({
      id: row.inventory_item_id,
      name: row.name,
      description: row.description ?? null,
      sku: row.sku ?? null,
      vendorName: row.vendor_name ?? null,
      manufacturer: row.manufacturer ?? null,
      category: row.category ?? null,
      unit: row.unit,
      active: row.active,
      quantity: Number(row.quantity),
      parLevel: nullableNumber(row.par_level),
      stockStatus: row.stock_status as InventoryStatus,
      unassignedQuantity: Number(row.unassigned_quantity),
      physicalQuantity: Number(row.physical_quantity),
      physicalLocationCount: row.physical_location_count,
      singlePhysicalLocationName: row.single_physical_location_name ?? null,
    })),
    nextCursor:
      page.length === input.limit && last
        ? { name: last.sort_name, id: last.inventory_item_id }
        : null,
  };
}

export async function getWorkspaceItemBalances(
  db: Db,
  organizationId: string,
  inventoryItemId: string,
): Promise<{ quantity: number; balances: InventoryLocationBalance[] }> {
  const { data, error } = await db.rpc("list_inventory_workspace_item_balances", {
    _organization_id: organizationId,
    _inventory_item_id: inventoryItemId,
  });
  if (error) throw new Error(error.message);
  const value = data as {
    inventoryItemId: string;
    quantity: number;
    balances: Array<{
      inventoryLocationId: string;
      quantity: number;
      version: number;
      updatedAt: string;
    }>;
  };
  return {
    quantity: Number(value.quantity),
    balances: value.balances.map((balance) => ({
      inventoryItemId: value.inventoryItemId,
      inventoryLocationId: balance.inventoryLocationId,
      quantity: Number(balance.quantity),
      version: balance.version,
      updatedAt: balance.updatedAt,
    })),
  };
}

// Phase 7B.2 count history. Owner+admin read functions over the immutable count sessions
// and lines; quantities arrive as exact JSON numbers (at most six decimals).
const toCorrectionUnits = (value: unknown): CountCorrectionUnit[] =>
  ((value as Array<Record<string, unknown>> | null) ?? []).map((unit) => ({
    unit: String(unit.unit ?? ""),
    changedLines: Number(unit.changedLines),
    netDelta: Number(unit.netDelta),
    increase: Number(unit.increase),
    decrease: Number(unit.decrease),
  }));

export async function listCountHistoryPage(
  db: Db,
  input: CountHistoryFilters & {
    organizationId: string;
    cursor: { submittedAt: string; id: string } | null;
    limit: number;
  },
): Promise<CountHistoryPage> {
  const { data, error } = await db.rpc("list_inventory_count_history", {
    _organization_id: input.organizationId,
    _changed_only: input.changedOnly,
    _limit: input.limit,
    ...(input.locationId ? { _inventory_location_id: input.locationId } : {}),
    ...(input.countedBy ? { _counted_by: input.countedBy } : {}),
    ...(input.submittedFrom ? { _submitted_from: input.submittedFrom } : {}),
    ...(input.submittedBefore ? { _submitted_before: input.submittedBefore } : {}),
    ...(input.cursor
      ? { _after_submitted_at: input.cursor.submittedAt, _after_id: input.cursor.id }
      : {}),
  });
  if (error) throw new Error(error.message);
  const page = data ?? [];
  const last = page[page.length - 1];
  return {
    rows: page.map((row) => ({
      sessionId: row.count_session_id,
      submittedAt: row.submitted_at,
      locationId: row.inventory_location_id,
      locationName: row.location_name,
      locationActive: row.location_active,
      countedBy: row.counted_by,
      countedByName: row.counted_by_name,
      lineCount: row.line_count,
      changedCount: row.changed_count,
      correctionSummary: toCorrectionUnits(row.correction_summary),
    })),
    nextCursor:
      page.length === input.limit && last
        ? { submittedAt: last.submitted_at, id: last.count_session_id }
        : null,
  };
}

// Phase 7G.4 review detail of one count line (absent from a pre-7G.4 server).
function countLineReview(line: Record<string, unknown>) {
  const review = line.review as Record<string, unknown> | undefined;
  if (!review) return {};
  const decision = review.decision as Record<string, unknown> | null;
  return {
    observedDelta: Number(line.observedDelta ?? line.delta),
    reviewState: review.state as CountSessionLine["reviewState"],
    reviewRuleCodes: (review.ruleCodes as string[] | null) ?? [],
    reviewDecidedByName: (decision?.decidedByName as string | undefined) ?? null,
    reviewReason: (decision?.reason as string | null | undefined) ?? null,
    reviewExceptional: Boolean(decision?.exceptional),
  };
}

export async function getCountSession(
  db: Db,
  organizationId: string,
  sessionId: string,
): Promise<CountSessionDetail> {
  const { data, error } = await db.rpc("get_inventory_count_session", {
    _organization_id: organizationId,
    _count_session_id: sessionId,
  });
  if (error) throw new Error(error.message);
  const row = data as Record<string, unknown>;
  return {
    sessionId: row.sessionId as string,
    submittedAt: row.submittedAt as string,
    locationId: row.locationId as string,
    locationName: row.locationName as string,
    locationActive: row.locationActive as boolean,
    countedBy: row.countedBy as string,
    countedByName: row.countedByName as string,
    lineCount: Number(row.lineCount),
    changedCount: Number(row.changedCount),
    correctionSummary: toCorrectionUnits(row.correctionSummary),
    lines: (row.lines as Array<Record<string, unknown>>).map((line) => ({
      inventoryItemId: line.inventoryItemId as string,
      name: line.name as string,
      sku: (line.sku as string | null) ?? null,
      unit: line.unit as string,
      previousQuantity: Number(line.previousQuantity),
      countedQuantity: Number(line.countedQuantity),
      delta: Number(line.delta),
      itemArchivedNow: line.itemArchivedNow as boolean,
      ...countLineReview(line),
    })),
  };
}

// Owner: revoke every active label and issue one replacement, atomically in the database.
export async function replaceLocationLabels(db: Db, organizationId: string, locationId: string) {
  const { data, error } = await db.rpc("replace_inventory_location_labels", {
    _organization_id: organizationId,
    _inventory_location_id: locationId,
  });
  if (error) throw new Error(error.message);
  return data as unknown as {
    labelId: string;
    token: string;
    issuedAt: string;
    locationId: string;
    locationName: string;
    revokedCount: number;
  };
}

// Phase 7B.5 count cadence. Owner+admin reads; the owner's write is checked again in the
// database. Freshness states come from the database as decided there.
const toCountPolicy = (row: JsonRow): CountPolicy => ({
  configured: Boolean(row.configured),
  enabled: Boolean(row.enabled),
  intervalDays: nullableNumber(row.intervalDays),
  updatedAt: (row.updatedAt as string | null) ?? null,
  updatedByName: (row.updatedByName as string | null) ?? null,
});

export async function getCountPolicy(db: Db, organizationId: string): Promise<CountPolicy> {
  const { data, error } = await db.rpc("get_inventory_count_policy", {
    _organization_id: organizationId,
  });
  if (error) throw new Error(error.message);
  return toCountPolicy(data as JsonRow);
}

export async function setCountPolicy(
  db: Db,
  input: { organizationId: string; enabled: boolean; intervalDays: number | null },
): Promise<CountPolicy> {
  const { data, error } = await db.rpc("set_inventory_count_policy", {
    _organization_id: input.organizationId,
    _enabled: input.enabled,
    // Null while turning cadence off keeps the stored interval.
    _interval_days: input.intervalDays as number,
  });
  if (error) throw new Error(error.message);
  return toCountPolicy(data as JsonRow);
}

export const COUNT_FRESHNESS_ATTENTION_LIMIT = 10;

export async function getCountFreshness(
  db: Db,
  input: { organizationId: string; locationId?: string | null; limit?: number },
): Promise<CountFreshness> {
  const { data, error } = await db.rpc("get_inventory_count_freshness", {
    _organization_id: input.organizationId,
    _limit: input.limit ?? COUNT_FRESHNESS_ATTENTION_LIMIT,
    ...(input.locationId ? { _inventory_location_id: input.locationId } : {}),
  });
  if (error) throw new Error(error.message);
  const value = data as JsonRow;
  const policy = value.policy as JsonRow;
  const summary = value.summary as JsonRow;
  const attention = value.attention as JsonRow;
  const nextDue = value.nextDue as JsonRow | null;
  const location = value.location as JsonRow | null;
  return {
    policy: { enabled: Boolean(policy.enabled), intervalDays: nullableNumber(policy.intervalDays) },
    evaluatedAt: value.evaluatedAt as string,
    summary: {
      current: Number(summary.current),
      due: Number(summary.due),
      overdue: Number(summary.overdue),
      neverCounted: Number(summary.neverCounted),
      counted: Number(summary.counted),
      nothingToCount: Number(summary.nothingToCount),
    },
    attention: {
      total: Number(attention.total),
      rows: (attention.rows as JsonRow[]).map((row): CountFreshnessRow => ({
        locationId: row.locationId as string,
        name: row.name as string,
        state: row.state as CountFreshnessState,
        lastCountedAt: (row.lastCountedAt as string | null) ?? null,
        nextDueAt: (row.nextDueAt as string | null) ?? null,
      })),
    },
    nextDue: nextDue
      ? {
          locationId: nextDue.locationId as string,
          name: nextDue.name as string,
          nextDueAt: nextDue.nextDueAt as string,
        }
      : null,
    location: location
      ? {
          locationId: location.locationId as string,
          state: location.state as CountFreshnessState,
          lastCountedAt: (location.lastCountedAt as string | null) ?? null,
          nextDueAt: (location.nextDueAt as string | null) ?? null,
          countableItemCount: nullableNumber(location.countableItemCount),
        }
      : null,
  };
}

// Phase 7B.4 Inventory Overview: one owner+admin read with the snapshot and the
// needs-attention lists. Recent activity reuses the count and activity reads above.
export const OVERVIEW_ATTENTION_LIMIT = 10;

type JsonRow = Record<string, unknown>;
const toItemRow = (row: JsonRow) => ({
  inventoryItemId: String(row.inventoryItemId),
  name: String(row.name),
  sku: (row.sku as string | null) ?? null,
  unit: String(row.unit ?? ""),
  itemActive: Boolean(row.itemActive),
});
function toList<T>(value: unknown, map: (row: JsonRow) => T) {
  const list = (value ?? {}) as { total?: unknown; rows?: JsonRow[] };
  return { total: Number(list.total ?? 0), rows: (list.rows ?? []).map(map) };
}

export async function getInventoryOverview(
  db: Db,
  organizationId: string,
): Promise<InventoryOverview> {
  const { data, error } = await db.rpc("get_inventory_overview", {
    _organization_id: organizationId,
    _attention_limit: OVERVIEW_ATTENTION_LIMIT,
  });
  if (error) throw new Error(error.message);
  const value = data as { snapshot: JsonRow; attention: JsonRow };
  const s = value.snapshot;
  const a = value.attention;
  return {
    snapshot: {
      activeItemCount: Number(s.activeItemCount),
      itemsInStockCount: Number(s.itemsInStockCount),
      recordedQuantity: Number(s.recordedQuantity),
      stockedUnitCount: Number(s.stockedUnitCount),
      activeStorageLocationCount: Number(s.activeStorageLocationCount),
      archivedStorageLocationCount: Number(s.archivedStorageLocationCount),
      unassignedLocationId: (s.unassignedLocationId as string | null) ?? null,
      unassignedItemCount: Number(s.unassignedItemCount),
      unassignedQuantity: Number(s.unassignedQuantity),
    },
    attention: {
      unassignedStock: toList(a.unassignedStock, (row) => ({
        ...toItemRow(row),
        quantity: Number(row.quantity),
      })),
      neverCountedLocations: toList(a.neverCountedLocations, (row) => ({
        locationId: String(row.locationId),
        name: String(row.name),
        countableItemCount: Number(row.countableItemCount),
      })),
      neverCountedItems: toList(a.neverCountedItems, (row) => ({
        ...toItemRow(row),
        locationCount: Number(row.locationCount),
      })),
      noActiveLabel: toList(a.noActiveLabel, (row) => ({
        locationId: String(row.locationId),
        name: String(row.name),
      })),
      archivedWithActiveLabel: toList(a.archivedWithActiveLabel, (row) => ({
        locationId: String(row.locationId),
        name: String(row.name),
        activeLabelCount: Number(row.activeLabelCount),
      })),
    },
  };
}

// Phase 7B.3 inventory activity. Owner+admin read functions over transfers and manual
// adjustments (never physical-count corrections or invoice receipts), keyset paged.
type ActivityInput<F> = F & {
  organizationId: string;
  cursor: ActivityCursor | null;
  limit: number;
};

const activityArgs = (input: ActivityInput<ActivityFilters>) => ({
  _organization_id: input.organizationId,
  _limit: input.limit,
  ...(input.locationId ? { _inventory_location_id: input.locationId } : {}),
  ...(input.itemId ? { _inventory_item_id: input.itemId } : {}),
  ...(input.createdBy ? { _created_by: input.createdBy } : {}),
  ...(input.createdFrom ? { _created_from: input.createdFrom } : {}),
  ...(input.createdBefore ? { _created_before: input.createdBefore } : {}),
  ...(input.cursor
    ? { _after_created_at: input.cursor.createdAt, _after_id: input.cursor.id }
    : {}),
});

function activityPage<T extends { createdAt: string }>(
  rows: T[],
  id: (row: T) => string,
  limit: number,
): ActivityPage<T> {
  const last = rows[rows.length - 1];
  return {
    rows,
    nextCursor: rows.length === limit && last ? { createdAt: last.createdAt, id: id(last) } : null,
  };
}

export async function listTransferHistoryPage(
  db: Db,
  input: ActivityInput<ActivityFilters>,
): Promise<ActivityPage<TransferHistoryRow>> {
  const { data, error } = await db.rpc("list_inventory_transfer_history", activityArgs(input));
  if (error) throw new Error(error.message);
  const rows = (data ?? []).map((row): TransferHistoryRow => ({
    transferId: row.transfer_id,
    createdAt: row.created_at,
    inventoryItemId: row.inventory_item_id,
    itemName: row.item_name,
    itemSku: row.item_sku ?? null,
    itemUnit: row.item_unit,
    quantity: Number(row.quantity),
    fromLocationId: row.from_location_id,
    fromLocationName: row.from_location_name,
    toLocationId: row.to_location_id,
    toLocationName: row.to_location_name,
    createdBy: row.created_by,
    createdByName: row.created_by_name,
  }));
  return activityPage(rows, (row) => row.transferId, input.limit);
}

export async function listAdjustmentHistoryPage(
  db: Db,
  input: ActivityInput<AdjustmentFilters>,
): Promise<ActivityPage<AdjustmentHistoryRow>> {
  const { data, error } = await db.rpc("list_inventory_adjustment_history", {
    ...activityArgs(input),
    ...(input.reason ? { _reason: input.reason } : {}),
  });
  if (error) throw new Error(error.message);
  const rows = (data ?? []).map((row): AdjustmentHistoryRow => ({
    adjustmentId: row.adjustment_id,
    createdAt: row.created_at,
    inventoryItemId: row.inventory_item_id,
    itemName: row.item_name,
    itemSku: row.item_sku ?? null,
    itemUnit: row.item_unit,
    locationId: row.inventory_location_id ?? null,
    locationName: row.location_name ?? null,
    previousQuantity: Number(row.previous_quantity),
    adjustmentAmount: Number(row.adjustment_amount),
    newQuantity: Number(row.new_quantity),
    reason: row.reason,
    sourceType: row.source_type ?? null,
    createdBy: row.created_by,
    createdByName: row.created_by_name,
  }));
  return activityPage(rows, (row) => row.adjustmentId, input.limit);
}
