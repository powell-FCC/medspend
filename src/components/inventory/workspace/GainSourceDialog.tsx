import { useState } from "react";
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
import { Textarea } from "@/components/ui/textarea";
import {
  additionalStockPlan,
  allInDoubt,
  allInDoubtText,
  EXCEPTIONAL_REASON_MIN,
  doubtHereText,
  earlierShortText,
  exceptionalReasonError,
  mayBeUnassignedStock,
  openLosses,
  placeList,
  REVIEW_REASON_MAX,
  settlePlan,
  unassignedInDoubt,
  unassignedInDoubtText,
  type CountReviewQueueRow,
} from "@/inventory/count-review";
import { formatCountDateTime } from "@/inventory/count-history";
import { formatQuantity } from "@/inventory/locations";
import { quantityWithUnit } from "@/inventory/staff-locations";

export type GainSource = "elsewhere" | "new" | "unknown";

// Reviewed on a phone as often as at a desk.
const TOUCH = "min-h-11 sm:min-h-9";

const amount = (value: string, unit: string) =>
  quantityWithUnit(formatQuantity(Number(value)), unit);

// Phase 7G.1 (R-3): a count found more of an item that the system also has on record elsewhere.
// Equal numbers prove nothing, so an administrator says where it came from. Not knowing is an
// answer too: the count keeps waiting and stock does not change.
export function GainSourceDialog({
  row,
  rows,
  busy,
  error,
  onClose,
  onSettle,
  onNewStock,
  onRecount,
  initialSource = null,
}: {
  row: CountReviewQueueRow | null;
  rows: CountReviewQueueRow[];
  busy: boolean;
  error?: string | null;
  onClose: () => void;
  onSettle: (
    row: CountReviewQueueRow,
    lossIds: string[],
    options: { reason: string; exceptional: boolean; versions: Record<string, number> },
  ) => void;
  onNewStock: (row: CountReviewQueueRow, reason: string, exceptional: boolean) => void;
  onRecount: (row: CountReviewQueueRow) => void;
  initialSource?: GainSource | null;
}) {
  return (
    <Dialog
      open={row !== null}
      onOpenChange={(open) => {
        if (!open && !busy) onClose();
      }}
    >
      <DialogContent className="max-h-[90dvh] overflow-y-auto">
        {row && (
          <GainSourceForm
            key={row.countLineId}
            {...{ row, rows, busy, error, onClose, onSettle, onNewStock, onRecount, initialSource }}
          />
        )}
      </DialogContent>
    </Dialog>
  );
}

