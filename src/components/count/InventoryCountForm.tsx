import {
  AlertTriangle,
  Archive,
  CheckCircle2,
  Clock,
  Loader2,
  Minus,
  Plus,
  RotateCw,
} from "lucide-react";
import { useMemo, useRef, useState } from "react";
import { countReviewRuleLabel } from "@/inventory/count-review";
import {
  buildCountNotes,
  buildCountSubmission,
  MAX_COUNT_NOTE,
  predictedHolds,
  COUNT_STALE_MESSAGE,
  countErrorKind,
  formatSignedDelta,
  initialCountEntries,
  newCountRequestKey,
  reviewCount,
  stepCountQuantity,
  type CountItem,
  type CountPage,
  type CountPreview,
  type CountReview,
  type CountSubmissionLine,
  type CountSummary,
} from "@/inventory/count";

const dateTime = (iso: string) =>
  new Date(iso).toLocaleString(undefined, {
    month: "short",
    day: "numeric",
    hour: "numeric",
    minute: "2-digit",
  });

export function CountHeader({
  name,
  lastCountedAt,
}: {
  name: string;
  lastCountedAt: string | null;
}) {
  return (
    <header className="pr-16">
      <p className="text-[0.7rem] font-semibold uppercase tracking-[0.18em] text-[#5c6878]">
        Physical inventory count
      </p>
      <h1 className="mt-1 break-words text-[1.6rem] font-semibold tracking-[-0.03em] text-[#071d38]">
        {name}
      </h1>
      <p className="mt-0.5 text-sm text-[#697687]">
        {lastCountedAt ? `Last counted ${dateTime(lastCountedAt)}` : "Not counted yet"}
      </p>
    </header>
  );
}

export function CountItemRow({
  item,
  value,
  error,
  onChange,
}: {
  item: CountItem;
  value: string;
  error?: string;
  onChange: (value: string) => void;
}) {
  const inputId = `count-${item.inventoryItemId}`;
  const errorId = `${inputId}-error`;
  return (
    <li
      className="rounded-2xl border border-[#e1e6ec] bg-white p-3.5"
      data-count-item={item.inventoryItemId}
    >
      <div className="flex min-w-0 items-start justify-between gap-3">
        <div className="min-w-0">
          <label
            htmlFor={inputId}
            className="block break-words font-semibold leading-snug text-[#071d38]"
          >
            {item.name}
          </label>
          <p className="mt-0.5 flex flex-wrap items-center gap-x-2 gap-y-1 text-xs text-[#697687]">
            {item.sku && <span className="font-mono">{item.sku}</span>}
            <span>{item.unit}</span>
            {item.archived && (
              <span className="inline-flex items-center gap-1 rounded-full bg-[#f1f3f5] px-2 py-0.5 font-medium text-[#4d5b6c]">
                <Archive className="size-3" aria-hidden="true" />
                Archived
              </span>
            )}
            <ReviewStateBadge state={item.reviewState} />
          </p>
        </div>
        <p className="shrink-0 text-right text-xs text-[#697687]">
          System
          <span className="block text-base font-semibold tabular-nums text-[#344256]">
            {item.quantity}
          </span>
        </p>
      </div>
      <div className="mt-3 flex items-center gap-2">
        <span className="w-16 shrink-0 text-xs font-medium text-[#4d5b6c]">Physical</span>
        <div className="flex min-w-0 flex-1 items-center rounded-xl border border-[#dce2e8] bg-white focus-within:border-[#d95700] focus-within:ring-2 focus-within:ring-[#d95700]/20">
          <button
            type="button"
            onClick={() => onChange(stepCountQuantity(value, -1))}
            aria-label={`Decrease ${item.name}`}
            className="flex size-11 shrink-0 items-center justify-center rounded-l-xl text-[#344256] active:bg-[#eef1f4]"
          >
            <Minus className="size-4" aria-hidden="true" />
          </button>
          <input
            id={inputId}
            type="text"
            inputMode="decimal"
            autoComplete="off"
            enterKeyHint="next"
            value={value}
            onChange={(event) => onChange(event.target.value)}
            aria-invalid={error ? true : undefined}
            aria-describedby={error ? errorId : undefined}
            className="h-11 w-full min-w-0 bg-transparent text-center text-lg font-semibold tabular-nums text-[#071d38] outline-none"
          />
          <button
            type="button"
            onClick={() => onChange(stepCountQuantity(value, 1))}
            aria-label={`Increase ${item.name}`}
            className="flex size-11 shrink-0 items-center justify-center rounded-r-xl text-[#071d38] active:bg-[#eef1f4]"
          >
            <Plus className="size-4" aria-hidden="true" />
          </button>
        </div>
      </div>
      {error && (
        <p id={errorId} className="mt-1.5 text-sm text-[#a83340]">
          {error}
        </p>
      )}
    </li>
  );
}

