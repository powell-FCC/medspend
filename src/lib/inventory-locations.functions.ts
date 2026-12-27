import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/integrations/supabase/types";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";
import { assertInventoryAdmin, assertInventoryMember } from "@/inventory/access";
import {
  LOCATION_TYPES,
  type LocationEvent,
  type LocationHome,
  type LocationNode,
  type StockSearchRow,
} from "@/inventory/staff-locations";
import type {
  AdditionalStockApproval,
  CountRelocation,
  ItemRequestRow,
} from "@/inventory/item-requests";

// Phase 7G.1 Staff locations. Every call checks the role here and again inside its SECURITY
// DEFINER database function. Nothing here reads an inventory table directly, and no price,
// vendor, cost, budget or invoice field is ever returned.

const uuid = z.string().uuid();
const requestKey = z.string().trim().min(1).max(200);
const name = z.string().trim().min(1).max(120);
const description = z.string().trim().max(500).nullable().default(null);
const locationType = z.enum(LOCATION_TYPES);
const quantity = z
  .string()
  .trim()
  .regex(/^\d{1,10}(\.\d{1,6})?$/)
  .refine((value) => Number(value) > 0, "Enter a quantity greater than zero");

type Db = SupabaseClient<Database>;

async function memberNames(db: Db, organizationId: string): Promise<Map<string, string>> {
  const { data } = await db.rpc("list_organization_member_identities", {
    _organization_id: organizationId,
  });
  return new Map((data ?? []).map((row) => [row.user_id, row.display_name ?? "A member"]));
}

export const listLocationTreeFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z.object({ organizationId: uuid, includeArchived: z.boolean().default(false) }).parse(value),
  )
  .handler(async ({ data, context }): Promise<LocationNode[]> => {
    await assertInventoryMember(context.supabase, context.userId, data.organizationId);
    const { data: rows, error } = await context.supabase.rpc("list_inventory_location_tree", {
      _organization_id: data.organizationId,
      _include_archived: data.includeArchived,
    });
    if (error) throw new Error(error.message);
    return (rows ?? []).map((row) => ({
      id: row.id,
      parentId: row.parent_id,
      name: row.name,
      path: row.path,
      locationType: row.location_type,
      kind: row.kind as LocationNode["kind"],
      active: row.active,
      depth: row.depth,
      childCount: row.child_count,
      assignedCount: row.assigned_count,
      stockedCount: row.stocked_count,
      underReviewCount: row.under_review_count,
      lastCountedAt: row.last_counted_at,
      activeLabelCount: row.active_label_count,
    }));
  });

export const getLocationHomeFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z.object({ organizationId: uuid, locationId: uuid }).parse(value),
  )
  .handler(async ({ data, context }): Promise<LocationHome> => {
    await assertInventoryMember(context.supabase, context.userId, data.organizationId);
    const { data: home, error } = await context.supabase.rpc("get_inventory_location_home", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
    });
    if (error) throw new Error(error.message);
    return home as unknown as LocationHome;
  });

export const searchStockFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        query: z.string().trim().max(100).default(""),
        locationId: uuid.optional(),
        unassignedOnly: z.boolean().default(false),
        limit: z.number().int().min(1).max(50).default(25),
        offset: z.number().int().min(0).max(10000).default(0),
      })
      .parse(value),
  )
  .handler(async ({ data, context }): Promise<StockSearchRow[]> => {
    await assertInventoryMember(context.supabase, context.userId, data.organizationId);
    const { data: rows, error } = await context.supabase.rpc("search_inventory_stock", {
      _organization_id: data.organizationId,
      _query: data.query,
      _inventory_location_id: data.locationId,
      _unassigned_only: data.unassignedOnly,
      _limit: data.limit,
      _offset: data.offset,
    });
    if (error) throw new Error(error.message);
    return (rows ?? []) as unknown as StockSearchRow[];
  });

export const listLocationEventsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        locationId: uuid,
        limit: z.number().int().min(1).max(50).default(10),
      })
      .parse(value),
  )
  .handler(async ({ data, context }): Promise<LocationEvent[]> => {
    await assertInventoryMember(context.supabase, context.userId, data.organizationId);
    const { data: rows, error } = await context.supabase.rpc("list_inventory_location_events", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
      _limit: data.limit,
    });
    if (error) throw new Error(error.message);
    const names = await memberNames(context.supabase, data.organizationId);
    return ((rows ?? []) as unknown as Array<LocationEvent & { actor: string | null }>).map(
      ({ actor, ...event }) => ({
        id: event.id,
        eventType: event.eventType,
        occurredAt: event.occurredAt,
        itemName: event.itemName,
        actorName: actor ? (names.get(actor) ?? "A former member") : null,
      }),
    );
  });

