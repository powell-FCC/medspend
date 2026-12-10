import * as Dialog from "@radix-ui/react-dialog";
import { X } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { AdminActionButton } from "@/components/admin/supply-requests/AdminActionButton";
import { AdminMessagePanel } from "@/components/admin/supply-requests/AdminMessagePanel";
import { ReceivingDestinationPicker } from "@/components/admin/supply-requests/ReceivingDestinationPicker";
import { CopyButton } from "@/components/admin/supply-requests/CopyButton";
import { OrderPrepPanel } from "@/components/admin/supply-requests/OrderPrepPanel";
import { defaultsToOrderPrep, orderPrepLine } from "@/supply-requests/order-prep";
import {
  UNASSIGNED_DESTINATION_LABEL,
  actionNeedsDestination,
  initialDestinationId,
  readLastUsedDestination,
  type ReceivingDestination,
} from "@/supply-requests/receiving";
import type { SupplyRequestStatus } from "@/supply-requests/lifecycle";
import { translateAdminRequestStatus, type AdminSupplyRequestViewModel } from "@/supply-requests/admin-dashboard";
import { requestItemIsCustom, requestTimestamp } from "@/supply-requests/admin-request-inbox";
import { RequestLineIntent } from "@/components/staff/RequestLineIntent";
import { formatUSD } from "@/budget/budget";
import { Link } from "@tanstack/react-router";
import {
  RequestItemPriceContext,
  type RenderLink,
} from "@/components/price-intelligence/PriceIntelligenceSections";
import type { RequestPriceContext } from "@/price-intelligence/vendor-intelligence";
import { pricingDescription, type CommitmentReleaseKind, type RequestBudgetImpact } from "@/supply-requests/commitments";
import {
  COMPOUND_ACTION_LABELS,
  adminPrimaryAction,
  collapseCompoundUpdates,
  type AdminWorkflowActionKind,
  type CompoundAction,
  type RequestWorkflowProfile,
} from "@/supply-requests/workflow-profiles";

type Update = {
  id: string;
  statusFrom: SupplyRequestStatus | null;
  statusTo: SupplyRequestStatus | null;
  staffVisibleNote: string | null;
  internalNote?: string | null;
  eventKind?: string | null;
  createdAt: string;
  compoundAction?: CompoundAction | null;
  // Phase 7C: set on the received row of a request that has a receipt (name snapshot).
  receivingDestination?: string | null;
  receivingDestinationKind?: "unassigned" | "storage" | null;
};

export type AdminDrawerAction = AdminWorkflowActionKind | "decline";

// Phase 6B.1: purchase history opens in Budget & Purchasing.
const priceLink: RenderLink = ({ to, search, className, children }) => (
  <Link to={to as never} search={search as never} className={className}>
    {children}
  </Link>
);

const primaryTransition: Partial<Record<SupplyRequestStatus, SupplyRequestStatus>> = {
  submitted: "approved", under_review: "approved", approved: "ordered",
  ordered: "received", received: "completed",
};
// Phase 7C.0: the primary action's label and whether it bundles canonical steps come from the
// organization's workflow profile (adminPrimaryAction); the canonical next status above does not
// change. Detailed is today's set of actions.

