import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";
import { assertInventoryAdmin } from "@/inventory/owner-access";
import {
  isGain,
  REVIEW_REASON_MAX,
  type CountDecisionResult,
  type CountReviewHistoryRow,
  type CountReviewQueue,
  type CountReviewSummary,
  type GainCheck,
} from "@/inventory/count-review";

// Phase 7G.4 count review (owners and admins). Every call is checked here and again inside
// its SECURITY DEFINER database function, which also enforces self-approval, the
// single-administrator exception, staleness and "never below zero".

const uuid = z.string().uuid();
const cursor = z.object({ at: z.string().datetime({ offset: true }), id: uuid }).optional();

export const getCountReviewSummaryFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => z.object({ organizationId: uuid }).parse(value))
  .handler(async ({ data, context }): Promise<CountReviewSummary> => {
    await assertInventoryAdmin(context.supabase, context.userId, data.organizationId);
    const { data: summary, error } = await context.supabase.rpc(
      "get_inventory_count_review_summary",
      { _organization_id: data.organizationId },
    );
    if (error) throw new Error(error.message);
    return summary as unknown as CountReviewSummary;
  });

export const listCountReviewQueueFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        locationId: uuid.optional(),
        limit: z.number().int().min(1).max(200).default(100),
        after: cursor,
      })
      .parse(value),
  )
  .handler(async ({ data, context }): Promise<CountReviewQueue> => {
    await assertInventoryAdmin(context.supabase, context.userId, data.organizationId);
    const { data: queue, error } = await context.supabase.rpc("list_inventory_count_review_queue", {
      _organization_id: data.organizationId,
      _inventory_location_id: data.locationId,
      _limit: data.limit,
      _after_submitted_at: data.after?.at,
      _after_count_line_id: data.after?.id,
    });
    if (error) throw new Error(error.message);
    const result = queue as unknown as CountReviewQueue;
    const gains = result.rows.filter(isGain).map((row) => row.countLineId);
    if (gains.length === 0) return result;
    const { data: checks, error: checksError } = await context.supabase.rpc(
      "list_inventory_count_gain_checks",
      { _organization_id: data.organizationId, _count_line_ids: gains },
    );
    if (checksError) throw new Error(checksError.message);
    const byLine = new Map(
      ((checks ?? []) as unknown as GainCheck[]).map((check) => [check.countLineId, check]),
    );
    return {
      ...result,
      rows: result.rows.map((row) => ({ ...row, gainCheck: byLine.get(row.countLineId) })),
    };
  });

export const listCountReviewHistoryFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        exceptionalOnly: z.boolean().default(false),
        limit: z.number().int().min(1).max(200).default(50),
        after: cursor,
      })
      .parse(value),
  )
  .handler(async ({ data, context }): Promise<CountReviewHistoryRow[]> => {
    await assertInventoryAdmin(context.supabase, context.userId, data.organizationId);
    const { data: rows, error } = await context.supabase.rpc(
      "list_inventory_count_review_history",
      {
        _organization_id: data.organizationId,
        _exceptional_only: data.exceptionalOnly,
        _limit: data.limit,
        _after_decided_at: data.after?.at,
        _after_decision_id: data.after?.id,
      },
    );
    if (error) throw new Error(error.message);
    return (rows ?? []) as unknown as CountReviewHistoryRow[];
  });

// Approve applies each line's observed difference to the stock as it is now; reject asks for
// a recount and changes nothing. All or nothing over the chosen lines; one request key per
// decision makes a retried click replay instead of deciding twice.
export const decideCountLinesFn = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) =>
    z
      .object({
        organizationId: uuid,
        countLineIds: z.array(uuid).min(1).max(200),
        decision: z.enum(["approve", "reject"]),
        reason: z.string().trim().max(REVIEW_REASON_MAX).default(""),
        exceptional: z.boolean().default(false),
        requestKey: z.string().trim().min(1).max(200),
        expectedVersions: z.record(uuid, z.number().int().positive()).optional(),
      })
      .parse(value),
  )
  .handler(async ({ data, context }): Promise<CountDecisionResult> => {
    await assertInventoryAdmin(context.supabase, context.userId, data.organizationId);
    const { data: result, error } = await context.supabase.rpc("decide_inventory_count_lines", {
      _organization_id: data.organizationId,
      _count_line_ids: data.countLineIds,
      _decision: data.decision,
      _reason: data.reason,
      _exceptional: data.exceptional,
      _request_key: data.requestKey,
      _expected_versions: data.expectedVersions,
    });
    if (error) throw new Error(error.message);
    return result as unknown as CountDecisionResult;
  });
