import { Link, useNavigate } from "@tanstack/react-router";
import { ChevronRight, MoreHorizontal, Plus } from "lucide-react";
import { useState } from "react";
import { StaffErrorState, StaffListSkeleton } from "@/components/staff/StaffStates";
import {
  cabinetActions,
  descendantIds,
  eventText,
  isPositive,
  itemChips,
  itemRequestText,
  lastCountedText,
  locationTypeLabel,
  quantityWithUnit,
  staffMessage,
  thisLocation,
  unitFor,
  type CabinetActionId,
  type HomeItem,
  type ItemChip,
  type LocationHome,
  type LocationNode,
  type StockSearchRow,
} from "@/inventory/staff-locations";
import {
  AddItemsForm,
  ItemDetails,
  ItemFacts,
  ItemRequestForm,
  PutAwayForm,
  SearchField,
} from "./item-forms";
import {
  AddLocationForm,
  MoveLocationForm,
  RemoveLocationForm,
  RenameLocationForm,
} from "./location-forms";
import { PrintLabelsForm } from "./PrintLabelsForm";
import { CabinetSheet, SheetError, useSubmit } from "./sheet";
import {
  useCabinetActions,
  useItemStock,
  useLocationEvents,
  useLocationHome,
  useLocationTree,
  useStockSearch,
} from "./useCabinets";

const SEARCH_FROM = 8;

const chipTone: Record<ItemChip["tone"], string> = {
  warn: "bg-[#fff1de] text-[#7a3500]",
  alert: "bg-[#fdecee] text-[#8d2d39]",
  info: "bg-[#e8f1f9] text-[#174a75]",
  quiet: "bg-[#eef1f4] text-[#4d5b6c]",
};

export function ItemRow({ item, onOpen }: { item: HomeItem; onOpen: () => void }) {
  const chips = itemChips(item);
  return (
    <li>
      <button
        type="button"
        onClick={onOpen}
        className="flex min-h-16 w-full items-center gap-3 px-4 py-2.5 text-left active:bg-[#f5f7f9]"
        data-home-item={item.inventoryItemId}
      >
        <span className="min-w-0 flex-1">
          <ItemFacts item={item}>
            {chips.map((chip) => (
              <span
                key={chip.key}
                className={`rounded-full px-2 py-0.5 text-xs font-medium ${chipTone[chip.tone]}`}
              >
                {chip.label}
              </span>
            ))}
          </ItemFacts>
        </span>
        <span className="max-w-[35%] shrink-0 text-right">
          <span className="block text-2xl font-semibold leading-none tabular-nums">
            {item.quantity}
          </span>
          <span className="block break-words text-xs text-[#566376]">
            {unitFor(item.quantity, item.unit)}
          </span>
        </span>
      </button>
    </li>
  );
}

