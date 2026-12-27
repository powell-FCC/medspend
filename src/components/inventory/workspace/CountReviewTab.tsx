import { useMemo, useRef, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Link } from "@tanstack/react-router";
import { useServerFn } from "@tanstack/react-start";
import { AlertCircle, CheckCircle2, ShieldAlert } from "lucide-react";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { Textarea } from "@/components/ui/textarea";
import {
  additionalStockPlan,
  allInDoubt,
  allInDoubtText,
  doubtHereText,
  earlierShortText,
  approvalBlock,
  approvalPlan,
  COUNT_REVIEW_RULE_VERSION,
  countReviewRuleLabel,
  decisionLabel,
  EXCEPTIONAL_REASON_MIN,
  exceptionalReasonError,
  expectedVersions,
  countElsewhereFirst,
  isGain,
  mayBeUnassignedStock,
  needsSource,
  newReviewRequestKey,
  openLosses,
  placeList,
  recountPlaces,
  rejectWarning,
  REVIEW_REASON_MAX,
  reviewErrorKind,
  unassignedInDoubt,
  unassignedInDoubtText,
  type CountReviewQueueRow,
} from "@/inventory/count-review";
import { formatCountDateTime } from "@/inventory/count-history";
import type { AdditionalStockApproval, CountRelocation } from "@/inventory/item-requests";
import { formatQuantity } from "@/inventory/locations";
import { cabinetsQueryKey, quantityWithUnit } from "@/inventory/staff-locations";
import { workspaceQueryKey } from "@/inventory/workspace";
import {
  approveAdditionalStockFn,
  listAdditionalStockApprovalsFn,
  listCountRelocationsFn,
  settleCountLinesFn,
} from "@/lib/inventory-locations.functions";
import {
  decideCountLinesFn,
  getCountReviewSummaryFn,
  listCountReviewHistoryFn,
  listCountReviewQueueFn,
} from "@/lib/inventory-review.functions";
import { GainSourceDialog } from "./GainSourceDialog";
import { useLocationPaths } from "./useLocationPaths";

type Pending =
  | { kind: "reject"; rows: CountReviewQueueRow[] }
  | { kind: "exceptional"; rows: CountReviewQueueRow[] }
  | { kind: "additional"; rows: CountReviewQueueRow[]; exceptional: boolean };

const signed = (value: string) => (value.startsWith("-") ? `−${value.slice(1)}` : `+${value}`);