export function AdminRequestDetail({ request, updates, loadingUpdates, updatesError, onRetryUpdates,
  budgetImpact, loadingBudgetImpact, budgetImpactError, onRetryBudgetImpact, priceContext,
  busy, error, onClose, onTransition, onReleaseCommitment, workflowProfile = "detailed",
  organizationId, destinations = [], loadingDestinations = false, destinationsError = false, onRetryDestinations = () => {},
}: {
  request: AdminSupplyRequestViewModel;
  updates: Update[];
  loadingUpdates: boolean;
  updatesError: boolean;
  onRetryUpdates: () => void;
  budgetImpact: RequestBudgetImpact | undefined;
  loadingBudgetImpact: boolean;
  budgetImpactError: boolean;
  onRetryBudgetImpact: () => void;
  priceContext?: RequestPriceContext;
  busy: boolean;
  error: string | null;
  onClose: () => void;
  onTransition: (action: AdminDrawerAction, staffMessage: string, internalNote: string, inventoryLocationId?: string) => void;
  onReleaseCommitment: (kind: CommitmentReleaseKind, reason: string) => void;
  workflowProfile?: RequestWorkflowProfile;
  // Phase 7C: the receiving picker's options (loaded only for a request awaiting delivery).
  organizationId?: string;
  destinations?: readonly ReceivingDestination[];
  loadingDestinations?: boolean;
  destinationsError?: boolean;
  onRetryDestinations?: () => void;
}) {
  const priceItem = (id: string) => priceContext?.items.find((context) => context.itemId === id);
  const [staffMessage, setStaffMessage] = useState("");
  const [internalNote, setInternalNote] = useState("");
  const [mode, setMode] = useState<"review" | "decline">("review");
  const [denialError, setDenialError] = useState<string | null>(null);
  const [releaseMode, setReleaseMode] = useState(false);
  const [releaseKind, setReleaseKind] = useState<CommitmentReleaseKind>("settled");
  const [releaseReason, setReleaseReason] = useState("");
  const [releaseError, setReleaseError] = useState<string | null>(null);
  const [destinationId, setDestinationId] = useState("");
  // Admin Order Prep: a compact, read-only ordering view of the same lines. It opens by default
  // only while purchasing is the next step; review and approval are unchanged.
  const [itemsView, setItemsView] = useState<"review" | "order-prep">(
    defaultsToOrderPrep(request.lifecycleStatus, workflowProfile) ? "order-prep" : "review",
  );
  const messageRef = useRef<HTMLTextAreaElement>(null);
  const pending = request.lifecycleStatus === "submitted" || request.lifecycleStatus === "under_review";
  const declining = pending && mode === "decline";
  const nextStatus = primaryTransition[request.lifecycleStatus];
  const action = nextStatus ? adminPrimaryAction(workflowProfile, request.lifecycleStatus) : null;
  // Phase 7C: Mark Received and Receive & Complete record where the delivery was received.
  const needsDestination = actionNeedsDestination(action?.kind) && !declining;
  const destinationOptions = destinations.map((destination) => destination.id).join(",");
  useEffect(() => {
    // Suggest the admin's last-used destination (this browser only) while it is still active.
    if (!needsDestination || !organizationId) return;
    setDestinationId((current) => current && destinations.some((destination) => destination.id === current)
      ? current
      : initialDestinationId(destinations, readLastUsedDestination(organizationId)));
  }, [needsDestination, organizationId, destinationOptions]); // eslint-disable-line react-hooks/exhaustive-deps
  // One user action is one step: the canonical rows a compound action wrote show together.
  const steps = collapseCompoundUpdates(updates.map((update) => ({
    ...update,
    status_to: update.statusTo,
    compound_action: update.compoundAction ?? null,
    created_at: update.createdAt,
    staff_visible_note: update.staffVisibleNote,
    internal_note: update.internalNote ?? null,
    receivingDestination: update.receivingDestination ?? null,
    receivingDestinationKind: update.receivingDestinationKind ?? null,
  })));
  const commitmentActive = budgetImpact?.commitmentStatus === "active";

  useEffect(() => {
    if (declining) messageRef.current?.focus();
  }, [declining]);

  function submit(event: React.FormEvent) {
    event.preventDefault();
    if (busy || !action) return;
    if (needsDestination && !destinationId) {
      setDenialError("Choose where this delivery was received.");
      return;
    }
    if (declining && !staffMessage.trim()) {
      setDenialError("Add a short reason so staff understand the decision.");
      messageRef.current?.focus();
      return;
    }
    setDenialError(null);
    onTransition(declining ? "decline" : action.kind, staffMessage, internalNote, needsDestination ? destinationId : undefined);
  }

  function releaseCommitment() {
    if (busy || !commitmentActive) return;
    if (!releaseReason.trim()) {
      setReleaseError("Explain why this commitment no longer needs to reserve budget.");
      return;
    }
    setReleaseError(null);
    onReleaseCommitment(releaseKind, releaseReason.trim());
  }

  return (
    <Dialog.Root open onOpenChange={(open) => { if (!open && !busy) onClose(); }}>
      <Dialog.Portal>
        <Dialog.Overlay className="fixed inset-0 z-50 bg-[#071d38]/35" />
        <Dialog.Content aria-describedby="request-detail-description" onEscapeKeyDown={(event) => { if (busy) event.preventDefault(); }} onInteractOutside={(event) => { if (busy) event.preventDefault(); }} className="fixed inset-y-0 right-0 z-50 flex w-full max-w-3xl flex-col bg-white shadow-2xl focus:outline-none">
          <header className="flex shrink-0 items-start justify-between gap-3 border-b border-[#dfe5eb] px-5 py-4">
            <div className="min-w-0">
              <p className="text-xs font-semibold text-[#697687]">{request.statusLabel} · {request.itemCount} item{request.itemCount === 1 ? "" : "s"}</p>
              <Dialog.Title className="mt-1 text-xl font-semibold text-[#102a49] [overflow-wrap:anywhere]">{request.itemName}</Dialog.Title>
              <Dialog.Description id="request-detail-description" className="sr-only">Review the requested items and staff context before making a decision.</Dialog.Description>
            </div>
            <Dialog.Close disabled={busy} aria-label="Close request details" className="flex size-11 shrink-0 items-center justify-center rounded-lg text-[#657284] hover:bg-[#f0f3f6] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#f56600] disabled:opacity-50"><X className="size-5" /></Dialog.Close>
          </header>
          <form onSubmit={submit} noValidate className="flex min-h-0 flex-1 flex-col">
            <div className="min-h-0 flex-1 space-y-6 overflow-y-auto p-5 sm:p-6">
              <dl className="grid grid-cols-2 gap-4 text-sm sm:grid-cols-3">
                <Detail label="Requested by" value={request.requesterName} />
                {request.requesterEmail && <Detail label="Email" value={request.requesterEmail} />}
                <Detail label="Submitted" value={requestTimestamp(request.submittedAt)} />
                <Detail label="Team" value={request.team ?? "Not specified"} />
                <Detail label="Location" value={request.location ?? "Not specified"} />
                <Detail label="Request type" value={request.requestTypeLabel} />
              </dl>

              <section aria-labelledby="requested-items-heading">
                <ItemsViewHeader
                  itemCount={request.itemCount}
                  view={itemsView}
                  onChange={setItemsView}
                />
                {itemsView === "order-prep" && (
                  <OrderPrepPanel
                    items={request.items}
                    status={request.lifecycleStatus}
                    workflowProfile={workflowProfile}
                  />
                )}
                <ul aria-label="Requested items" hidden={itemsView !== "review"} className="divide-y divide-[#e6ebf0]">
                  {request.items.map((item) => <li key={item.id} className="flex items-start justify-between gap-4 py-3">
                    <div className="min-w-0">
                      <div className="font-medium text-[#293e55] [overflow-wrap:anywhere]">{item.name}</div>
                      {requestItemIsCustom(item) ? <p className="mt-1 text-xs text-[#697687]">Custom item · no vendor or SKU yet</p> : <>
                        {(item.manufacturer || item.vendorName) && <p className="mt-1 text-xs leading-5 text-[#697687] [overflow-wrap:anywhere]">{[item.manufacturer, item.vendorName].filter((value, index, values) => value && values.indexOf(value) === index).join(" · ")}</p>}
                        <ReviewSku item={item} />{item.packageDisplay && <p className="text-xs leading-5 text-[#697687] [overflow-wrap:anywhere]">{item.packageDisplay}</p>}
                        <RequestLineIntent item={item} />
                      </>}
                        <RequestItemPriceContext item={priceItem(item.id)} renderLink={priceLink} />
                    </div>
                    <div className="shrink-0 text-right text-sm"><span className="text-xs text-[#697687]">Qty </span><span className="font-semibold tabular-nums text-[#293e55]">{item.quantity}</span>{item.unit && <p className="mt-1 text-xs text-[#697687]">{item.unit}</p>}</div>
                  </li>)}
                </ul>
              </section>

              <FinancialContext impact={budgetImpact} loading={loadingBudgetImpact} error={budgetImpactError} onRetry={onRetryBudgetImpact} />

              {releaseMode && commitmentActive && <section aria-labelledby="release-commitment-heading" className="rounded-lg border border-amber-200 bg-amber-50 p-4">
                <h3 id="release-commitment-heading" className="text-sm font-semibold text-amber-950">Release this commitment</h3>
                <p className="mt-1 text-xs leading-5 text-amber-900">Release only after the cost is represented by posted actual spend, or when the purchase will no longer occur. SportSpend does not match invoices to requests automatically.</p>
                <label htmlFor="commitment-release-kind" className="mt-3 block text-xs font-semibold text-amber-950">Reason type</label>
                <select id="commitment-release-kind" value={releaseKind} disabled={busy} onChange={(event) => setReleaseKind(event.target.value as CommitmentReleaseKind)} className="mt-1 min-h-11 w-full rounded-md border border-amber-300 bg-white px-3 text-sm">
                  <option value="settled">Covered by posted actual spend</option>
                  <option value="cancelled">Purchase cancelled</option>
                  <option value="adjustment">Accounting adjustment</option>
                  <option value="other">Other</option>
                </select>
                <label htmlFor="commitment-release-reason" className="mt-3 block text-xs font-semibold text-amber-950">Explanation</label>
                <textarea id="commitment-release-reason" value={releaseReason} maxLength={1000} disabled={busy} onChange={(event) => { setReleaseReason(event.target.value); if (event.target.value.trim()) setReleaseError(null); }} placeholder="Example: Invoice INV-1042 was posted on Sep 14." className="mt-1 min-h-24 w-full rounded-md border border-amber-300 bg-white p-3 text-sm" />
              </section>}

              <section aria-labelledby="staff-note-heading">
                <h3 id="staff-note-heading" className="text-sm font-semibold text-[#102a49]">Staff note</h3>
                <p className="mt-2 whitespace-pre-wrap rounded-lg bg-[#f5f7f9] p-3 text-sm leading-6 text-[#526174] [overflow-wrap:anywhere]">{request.staffNote || "No note provided."}</p>
              </section>

              {needsDestination && <ReceivingDestinationPicker destinations={destinations} value={destinationId}
                onChange={(value) => { setDestinationId(value); setDenialError(null); }}
                loading={loadingDestinations} error={destinationsError} onRetry={onRetryDestinations} disabled={busy}
                requestTeam={request.team} requestLocation={request.location} />}

              {nextStatus && <AdminMessagePanel staffMessage={staffMessage} internalNote={internalNote}
                onStaffMessageChange={(value) => { setStaffMessage(value); if (value.trim()) setDenialError(null); }}
                onInternalNoteChange={setInternalNote} staffMessageRequired={declining} disabled={busy} staffMessageRef={messageRef}
                staffGuidance={declining ? "Explain why this request is being declined." : pending ? "Optional context for your decision." : "Share any useful update."}
                staffPlaceholder={declining ? "We already have these supplies in storage." : pending ? "Optional message about this request" : "When or where to expect these supplies"}
              />}

              <details className="border-t border-[#dfe5eb] pt-3">
                <summary className="min-h-11 cursor-pointer py-2 text-sm font-semibold text-[#526174]">Activity &amp; messages</summary>
                {loadingUpdates ? <p role="status" className="py-3 text-sm text-[#697687]">Loading updates…</p> : updatesError ? <div role="alert" className="py-3 text-sm text-[#a83340]">Could not load activity. <button type="button" onClick={onRetryUpdates} className="min-h-11 underline">Try again</button></div> : (
                  <ol className="space-y-4 border-l border-[#dce2e8] pl-4 text-sm">
                    <li><div className="font-medium text-[#263b53]">Submitted</div><time dateTime={request.submittedAt} className="text-xs text-[#75808e]">{requestTimestamp(request.submittedAt)}</time></li>
                    {steps.map((update) => { const receipt = update.canonicalRows.find((row) => row.receivingDestination); return <li key={update.id}>
                      <div className="font-medium text-[#263b53]">{update.eventKind === "requester_edited" ? "Requester edited request" : update.compound_action && update.canonicalRows.length > 1 ? COMPOUND_ACTION_LABELS[update.compound_action] : receipt ? "Received" : update.statusTo ? translateAdminRequestStatus(update.statusTo).statusLabel : "Update"}{receipt && <span data-testid="receipt-destination"> — {receipt.receivingDestinationKind === "unassigned" ? UNASSIGNED_DESTINATION_LABEL : receipt.receivingDestination}</span>}</div>
                      {update.canonicalRows.length > 1 && <div className="text-xs text-[#75808e]" data-testid="compound-canonical-steps">Recorded as {update.canonicalRows.map((row) => row.status_to ? translateAdminRequestStatus(row.status_to).statusLabel : "Update").join(" → ")}</div>}
                      <time dateTime={update.createdAt} className="text-xs text-[#75808e]">{requestTimestamp(update.createdAt)}</time>
                      {update.staff_visible_note && <div className="mt-2 rounded border border-[#edd8c9] bg-[#fff8f3] p-3"><div className="text-xs font-semibold text-[#8c4b1f]">Staff Communication</div><p className="mt-1 whitespace-pre-wrap text-[#624b3b] [overflow-wrap:anywhere]">{update.staff_visible_note}</p></div>}
                      {update.internal_note && <div className="mt-2 rounded border border-[#dce2e8] bg-[#f7f9fb] p-3"><div className="text-xs font-semibold text-[#586779]">Internal Note · Admins only</div><p className="mt-1 whitespace-pre-wrap text-[#526174] [overflow-wrap:anywhere]">{update.internal_note}</p></div>}
                    </li>; })}
                  </ol>
                )}
              </details>
            </div>
            <footer className="shrink-0 border-t border-[#dfe5eb] bg-white px-5 py-4">
              {(error || denialError || releaseError) && <p role="alert" className="mb-3 rounded-lg bg-[#fff0f1] p-3 text-sm text-[#a83340]">{error ?? denialError ?? releaseError}</p>}
              <div className="flex flex-wrap items-center justify-end gap-2">
                {commitmentActive && !releaseMode && <AdminActionButton variant="secondary" disabled={busy} onClick={() => setReleaseMode(true)}>Release Commitment</AdminActionButton>}
                {commitmentActive && releaseMode && <>
                  <AdminActionButton variant="secondary" disabled={busy} onClick={() => { setReleaseMode(false); setReleaseError(null); }}>Cancel Release</AdminActionButton>
                  <AdminActionButton variant="danger" disabled={busy} onClick={releaseCommitment}>{busy ? "Releasing…" : "Confirm Release"}</AdminActionButton>
                </>}
                {pending && !declining && <AdminActionButton variant="danger" disabled={busy} onClick={() => setMode("decline")}>Decline</AdminActionButton>}
                {declining && <AdminActionButton variant="secondary" disabled={busy} onClick={() => { setMode("review"); setDenialError(null); }}>Cancel</AdminActionButton>}
                {nextStatus && <AdminActionButton type="submit" variant={declining ? "danger" : "primary"} disabled={busy || (needsDestination && !destinationId)}>{busy ? "Saving…" : declining ? "Decline Request" : action?.label}</AdminActionButton>}
                {!nextStatus && <AdminActionButton variant="secondary" onClick={onClose}>Close</AdminActionButton>}
              </div>
            </footer>
          </form>
        </Dialog.Content>
      </Dialog.Portal>
    </Dialog.Root>
  );
}

