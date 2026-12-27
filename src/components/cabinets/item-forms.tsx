import { Check, PackagePlus, Search } from "lucide-react";
import { useRef, useState, type ReactNode } from "react";
import { parseCountQuantity } from "@/inventory/count";
import {
  addItemsLabel,
  isPositive,
  newRequestKey,
  putAwayLabel,
  quantityWithUnit,
  stockDestinations,
  thisLocation,
  unitWarning,
  type HomeItem,
  type LocationHome,
  type LocationNode,
  type StockSearchRow,
} from "@/inventory/staff-locations";
import { LocationPicker } from "./LocationPicker";
import {
  inputClass,
  primaryClass,
  QuantityField,
  secondaryClass,
  SheetError,
  SheetFooter,
  SubmitButton,
  useSubmit,
} from "./sheet";

export interface StockSearch {
  query: string;
  setQuery: (query: string) => void;
  rows: StockSearchRow[] | undefined;
  loading: boolean;
  error: string | null;
}

export function SearchField({
  id,
  label,
  value,
  onChange,
  autoFocus,
}: {
  id: string;
  label: string;
  value: string;
  onChange: (value: string) => void;
  autoFocus?: boolean;
}) {
  return (
    <div className="relative">
      <Search
        className="pointer-events-none absolute left-3.5 top-1/2 size-4 -translate-y-1/2 text-[#566376]"
        aria-hidden="true"
      />
      <input
        id={id}
        type="search"
        value={value}
        autoFocus={autoFocus}
        autoComplete="off"
        onChange={(event) => onChange(event.target.value)}
        placeholder={label}
        aria-label={label}
        className={`${inputClass} pl-10`}
      />
    </div>
  );
}

// `children` (status chips) share the SKU line when they fit, so more rows fit on a phone.
export function ItemFacts({
  item,
  children,
}: {
  item: Pick<StockSearchRow, "name" | "sku" | "manufacturer">;
  children?: ReactNode;
}) {
  const detail = [item.sku, item.manufacturer].filter(Boolean).join(" · ");
  return (
    <>
      <span className="block break-words font-medium leading-snug">{item.name}</span>
      {(detail || children) && (
        <span className="flex flex-wrap items-center gap-x-2 gap-y-1">
          {detail && <span className="min-w-0 break-words text-xs text-[#566376]">{detail}</span>}
          {children}
        </span>
      )}
    </>
  );
}

export function CantFindIt({ query, onAsk }: { query: string; onAsk: (name: string) => void }) {
  return (
    <button
      type="button"
      onClick={() => onAsk(query.trim())}
      className="flex min-h-12 w-full items-center gap-3 rounded-xl border border-dashed border-[#b8c2cd] px-3.5 py-2.5 text-left text-sm active:bg-[#f5f7f9]"
    >
      <PackagePlus className="size-5 shrink-0 text-[#b94c00]" aria-hidden="true" />
      <span className="min-w-0">
        <span className="font-semibold">Can't find it?</span> Ask an admin to add it
      </span>
    </button>
  );
}