// Phase 7G.4 Review (owners and admins). Large count differences wait here: approving applies
// the counted difference to the stock as it is now (never below zero); requesting a recount
// changes nothing. Your own counts need another administrator, except that the only
// administrator may approve their own count as a flagged exception with a reason.
export function CountReviewTab({ organizationId }: { organizationId: string }) {
  const queryClient = useQueryClient();
  const getSummary = useServerFn(getCountReviewSummaryFn);
  const listQueue = useServerFn(listCountReviewQueueFn);
  const listHistory = useServerFn(listCountReviewHistoryFn);
  const decide = useServerFn(decideCountLinesFn);
  const approveAdditional = useServerFn(approveAdditionalStockFn);
  const listAdditional = useServerFn(listAdditionalStockApprovalsFn);
  const settle = useServerFn(settleCountLinesFn);
  const listRelocations = useServerFn(listCountRelocationsFn);
  const { pathOf } = useLocationPaths(organizationId);
  const baseKey = [...workspaceQueryKey(organizationId), "count-review"];
  const summary = useQuery({
    queryKey: [...baseKey, "summary"],
    queryFn: () => getSummary({ data: { organizationId } }),
  });
  const queue = useQuery({
    queryKey: [...baseKey, "queue"],
    queryFn: () => listQueue({ data: { organizationId, limit: 200 } }),
  });
  const [exceptionalOnly, setExceptionalOnly] = useState(false);
  const history = useQuery({
    queryKey: [...baseKey, "history", exceptionalOnly],
    queryFn: () => listHistory({ data: { organizationId, exceptionalOnly, limit: 50 } }),
  });
  const additional = useQuery({
    queryKey: [...baseKey, "additional"],
    queryFn: () => listAdditional({ data: { organizationId, limit: 50 } }),
  });
  const relocations = useQuery({
    queryKey: [...baseKey, "relocations"],
    queryFn: () => listRelocations({ data: { organizationId, limit: 50 } }),
  });
  const [selected, setSelected] = useState<Set<string>>(new Set());
  // The gain whose source is being decided.
  const [sourceId, setSourceId] = useState<string | null>(null);
  const [pending, setPending] = useState<Pending | null>(null);
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState<{ tone: "error" | "ok"; text: string } | null>(null);
  // One key per decision attempt: a retried click of the same decision replays.
  const requestKey = useRef<string | null>(null);

  const rows = useMemo(() => queue.data?.rows ?? [], [queue.data]);
  // Shown by path; two cabinets may both have a "Shelf 1".
  const shown = rows.map((row) => ({
    ...row,
    locationName: pathOf(row.inventoryLocationId, row.locationName),
  }));
  const chosen = useMemo(
    () => rows.filter((row) => selected.has(row.countLineId)),
    [rows, selected],
  );
  // The database refuses a whole batch for one blocked line, so blocked lines are left out.
  const ready = chosen.filter((row) => approvalBlock(row) === null);
  // Several gains with one explanation, such as the first count of a new cabinet.
  const allNew = chosen.filter((row) => {
    const plan = additionalStockPlan(row);
    return needsSource(row) && !mayBeUnassignedStock(row) && plan.allowed && !plan.exceptional;
  });

  const run = async (
    decision: "approve" | "reject" | "additional" | "settle",
    target: CountReviewQueueRow[],
    options: {
      reason?: string;
      exceptional?: boolean;
      lossIds?: string[];
      versions?: Record<string, number>;
    } = {},
  ) => {
    if (busy) return;
    setBusy(true);
    setMessage(null);
    requestKey.current ??= newReviewRequestKey();
    try {
      const shared = {
        organizationId,
        countLineIds: target.map((row) => row.countLineId),
        reason: options.reason ?? "",
        exceptional: options.exceptional ?? false,
        requestKey: requestKey.current,
      };
      if (decision === "settle")
        await settle({
          data: {
            organizationId,
            gainLineIds: shared.countLineIds,
            lossLineIds: options.lossIds ?? [],
            reason: shared.reason,
            exceptional: shared.exceptional,
            requestKey: shared.requestKey,
            expectedVersions: options.versions ?? {},
          },
        });
      else if (decision === "additional")
        await approveAdditional({
          data: { ...shared, expectedVersions: expectedVersions(target) },
        });
      else
        await decide({
          data: {
            ...shared,
            decision,
            expectedVersions: decision === "approve" ? expectedVersions(target) : undefined,
          },
        });
      requestKey.current = null;
      setPending(null);
      setSourceId(null);
      setReason("");
      setSelected(new Set());
      setMessage({
        tone: "ok",
        text:
          decision === "settle"
            ? "Settled both places. The moved stock is counted once."
            : decision !== "reject"
              ? `Approved ${target.length} count${target.length === 1 ? "" : "s"}. Stock was updated.`
              : `Asked for a recount of ${target.length} item${target.length === 1 ? "" : "s"}. Stock was not changed.`,
      });
      await queryClient.invalidateQueries({ queryKey: workspaceQueryKey(organizationId) });
      void queryClient.invalidateQueries({ queryKey: cabinetsQueryKey(organizationId) });
    } catch (cause) {
      const text = cause instanceof Error ? cause.message : "Could not save the decision.";
      requestKey.current = null;
      setMessage({ tone: "error", text });
      if (reviewErrorKind(text) !== "other") await queue.refetch();
    } finally {
      setBusy(false);
    }
  };

  const approveRows = (target: CountReviewQueueRow[]) => {
    const plan = approvalPlan(target);
    if (plan.kind === "blocked") return setMessage({ tone: "error", text: plan.reason });
    if (plan.kind === "exceptional") {
      setReason("");
      return setPending({ kind: "exceptional", rows: target });
    }
    void run("approve", target);
  };

  const toggle = (id: string, on: boolean) =>
    setSelected((current) => {
      const next = new Set(current);
      if (on) next.add(id);
      else next.delete(id);
      return next;
    });

  if (queue.error)
    return (
      <Alert variant="destructive">
        <AlertCircle />
        <AlertTitle>Couldn't load counts awaiting review</AlertTitle>
        <AlertDescription>
          {queue.error instanceof Error ? queue.error.message : "Try again."}
        </AlertDescription>
      </Alert>
    );

  const reasonError = pending && pending.kind !== "reject" ? exceptionalReasonError(reason) : null;

  return (
    <div className="space-y-6" data-testid="count-review">
      <section className="space-y-2">
        <h2 className="text-lg font-semibold">Counts awaiting review</h2>
        <p className="max-w-3xl text-sm text-muted-foreground">
          Large differences from a count wait here before they change stock. Approve applies the
          counted difference to the stock as it is now; Request recount leaves stock unchanged and
          tells the counter to count again. If some of the item is still in Unassigned, put it away
          and count again first: it may be the same stock. If stock moved after a count found extra,
          only a recount can settle it. If another place has the item too, you say whether it is the
          same stock or new. Your own counts need another administrator. Rule set:{" "}
          {COUNT_REVIEW_RULE_VERSION}.
        </p>
        {summary.data && (
          <p className="text-sm" data-testid="review-summary">
            <span className="font-semibold tabular-nums">{summary.data.pending}</span> waiting
            {summary.data.pending > 0 && (
              <>
                {" "}
                at <span className="tabular-nums">{summary.data.pendingLocations}</span> location
                {summary.data.pendingLocations === 1 ? "" : "s"}
              </>
            )}
            {summary.data.ownPending > 0 && <> · {summary.data.ownPending} counted by you</>}
          </p>
        )}
      </section>

      {message && (
        <Alert variant={message.tone === "error" ? "destructive" : "default"} role="status">
          {message.tone === "error" ? <AlertCircle /> : <CheckCircle2 />}
          <AlertDescription>{message.text}</AlertDescription>
        </Alert>
      )}

      {chosen.length > 0 && (
        <div
          className="sticky top-2 z-10 flex flex-wrap items-center gap-2 rounded-xl border bg-card p-3 shadow-sm"
          data-testid="review-bulk-bar"
        >
          <span className="text-sm font-medium">{chosen.length} selected</span>
          <Button
            size="sm"
            disabled={busy || ready.length === 0}
            onClick={() => approveRows(ready)}
          >
            {ready.length === chosen.length
              ? "Approve selected"
              : `Approve ${ready.length} of ${chosen.length}`}
          </Button>
          <Button
            size="sm"
            variant="outline"
            disabled={busy}
            onClick={() => {
              setReason("");
              setPending({ kind: "reject", rows: chosen });
            }}
          >
            Request recount
          </Button>
          <Button size="sm" variant="ghost" onClick={() => setSelected(new Set())}>
            Clear
          </Button>
          {allNew.length > 1 && (
            <Button
              size="sm"
              variant="outline"
              disabled={busy}
              onClick={() => {
                setReason("");
                setPending({ kind: "additional", rows: allNew, exceptional: false });
              }}
            >
              Approve {allNew.length} as new stock…
            </Button>
          )}
          {ready.length < chosen.length && (
            <p className="basis-full text-sm text-muted-foreground">
              {chosen.length - ready.length} selected cannot be approved here. Each says why, and
              stays in the list.
            </p>
          )}
        </div>
      )}

      {queue.isLoading ? (
        <p className="text-sm text-muted-foreground">Loading counts awaiting review…</p>
      ) : rows.length === 0 ? (
        <div
          className="flex items-center gap-2 rounded-xl border bg-card px-4 py-3 text-sm"
          data-testid="review-empty"
        >
          <CheckCircle2 className="h-4 w-4 text-primary" />
          Nothing is waiting for review.
        </div>
      ) : (
        <ul className="grid gap-3 lg:grid-cols-2" aria-label="Counts awaiting review">
          {shown.map((row) => (
            <QueueCard
              key={row.countLineId}
              row={row}
              onApproveAdditional={() => {
                const plan = additionalStockPlan(row);
                if (!plan.allowed) return;
                setReason("");
                setPending({ kind: "additional", rows: [row], exceptional: plan.exceptional });
              }}
              onSource={() => {
                setMessage(null);
                setSourceId(row.countLineId);
              }}
              selected={selected.has(row.countLineId)}
              busy={busy}
              onSelect={(on) => toggle(row.countLineId, on)}
              onApprove={() => approveRows([row])}
              onReject={() => {
                setReason("");
                setPending({ kind: "reject", rows: [row] });
              }}
            />
          ))}
        </ul>
      )}

      <section className="space-y-3" aria-labelledby="review-history">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <h2 id="review-history" className="text-lg font-semibold">
            Review history
          </h2>
          <div className="flex items-center gap-2">
            <Switch
              id="exceptional-only"
              checked={exceptionalOnly}
              onCheckedChange={setExceptionalOnly}
            />
            <Label htmlFor="exceptional-only">Exceptional approvals only</Label>
          </div>
        </div>
        {history.data?.length ? (
          <ul className="divide-y rounded-xl border bg-card" data-testid="review-history-list">
            {history.data.map((row) => (
              <li key={row.decisionId} className="space-y-1 px-4 py-3 text-sm">
                <div className="flex flex-wrap items-center gap-2">
                  <span className="font-medium">{row.itemName}</span>
                  <span className="text-muted-foreground">
                    at {pathOf(row.inventoryLocationId, row.locationName)}
                  </span>
                  <Badge variant={row.decision === "approved" ? "default" : "outline"}>
                    {decisionLabel[row.decision]}
                  </Badge>
                  {row.exceptional && (
                    <Badge variant="destructive" data-testid="exceptional-badge">
                      Exceptional self-approval
                    </Badge>
                  )}
                </div>
                <p className="tabular-nums text-muted-foreground">
                  Recorded {row.systemQuantity} → counted {row.countedQuantity} {row.unit} (
                  {signed(row.difference)}) · counted by {row.countedByName} ·{" "}
                  {row.decision === "superseded" ? "replaced" : `decided by ${row.decidedByName}`}{" "}
                  {formatCountDateTime(row.decidedAt)}
                  {row.decision === "approved" &&
                    ` · stock ${row.balanceBefore} → ${row.balanceAfter}`}
                </p>
                {row.reason && <p className="break-words">“{row.reason}”</p>}
              </li>
            ))}
          </ul>
        ) : (
          <p className="text-sm text-muted-foreground">
            {history.isLoading ? "Loading…" : "No review decisions yet."}
          </p>
        )}
      </section>

      <AdditionalStockApprovals rows={additional.data} />
      <CountRelocations rows={relocations.data} />

      <GainSourceDialog
        row={shown.find((row) => row.countLineId === sourceId) ?? null}
        rows={shown}
        busy={busy}
        error={message?.tone === "error" ? message.text : null}
        onClose={() => setSourceId(null)}
        onSettle={(row, lossIds, options) => void run("settle", [row], { ...options, lossIds })}
        onNewStock={(row, text, exceptional) =>
          void run("additional", [row], { reason: text, exceptional })
        }
        onRecount={(row) => {
          setSourceId(null);
          setReason("");
          setPending({ kind: "reject", rows: [row] });
        }}
      />

      <Dialog
        open={pending !== null}
        onOpenChange={(open) => {
          if (!open && !busy) setPending(null);
        }}
      >
        <DialogContent>
          {pending?.kind === "additional" && (
            <>
              <DialogHeader>
                <DialogTitle>
                  {mayBeUnassignedStock(pending.rows[0])
                    ? "Approve as additional stock?"
                    : `Approve ${pending.rows.length} as new stock?`}
                </DialogTitle>
                {!mayBeUnassignedStock(pending.rows[0]) ? (
                  <DialogDescription>
                    Only when none of it is the stock on record at the other place. The totals go
                    up. Your reason is kept with each.
                  </DialogDescription>
                ) : (
                  <DialogDescription>
                    Only when the {signed(pending.rows[0].difference)} {pending.rows[0].unit} of{" "}
                    {pending.rows[0].itemName} at {pending.rows[0].locationName} are not the ones
                    still in Unassigned. Unassigned stays as it is, so both are counted.
                    {pending.exceptional &&
                      " This is your own count and you are the only administrator, so it is also recorded as an exception."}
                  </DialogDescription>
                )}
              </DialogHeader>
              {!mayBeUnassignedStock(pending.rows[0]) && (
                <ul className="max-h-40 list-disc space-y-1 overflow-y-auto pl-5 text-sm">
                  {pending.rows.map((row) => (
                    <li key={row.countLineId} className="break-words">
                      {row.itemName} {signed(row.difference)} at {row.locationName}; also at{" "}
                      {(row.gainCheck?.recordedElsewhere ?? [])
                        .map((place) => `${place.path} (${place.quantity})`)
                        .join(", ")}
                      . {doubtHereText(row)} {earlierShortText(row)}
                    </li>
                  ))}
                </ul>
              )}
              <Label htmlFor="additional-reason">
                How do you know it is not the same stock? (at least {EXCEPTIONAL_REASON_MIN}{" "}
                characters)
              </Label>
              <Textarea
                id="additional-reason"
                value={reason}
                maxLength={REVIEW_REASON_MAX}
                onChange={(event) => setReason(event.target.value)}
                aria-invalid={reason.length > 0 && reasonError ? true : undefined}
              />
              {reason.length > 0 && reasonError && (
                <p className="text-sm text-destructive">{reasonError}</p>
              )}
              <DialogFooter>
                <Button variant="outline" disabled={busy} onClick={() => setPending(null)}>
                  Cancel
                </Button>
                <Button
                  variant="destructive"
                  disabled={busy || reasonError !== null}
                  onClick={() =>
                    void run("additional", pending.rows, {
                      reason: reason.trim(),
                      exceptional: pending.exceptional,
                    })
                  }
                >
                  {mayBeUnassignedStock(pending.rows[0])
                    ? "Approve as additional stock"
                    : "Approve as new stock"}
                </Button>
              </DialogFooter>
            </>
          )}
          {pending?.kind === "reject" && (
            <>
              <DialogHeader>
                <DialogTitle>Request a recount?</DialogTitle>
                <DialogDescription>
                  Stock stays as it is for {pending.rows.length} item
                  {pending.rows.length === 1 ? "" : "s"}. The counter sees “Recount requested” and
                  your note.
                </DialogDescription>
              </DialogHeader>
              {pending.rows.map((row) => {
                const warning = rejectWarning(row, shown);
                return warning ? (
                  <p
                    key={row.countLineId}
                    className="break-words rounded-lg border border-amber-300 bg-amber-50 px-3 py-2 text-sm text-amber-950"
                    data-testid="reject-warning"
                  >
                    {warning}
                  </p>
                ) : null;
              })}
              <Label htmlFor="review-reason">Note for the counter (optional)</Label>
              <Textarea
                id="review-reason"
                value={reason}
                maxLength={REVIEW_REASON_MAX}
                onChange={(event) => setReason(event.target.value)}
                placeholder="For example: check the back of the shelf too"
              />
              <DialogFooter>
                <Button variant="outline" disabled={busy} onClick={() => setPending(null)}>
                  Cancel
                </Button>
                <Button
                  disabled={busy}
                  onClick={() => void run("reject", pending.rows, { reason })}
                >
                  Request recount
                </Button>
              </DialogFooter>
            </>
          )}
          {pending?.kind === "exceptional" && (
            <>
              <DialogHeader>
                <DialogTitle className="flex items-center gap-2">
                  <ShieldAlert className="h-5 w-5 text-destructive" />
                  Approve your own count?
                </DialogTitle>
                <DialogDescription>
                  You are this organization's only administrator, so no one else can review your
                  count. This approval is recorded as an exception, with your reason, for audit.
                </DialogDescription>
              </DialogHeader>
              <Label htmlFor="exceptional-reason">
                Why is this count right? (at least {EXCEPTIONAL_REASON_MIN} characters)
              </Label>
              <Textarea
                id="exceptional-reason"
                value={reason}
                maxLength={REVIEW_REASON_MAX}
                onChange={(event) => setReason(event.target.value)}
                aria-invalid={reason.length > 0 && reasonError ? true : undefined}
              />
              {reason.length > 0 && reasonError && (
                <p className="text-sm text-destructive">{reasonError}</p>
              )}
              <DialogFooter>
                <Button variant="outline" disabled={busy} onClick={() => setPending(null)}>
                  Cancel
                </Button>
                <Button
                  variant="destructive"
                  disabled={busy || reasonError !== null}
                  onClick={() =>
                    void run("approve", pending.rows, { reason: reason.trim(), exceptional: true })
                  }
                >
                  Approve as exception
                </Button>
              </DialogFooter>
            </>
          )}
        </DialogContent>
      </Dialog>
    </div>
  );
}