// The review list's SKU: a verified listing SKU with one-click copy, an inventory label marked
// as unverified, or an explicit "no vendor SKU" so a missing SKU never looks like a valid one.
export function ReviewSku({ item }: { item: AdminSupplyRequestViewModel["items"][number] }) {
  const line = orderPrepLine(item);
  if (!line.sku)
    return (
      <p data-testid="review-no-sku" className="text-xs leading-5 text-[#8c4b1f]">
        No verified vendor SKU{line.archived ? " · Archived inventory item" : ""}
      </p>
    );
  return (
    <div className="flex flex-wrap items-center gap-1 text-xs leading-5 text-[#697687]">
      <span>{line.kind === "listed" ? "SKU" : "Inventory label"}</span>
      <code
        data-testid="review-sku"
        className="select-all break-all font-mono font-semibold text-[#293e55]"
      >
        {line.sku}
      </code>
      <CopyButton
        text={line.sku}
        label={`Copy SKU ${line.sku} for ${line.name}`}
        copiedMessage={`Copied SKU ${line.sku}`}
      />
      {line.kind === "unverified" && (
        <span className="text-[#8c4b1f]">
          (not verified; may have changed after later invoices)
        </span>
      )}
      {line.archived && <span className="text-[#8c4b1f]">· Archived inventory item</span>}
    </div>
  );
}