export const createLocationFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        name,
        description,
        parentId: uuid.nullable(),
        locationType,
        requestKey,
      })
      .parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertInventoryMember(context.supabase, context.userId, data.organizationId);
    const { data: result, error } = await context.supabase.rpc("create_inventory_location", {
      _organization_id: data.organizationId,
      _name: data.name,
      _description: data.description,
      _parent_id: data.parentId,
      _location_type: data.locationType,
      _request_key: data.requestKey,
    });
    if (error) throw new Error(error.message);
    return result as unknown as { locationId: string; path: string; replayed: boolean };
  });

export const updateLocationFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({ organizationId: uuid, locationId: uuid, name, description, locationType })
      .parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertInventoryMember(context.supabase, context.userId, data.organizationId);
    const { error } = await context.supabase.rpc("update_inventory_location_details", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
      _name: data.name,
      _description: data.description,
      _location_type: data.locationType,
    });
    if (error) throw new Error(error.message);
    return { ok: true };
  });

export const moveLocationFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z.object({ organizationId: uuid, locationId: uuid, parentId: uuid.nullable() }).parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertInventoryMember(context.supabase, context.userId, data.organizationId);
    const { error } = await context.supabase.rpc("set_inventory_location_parent", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
      _parent_id: data.parentId,
    });
    if (error) throw new Error(error.message);
    return { ok: true };
  });

// Removes a location; its stock, if any, moves to the destination in the same transaction.
export const removeLocationFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        locationId: uuid,
        destinationId: uuid.nullable(),
        requestKey,
      })
      .parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertInventoryMember(context.supabase, context.userId, data.organizationId);
    const { error } = await context.supabase.rpc("archive_inventory_location", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
      _destination_id: data.destinationId,
      _request_key: data.requestKey,
    });
    if (error) throw new Error(error.message);
    return { ok: true };
  });

export const bringBackLocationFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z.object({ organizationId: uuid, locationId: uuid }).parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertInventoryMember(context.supabase, context.userId, data.organizationId);
    const { error } = await context.supabase.rpc("set_inventory_location_active", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
      _active: true,
    });
    if (error) throw new Error(error.message);
    return { ok: true };
  });

export const addLocationItemsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        locationId: uuid,
        inventoryItemIds: z.array(uuid).min(1).max(100),
      })
      .parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertInventoryMember(context.supabase, context.userId, data.organizationId);
    const { data: result, error } = await context.supabase.rpc("assign_inventory_location_items", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
      _inventory_item_ids: data.inventoryItemIds,
    });
    if (error) throw new Error(error.message);
    return result as unknown as { assigned: string[]; alreadyAssigned: string[] };
  });

export const removeLocationItemFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        locationId: uuid,
        inventoryItemId: uuid,
        // Admins only (the database refuses Staff): also turn off its keep at least / fill up to.
        disableRule: z.boolean().default(false),
      })
      .parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertInventoryMember(context.supabase, context.userId, data.organizationId);
    const { error } = await context.supabase.rpc("unassign_inventory_location_item", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
      _inventory_item_id: data.inventoryItemId,
      _disable_rule: data.disableRule,
    });
    if (error) throw new Error(error.message);
    return { ok: true };
  });

export const putAwayStockFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        inventoryItemId: uuid,
        toLocationId: uuid,
        quantity,
        requestKey,
      })
      .parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertInventoryMember(context.supabase, context.userId, data.organizationId);
    const { data: result, error } = await context.supabase.rpc("put_away_inventory_stock", {
      _organization_id: data.organizationId,
      _inventory_item_id: data.inventoryItemId,
      _to_inventory_location_id: data.toLocationId,
      _quantity: Number(data.quantity),
      _request_key: data.requestKey,
    });
    if (error) throw new Error(error.message);
    return result as unknown as {
      transferId: string;
      unassignedQuantity: string;
      locationQuantity: string;
      unit: string;
      locationPath: string;
      replayed: boolean;
    };
  });

export const requestItemFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        locationId: uuid.nullable(),
        requestedName: z.string().trim().min(1).max(200),
        details: z.string().trim().max(500).default(""),
        requestKey,
      })
      .parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertInventoryMember(context.supabase, context.userId, data.organizationId);
    const { data: result, error } = await context.supabase.rpc("request_inventory_item", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
      _requested_name: data.requestedName,
      _details: data.details || null,
      _request_key: data.requestKey,
    });
    if (error) throw new Error(error.message);
    return result as unknown as {
      requestId: string;
      duplicate: boolean;
      requestedAt?: string;
      requestedByMe?: boolean;
    };
  });

// Admins: the item request queue and genuinely additional stock (G1-D9 C6).

