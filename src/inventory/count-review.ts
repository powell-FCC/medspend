// Phase 7G.4 count review: what the review queue shows and how a decision is described.
// count-review-v2 (v1 plus rules U and M, Phase 7G.1) holds a count line for an administrator when any rule fires; these labels
// explain each rule in plain words. The database is the only place the rule is decided.
import type { CountReviewRuleCode } from "@/inventory/count";

export const COUNT_REVIEW_RULE_VERSION = "count-review-v2";

export const COUNT_REVIEW_RULES: Record<CountReviewRuleCode, string> = {
  L1: "Loss of 3 or more",
  L2: "Loss of 2 or more and at least 25% of the recorded quantity",
  Z: "Counted to zero from 2 or more",
  G: "Gain of 3 or more",
  O: "Stock found where the system had none",
  CL: "Losses of 3 or more here in 30 days",
  CG: "Gains of 3 or more here in 30 days",
  U: "Some of this item was in Unassigned when it was counted",
  M: "May be stock recorded at another place",
};

export function countReviewRuleLabel(code: string): string {
  return COUNT_REVIEW_RULES[code as CountReviewRuleCode] ?? code;
}

// What a counter sees instead (Staff wording, spec §17.2). Never a rule code.
const STAFF_COUNT_REASONS: Record<CountReviewRuleCode, string> = {
  L1: "3 or more missing",
  L2: "many fewer than expected",
  Z: "none left",
  G: "3 or more extra",
  O: "none was expected here",
  CL: "this keeps running short here",
  CG: "extra keeps turning up here",
  U: "some of this item has not been put away yet",
  M: "it may be the same stock as somewhere else",
};
export const staffCountReason = (code: string) =>
  STAFF_COUNT_REASONS[code as CountReviewRuleCode] ?? "a large difference";

export interface CountReviewMovement {
  kind: "adjustment" | "transfer_in" | "transfer_out";
  reason: string | null;
  quantity: string;
  at: string;
}

export interface CountReviewQueueRow {
  countLineId: string;
  countSessionId: string;
  inventoryItemId: string;
  itemName: string;
  sku: string | null;
  unit: string;
  itemArchivedNow: boolean;
  inventoryLocationId: string;
  locationName: string;
  locationLabelSnapshot: string;
  systemQuantity: string;
  countedQuantity: string;
  difference: string;
  ruleVersion: string;
  ruleCodes: CountReviewRuleCode[];
  priorLoss: string;
  priorGain: string;
  counterNote: string | null;
  countedBy: string;
  countedByName: string;
  counterRole: string;
  submittedAt: string;
  isOwnSubmission: boolean;
  exceptionEligible: boolean;
  currentQuantity: string;
  currentVersion: number;
  projectedQuantity: string;
  wouldGoBelowZero: boolean;
  recentMovements: CountReviewMovement[];
  // Gains only (Phase 7G.1): what the database would say to an approval right now.
  gainCheck?: GainCheck;
}

export interface GainCheck {
  countLineId: string;
  unassignedQuantity: string;
  // Where to count again when the gain is out of date; null while it can still be approved.
  recountPlaces: string | null;
  // False when this count is current and only other places must be counted first.
  recountHere: boolean;
  // Places where a count found less of this item and that is not settled yet.
  openLosses: Array<{
    locationId: string;
    path: string;
    state: "waiting" | "recount" | "moved" | "review";
    countLineId: string | null;
    missing: string | null;
  }>;
  // Counted short as well, with a newer count waiting. It does not stop this gain, because this
  // place is in doubt itself and the two would block each other.
  alsoInDoubt?: Array<{ locationId: string; path: string }>;
  // Missing stock this gain can be matched to: still waiting, or applied in the last 30 days.
  matchableLosses: MatchableLoss[];
  recordedElsewhere: RecordedElsewhere[];
}

export interface MatchableLoss {
  countLineId: string;
  locationId: string;
  path: string;
  missing: string;
  applied: boolean;
  countedAt: string;
}