// Admin Order Prep: switches the item list between the review list and the compact ordering
// view. Presentation only; the decision form and its actions are unaffected.
function ItemsViewHeader({
  itemCount,
  view,
  onChange,
}: {
  itemCount: number;
  view: "review" | "order-prep";
  onChange: (view: "review" | "order-prep") => void;
}) {
  const views = [
    ["review", "Review"],
    ["order-prep", "Order prep"],
  ] as const;
  return (
    <div className="flex flex-wrap items-center justify-between gap-2 border-b border-[#dfe5eb] pb-2">
      <h3 id="requested-items-heading" className="text-sm font-semibold text-[#102a49]">
        Requested items · {itemCount}
      </h3>
      <div
        role="group"
        aria-label="Item view"
        className="inline-flex rounded-lg border border-[#d9e0e7] bg-[#f5f7f9] p-0.5"
      >
        {views.map(([value, label]) => (
          <button
            key={value}
            type="button"
            aria-pressed={view === value}
            data-testid={"items-view-" + value}
            onClick={() => onChange(value)}
            className={
              "min-h-11 rounded-md px-3 text-xs font-semibold focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#f56600] sm:min-h-8 " +
              (view === value
                ? "bg-white text-[#102a49] shadow-sm"
                : "text-[#526174] hover:text-[#102a49]")
            }
          >
            {label}
          </button>
        ))}
      </div>
    </div>
  );
}