export const listItemRequestsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        status: z.enum(["open", "added", "declined", "all"]).default("open"),
        limit: z.number().int().min(1).max(50).default(50),
      })
      .parse(value),
  )
  .handler(async ({ data, context }): Promise<ItemRequestRow[]> => {
    await assertInventoryAdmin(context.supabase, context.userId, data.organizationId);
    const { data: rows, error } = await context.supabase.rpc("list_inventory_item_requests", {
      _organization_id: data.organizationId,
      _status: data.status,
      _limit: data.limit,
    });
    if (error) throw new Error(error.message);
    const names = await memberNames(context.supabase, data.organizationId);
    const nameOf = (id: string | null) => (id ? (names.get(id) ?? "A former member") : null);
    return (
      (rows ?? []) as unknown as Array<
        ItemRequestRow & { requestedBy: string | null; resolvedBy: string | null }
      >
    ).map(({ requestedBy, resolvedBy, ...row }) => ({
      ...row,
      requestedByName: nameOf(requestedBy),
      resolvedByName: nameOf(resolvedBy),
    }));
  });

export const resolveItemRequestFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        requestId: uuid,
        outcome: z.enum(["added", "declined"]),
        inventoryItemId: uuid.nullable().default(null),
        addToLocation: z.boolean().default(false),
        note: z.string().trim().max(500).default(""),
        requestKey,
      })
      .refine((input) => input.outcome === "declined" || input.inventoryItemId !== null, {
        message: "Choose an item in your inventory",
      })
      .refine((input) => input.outcome === "added" || input.note !== "", {
        message: "Say why, so the person who asked knows",
      })
      .parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertInventoryAdmin(context.supabase, context.userId, data.organizationId);
    const { error } = await context.supabase.rpc("resolve_inventory_item_request", {
      _organization_id: data.organizationId,
      _request_id: data.requestId,
      _outcome: data.outcome,
      _inventory_item_id: data.inventoryItemId,
      _add_to_location: data.addToLocation,
      _note: data.note || null,
      _request_key: data.requestKey,
    });
    if (error) throw new Error(error.message);
    return { ok: true };
  });

export const approveAdditionalStockFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        countLineIds: z.array(uuid).min(1).max(200),
        reason: z.string().trim().min(10).max(500),
        exceptional: z.boolean().default(false),
        requestKey,
        expectedVersions: z.record(uuid, z.number().int().positive()).optional(),
      })
      .parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertInventoryAdmin(context.supabase, context.userId, data.organizationId);
    const { error } = await context.supabase.rpc("approve_inventory_count_lines_as_additional", {
      _organization_id: data.organizationId,
      _count_line_ids: data.countLineIds,
      _reason: data.reason,
      _exceptional: data.exceptional,
      _request_key: data.requestKey,
      _expected_versions: data.expectedVersions,
    });
    if (error) throw new Error(error.message);
    return { ok: true };
  });

// The extra stock is stock counted short at another place: both sides in one decision.
export const settleCountLinesFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        gainLineIds: z.array(uuid).min(1).max(100),
        lossLineIds: z.array(uuid).min(1).max(100),
        reason: z.string().trim().max(500).default(""),
        exceptional: z.boolean().default(false),
        requestKey,
        expectedVersions: z.record(uuid, z.number().int().positive()),
      })
      .parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertInventoryAdmin(context.supabase, context.userId, data.organizationId);
    const { error } = await context.supabase.rpc("reconcile_inventory_count_lines", {
      _organization_id: data.organizationId,
      _gain_line_ids: data.gainLineIds,
      _loss_line_ids: data.lossLineIds,
      _reason: data.reason,
      _exceptional: data.exceptional,
      _request_key: data.requestKey,
      _expected_versions: data.expectedVersions,
    });
    if (error) throw new Error(error.message);
    return { ok: true };
  });

export const listCountRelocationsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({ organizationId: uuid, limit: z.number().int().min(1).max(50).default(50) })
      .parse(value),
  )
  .handler(async ({ data, context }): Promise<CountRelocation[]> => {
    await assertInventoryAdmin(context.supabase, context.userId, data.organizationId);
    const { data: rows, error } = await context.supabase.rpc("list_inventory_count_relocations", {
      _organization_id: data.organizationId,
      _limit: data.limit,
    });
    if (error) throw new Error(error.message);
    const names = await memberNames(context.supabase, data.organizationId);
    return ((rows ?? []) as unknown as Array<CountRelocation & { reconciledBy: string }>).map(
      ({ reconciledBy, ...row }) => ({
        ...row,
        reconciledByName: names.get(reconciledBy) ?? null,
      }),
    );
  });

export const listAdditionalStockApprovalsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({ organizationId: uuid, limit: z.number().int().min(1).max(50).default(50) })
      .parse(value),
  )
  .handler(async ({ data, context }): Promise<AdditionalStockApproval[]> => {
    await assertInventoryAdmin(context.supabase, context.userId, data.organizationId);
    const { data: rows, error } = await context.supabase.rpc(
      "list_inventory_additional_stock_approvals",
      { _organization_id: data.organizationId, _limit: data.limit },
    );
    if (error) throw new Error(error.message);
    const names = await memberNames(context.supabase, data.organizationId);
    return ((rows ?? []) as unknown as Array<AdditionalStockApproval & { decidedBy: string }>).map(
      ({ decidedBy, ...row }) => ({
        ...row,
        decidedByName: names.get(decidedBy) ?? "A former member",
      }),
    );
  });