// Phase 7G.4: an item whose last count is waiting for an administrator, or was sent back
// for a recount. Staff see the state only, never who decided or why beyond the note.
export function ReviewStateBadge({ state }: { state?: CountItem["reviewState"] }) {
  if (state === "pending")
    return (
      <span
        className="inline-flex items-center gap-1 rounded-full bg-[#fff4e5] px-2 py-0.5 font-medium text-[#8a3b00]"
        data-review-state="pending"
      >
        <Clock className="size-3" aria-hidden="true" />
        Under review
      </span>
    );
  if (state === "recount_requested")
    return (
      <span
        className="inline-flex items-center gap-1 rounded-full bg-[#fdecee] px-2 py-0.5 font-medium text-[#8d2d39]"
        data-review-state="recount_requested"
      >
        <RotateCw className="size-3" aria-hidden="true" />
        Recount requested
      </span>
    );
  return null;
}

export function CountConfirmation({
  review,
  total,
  saving,
  onConfirm,
  onCancel,
  preview = null,
  previewing = false,
  notes = {},
  onNoteChange,
}: {
  review: CountReview;
  total: number;
  saving: boolean;
  onConfirm: () => void;
  onCancel: () => void;
  preview?: CountPreview | null;
  previewing?: boolean;
  notes?: Record<string, string>;
  onNoteChange?: (inventoryItemId: string, note: string) => void;
}) {
  const holds = predictedHolds(preview);
  const ruleCodes = new Map(
    (preview?.items ?? []).map((item) => [item.inventoryItemId, item.ruleCodes]),
  );
  const heldCount = review.changed.filter(({ item }) => holds.has(item.inventoryItemId)).length;
  return (
    <div
      role="dialog"
      aria-modal="true"
      aria-labelledby="count-confirm-title"
      className="fixed inset-0 z-50 flex items-end justify-center bg-[#071d38]/40 sm:items-center sm:p-6"
    >
      <div className="max-h-[88dvh] w-full max-w-md overflow-y-auto rounded-t-3xl bg-white p-5 pb-[max(1.25rem,env(safe-area-inset-bottom))] shadow-xl sm:rounded-3xl">
        <h2 id="count-confirm-title" className="text-lg font-semibold text-[#071d38]">
          Save this count?
        </h2>
        <p className="mt-1 text-sm text-[#4d5b6c]">
          You checked all {total} item{total === 1 ? "" : "s"} here.{" "}
          {review.changed.length === 0
            ? "Every quantity matches the system."
            : `${review.changed.length} quantit${review.changed.length === 1 ? "y" : "ies"} differ; ${review.unchanged} stay the same.`}
        </p>
        {previewing && (
          <p className="mt-2 flex items-center gap-2 text-sm text-[#697687]" aria-live="polite">
            <Loader2 className="size-4 animate-spin" aria-hidden="true" />
            Checking which differences need review…
          </p>
        )}
        {heldCount > 0 && (
          <p
            className="mt-2 rounded-xl bg-[#fff4e5] px-3 py-2 text-sm text-[#6b4a33]"
            data-testid="review-notice"
          >
            {heldCount} large difference{heldCount === 1 ? "" : "s"} will be sent to an
            administrator for review. Stock there stays at the system quantity until it is approved.
            You can add a note for the reviewer.
          </p>
        )}
        {review.changed.length > 0 && (
          <ul
            className="mt-3 divide-y rounded-2xl border border-[#e1e6ec]"
            data-testid="changed-items"
          >
            {review.changed.map(({ item, counted, delta }) => {
              const held = holds.has(item.inventoryItemId);
              const noteId = `count-note-${item.inventoryItemId}`;
              return (
                <li key={item.inventoryItemId} className="px-3.5 py-2.5 text-sm">
                  <div className="flex items-center justify-between gap-3">
                    <span className="min-w-0 break-words text-[#071d38]">{item.name}</span>
                    <span className="shrink-0 text-right tabular-nums text-[#4d5b6c]">
                      {item.quantity} →{" "}
                      <span className="font-semibold text-[#071d38]">{counted}</span>{" "}
                      <span className={delta.startsWith("-") ? "text-[#a83340]" : "text-[#1d7a46]"}>
                        ({formatSignedDelta(delta)})
                      </span>
                    </span>
                  </div>
                  {held && (
                    <div className="mt-2 space-y-1.5" data-held-item={item.inventoryItemId}>
                      <p className="text-xs font-medium text-[#8a3b00]">
                        Needs review:{" "}
                        {(ruleCodes.get(item.inventoryItemId) ?? [])
                          .map(countReviewRuleLabel)
                          .join("; ")}
                      </p>
                      {onNoteChange && (
                        <>
                          <label htmlFor={noteId} className="sr-only">
                            Note for the reviewer about {item.name}
                          </label>
                          <textarea
                            id={noteId}
                            rows={2}
                            maxLength={MAX_COUNT_NOTE}
                            value={notes[item.inventoryItemId] ?? ""}
                            onChange={(event) =>
                              onNoteChange(item.inventoryItemId, event.target.value)
                            }
                            placeholder="Optional note for the reviewer (for example, damaged box)"
                            className="w-full rounded-xl border border-[#dce2e8] px-3 py-2 text-sm text-[#071d38] outline-none focus:border-[#d95700] focus:ring-2 focus:ring-[#d95700]/20"
                          />
                        </>
                      )}
                    </div>
                  )}
                </li>
              );
            })}
          </ul>
        )}
        <div className="mt-5 flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
          <button
            type="button"
            onClick={onCancel}
            disabled={saving}
            className="min-h-12 rounded-2xl border border-[#dce2e8] px-5 font-semibold text-[#344256] active:bg-[#f2f4f6]"
          >
            Keep counting
          </button>
          <button
            type="button"
            onClick={onConfirm}
            disabled={saving || previewing}
            className="inline-flex min-h-12 items-center justify-center gap-2 rounded-2xl bg-[#d95700] px-5 font-semibold text-white active:bg-[#bf4c00] disabled:opacity-70"
          >
            {saving && <Loader2 className="size-4 animate-spin" aria-hidden="true" />}
            {saving ? "Saving…" : heldCount > 0 ? "Save and send for review" : "Save count"}
          </button>
        </div>
      </div>
    </div>
  );
}