export interface RecordedElsewhere {
  locationId: string;
  path: string;
  quantity: string;
  recentlyMissing: string;
}

export interface CountReviewQueue {
  rows: CountReviewQueueRow[];
  otherAdministratorCount: number;
}

export interface CountReviewSummary {
  pending: number;
  pendingLocations: number;
  ownPending: number;
  otherAdministratorCount: number;
}

export interface CountReviewHistoryRow {
  decisionId: string;
  decision: "approved" | "rejected" | "superseded";
  decidedAt: string;
  decidedBy: string;
  decidedByName: string;
  reason: string | null;
  exceptional: boolean;
  appliedDelta: string | null;
  balanceBefore: string | null;
  balanceAfter: string | null;
  countLineId: string;
  countSessionId: string;
  supersededBySessionId: string | null;
  inventoryItemId: string;
  itemName: string;
  unit: string;
  inventoryLocationId: string;
  locationName: string;
  systemQuantity: string;
  countedQuantity: string;
  difference: string;
  ruleCodes: CountReviewRuleCode[];
  countedBy: string;
  countedByName: string;
  submittedAt: string;
}

export interface CountDecisionResult {
  replayed: boolean;
  decision: "approve" | "reject";
  exceptional: boolean;
  lines: Array<{
    countLineId: string;
    decision: "approved" | "rejected";
    appliedDelta?: string;
    balanceBefore?: string;
    balanceAfter?: string;
  }>;
}

export const EXCEPTIONAL_REASON_MIN = 10;
export const REVIEW_REASON_MAX = 500;

// What an approve or reject of these rows needs before it is sent. Own counts need another
// administrator; the only administrator may approve their own counts one at a time as an
// exceptional, flagged approval with a reason.
export type ApprovalPlan =
  | { kind: "normal" }
  | { kind: "exceptional" }
  | { kind: "blocked"; reason: string };

export function approvalPlan(rows: CountReviewQueueRow[]): ApprovalPlan {
  if (rows.length === 0) return { kind: "blocked", reason: "Choose at least one count." };
  const own = rows.filter((row) => row.isOwnSubmission);
  if (own.length === 0) {
    const negative = rows.find((row) => row.wouldGoBelowZero);
    if (negative)
      return {
        kind: "blocked",
        reason: `Recount needed: approving ${negative.itemName} at ${negative.locationName} would go below zero.`,
      };
    return { kind: "normal" };
  }
  if (own.length !== rows.length)
    return {
      kind: "blocked",
      reason: "Approve your own counts separately from other people's.",
    };
  if (!own.every((row) => row.exceptionEligible))
    return {
      kind: "blocked",
      reason: "Another administrator must approve your own counts.",
    };
  if (rows.some((row) => row.wouldGoBelowZero))
    return { kind: "blocked", reason: "Recount needed: approving would go below zero." };
  return { kind: "exceptional" };
}

// Phase 7G.1 (G1-D9): a gain may be stock the system already has somewhere else. The database
// refuses these approvals; the screen says so first.
export const isGain = (row: Pick<CountReviewQueueRow, "difference">) => Number(row.difference) > 0;

// Stock moved after the count, or after an earlier count it replaced: only counting the named
// places can tell. Nobody can approve it, not even as
// additional stock.
export const recountPlaces = (row: CountReviewQueueRow) => row.gainCheck?.recountPlaces ?? null;

// This count stands, but stock it may include is recorded at another place not counted since.
export const countElsewhereFirst = (row: CountReviewQueueRow) =>
  recountPlaces(row) !== null && row.gainCheck?.recountHere === false;

// Some of the item is still in Unassigned. The default is to put it away and recount; only stock
// that is genuinely extra is approved as additional, with a reason.
export const mayBeUnassignedStock = (row: CountReviewQueueRow) =>
  recountPlaces(row) === null && Number(row.gainCheck?.unassignedQuantity ?? 0) > 0;