// Contents first: name, where it is, what's inside, then the actions within thumb's reach.
export function CabinetHomeView({
  home,
  notice,
  onAction,
  onItem,
}: {
  home: LocationHome;
  notice?: string | null;
  onAction: (action: CabinetActionId) => void;
  onItem: (item: HomeItem) => void;
}) {
  const [filter, setFilter] = useState("");
  const { location } = home;
  const { primary, more } = cabinetActions(home);
  const needle = filter.trim().toLowerCase();
  const items = home.items.filter(
    (item) =>
      !needle ||
      [item.name, item.sku, item.manufacturer].some((text) => text?.toLowerCase().includes(needle)),
  );
  const ancestors = location.breadcrumb.filter((entry) => entry.id !== location.id);
  const children = home.children.filter((child) => child.active);
  return (
    <div className="space-y-4 pb-28" data-page="cabinet-home">
      <header className="pr-14">
        <nav aria-label="Where this is" className="flex flex-wrap items-center text-sm">
          <Link
            to="/inventory/l"
            className="-ml-1 inline-flex min-h-11 items-center px-1 font-medium text-[#a84300]"
          >
            Cabinets
          </Link>
          {ancestors.map((entry) => (
            <span key={entry.id} className="inline-flex min-w-0 items-center">
              <ChevronRight className="size-3.5 shrink-0 text-[#8a96a3]" aria-hidden="true" />
              <Link
                to="/inventory/l/$locationId"
                params={{ locationId: entry.id }}
                className="inline-flex min-h-11 min-w-11 items-center break-words px-1 font-medium text-[#a84300]"
              >
                {entry.name}
              </Link>
            </span>
          ))}
        </nav>
        <h1 className="break-words text-[1.6rem] font-semibold leading-tight tracking-[-0.03em]">
          {location.name}
        </h1>
        <p className="mt-0.5 text-sm text-[#566376]">
          {locationTypeLabel(location.locationType)} · {lastCountedText(location.lastCountedAt)}
        </p>
        {location.description && (
          <p className="mt-0.5 break-words text-sm text-[#566376]">{location.description}</p>
        )}
      </header>

      {notice && (
        <p
          role="status"
          className="rounded-xl bg-[#e8f6ee] px-3.5 py-2.5 text-sm font-medium text-[#1d5b38]"
          data-testid="cabinet-notice"
        >
          {notice}
        </p>
      )}

      {!location.active && (
        <p
          className="rounded-xl bg-[#fff8f2] px-4 py-3 text-sm text-[#6b4a33]"
          data-testid="removed-notice"
        >
          This location was removed. Its history is kept.
          {!location.parentActive && " Bring back the location it is in first."}
        </p>
      )}

      {children.length > 0 && (
        <section aria-label="Inside here" className="-mx-4 overflow-x-auto px-4">
          <ul className="flex w-max gap-2">
            {children.map((child) => (
              <li key={child.id}>
                <Link
                  to="/inventory/l/$locationId"
                  params={{ locationId: child.id }}
                  className="inline-flex min-h-11 items-center gap-1.5 rounded-full border border-[#c9d1da] bg-white px-4 text-sm font-semibold active:bg-[#f2f4f6]"
                >
                  {child.name}
                  <span className="font-normal text-[#566376]">
                    {child.itemCount} item{child.itemCount === 1 ? "" : "s"}
                  </span>
                </Link>
              </li>
            ))}
            {more.some((action) => action.id === "add-inside") && (
              <li>
                <button
                  type="button"
                  onClick={() => onAction("add-inside")}
                  aria-label={`Add a location inside ${location.name}`}
                  className="flex size-11 items-center justify-center rounded-full border border-dashed border-[#8a96a3] bg-white"
                >
                  <Plus className="size-5" aria-hidden="true" />
                </button>
              </li>
            )}
          </ul>
        </section>
      )}

      {home.items.length >= SEARCH_FROM && (
        <SearchField
          id="cabinet-filter"
          label={`Find in ${location.name}`}
          value={filter}
          onChange={setFilter}
        />
      )}
      {items.length > 0 && (
        <ul
          aria-label={`Items in ${location.name}`}
          className="divide-y divide-[#edf0f3] overflow-hidden rounded-2xl border border-[#dce2e8] bg-white"
        >
          {items.map((item) => (
            <ItemRow key={item.inventoryItemId} item={item} onOpen={() => onItem(item)} />
          ))}
        </ul>
      )}
      {home.items.length > 0 && items.length === 0 && (
        <p role="status" className="py-4 text-center text-sm text-[#566376]">
          Nothing here matches "{filter.trim()}".
        </p>
      )}
      {home.items.length === 0 && location.active && (
        <div className="rounded-2xl border border-dashed border-[#b8c2cd] bg-white px-5 py-8 text-center">
          <p className="font-semibold">Nothing here yet</p>
          <p className="mt-1 text-sm text-[#566376]">
            Add the items you keep in {thisLocation(location.locationType)}, then count them.
          </p>
        </div>
      )}
      {home.itemRequests.length > 0 && (
        <ul aria-label="Items asked for here" className="space-y-1.5">
          {home.itemRequests.map((request) => (
            <li
              key={request.id}
              className="break-words rounded-xl bg-[#eef1f4] px-3.5 py-2 text-sm text-[#344256]"
            >
              {itemRequestText(request)}
            </li>
          ))}
        </ul>
      )}

      {(primary.length > 0 || more.length > 0) && (
        <div
          className="fixed inset-x-0 bottom-[calc(var(--app-bottom-nav,0rem)+env(safe-area-inset-bottom))] z-30 px-3 pb-6"
          data-testid="cabinet-actions"
        >
          <div className="mx-auto flex max-w-2xl gap-2 rounded-2xl border border-[#dce2e8] bg-white p-2 shadow-[0_8px_28px_rgba(7,29,56,0.16)]">
            {primary.map((action, index) => (
              <button
                key={action.id}
                type="button"
                onClick={() => onAction(action.id)}
                className={`min-h-12 min-w-0 flex-1 rounded-xl px-2 text-sm font-semibold leading-tight ${index === 0 ? "bg-[#b94c00] text-white active:bg-[#9c4000]" : "border border-[#c9d1da] bg-white text-[#071d38] active:bg-[#f2f4f6]"}`}
              >
                {action.label}
              </button>
            ))}
            {more.length > 0 && (
              <button
                type="button"
                onClick={() => onAction("more")}
                aria-label={`More for ${location.name}`}
                className={`flex min-h-12 min-w-12 items-center justify-center gap-2 rounded-xl border border-[#c9d1da] px-2 text-sm font-semibold active:bg-[#f2f4f6] ${primary.length === 0 ? "flex-1" : ""}`}
              >
                <MoreHorizontal className="size-5" aria-hidden="true" />
              </button>
            )}
          </div>
        </div>
      )}
    </div>
  );
}