export function CountStale({ onReload }: { onReload: () => void }) {
  return (
    <div
      role="alert"
      className="rounded-2xl border border-[#f1d3bf] bg-[#fff8f2] p-4"
      data-count-state="stale"
    >
      <p className="flex items-center gap-2 font-semibold text-[#8a3b00]">
        <AlertTriangle className="size-4 shrink-0" aria-hidden="true" />
        Inventory changed
      </p>
      <p className="mt-1 text-sm text-[#6b4a33]">{COUNT_STALE_MESSAGE}</p>
      <button
        type="button"
        onClick={onReload}
        className="mt-3 inline-flex min-h-11 items-center gap-2 rounded-xl bg-[#8a3b00] px-4 text-sm font-semibold text-white active:bg-[#733100]"
      >
        <RotateCw className="size-4" aria-hidden="true" />
        Reload this location
      </button>
    </div>
  );
}

export function CountSuccess({
  summary,
  onDone,
  onBack,
  backLabel = "Back to Staff Workspace",
}: {
  summary: CountSummary;
  onDone: () => void;
  onBack: () => void;
  backLabel?: string;
}) {
  return (
    <section className="space-y-5" aria-labelledby="count-saved-title" data-count-state="saved">
      <p className="pr-16 text-[0.7rem] font-semibold uppercase tracking-[0.18em] text-[#5c6878]">
        Physical inventory count
      </p>
      <div className="rounded-3xl border border-[#cfe6d8] bg-[#f3fbf6] p-5 text-center">
        <CheckCircle2 className="mx-auto size-10 text-[#1d7a46]" aria-hidden="true" />
        <h1 id="count-saved-title" className="mt-2 text-xl font-semibold text-[#071d38]">
          Inventory count saved
        </h1>
        <p className="mt-1 break-words text-sm text-[#4d5b6c]">{summary.locationName}</p>
      </div>
      <dl className="grid grid-cols-3 gap-3 text-sm">
        <div className="rounded-2xl border border-[#e1e6ec] bg-white p-3.5">
          <dt className="text-[#697687]">Items counted</dt>
          <dd className="mt-0.5 text-xl font-semibold tabular-nums text-[#071d38]">
            {summary.lineCount}
          </dd>
        </div>
        <div className="rounded-2xl border border-[#e1e6ec] bg-white p-3.5">
          <dt className="text-[#697687]">Updated</dt>
          <dd
            className="mt-0.5 text-xl font-semibold tabular-nums text-[#071d38]"
            data-testid="applied-count"
          >
            {summary.changedCount}
          </dd>
        </div>
        <div className="rounded-2xl border border-[#e1e6ec] bg-white p-3.5">
          <dt className="text-[#697687]">Sent for review</dt>
          <dd
            className="mt-0.5 text-xl font-semibold tabular-nums text-[#071d38]"
            data-testid="held-count"
          >
            {summary.heldCount ?? 0}
          </dd>
        </div>
        <div className="col-span-3 rounded-2xl border border-[#e1e6ec] bg-white p-3.5">
          <dt className="text-[#697687]">Saved</dt>
          <dd className="mt-0.5 font-semibold text-[#071d38]">{dateTime(summary.submittedAt)}</dd>
        </div>
      </dl>
      {(summary.heldItems?.length ?? 0) > 0 && (
        <div
          className="rounded-2xl border border-[#f1d3bf] bg-[#fff8f2] p-4"
          data-testid="held-items"
        >
          <p className="font-semibold text-[#8a3b00]">Waiting for an administrator</p>
          <p className="mt-1 text-sm text-[#6b4a33]">
            These differences were not applied yet. Stock stays at the system quantity until an
            administrator approves them, or asks for a recount.
          </p>
          <ul className="mt-2 divide-y divide-[#f1d3bf] text-sm">
            {summary.heldItems!.map((held) => (
              <li key={held.inventoryItemId} className="flex justify-between gap-3 py-1.5">
                <span className="min-w-0 break-words text-[#071d38]">{held.name}</span>
                <span className="shrink-0 tabular-nums text-[#4d5b6c]">
                  {held.systemQuantity} → {held.countedQuantity}
                </span>
              </li>
            ))}
          </ul>
        </div>
      )}
      <div className="flex flex-col gap-2">
        <button
          type="button"
          onClick={onDone}
          className="min-h-12 rounded-2xl bg-[#071d38] px-5 font-semibold text-white active:bg-[#0d2a4d]"
        >
          Done
        </button>
        <button
          type="button"
          onClick={onBack}
          className="min-h-12 rounded-2xl border border-[#dce2e8] bg-white px-5 font-semibold text-[#344256] active:bg-[#f2f4f6]"
        >
          {backLabel}
        </button>
      </div>
    </section>
  );
}