// Search, tick several, add them at once. Items delivered but not put away come first.
export function AddItemsForm({
  place,
  search,
  onAdd,
  onAskAdmin,
}: {
  place: string;
  search: StockSearch;
  onAdd: (items: StockSearchRow[]) => Promise<void>;
  onAskAdmin: (name: string) => void;
}) {
  // Kept whole so a ticked item still counts after another search.
  const [chosen, setChosen] = useState<Map<string, StockSearchRow>>(new Map());
  const { busy, error, run } = useSubmit();
  const toggle = (row: StockSearchRow) =>
    setChosen((current) => {
      const next = new Map(current);
      if (!next.delete(row.inventoryItemId)) next.set(row.inventoryItemId, row);
      return next;
    });
  return (
    <form
      className="space-y-3"
      onSubmit={(event) => {
        event.preventDefault();
        if (chosen.size > 0) void run(() => onAdd([...chosen.values()]));
      }}
    >
      <SearchField
        id="add-items-search"
        label="Find an item"
        value={search.query}
        onChange={search.setQuery}
        autoFocus
      />
      {search.error && <SheetError message={search.error} />}
      {search.loading && !search.rows && (
        <p role="status" className="py-4 text-center text-sm text-[#566376]">
          Loading items…
        </p>
      )}
      {search.rows && search.rows.length > 0 && (
        <ul className="divide-y divide-[#edf0f3] rounded-xl border border-[#dce2e8]">
          {search.rows.map((row) => {
            const here = row.assignedHere === true;
            return (
              <li key={row.inventoryItemId}>
                <label
                  className={`flex min-h-14 items-center gap-3 px-3.5 py-2 ${here ? "bg-[#f7f8fa]" : "active:bg-[#f5f7f9]"}`}
                >
                  <input
                    type="checkbox"
                    disabled={here}
                    checked={here || chosen.has(row.inventoryItemId)}
                    onChange={() => toggle(row)}
                    className="size-5 shrink-0 accent-[#b94c00]"
                  />
                  <span className="min-w-0 flex-1">
                    <ItemFacts item={row} />
                  </span>
                  <span className="max-w-[38%] shrink-0 text-right text-xs text-[#566376]">
                    {here ? (
                      <span className="inline-flex items-center gap-1 font-medium">
                        <Check className="size-3.5" aria-hidden="true" />
                        Already here
                      </span>
                    ) : isPositive(row.unassignedQuantity) ? (
                      <span className="font-medium text-[#1f5f94]">
                        {quantityWithUnit(row.unassignedQuantity, row.unit)} not put away yet
                      </span>
                    ) : (
                      row.unit
                    )}
                  </span>
                </label>
              </li>
            );
          })}
        </ul>
      )}
      {search.rows?.length === 0 && (
        <p role="status" className="py-3 text-center text-sm text-[#566376]">
          {search.query.trim() ? `Nothing matches "${search.query.trim()}".` : "No items yet."}
        </p>
      )}
      <CantFindIt query={search.query} onAsk={onAskAdmin} />
      <SheetFooter>
        <SheetError message={error} />
        <SubmitButton busy={busy} disabled={chosen.size === 0}>
          {chosen.size === 0 ? "Choose items to add" : addItemsLabel(chosen.size, place)}
        </SubmitButton>
      </SheetFooter>
    </form>
  );
}

export type ItemRequestResult = {
  duplicate: boolean;
  requestedAt?: string;
  requestedByMe?: boolean;
};

