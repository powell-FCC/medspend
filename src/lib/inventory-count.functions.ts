import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";
import { assertInventoryOwner as assertOwner } from "@/inventory/owner-access";
import { replaceLocationLabels } from "@/inventory/workspace-reads";
import {
  MAX_COUNT_NOTE,
  type CountPage,
  type CountPreview,
  type CountSummary,
  type LabelResolution,
  type MyCountReview,
} from "@/inventory/count";

// Phase 7A.2 physical counts. Every call goes through a SECURITY DEFINER function that
// checks membership itself and returns staff-safe fields only; nothing here reads inventory
// tables directly. Owners additionally issue and revoke QR labels.

const uuid = z.string().uuid();
const token = z.string().regex(/^[A-Za-z0-9_-]{43}$/);

// Quantities travel as decimal strings: the database parses them exactly.
const countLine = z.object({
  inventoryItemId: uuid,
  observedVersion: z.number().int().positive(),
  countedQuantity: z
    .string()
    .trim()
    .regex(/^\d{1,10}(\.\d{1,6})?$/),
});

// A label token resolves for active members of its organization only. Anyone else (and any
// malformed token) gets the same bare 'unavailable'.
export const resolveCountLabelFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => z.object({ token: z.string().max(200) }).parse(value))
  .handler(async ({ data, context }): Promise<LabelResolution> => {
    if (!token.safeParse(data.token).success) return { status: "unavailable" };
    const { data: result, error } = await context.supabase.rpc("resolve_inventory_count_label", {
      _token: data.token,
    });
    if (error) throw new Error(error.message);
    return result as unknown as LabelResolution;
  });

export const listCountableLocationsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => z.object({ organizationId: uuid }).parse(value))
  .handler(async ({ data, context }) => {
    const { data: rows, error } = await context.supabase.rpc("list_countable_inventory_locations", {
      _organization_id: data.organizationId,
    });
    if (error) throw new Error(error.message);
    return (rows ?? []).map((row) => ({
      id: row.inventory_location_id,
      name: row.name,
      lastCountedAt: row.last_counted_at,
    }));
  });

export const getCountLocationFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z.object({ organizationId: uuid, locationId: uuid }).parse(value),
  )
  .handler(async ({ data, context }): Promise<CountPage> => {
    const { data: page, error } = await context.supabase.rpc("get_inventory_count_location", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
    });
    if (error) throw new Error(error.message);
    // Quantities arrive as exact decimal text (the function casts them).
    return page as unknown as CountPage;
  });

// Phase 7G.4: the count goes through the 5-argument call, which may hold large differences
// for an administrator's review and keeps optional counter notes ({ itemId: note }).
const countNotes = z
  .record(uuid, z.string().max(MAX_COUNT_NOTE))
  .refine((notes) => Object.keys(notes).length <= 1000);

export const submitCountFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        locationId: uuid,
        lines: z.array(countLine).min(1).max(1000),
        requestKey: z.string().trim().min(1).max(200),
        lineNotes: countNotes.default({}),
      })
      .parse(value),
  )
  .handler(async ({ data, context }): Promise<CountSummary> => {
    const { data: result, error } = await context.supabase.rpc("submit_inventory_count", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
      _lines: data.lines,
      _idempotency_key: data.requestKey,
      _line_notes: data.lineNotes,
    });
    if (error) throw new Error(error.message);
    return result as unknown as CountSummary;
  });

// What count-review-v1 predicts for these quantities now. Read-only; the save decides.
export const previewCountFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        locationId: uuid,
        lines: z.array(countLine).min(1).max(1000),
      })
      .parse(value),
  )
  .handler(async ({ data, context }): Promise<CountPreview> => {
    const { data: result, error } = await context.supabase.rpc("preview_inventory_count", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
      _lines: data.lines,
    });
    if (error) throw new Error(error.message);
    return result as unknown as CountPreview;
  });

// A member's own held counts and what happened to them (staff-safe).
export const listMyCountReviewsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({ organizationId: uuid, limit: z.number().int().min(1).max(100).default(20) })
      .parse(value),
  )
  .handler(async ({ data, context }): Promise<MyCountReview[]> => {
    const { data: rows, error } = await context.supabase.rpc("list_my_inventory_count_reviews", {
      _organization_id: data.organizationId,
      _limit: data.limit,
    });
    if (error) throw new Error(error.message);
    return (rows ?? []) as unknown as MyCountReview[];
  });

// Owners: QR labels.

export const listLocationCountStatusFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => z.object({ organizationId: uuid }).parse(value))
  .handler(async ({ data, context }) => {
    const { data: rows, error } = await context.supabase.rpc(
      "list_inventory_location_count_status",
      { _organization_id: data.organizationId },
    );
    if (error) throw new Error(error.message);
    return (rows ?? []).map((row) => ({
      locationId: row.inventory_location_id,
      activeLabelCount: row.active_label_count,
      lastLabelIssuedAt: row.last_label_issued_at,
      lastCountedAt: row.last_counted_at,
    }));
  });

export const issueLocationLabelFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z.object({ organizationId: uuid, locationId: uuid }).parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertOwner(context.supabase, context.userId, data.organizationId);
    const { data: result, error } = await context.supabase.rpc("issue_inventory_location_label", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
    });
    if (error) throw new Error(error.message);
    return result as unknown as {
      labelId: string;
      token: string;
      issuedAt: string;
      locationId: string;
      locationName: string;
    };
  });

export const revokeLocationLabelsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z.object({ organizationId: uuid, locationId: uuid }).parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertOwner(context.supabase, context.userId, data.organizationId);
    const { data: revoked, error } = await context.supabase.rpc(
      "revoke_inventory_location_labels",
      { _organization_id: data.organizationId, _inventory_location_id: data.locationId },
    );
    if (error) throw new Error(error.message);
    return { revoked: revoked ?? 0 };
  });

// Replace labels: every active label is revoked and exactly one new one issued, in one
// database transaction. If issuing fails, nothing was revoked.
export const replaceLocationLabelsFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z.object({ organizationId: uuid, locationId: uuid }).parse(value),
  )
  .handler(async ({ data, context }) => {
    await assertOwner(context.supabase, context.userId, data.organizationId);
    return replaceLocationLabels(context.supabase, data.organizationId, data.locationId);
  });