// The whole count: every item starts at its system quantity; staff change what doesn't
// match the shelf, review the changes, and save once. One request key per page load makes a
// retried save replay instead of counting twice.
export function InventoryCountForm({
  page,
  onSubmit,
  onPreview,
  onReload,
  onDone,
  onBack,
  backLabel = "Back to Staff Workspace",
  initialPhase = "editing",
  initialEntries,
}: {
  page: CountPage;
  onSubmit: (
    lines: CountSubmissionLine[],
    requestKey: string,
    notes: Record<string, string>,
  ) => Promise<CountSummary>;
  onPreview?: (lines: CountSubmissionLine[]) => Promise<CountPreview>;
  onReload: () => void;
  onDone: () => void;
  onBack: () => void;
  backLabel?: string;
  initialPhase?: "editing" | "confirming" | "stale";
  initialEntries?: Record<string, string>;
}) {
  const [entries, setEntries] = useState<Record<string, string>>(
    () => initialEntries ?? initialCountEntries(page.items),
  );
  const [phase, setPhase] = useState<"editing" | "confirming" | "stale">(initialPhase);
  const [showErrors, setShowErrors] = useState(false);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [summary, setSummary] = useState<CountSummary | null>(null);
  const [preview, setPreview] = useState<CountPreview | null>(null);
  const [previewing, setPreviewing] = useState(false);
  const [notes, setNotes] = useState<Record<string, string>>({});
  const requestKey = useRef(newCountRequestKey());
  // Guards a second tap that lands before React re-renders the disabled button.
  const submitting = useRef(false);
  const review = useMemo(() => reviewCount(page.items, entries), [page.items, entries]);

  if (summary)
    return <CountSuccess summary={summary} onDone={onDone} onBack={onBack} backLabel={backLabel} />;

  if (page.items.length === 0) {
    return (
      <div className="space-y-5">
        <CountHeader name={page.location.name} lastCountedAt={page.location.lastCountedAt} />
        <div
          className="rounded-2xl border border-dashed border-[#cfd6de] bg-white p-6 text-center"
          data-count-state="empty"
        >
          <p className="font-semibold text-[#071d38]">Nothing is stocked here</p>
          <p className="mt-1 text-sm text-[#697687]">
            No items are recorded at this location, so there's nothing to count. If you see stock
            here, let an owner know so it can be placed.
          </p>
        </div>
        <button
          type="button"
          onClick={onBack}
          className="min-h-12 w-full rounded-2xl border border-[#dce2e8] bg-white px-5 font-semibold text-[#344256]"
        >
          {backLabel}
        </button>
      </div>
    );
  }

  const submit = async () => {
    if (submitting.current) return;
    submitting.current = true;
    setSaving(true);
    setError(null);
    try {
      setSummary(
        await onSubmit(
          buildCountSubmission(page.items, entries),
          requestKey.current,
          buildCountNotes(page.items, notes),
        ),
      );
    } catch (cause) {
      const message = cause instanceof Error ? cause.message : "Could not save the count.";
      if (countErrorKind(message) === "stale") setPhase("stale");
      else {
        setError(message);
        setPhase("editing");
      }
    } finally {
      submitting.current = false;
      setSaving(false);
    }
  };

  return (
    <div className="space-y-5 pb-28">
      <CountHeader name={page.location.name} lastCountedAt={page.location.lastCountedAt} />
      {(page.location.pendingReviewCount ?? 0) > 0 && (
        <p
          className="rounded-2xl border border-[#f1d3bf] bg-[#fff8f2] px-4 py-3 text-sm text-[#6b4a33]"
          data-testid="pending-review-notice"
        >
          {page.location.pendingReviewCount} earlier difference
          {page.location.pendingReviewCount === 1 ? " here is" : "s here are"} waiting for an
          administrator. Count what you see now: a new count replaces one still waiting.
        </p>
      )}
      {phase === "stale" ? (
        <CountStale onReload={onReload} />
      ) : (
        <p className="rounded-2xl bg-[#eef3f8] px-4 py-3 text-sm text-[#344256]">
          Check every item on the shelf. Each one starts at the system quantity: change anything
          that doesn't match. Saving confirms you counted all {page.items.length}.
        </p>
      )}
      {error && (
        <p
          role="alert"
          className="rounded-2xl border border-[#f1c8cc] bg-[#fff5f5] px-4 py-3 text-sm text-[#8d2d39]"
        >
          {error}
        </p>
      )}
      <ul className="space-y-2.5" aria-label={`Items at ${page.location.name}`}>
        {page.items.map((item) => (
          <CountItemRow
            key={item.inventoryItemId}
            item={item}
            value={entries[item.inventoryItemId] ?? ""}
            error={showErrors ? review.errors[item.inventoryItemId] : undefined}
            onChange={(value) =>
              setEntries((current) => ({ ...current, [item.inventoryItemId]: value }))
            }
          />
        ))}
      </ul>
      {phase !== "stale" && (
        <div className="fixed inset-x-0 bottom-[calc(4.75rem+env(safe-area-inset-bottom))] z-30 px-4">
          <div className="mx-auto flex max-w-2xl items-center justify-between gap-3 rounded-2xl border border-[#e1e6ec] bg-white/95 p-3 shadow-[0_8px_28px_rgba(7,29,56,0.12)] backdrop-blur">
            <p
              className="min-w-0 text-sm text-[#344256]"
              aria-live="polite"
              data-testid="count-summary"
            >
              <span className="font-semibold tabular-nums">{review.changed.length}</span> changed ·{" "}
              <span className="font-semibold tabular-nums">{review.unchanged}</span> unchanged
            </p>
            <button
              type="button"
              disabled={saving}
              onClick={() => {
                if (!review.complete) {
                  setShowErrors(true);
                  // Take the person to the first field that needs a quantity.
                  const first = page.items.find((item) => review.errors[item.inventoryItemId]);
                  if (first) document.getElementById(`count-${first.inventoryItemId}`)?.focus();
                  return;
                }
                setPhase("confirming");
                setPreview(null);
                if (onPreview && review.changed.length > 0) {
                  // A prediction only: if it fails, the save still decides and reports.
                  setPreviewing(true);
                  onPreview(buildCountSubmission(page.items, entries))
                    .then(setPreview)
                    .catch(() => setPreview(null))
                    .finally(() => setPreviewing(false));
                }
              }}
              className="min-h-12 shrink-0 rounded-2xl bg-[#d95700] px-5 font-semibold text-white active:bg-[#bf4c00] disabled:opacity-70"
            >
              Review & save
            </button>
          </div>
        </div>
      )}
      {phase === "confirming" && (
        <CountConfirmation
          review={review}
          total={page.items.length}
          saving={saving}
          onConfirm={submit}
          onCancel={() => setPhase("editing")}
          preview={preview}
          previewing={previewing}
          notes={notes}
          onNoteChange={(id, note) => setNotes((current) => ({ ...current, [id]: note }))}
        />
      )}
    </div>
  );
}