// Why a gain is not simply approved: it may be stock the system already has somewhere else.
export function GainNotice({ row }: { row: CountReviewQueueRow }) {
  const places = recountPlaces(row);
  const short = openLosses(row);
  // Where the next count helps, when that is not here.
  const countNext =
    places === null && !mayBeUnassignedStock(row)
      ? (short[0] ?? row.gainCheck?.recordedElsewhere[0])
      : undefined;
  // Said only when an approval is possible: what it settles, and what was counted elsewhere before.
  const notes =
    places === null && short.length === 0
      ? [doubtHereText(row), earlierShortText(row)].filter(Boolean).join(" ")
      : "";
  if (places === null && !mayBeUnassignedStock(row) && !needsSource(row) && !notes) return null;
  return (
    <div
      className="break-words rounded-lg border border-amber-300 bg-amber-50 px-3 py-2 text-sm text-amber-950"
      data-testid="gain-notice"
    >
      {places !== null
        ? countElsewhereFirst(row)
          ? `This item moved after an earlier count here, so approving could count the same stock twice. Count ${places} first, then approve this.`
          : `This item moved or its stock changed after it was counted here, so approving could count the same stock twice. Recount ${places}.`
        : unassignedInDoubt(row)
          ? unassignedInDoubtText(row)
          : !mayBeUnassignedStock(row)
            ? allInDoubt(row)
              ? allInDoubtText(row)
              : short.length > 0
                ? short.some((place) => place.state === "waiting")
                  ? `${placeList(short)} is short of this item, so it may be the same stock. Settle both together.`
                  : short.every((place) => place.state === "review")
                    ? `${placeList(short)} was counted short of this item, and a newer count there is waiting. Decide that count first.`
                    : short.every((place) => place.state === "moved")
                      ? `${placeList(short)} has stock of this item from a place that was counted short. Count ${placeList(short)} first.`
                      : `${placeList(short)} was counted short of this item and that is not settled. Count ${placeList(short)} again first.`
                : needsSource(row)
                  ? `Also on record at ${placeList(row.gainCheck?.recordedElsewhere ?? [])}. Say whether this is the same stock or new.`
                  : ""
            : `${quantityWithUnit(formatQuantity(Number(row.gainCheck?.unassignedQuantity)), row.unit)} still in Unassigned. Check that this is not the same stock. If it is, put it away and count again.${short.length > 0 ? ` ${placeList(short)} was also counted short, and that is not settled.` : ""}`}{" "}
      {notes && `${notes} `}
      <Link
        to="/inventory/l/$locationId"
        params={{ locationId: countNext?.locationId ?? row.inventoryLocationId }}
        className="font-medium underline"
      >
        {countNext ? `Open ${countNext.path}` : "Open this location"}
      </Link>
    </div>
  );
}