export function GainSourceForm({
  row,
  rows,
  busy,
  error,
  onClose,
  onSettle,
  onNewStock,
  onRecount,
  initialSource = null,
}: Omit<Parameters<typeof GainSourceDialog>[0], "row"> & { row: CountReviewQueueRow }) {
  const losses = row.gainCheck?.matchableLosses ?? [];
  const elsewhere = row.gainCheck?.recordedElsewhere ?? [];
  const open = openLosses(row);
  const [source, setSource] = useState<GainSource | null>(initialSource);
  const [chosen, setChosen] = useState<ReadonlySet<string>>(new Set());
  const [reason, setReason] = useState("");
  const settle = settlePlan(row, chosen, rows);
  const added = additionalStockPlan(row);
  // Every answer leads to the same steps while this stands.
  const checkFirst = unassignedInDoubt(row)
    ? unassignedInDoubtText(row)
    : allInDoubt(row)
      ? allInDoubtText(row)
      : null;
  const notes = [doubtHereText(row), earlierShortText(row)].filter(Boolean).join(" ");
  const newerCount = open.length > 0 && open.every((place) => place.state === "review");
  const inUnassigned = mayBeUnassignedStock(row);
  const exceptional = settle.kind === "ready" && settle.exceptional;
  const reasonError = exceptionalReasonError(reason);
  const toCount = placeList(open.length > 0 ? open : elsewhere);

  const option = (value: GainSource, title: string, hint: string) => (
    <label className="flex cursor-pointer items-start gap-3 rounded-lg border p-3 has-[:checked]:border-primary has-[:checked]:bg-muted/50">
      <input
        type="radio"
        name="gain-source"
        value={value}
        checked={source === value}
        onChange={() => setSource(value)}
        className="mt-1 size-4 shrink-0 accent-primary"
      />
      <span className="min-w-0">
        <span className="block font-medium">{title}</span>
        <span className="block break-words text-sm text-muted-foreground">{hint}</span>
      </span>
    </label>
  );

  return (
    <>
      <DialogHeader>
        <DialogTitle>Where did the extra stock come from?</DialogTitle>
        <DialogDescription>
          {row.itemName} at {row.locationName}: {amount(row.difference, row.unit)} more than on
          record.
        </DialogDescription>
      </DialogHeader>
      <fieldset className="space-y-2">
        <legend className="sr-only">Where the extra stock came from</legend>
        {option("elsewhere", "Another place", "It was moved. It is not counted twice.")}
        {source === "elsewhere" && (
          <div className="space-y-2 pl-2" data-testid="matchable-losses">
            {checkFirst ? (
              <p className="break-words text-sm">{checkFirst}</p>
            ) : inUnassigned ? (
              <p className="text-sm">
                Some of it is still in Unassigned. Put that away and count again first.
              </p>
            ) : losses.length === 0 ? (
              <p className="break-words text-sm">
                {newerCount
                  ? `A newer count at ${toCount} is waiting. Decide that count first.`
                  : open.length > 0
                    ? `The count that found ${toCount} short was sent back or replaced. Count ${toCount} again, then come back to settle both.`
                    : `No other place is short of it yet. Count ${toCount || "the place it came from"}, then come back to settle both.`}
              </p>
            ) : (
              losses.map((loss) => (
                <div
                  key={loss.countLineId}
                  className="flex items-start gap-3 rounded-lg border p-3"
                >
                  <Checkbox
                    id={`loss-${loss.countLineId}`}
                    className="mt-3.5"
                    checked={chosen.has(loss.countLineId)}
                    onCheckedChange={(value) =>
                      setChosen((current) => {
                        const next = new Set(current);
                        if (value === true) next.add(loss.countLineId);
                        else next.delete(loss.countLineId);
                        return next;
                      })
                    }
                  />
                  <Label
                    htmlFor={`loss-${loss.countLineId}`}
                    className="min-w-0 flex-1 py-3 font-normal"
                  >
                    <span className="block break-words font-medium">
                      {loss.path}: {amount(loss.missing, row.unit)} missing
                    </span>
                    <span className="mt-1 block text-muted-foreground">
                      Counted {formatCountDateTime(loss.countedAt)} ·{" "}
                      {loss.applied ? "already lowered" : "waiting for review"}
                    </span>
                  </Label>
                </div>
              ))
            )}
            {chosen.size > 0 && settle.kind === "blocked" && (
              <p className="text-sm text-destructive">{settle.reason}</p>
            )}
          </div>
        )}
        {option(
          "new",
          "New stock",
          "It was not on record anywhere, for example bought locally. The total goes up.",
        )}
        {source === "new" && (
          <div className="space-y-2 pl-2">
            {checkFirst ? (
              <p className="break-words text-sm">{checkFirst}</p>
            ) : newerCount ? (
              <p className="break-words text-sm">
                {toCount} was counted short, and a newer count there is waiting. Decide that count
                first.
              </p>
            ) : open.length > 0 ? (
              <p className="break-words text-sm">
                {placeList(open)} may hold the same stock. Settle that first, or count it again.
              </p>
            ) : !added.allowed ? (
              <p className="text-sm">Another administrator must approve your own count.</p>
            ) : (
              <p className="break-words text-sm" data-testid="recorded-elsewhere">
                Also on record:{" "}
                {elsewhere
                  .map((place) =>
                    Number(place.recentlyMissing) > 0
                      ? `${place.path} (${place.quantity}, recently ${place.recentlyMissing} short)`
                      : `${place.path} (${place.quantity})`,
                  )
                  .join(", ")}
                . Check that it is not the same stock.{notes && ` ${notes}`}
              </p>
            )}
          </div>
        )}
        {option("unknown", "Not sure yet", "Nothing changes. The count keeps waiting.")}
        {source === "unknown" && (
          <p className="break-words pl-2 text-sm">
            {checkFirst ??
              `${toCount ? `Counting ${toCount} will usually tell. ` : ""}You can also ask for this place to be counted again.`}
          </p>
        )}
      </fieldset>
      {((source === "new" && open.length === 0 && added.allowed) ||
        (source === "elsewhere" && settle.kind === "ready")) && (
        <div className="space-y-2">
          <Label htmlFor="gain-source-reason">
            {source === "new"
              ? `How do you know it is new? (at least ${EXCEPTIONAL_REASON_MIN} characters)`
              : exceptional
                ? `This is your own count. Why is it right? (at least ${EXCEPTIONAL_REASON_MIN} characters)`
                : "Note (optional)"}
          </Label>
          <Textarea
            id="gain-source-reason"
            value={reason}
            maxLength={REVIEW_REASON_MAX}
            onChange={(event) => setReason(event.target.value)}
          />
          {(source === "new" || exceptional) && reason.length > 0 && reasonError && (
            <p className="text-sm text-destructive">{reasonError}</p>
          )}
        </div>
      )}
      {error && (
        <p role="alert" className="break-words text-sm text-destructive">
          {error}
        </p>
      )}
      <DialogFooter className="gap-2">
        <Button className={TOUCH} variant="outline" disabled={busy} onClick={onClose}>
          {source === "unknown" ? "Leave it waiting" : "Cancel"}
        </Button>
        {source === "elsewhere" && (
          <Button
            className={TOUCH}
            disabled={
              busy ||
              inUnassigned ||
              settle.kind !== "ready" ||
              (exceptional && reasonError !== null)
            }
            onClick={() =>
              settle.kind === "ready" &&
              onSettle(row, [...chosen], {
                reason: reason.trim(),
                exceptional: settle.exceptional,
                versions: settle.versions,
              })
            }
          >
            Settle both
          </Button>
        )}
        {source === "new" && (
          <Button
            className={TOUCH}
            disabled={busy || !added.allowed || reasonError !== null}
            onClick={() => added.allowed && onNewStock(row, reason.trim(), added.exceptional)}
          >
            Approve as new stock
          </Button>
        )}
        {source === "unknown" && (
          <Button className={TOUCH} disabled={busy} onClick={() => onRecount(row)}>
            Request recount
          </Button>
        )}
      </DialogFooter>
    </>
  );
}