// The item was counted short at another place and that is not settled. Nobody can approve the gain
// alone, not even as new stock: match the two, or count the other place again.
export const openLosses = (row: CountReviewQueueRow) => row.gainCheck?.openLosses ?? [];

// Not a refusal, but the administrator has to know before calling a gain new stock.
export const inDoubtNote = (row: CountReviewQueueRow): string | null => {
  const places = row.gainCheck?.alsoInDoubt ?? [];
  if (places.length === 0) return null;
  const many = places.length > 1;
  return `${placeList(places)} ${many ? "were" : "was"} also counted short, and ${many ? "newer counts there are" : "a newer count there is"} waiting. It may be the same stock.`;
};

// The system has this item on record elsewhere, so an administrator has to say whether the gain is
// that stock or new stock.
export const needsSource = (row: CountReviewQueueRow) =>
  recountPlaces(row) === null &&
  (openLosses(row).length > 0 || (row.gainCheck?.recordedElsewhere.length ?? 0) > 0);

export const placeList = (places: Array<{ path: string }>) =>
  [...new Set(places.map((place) => place.path))].join(" and ");

// Why this line cannot simply be approved, or null.
export function approvalBlock(row: CountReviewQueueRow): string | null {
  if (row.isOwnSubmission && !row.exceptionEligible)
    return "Another administrator must approve your own count.";
  if (countElsewhereFirst(row))
    return "Stock moved after an earlier count. Count the other place first.";
  if (recountPlaces(row) !== null) return "Stock moved after this count. Recount it.";
  if (mayBeUnassignedStock(row)) return "Some of this item is still in Unassigned.";
  const open = openLosses(row);
  if (open.length > 0 && open.every((place) => place.state === "review"))
    return `Decide the newer count at ${placeList(open)} first.`;
  if (open.length > 0 && open.every((place) => place.state === "moved"))
    return `Count ${placeList(open)} first. Its stock came from a place that was counted short.`;
  if (open.length > 0) return `${placeList(open)} is short of this item. Settle that first.`;
  if (needsSource(row)) return "Say where the extra stock came from first.";
  if (row.wouldGoBelowZero) return "Approving it would go below zero. Recount it.";
  return null;
}

// Someone else must approve additional stock, except for the only administrator (flagged as an
// exception).
export type AdditionalStockPlan = { allowed: true; exceptional: boolean } | { allowed: false };
export function additionalStockPlan(row: CountReviewQueueRow): AdditionalStockPlan {
  if (recountPlaces(row) !== null || openLosses(row).length > 0) return { allowed: false };
  if (!mayBeUnassignedStock(row) && !needsSource(row)) return { allowed: false };
  if (!row.isOwnSubmission) return { allowed: true, exceptional: false };
  return row.exceptionEligible ? { allowed: true, exceptional: true } : { allowed: false };
}

// Matching the gain to missing stock elsewhere: which losses are chosen, and whether the reviewer
// may settle them. The database decides again.
export type SettlePlan =
  | { kind: "ready"; exceptional: boolean; versions: Record<string, number> }
  | { kind: "blocked"; reason: string };