export function CountRelocations({ rows }: { rows: CountRelocation[] | undefined }) {
  if (!rows?.length) return null;
  return (
    <section className="space-y-3" aria-labelledby="count-relocations">
      <h2 id="count-relocations" className="text-lg font-semibold">
        Settled as moved stock
      </h2>
      <ul className="divide-y rounded-xl border bg-card">
        {rows.map((row) => (
          <li key={row.relocationId} className="space-y-1 px-4 py-3 text-sm">
            <p className="break-words">
              <span className="font-medium">{row.itemName}</span>{" "}
              <span className="text-muted-foreground">
                {row.quantity} {row.unit} from {row.fromPath} to {row.toPath}
              </span>
            </p>
            <p className="text-muted-foreground">
              {row.reconciledByName} · {formatCountDateTime(row.reconciledAt)}
            </p>
            {row.reason && <p className="break-words">“{row.reason}”</p>}
          </li>
        ))}
      </ul>
    </section>
  );
}

export function AdditionalStockApprovals({
  rows,
}: {
  rows: AdditionalStockApproval[] | undefined;
}) {
  if (!rows?.length) return null;
  return (
    <section className="space-y-3" aria-labelledby="additional-stock">
      <h2 id="additional-stock" className="text-lg font-semibold">
        Approved as additional stock
      </h2>
      <ul className="divide-y rounded-xl border bg-card">
        {rows.map((row) => (
          <li key={row.countLineId} className="space-y-1 px-4 py-3 text-sm">
            <div className="flex flex-wrap items-center gap-2">
              <span className="break-words font-medium">{row.itemName}</span>
              <span className="break-words text-muted-foreground">at {row.locationPath}</span>
              {row.exceptionalSelfApproval && (
                <Badge variant="destructive">Exceptional self-approval</Badge>
              )}
            </div>
            <p className="tabular-nums text-muted-foreground">
              {signed(row.appliedDelta)} {row.unit}
              {Number(row.unassignedQuantity) > 0 &&
                ` while ${row.unassignedQuantity} were in Unassigned`}
              {(row.recordedElsewhere?.length ?? 0) > 0 &&
                ` while on record at ${row.recordedElsewhere!.map((place) => `${place.path} (${place.quantity}${place.shortCount ? `, counted at ${place.shortCount.counted} before` : ""})`).join(", ")}`}{" "}
              · {row.decidedByName} · {formatCountDateTime(row.decidedAt)}
            </p>
            <p className="break-words">“{row.reason}”</p>
          </li>
        ))}
      </ul>
    </section>
  );
}