export function ItemRequestForm({
  initialName,
  place,
  onSend,
  onDone,
  initialResult = null,
}: {
  initialName: string;
  // Where it was asked from, when it was asked from a location.
  place: string | null;
  onSend: (input: {
    requestedName: string;
    details: string;
    requestKey: string;
  }) => Promise<ItemRequestResult>;
  onDone: () => void;
  initialResult?: ItemRequestResult | null;
}) {
  const [name, setName] = useState(initialName);
  const [details, setDetails] = useState("");
  const [result, setResult] = useState<ItemRequestResult | null>(initialResult);
  const key = useRef(newRequestKey("item-request"));
  const { busy, error, run } = useSubmit();
  if (result) {
    const day = result.requestedAt
      ? new Date(result.requestedAt).toLocaleDateString(undefined, {
          month: "short",
          day: "numeric",
        })
      : null;
    return (
      <div className="space-y-4">
        <p role="status" className="rounded-xl bg-[#f3fbf6] px-4 py-3 text-sm text-[#1d5b38]">
          {result.duplicate
            ? `${result.requestedByMe ? "You already asked for this" : "Someone already asked for this"}${day ? ` on ${day}` : ""} · waiting for an admin.`
            : `Sent. An admin will add ${name.trim()} or tell you why not.`}
        </p>
        <button type="button" onClick={onDone} className={secondaryClass}>
          Done
        </button>
      </div>
    );
  }
  return (
    <form
      className="space-y-4"
      onSubmit={(event) => {
        event.preventDefault();
        if (!name.trim()) return;
        void run(async () =>
          setResult(
            await onSend({
              requestedName: name.trim(),
              details: details.trim(),
              requestKey: key.current,
            }),
          ),
        );
      }}
    >
      <div>
        <label htmlFor="item-request-name" className="mb-1.5 block text-sm font-semibold">
          What is it?
        </label>
        <input
          id="item-request-name"
          value={name}
          maxLength={200}
          autoComplete="off"
          onChange={(event) => setName(event.target.value)}
          className={inputClass}
        />
      </div>
      <div>
        <label htmlFor="item-request-details" className="mb-1.5 block text-sm font-semibold">
          Anything that helps{" "}
          <span className="font-normal text-[#566376]">(brand, size; optional)</span>
        </label>
        <input
          id="item-request-details"
          value={details}
          maxLength={500}
          autoComplete="off"
          onChange={(event) => setDetails(event.target.value)}
          className={inputClass}
        />
      </div>
      {place && <p className="text-sm text-[#566376]">For {place}</p>}
      <p className="text-sm text-[#566376]">
        This asks an admin to add the item to inventory. To order more of something, use Request.
      </p>
      <SheetFooter>
        <SheetError message={error} />
        <SubmitButton busy={busy} disabled={!name.trim()}>
          {name.trim() ? `Ask an admin to add "${name.trim()}"` : "Ask an admin to add it"}
        </SubmitButton>
      </SheetFooter>
    </form>
  );
}

// Moves delivered stock into a location. The amount starts at everything still waiting.
export function PutAwayForm({
  item,
  nodes,
  initialLocationId,
  onPutAway,
}: {
  item: StockSearchRow;
  nodes: LocationNode[];
  initialLocationId: string | null;
  onPutAway: (input: {
    toLocationId: string;
    quantity: string;
    requestKey: string;
  }) => Promise<void>;
}) {
  const known = item.locations
    .map((entry) => entry.locationId)
    .filter((id) => nodes.some((node) => node.id === id && node.active));
  const [to, setTo] = useState<string | null>(
    initialLocationId ?? (known.length === 1 ? known[0] : null),
  );
  const [choosing, setChoosing] = useState(to === null);
  const [quantity, setQuantity] = useState(item.unassignedQuantity);
  const key = useRef(newRequestKey("put-away"));
  const { busy, error, run } = useSubmit();
  const target = nodes.find((node) => node.id === to);
  const parsed = parseCountQuantity(quantity);
  const problem = !parsed.ok
    ? "Enter how many you are putting away."
    : Number(parsed.value) <= 0
      ? "Enter more than zero."
      : Number(parsed.value) > Number(item.unassignedQuantity)
        ? `Only ${quantityWithUnit(item.unassignedQuantity, item.unit)} left to put away.`
        : null;
  const warning = unitWarning(item);
  return (
    <form
      className="space-y-4"
      onSubmit={(event) => {
        event.preventDefault();
        if (!to || problem || !parsed.ok) return;
        void run(() =>
          onPutAway({ toLocationId: to, quantity: parsed.value, requestKey: key.current }),
        );
      }}
    >
      <p className="text-sm text-[#344256]">
        <span className="font-semibold">
          {quantityWithUnit(item.unassignedQuantity, item.unit)}
        </span>{" "}
        not put away yet
      </p>
      {target && !choosing ? (
        <p className="flex items-center justify-between gap-3 rounded-xl bg-[#f5f7f9] pl-3.5 text-sm">
          <span className="min-w-0 break-words py-2">
            To <span className="font-semibold">{target.path}</span>
          </span>
          <button
            type="button"
            onClick={() => setChoosing(true)}
            className="min-h-11 shrink-0 px-3.5 font-semibold text-[#a84300]"
          >
            Change
          </button>
        </p>
      ) : (
        <LocationPicker
          legend="Where are you putting it?"
          nodes={stockDestinations(nodes)}
          value={to ?? undefined}
          suggestedIds={known}
          onChange={(id) => {
            setTo(id);
            setChoosing(false);
          }}
        />
      )}
      {warning && (
        <p className="rounded-xl bg-[#fff8f2] px-3.5 py-2.5 text-sm text-[#6b4a33]">{warning}</p>
      )}
      <QuantityField
        id="put-away-quantity"
        label="How many"
        unit={item.unit}
        value={quantity}
        onChange={setQuantity}
        error={problem}
      />
      <SheetFooter>
        <SheetError message={error} />
        <SubmitButton busy={busy} disabled={!target || problem !== null}>
          {target && parsed.ok && !problem
            ? putAwayLabel(parsed.value, item.unit, item.name, target.name)
            : target
              ? "Check the quantity"
              : "Choose where it goes"}
        </SubmitButton>
      </SheetFooter>
    </form>
  );
}