function FinancialContext({ impact, loading, error, onRetry }: { impact: RequestBudgetImpact | undefined; loading: boolean; error: boolean; onRetry: () => void }) {
  return <section aria-labelledby="financial-context-heading" className="rounded-lg border border-[#dfe5eb] bg-[#f8fafc] p-4">
    <h3 id="financial-context-heading" className="text-sm font-semibold text-[#102a49]">Budget impact · Admin only</h3>
    {loading && <p role="status" className="mt-3 text-sm text-[#697687]">Loading financial context…</p>}
    {error && <p role="alert" className="mt-3 text-sm text-[#a83340]">Could not load budget impact. <button type="button" onClick={onRetry} className="min-h-11 underline">Try again</button></p>}
    {impact && <>
      <dl className="mt-3 grid grid-cols-2 gap-3 text-sm sm:grid-cols-3">
        <FinancialDetail label={impact.pricingStatus === "partially_priced" ? "Known request subtotal" : "Estimated request cost"} value={impact.pricingStatus === "unpriced" ? "Unavailable" : formatUSD(impact.estimatedAmount)} />
        {impact.budgetId ? <>
          <FinancialDetail label="Budget" value={formatUSD(impact.budgetAmount!)} />
          <FinancialDetail label="Actual spend" value={formatUSD(impact.actualSpend!)} />
          <FinancialDetail label="Remaining after posted spend" value={formatUSD(impact.budgetAmount! - impact.actualSpend!)} />
          <FinancialDetail label="Active commitments (not subtracted)" value={formatUSD(impact.committedSpend!)} />
        </> : <div className="col-span-2 sm:col-span-2"><dt className="text-xs text-[#697687]">Current budget</dt><dd className="mt-1 font-medium text-[#293e55]">No active budget covers today.</dd></div>}
      </dl>
      <p className="mt-3 text-xs leading-5 text-[#697687]">{pricingDescription(impact)}</p>
      {impact.commitmentStatus === "active" && <p className="mt-2 text-xs leading-5 text-[#526174]">This request is actively reserving budget. Receiving or completing it does not release the commitment automatically.</p>}
      {impact.commitmentStatus === "released" && <p className="mt-2 text-xs leading-5 text-[#526174]">Commitment released{impact.commitmentReleaseReason ? `: ${impact.commitmentReleaseReason}` : "."}</p>}
    </>}
  </section>;
}

function FinancialDetail({ label, value }: { label: string; value: string }) {
  return <div><dt className="text-xs text-[#697687]">{label}</dt><dd className="mt-1 font-semibold tabular-nums text-[#293e55]">{value}</dd></div>;
}

function Detail({ label, value }: { label: string; value: string }) {
  return <div className="min-w-0"><dt className="text-xs text-[#697687]">{label}</dt><dd className="mt-1 font-medium text-[#293e55] [overflow-wrap:anywhere]">{value}</dd></div>;
}
