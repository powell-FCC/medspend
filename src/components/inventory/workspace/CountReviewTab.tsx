import { useMemo, useRef, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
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
  approvalPlan,
  COUNT_REVIEW_RULE_VERSION,
  countReviewRuleLabel,
  decisionLabel,
  EXCEPTIONAL_REASON_MIN,
  exceptionalReasonError,
  expectedVersions,
  newReviewRequestKey,
  REVIEW_REASON_MAX,
  reviewErrorKind,
  type CountReviewQueueRow,
} from "@/inventory/count-review";
import { formatCountDateTime } from "@/inventory/count-history";
import { workspaceQueryKey } from "@/inventory/workspace";
import {
  decideCountLinesFn,
  getCountReviewSummaryFn,
  listCountReviewHistoryFn,
  listCountReviewQueueFn,
} from "@/lib/inventory-review.functions";

type Pending =
  | { kind: "reject"; rows: CountReviewQueueRow[] }
  | { kind: "exceptional"; rows: CountReviewQueueRow[] };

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
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [pending, setPending] = useState<Pending | null>(null);
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState<{ tone: "error" | "ok"; text: string } | null>(null);
  // One key per decision attempt: a retried click of the same decision replays.
  const requestKey = useRef<string | null>(null);

  const rows = useMemo(() => queue.data?.rows ?? [], [queue.data]);
  const chosen = useMemo(
    () => rows.filter((row) => selected.has(row.countLineId)),
    [rows, selected],
  );

  const run = async (
    decision: "approve" | "reject",
    target: CountReviewQueueRow[],
    options: { reason?: string; exceptional?: boolean } = {},
  ) => {
    if (busy) return;
    setBusy(true);
    setMessage(null);
    requestKey.current ??= newReviewRequestKey();
    try {
      await decide({
        data: {
          organizationId,
          countLineIds: target.map((row) => row.countLineId),
          decision,
          reason: options.reason ?? "",
          exceptional: options.exceptional ?? false,
          requestKey: requestKey.current,
          expectedVersions: decision === "approve" ? expectedVersions(target) : undefined,
        },
      });
      requestKey.current = null;
      setPending(null);
      setReason("");
      setSelected(new Set());
      setMessage({
        tone: "ok",
        text:
          decision === "approve"
            ? `Approved ${target.length} count${target.length === 1 ? "" : "s"}. Stock was updated.`
            : `Asked for a recount of ${target.length} item${target.length === 1 ? "" : "s"}. Stock was not changed.`,
      });
      await queryClient.invalidateQueries({ queryKey: workspaceQueryKey(organizationId) });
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

  const reasonError = pending?.kind === "exceptional" ? exceptionalReasonError(reason) : null;

  return (
    <div className="space-y-6" data-testid="count-review">
      <section className="space-y-2">
        <h2 className="text-lg font-semibold">Counts awaiting review</h2>
        <p className="max-w-3xl text-sm text-muted-foreground">
          Large differences from a count wait here before they change stock. Approve applies the
          counted difference to the stock as it is now; Request recount leaves stock unchanged and
          tells the counter to count again. Your own counts need another administrator. Rule set:{" "}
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
          <Button size="sm" disabled={busy} onClick={() => approveRows(chosen)}>
            Approve selected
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
          {rows.map((row) => (
            <QueueCard
              key={row.countLineId}
              row={row}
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
                  <span className="text-muted-foreground">at {row.locationName}</span>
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

      <Dialog
        open={pending !== null}
        onOpenChange={(open) => {
          if (!open && !busy) setPending(null);
        }}
      >
        <DialogContent>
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

export function QueueCard({
  row,
  selected,
  busy,
  onSelect,
  onApprove,
  onReject,
}: {
  row: CountReviewQueueRow;
  selected: boolean;
  busy: boolean;
  onSelect: (on: boolean) => void;
  onApprove: () => void;
  onReject: () => void;
}) {
  const ownBlocked = row.isOwnSubmission && !row.exceptionEligible;
  const loss = row.difference.startsWith("-");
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
            Stock here {row.currentQuantity} → {row.projectedQuantity}
            {row.wouldGoBelowZero && (
              <span className="ml-2 font-medium text-destructive">
                Would go below zero: request a recount
              </span>
            )}
          </dd>
        </div>
      </dl>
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
        ) : (
          <Button size="sm" disabled={busy || row.wouldGoBelowZero} onClick={onApprove}>
            {row.isOwnSubmission ? "Approve as only administrator" : "Approve"}
          </Button>
        )}
        <Button size="sm" variant="outline" disabled={busy} onClick={onReject}>
          Request recount
        </Button>
      </div>
    </li>
  );
}