// Keep at least / Fill up to for one item here.
export function KeepLevelsForm({
  item,
  place,
  onSave,
  onTurnOff,
}: {
  item: HomeItem;
  place: string;
  onSave: (minimum: number, target: number) => Promise<void>;
  onTurnOff: () => Promise<void>;
}) {
  const [minimum, setMinimum] = useState(item.rule?.minimum ?? "0");
  const [target, setTarget] = useState(item.rule?.target ?? "1");
  const { busy, error, run } = useSubmit();
  const low = parseCountQuantity(minimum);
  const high = parseCountQuantity(target);
  const problem =
    !low.ok || !high.ok
      ? "Enter both numbers."
      : Number(high.value) <= 0
        ? "Fill up to must be more than zero."
        : Number(high.value) < Number(low.value)
          ? "Fill up to must be at least the keep at least number."
          : null;
  return (
    <form
      className="space-y-3"
      onSubmit={(event) => {
        event.preventDefault();
        if (problem || !low.ok || !high.ok) return;
        void run(() => onSave(Number(low.value), Number(high.value)));
      }}
    >
      <div className="grid gap-3 min-[360px]:grid-cols-2">
        <QuantityField
          id="keep-at-least"
          label="Keep at least"
          unit={item.unit}
          value={minimum}
          onChange={setMinimum}
        />
        <QuantityField
          id="fill-up-to"
          label="Fill up to"
          unit={item.unit}
          value={target}
          onChange={setTarget}
        />
      </div>
      {problem && <p className="text-sm text-[#8d2d39]">{problem}</p>}
      <SheetError message={error} />
      <SubmitButton busy={busy} disabled={problem !== null}>
        {problem || !low.ok || !high.ok
          ? "Save"
          : `Keep ${low.value} to ${quantityWithUnit(high.value, item.unit)} of ${item.name} in ${place}`}
      </SubmitButton>
      {item.rule?.enabled && (
        <button
          type="button"
          disabled={busy}
          onClick={() => void run(onTurnOff)}
          className="min-h-11 w-full text-sm font-semibold text-[#8d2d39]"
        >
          Turn this off
        </button>
      )}
    </form>
  );
}