function SetupHistory({
  organizationId,
  locationId,
}: {
  organizationId: string;
  locationId: string;
}) {
  const [open, setOpen] = useState(false);
  const events = useLocationEvents(organizationId, locationId, open);
  return (
    <details
      className="rounded-xl border border-[#dce2e8] bg-white text-sm"
      onToggle={(event) => setOpen(event.currentTarget.open)}
    >
      <summary className="flex min-h-11 cursor-pointer items-center px-3.5 font-semibold">
        Recent changes
      </summary>
      <ul className="divide-y divide-[#edf0f3] border-t border-[#edf0f3]">
        {events.isLoading && <li className="px-3.5 py-2.5 text-[#566376]">Loading…</li>}
        {events.data?.map((event) => (
          <li key={event.id} className="px-3.5 py-2">
            <span className="block break-words">{eventText(event)}</span>
            <span className="block text-xs text-[#566376]">
              {[
                event.actorName,
                new Date(event.occurredAt).toLocaleDateString(undefined, {
                  month: "short",
                  day: "numeric",
                }),
              ]
                .filter(Boolean)
                .join(" · ")}
            </span>
          </li>
        ))}
        {events.data?.length === 0 && (
          <li className="px-3.5 py-2.5 text-[#566376]">No changes yet.</li>
        )}
      </ul>
    </details>
  );
}

type Open =
  | { kind: CabinetActionId }
  | { kind: "item"; itemId: string }
  | { kind: "put-away-item"; itemId: string }
  | { kind: "ask"; name: string };