export function settlePlan(
  row: CountReviewQueueRow,
  lossIds: ReadonlySet<string>,
  rows: CountReviewQueueRow[],
): SettlePlan {
  const chosen = (row.gainCheck?.matchableLosses ?? []).filter((loss) =>
    lossIds.has(loss.countLineId),
  );
  if (chosen.length === 0) return { kind: "blocked", reason: "Choose where it is missing." };
  const missing = chosen.reduce((sum, loss) => sum + Number(loss.missing), 0);
  // Quantities have at most six decimals; compare in whole millionths.
  if (Math.round(Number(row.difference) * 1e6) > Math.round(missing * 1e6))
    return {
      kind: "blocked",
      reason: `${row.difference.replace("+", "")} extra is more than the ${formatNumber(missing)} missing there.`,
    };
  const waiting: CountReviewQueueRow[] = [];
  for (const loss of chosen.filter((item) => !item.applied)) {
    const line = rows.find((candidate) => candidate.countLineId === loss.countLineId);
    if (!line)
      return {
        kind: "blocked",
        reason: "The missing stock is not among the counts shown. Review some others first.",
      };
    waiting.push(line);
  }
  const lines = [row, ...waiting];
  const own = lines.filter((line) => line.isOwnSubmission);
  if (own.length > 0 && !own.every((line) => line.exceptionEligible))
    return {
      kind: "blocked",
      reason: "You counted one of these, so another admin must settle it.",
    };
  if (own.length > 0 && own.length < lines.length)
    return row.isOwnSubmission
      ? {
          kind: "blocked",
          reason: "Approve the missing stock first, then settle your own count against it.",
        }
      : {
          kind: "blocked",
          reason: "Approve your own count of the missing stock first, then settle this.",
        };
  return { kind: "ready", exceptional: own.length > 0, versions: expectedVersions(lines) };
}

const formatNumber = (value: number) => String(Math.round(value * 1e6) / 1e6);

// Rejecting one side of what may be the same stock leaves a wrong total until someone counts again.
export function rejectWarning(
  row: CountReviewQueueRow,
  rows: CountReviewQueueRow[],
): string | null {
  if (isGain(row)) {
    const gone = (row.gainCheck?.matchableLosses ?? []).filter((loss) => loss.applied);
    return gone.length > 0
      ? `${placeList(gone)} was already lowered. If this is that stock, it stays off the books until it is counted here again.`
      : null;
  }
  const waiting = rows.filter(
    (other) => other.inventoryItemId === row.inventoryItemId && isGain(other),
  );
  return waiting.length > 0
    ? `The extra ${row.itemName} at ${waiting.map((other) => other.locationName).join(" and ")} cannot be approved until ${row.locationName} is counted again.`
    : null;
}

export function exceptionalReasonError(reason: string): string | null {
  const text = reason.trim();
  if (text.length < EXCEPTIONAL_REASON_MIN)
    return `Explain why in at least ${EXCEPTIONAL_REASON_MIN} characters.`;
  if (text.length > REVIEW_REASON_MAX) return `Use at most ${REVIEW_REASON_MAX} characters.`;
  return null;
}

// Versions the approver saw, so an approval refuses if stock moved since the queue loaded.
export function expectedVersions(rows: CountReviewQueueRow[]): Record<string, number> {
  return Object.fromEntries(rows.map((row) => [row.countLineId, row.currentVersion]));
}

export type ReviewErrorKind =
  | "already_decided"
  | "stock_changed"
  | "recount_needed"
  | "forbidden"
  | "other";

export function reviewErrorKind(message: string): ReviewErrorKind {
  if (message.includes("no longer awaiting review") || message.includes("not awaiting review"))
    return "already_decided";
  if (message.includes("changed since you opened the review")) return "stock_changed";
  if (
    message.includes("Recount needed") ||
    message.includes("still in Unassigned") ||
    message.includes("counted short at") ||
    message.includes("also recorded at") ||
    message.includes("no longer be matched") ||
    message.includes("count the same stock twice")
  )
    return "recount_needed";
  if (message.includes("Forbidden")) return "forbidden";
  return "other";
}

export function newReviewRequestKey(): string {
  return typeof crypto !== "undefined" && "randomUUID" in crypto
    ? `review-${crypto.randomUUID()}`
    : `review-${Date.now()}-${Math.random().toString(36).slice(2)}`;
}

export const myReviewStateLabel: Record<string, string> = {
  pending: "Waiting for an admin to check",
  approved: "Accepted",
  rejected: "Count again",
  superseded: "Replaced by a later count",
};

export const decisionLabel: Record<CountReviewHistoryRow["decision"], string> = {
  approved: "Approved",
  rejected: "Recount requested",
  superseded: "Replaced by a later count",
};