// Everything about one item in this location: how much, where else, and what can be done.
export function ItemDetails({
  home,
  item,
  elsewhere,
  onPutAway,
  onSaveLevels,
  onTurnOffLevels,
  onRemove,
  initialPanel = null,
}: {
  home: LocationHome;
  item: HomeItem;
  // undefined while loading
  elsewhere: StockSearchRow["locations"] | undefined;
  onPutAway: () => void;
  onSaveLevels: (minimum: number, target: number) => Promise<void>;
  onTurnOffLevels: () => Promise<void>;
  onRemove: () => Promise<void>;
  initialPanel?: "levels" | "remove" | null;
}) {
  const [panel, setPanel] = useState(initialPanel);
  const { busy, error, run } = useSubmit();
  const { location, capabilities } = home;
  const place = location.name;
  const others = elsewhere?.filter(
    (entry) => entry.locationId !== location.id && isPositive(entry.quantity),
  );
  const waiting = isPositive(item.unassignedQuantity);
  const canManage = location.active && capabilities.addItems;
  return (
    <div className="space-y-4">
      <dl className="divide-y divide-[#edf0f3] rounded-xl border border-[#dce2e8] text-sm">
        <div className="flex items-baseline justify-between gap-3 px-3.5 py-2.5">
          <dt>Here</dt>
          <dd className="text-lg font-semibold tabular-nums">
            {quantityWithUnit(item.quantity, item.unit)}
          </dd>
        </div>
        {waiting && (
          <div className="flex items-baseline justify-between gap-3 px-3.5 py-2.5">
            <dt>Not put away yet</dt>
            <dd className="font-semibold tabular-nums">
              {quantityWithUnit(item.unassignedQuantity, item.unit)}
            </dd>
          </div>
        )}
        {others?.map((entry) => (
          <div
            key={entry.locationId}
            className="flex items-baseline justify-between gap-3 px-3.5 py-2.5"
          >
            <dt className="min-w-0 break-words">{entry.path}</dt>
            <dd className="shrink-0 font-semibold tabular-nums">
              {quantityWithUnit(entry.quantity, item.unit)}
            </dd>
          </div>
        ))}
        <div className="flex items-baseline justify-between gap-3 px-3.5 py-2.5">
          <dt>Keep at least / Fill up to</dt>
          <dd className="shrink-0 font-semibold tabular-nums">
            {item.rule?.enabled ? `${item.rule.minimum} / ${item.rule.target}` : "Not set"}
          </dd>
        </div>
      </dl>
      {item.underReview && (
        <p className="rounded-xl bg-[#fff4e5] px-3.5 py-2.5 text-sm text-[#6b4a33]">
          The last count is waiting for an admin to check. The number here stays the same until
          then.
        </p>
      )}
      {canManage && panel === null && (
        <div className="space-y-2">
          {waiting && capabilities.putAway && (
            <button type="button" onClick={onPutAway} className={primaryClass}>
              Put away in {place}
            </button>
          )}
          {item.itemActive && (
            <button type="button" onClick={() => setPanel("levels")} className={secondaryClass}>
              {item.rule?.enabled ? "Change" : "Set"} keep at least / fill up to
            </button>
          )}
          {item.assigned && (
            <button type="button" onClick={() => setPanel("remove")} className={secondaryClass}>
              Remove from {thisLocation(location.locationType)}
            </button>
          )}
        </div>
      )}
      {panel === "levels" && (
        <KeepLevelsForm
          item={item}
          place={place}
          onSave={onSaveLevels}
          onTurnOff={onTurnOffLevels}
        />
      )}
      {panel === "remove" && (
        <div className="space-y-3">
          {isPositive(item.quantity) ? (
            <p className="rounded-xl bg-[#fff8f2] px-3.5 py-2.5 text-sm text-[#6b4a33]">
              {place} still has {quantityWithUnit(item.quantity, item.unit)} of {item.name}. Count
              it as 0 if none is left, or ask an admin to move it.
            </p>
          ) : item.rule?.enabled && home.role === "staff" ? (
            <p className="rounded-xl bg-[#fff8f2] px-3.5 py-2.5 text-sm text-[#6b4a33]">
              Turn off keep at least / fill up to for {item.name} first. Then you can remove it.
            </p>
          ) : (
            <>
              <p className="text-sm text-[#344256]">
                {item.name} will no longer be listed in {place}. History is kept.
              </p>
              <SheetError message={error} />
              <SubmitButton type="button" busy={busy} onClick={() => void run(onRemove)}>
                Remove {item.name} from {place}
              </SubmitButton>
            </>
          )}
          <button
            type="button"
            onClick={() => setPanel(null)}
            className="min-h-11 w-full text-sm font-semibold text-[#344256]"
          >
            Back
          </button>
        </div>
      )}
    </div>
  );
}