export function CabinetHome({
  organizationId,
  locationId,
}: {
  organizationId: string;
  locationId: string;
}) {
  const navigate = useNavigate();
  const [open, setOpen] = useState<Open | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const query = useLocationHome(organizationId, locationId);
  const tree = useLocationTree(organizationId);
  const actions = useCabinetActions(organizationId);
  const search = useStockSearch(organizationId, {
    locationId,
    enabled: open?.kind === "add-items",
  });
  const home = query.data;
  const nodes: LocationNode[] = tree.data ?? [];
  const itemId = open && "itemId" in open ? open.itemId : null;
  const item = home?.items.find((row) => row.inventoryItemId === itemId) ?? null;
  const stock = useItemStock(organizationId, item);
  const bringBack = useSubmit();

  if (!home) {
    if (query.error)
      return (
        <div className="space-y-4">
          <StaffErrorState
            message={staffMessage(query.error, "That didn't load.")}
            onRetry={() => void query.refetch()}
          />
          <Link
            to="/inventory/l"
            className="inline-flex min-h-11 items-center font-semibold text-[#a84300]"
          >
            See all cabinets
          </Link>
        </div>
      );
    return <StaffListSkeleton label="Opening this location" rows={5} />;
  }

  const { location } = home;
  const close = () => setOpen(null);
  const finish = (message: string) => {
    setOpen(null);
    setNotice(message);
  };
  const waiting = home.items.filter((row) => isPositive(row.unassignedQuantity));
  const act = (action: CabinetActionId) => {
    setNotice(null);
    if (action === "count")
      void navigate({ to: "/inventory/l/$locationId/count", params: { locationId } });
    else if (action === "admin-details")
      void navigate({ to: "/inventory/locations/$locationId", params: { locationId } });
    else if (action === "bring-back")
      void bringBack.run(async () => {
        await actions.bringBack(locationId);
        setNotice(`${location.name} is back.`);
      });
    else if (action === "put-away" && waiting.length === 1)
      setOpen({ kind: "put-away-item", itemId: waiting[0].inventoryItemId });
    else setOpen({ kind: action });
  };
  const inside = descendantIds(nodes, locationId);
  const printable = nodes
    .filter((node) => node.kind === "storage" && node.active && inside.has(node.id))
    .sort((a, b) =>
      a.id === locationId
        ? -1
        : b.id === locationId
          ? 1
          : a.path.localeCompare(b.path, undefined, { numeric: true }),
    );
  const ready = tree.isLoading ? (
    <p role="status" className="py-6 text-center text-sm text-[#566376]">
      Loading…
    </p>
  ) : null;

  return (
    <>
      <CabinetHomeView
        home={home}
        notice={notice}
        onAction={act}
        onItem={(row) => {
          setNotice(null);
          setOpen({ kind: "item", itemId: row.inventoryItemId });
        }}
      />
      {bringBack.error && (
        <div className="-mt-20 pb-24">
          <SheetError message={bringBack.error} />
        </div>
      )}

      <CabinetSheet open={open?.kind === "more"} onClose={close} title={location.name}>
        <div className="space-y-4">
          <ul className="divide-y divide-[#edf0f3] rounded-xl border border-[#dce2e8]">
            {cabinetActions(home).more.map((action) => (
              <li key={action.id}>
                <button
                  type="button"
                  onClick={() => act(action.id)}
                  className={`flex min-h-12 w-full items-center justify-between px-4 text-left font-medium active:bg-[#f5f7f9] ${action.id === "remove" ? "text-[#8d2d39]" : ""}`}
                >
                  {action.label}
                  <ChevronRight className="size-4 text-[#8a96a3]" aria-hidden="true" />
                </button>
              </li>
            ))}
          </ul>
          <SetupHistory organizationId={organizationId} locationId={locationId} />
        </div>
      </CabinetSheet>

      <CabinetSheet
        open={open?.kind === "add-items"}
        onClose={close}
        title={`Add items to ${location.name}`}
        description="This lists what is kept here. It doesn't change how many there are."
      >
        <AddItemsForm
          place={location.name}
          search={search}
          onAdd={async (added) => {
            await actions.addItems(
              locationId,
              added.map((row) => row.inventoryItemId),
            );
            finish(addedNotice(added, location.name));
          }}
          onAskAdmin={(name) => setOpen({ kind: "ask", name })}
        />
      </CabinetSheet>

      <CabinetSheet open={open?.kind === "ask"} onClose={close} title="Ask an admin to add an item">
        <ItemRequestForm
          initialName={open?.kind === "ask" ? open.name : ""}
          place={location.path}
          onSend={(input) => actions.requestItem({ locationId, ...input })}
          onDone={close}
        />
      </CabinetSheet>

      <CabinetSheet
        open={open?.kind === "put-away"}
        onClose={close}
        title={`Put away in ${location.name}`}
      >
        <ul className="divide-y divide-[#edf0f3] rounded-xl border border-[#dce2e8]">
          {waiting.map((row) => (
            <li key={row.inventoryItemId}>
              <button
                type="button"
                onClick={() => setOpen({ kind: "put-away-item", itemId: row.inventoryItemId })}
                className="flex min-h-14 w-full items-center justify-between gap-3 px-3.5 py-2 text-left active:bg-[#f5f7f9]"
              >
                <span className="min-w-0">
                  <ItemFacts item={row} />
                </span>
                <span className="shrink-0 text-sm font-semibold tabular-nums text-[#174a75]">
                  {quantityWithUnit(row.unassignedQuantity, row.unit)}
                </span>
              </button>
            </li>
          ))}
        </ul>
      </CabinetSheet>

      <CabinetSheet
        open={open?.kind === "put-away-item" && item !== null}
        onClose={close}
        title={item ? `Put away ${item.name}` : "Put away"}
      >
        {ready ??
          (item && !stock.isLoading && (
            <PutAwayForm
              key={item.inventoryItemId}
              item={{
                ...item,
                assignedHere: item.assigned,
                lastReceiptUnit: stock.data?.lastReceiptUnit ?? null,
                locations: stock.data?.locations ?? [],
              }}
              nodes={nodes}
              initialLocationId={locationId}
              onPutAway={async (input) => {
                const result = await actions.putAway({
                  inventoryItemId: item.inventoryItemId,
                  ...input,
                });
                finish(putAwayNotice(result));
              }}
            />
          ))}
      </CabinetSheet>

      <CabinetSheet
        open={open?.kind === "item" && item !== null}
        onClose={close}
        title={item?.name ?? ""}
        description={item ? [item.sku, item.manufacturer].filter(Boolean).join(" · ") : undefined}
      >
        {item && (
          <ItemDetails
            key={item.inventoryItemId}
            home={home}
            item={item}
            elsewhere={stock.data?.locations}
            onPutAway={() => setOpen({ kind: "put-away-item", itemId: item.inventoryItemId })}
            onSaveLevels={async (minimumQuantity, targetQuantity) => {
              const saved = await actions.setLevels({
                inventoryItemId: item.inventoryItemId,
                locationId,
                minimumQuantity,
                targetQuantity,
                expectedUpdatedAt: item.rule?.updatedAt ?? null,
              });
              // Saving numbers for a setting that was off turns it on again.
              if (!saved.enabled)
                await actions.setLevelsEnabled(saved.ruleId, true, saved.updatedAt);
              finish(
                `${location.name} keeps ${minimumQuantity} to ${targetQuantity} of ${item.name}.`,
              );
            }}
            onTurnOffLevels={async () => {
              if (!item.rule) return;
              await actions.setLevelsEnabled(item.rule.ruleId, false, item.rule.updatedAt);
              finish(`Keep at least / fill up to is off for ${item.name}.`);
            }}
            onRemove={async () => {
              await actions.removeItem(
                locationId,
                item.inventoryItemId,
                home.role !== "staff" && item.rule?.enabled === true,
              );
              finish(`${item.name} is no longer listed in ${location.name}.`);
            }}
          />
        )}
      </CabinetSheet>

      <CabinetSheet
        open={open?.kind === "add-inside"}
        onClose={close}
        title={`Add inside ${location.name}`}
      >
        {ready ?? (
          <AddLocationForm
            nodes={nodes}
            parentId={locationId}
            onCreate={actions.create}
            onPrint={(created) => actions.printLabels([created])}
            onOpen={(created) => {
              close();
              void navigate({
                to: "/inventory/l/$locationId",
                params: { locationId: created.id },
              });
            }}
            onDone={close}
          />
        )}
      </CabinetSheet>

      <CabinetSheet
        open={open?.kind === "print-label"}
        onClose={close}
        title={`Label for ${location.name}`}
      >
        {ready ?? (
          <PrintLabelsForm
            nodes={printable}
            locationId={locationId}
            onPrint={actions.printLabels}
            onReprint={actions.reprint}
          />
        )}
      </CabinetSheet>

      <CabinetSheet
        open={open?.kind === "rename"}
        onClose={close}
        title={`Rename ${location.name}`}
      >
        <RenameLocationForm
          location={location}
          onSave={async (input) => {
            await actions.update(locationId, input);
            finish("Saved.");
          }}
        />
      </CabinetSheet>

      <CabinetSheet open={open?.kind === "move"} onClose={close} title={`Move ${location.name}`}>
        {ready ?? (
          <MoveLocationForm
            location={location}
            nodes={nodes}
            onMove={async (parentId) => {
              await actions.move(locationId, parentId);
              finish(`${location.name} moved.`);
            }}
          />
        )}
      </CabinetSheet>

      <CabinetSheet
        open={open?.kind === "remove"}
        onClose={close}
        title={`Remove ${location.name}?`}
      >
        {ready ?? (
          <RemoveLocationForm
            home={home}
            nodes={nodes}
            onRemove={async (destinationId, requestKey) => {
              await actions.remove(locationId, destinationId, requestKey);
              finish(`${location.name} was removed.`);
            }}
          />
        )}
      </CabinetSheet>
    </>
  );
}

// What to do next: stock that was delivered is put away first, so a count doesn't add it twice.
export function addedNotice(
  added: Array<Pick<StockSearchRow, "unassignedQuantity">>,
  place: string,
): string {
  const next = added.some((row) => isPositive(row.unassignedQuantity))
    ? "Put away what was delivered, then count."
    : "Count to record how many.";
  return `${added.length} item${added.length === 1 ? "" : "s"} added to ${place}. ${next}`;
}

export function putAwayNotice(result: {
  locationPath: string;
  locationQuantity: string;
  unassignedQuantity: string;
  unit: string;
}): string {
  const place = result.locationPath.split(" › ").at(-1) ?? result.locationPath;
  const left = isPositive(result.unassignedQuantity)
    ? ` · ${quantityWithUnit(result.unassignedQuantity, result.unit)} not put away yet`
    : "";
  return `${place} now has ${quantityWithUnit(result.locationQuantity, result.unit)}${left}`;
}