export function QueueCard({
  row,
  onApproveAdditional,
  onSource,
  selected,
  busy,
  onSelect,
  onApprove,
  onReject,
}: {
  row: CountReviewQueueRow;
  onApproveAdditional?: () => void;
  onSource?: () => void;
  selected: boolean;
  busy: boolean;
  onSelect: (on: boolean) => void;
  onApprove: () => void;
  onReject: () => void;
}) {
  const ownBlocked = row.isOwnSubmission && !row.exceptionEligible;
  const loss = row.difference.startsWith("-");
  // Stock that moved, or may still be in Unassigned: counting again is the safe default.
  const recountFirst =
    !countElsewhereFirst(row) && (recountPlaces(row) !== null || mayBeUnassignedStock(row));
  // Approving is not one click when the item is on record elsewhere: the source comes first.
  const askSource = !ownBlocked && isGain(row) && needsSource(row) && !mayBeUnassignedStock(row);
  return (
    <li
      className="space-y-3 rounded-xl border bg-card p-4"
      data-review-line={row.countLineId}
      data-testid="review-row"
    >
      <div className="flex items-start gap-3">
        <Checkbox
          checked={selected}
          onCheckedChange={(value) => onSelect(value === true)}
          aria-label={`Select ${row.itemName} at ${row.locationName}`}
          className="mt-1"
        />
        <div className="min-w-0 flex-1">
          <div className="flex flex-wrap items-center gap-2">
            <span className="break-words font-semibold">{row.itemName}</span>
            {row.itemArchivedNow && <Badge variant="outline">Archived now</Badge>}
            {row.isOwnSubmission && <Badge variant="secondary">Your count</Badge>}
          </div>
          <p className="text-sm text-muted-foreground">
            {row.locationName} · {row.sku ? `${row.sku} · ` : ""}counted by {row.countedByName} ·{" "}
            {formatCountDateTime(row.submittedAt)}
          </p>
        </div>
      </div>
      <dl className="grid grid-cols-3 gap-2 text-sm">
        <div>
          <dt className="text-xs text-muted-foreground">System at count</dt>
          <dd className="font-medium tabular-nums">{row.systemQuantity}</dd>
        </div>
        <div>
          <dt className="text-xs text-muted-foreground">Counted</dt>
          <dd className="font-medium tabular-nums">{row.countedQuantity}</dd>
        </div>
        <div>
          <dt className="text-xs text-muted-foreground">Difference</dt>
          <dd
            className={`font-semibold tabular-nums ${loss ? "text-destructive" : "text-primary"}`}
          >
            {signed(row.difference)} {row.unit}
          </dd>
        </div>
        <div className="col-span-3">
          <dt className="text-xs text-muted-foreground">If approved now</dt>
          <dd className="tabular-nums">
            {recountPlaces(row) !== null
              ? `Cannot be approved: ${countElsewhereFirst(row) ? "count the other place first" : "recount needed"}`
              : `Stock here ${row.currentQuantity} → ${row.projectedQuantity}`}
            {row.wouldGoBelowZero && (
              <span className="ml-2 font-medium text-destructive">
                Would go below zero: request a recount
              </span>
            )}
          </dd>
        </div>
      </dl>
      <GainNotice row={row} />
      <ul className="flex flex-wrap gap-1.5" aria-label="Why this needs review">
        {row.ruleCodes.map((code) => (
          <li key={code}>
            <Badge variant="outline" title={code}>
              {countReviewRuleLabel(code)}
            </Badge>
          </li>
        ))}
      </ul>
      {row.counterNote && (
        <p className="break-words rounded-lg bg-muted px-3 py-2 text-sm">
          Counter's note: “{row.counterNote}”
        </p>
      )}
      {row.recentMovements.length > 0 && (
        <details className="text-sm">
          <summary className="cursor-pointer text-muted-foreground">Recent movements here</summary>
          <ul className="mt-1 space-y-0.5 tabular-nums">
            {row.recentMovements.map((movement, index) => (
              <li key={`${movement.at}-${index}`}>
                {formatCountDateTime(movement.at)} ·{" "}
                {movement.kind === "adjustment"
                  ? (movement.reason ?? "Adjustment")
                  : movement.kind === "transfer_in"
                    ? "Moved in"
                    : "Moved out"}{" "}
                {signed(movement.quantity)}
              </li>
            ))}
          </ul>
        </details>
      )}
      <div className="flex flex-wrap gap-2">
        {ownBlocked ? (
          <p className="text-sm text-muted-foreground">
            Another administrator must approve your own count.
          </p>
        ) : askSource ? (
          <Button size="sm" disabled={busy} onClick={onSource}>
            Where did it come from?
          </Button>
        ) : (
          <Button
            size="sm"
            variant={recountFirst ? "outline" : "default"}
            disabled={busy || approvalBlock(row) !== null}
            onClick={onApprove}
          >
            {row.isOwnSubmission ? "Approve as only administrator" : "Approve"}
          </Button>
        )}
        <Button
          size="sm"
          variant={recountFirst ? "default" : "outline"}
          disabled={busy}
          onClick={onReject}
        >
          Request recount
        </Button>
        {onApproveAdditional && mayBeUnassignedStock(row) && additionalStockPlan(row).allowed && (
          <Button size="sm" variant="ghost" disabled={busy} onClick={onApproveAdditional}>
            Approve as additional stock…
          </Button>
        )}
      </div>
    </li>
  );
}
