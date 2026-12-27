import { Link, useNavigate } from "@tanstack/react-router";
import { ChevronDown, ChevronRight, PackageOpen, Plus } from "lucide-react";
import { useState } from "react";
import { StaffErrorState, StaffListSkeleton } from "@/components/staff/StaffStates";
import {
  buildLocationTree,
  isPositive,
  locationTypeLabel,
  quantityWithUnit,
  staffMessage,
  type LocationBranch,
  type LocationNode,
  type StockSearchRow,
} from "@/inventory/staff-locations";
import { CantFindIt, ItemFacts, ItemRequestForm, SearchField } from "./item-forms";
import { AddLocationForm } from "./location-forms";
import { CabinetSheet, primaryClass } from "./sheet";
import { useCabinetActions, useLocationTree, useStockSearch } from "./useCabinets";

export function PutAwayBanner({ count }: { count: number }) {
  if (count === 0) return null;
  return (
    <Link
      to="/inventory/put-away"
      className="flex min-h-14 items-center gap-3 rounded-2xl bg-[#e8f1f9] px-4 py-3 text-[#174a75] active:bg-[#dbe8f4]"
      data-testid="put-away-banner"
    >
      <PackageOpen className="size-5 shrink-0" aria-hidden="true" />
      <span className="min-w-0 flex-1 font-medium">
        {count >= 50 ? "50 or more items" : `${count} item${count === 1 ? "" : "s"}`} not put away
        yet
      </span>
      <span className="shrink-0 font-semibold">Put away</span>
      <ChevronRight className="size-4 shrink-0" aria-hidden="true" />
    </Link>
  );
}

const itemCount = (count: number) => `${count} item${count === 1 ? "" : "s"}`;
// "Room · 2 inside", not "0 items", when everything is kept in the cabinets inside it.
const holds = (branch: LocationBranch) =>
  [
    branch.children.length > 0 && `${branch.children.length} inside`,
    (branch.assignedCount > 0 || branch.children.length === 0) && itemCount(branch.assignedCount),
  ]
    .filter(Boolean)
    .join(" · ");

function Branch({
  branch,
  level,
  gutter,
  open,
  onToggle,
}: {
  branch: LocationBranch;
  level: number;
  // Room for the arrow, also beside a location without one, so siblings line up.
  gutter: string;
  open: (id: string) => boolean;
  onToggle: (id: string) => void;
}) {
  const expanded = open(branch.id);
  return (
    <li>
      <div className="flex items-stretch" style={{ paddingLeft: `${Math.min(level, 4) * 1.1}rem` }}>
        {branch.children.length > 0 ? (
          <button
            type="button"
            aria-expanded={expanded}
            aria-label={`${expanded ? "Hide" : "Show"} what's inside ${branch.name}`}
            onClick={() => onToggle(branch.id)}
            className="flex w-11 shrink-0 items-center justify-center text-[#566376] active:bg-[#eef1f4]"
          >
            {expanded ? (
              <ChevronDown className="size-5" aria-hidden="true" />
            ) : (
              <ChevronRight className="size-5" aria-hidden="true" />
            )}
          </button>
        ) : (
          <span className={`${gutter} shrink-0`} />
        )}
        <Link
          to="/inventory/l/$locationId"
          params={{ locationId: branch.id }}
          className="flex min-h-14 min-w-0 flex-1 items-center gap-3 py-2 pr-4 active:bg-[#f5f7f9]"
        >
          <span className="min-w-0 flex-1">
            <span className="block break-words font-medium leading-snug">{branch.name}</span>
            <span className="block text-xs text-[#566376]">
              {locationTypeLabel(branch.locationType)} · {holds(branch)}
              {branch.underReviewCount > 0 &&
                ` · ${branch.underReviewCount} waiting for an admin to check`}
            </span>
          </span>
        </Link>
      </div>
      {expanded && branch.children.length > 0 && (
        <ul>
          {branch.children.map((child) => (
            <Branch
              key={child.id}
              branch={child}
              level={level + 1}
              gutter={gutter}
              open={open}
              onToggle={onToggle}
            />
          ))}
        </ul>
      )}
    </li>
  );
}

export function LocationTree({ nodes }: { nodes: LocationNode[] }) {
  const tree = buildLocationTree(nodes.filter((node) => node.active));
  // The top level starts open: rooms show their cabinets.
  const [toggled, setToggled] = useState<Set<string>>(new Set());
  const roots = new Set(tree.map((branch) => branch.id));
  const gutter = tree.some((branch) => branch.children.length > 0) ? "w-11" : "w-4";
  const open = (id: string) => roots.has(id) !== toggled.has(id);
  const toggle = (id: string) =>
    setToggled((current) => {
      const next = new Set(current);
      if (!next.delete(id)) next.add(id);
      return next;
    });
  return (
    <ul
      className="divide-y divide-[#edf0f3] overflow-hidden rounded-2xl border border-[#dce2e8] bg-white"
      aria-label="Locations"
    >
      {tree.map((branch) => (
        <Branch
          key={branch.id}
          branch={branch}
          level={0}
          gutter={gutter}
          open={open}
          onToggle={toggle}
        />
      ))}
    </ul>
  );
}

export function SearchResults({
  query,
  locations,
  items,
  loading,
  onAskAdmin,
}: {
  query: string;
  locations: LocationNode[];
  items: StockSearchRow[] | undefined;
  loading: boolean;
  onAskAdmin: (name: string) => void;
}) {
  return (
    <div className="space-y-5">
      {locations.length > 0 && (
        <section aria-labelledby="found-locations">
          <h2 id="found-locations" className="mb-2 text-sm font-semibold">
            Locations
          </h2>
          <ul className="divide-y divide-[#edf0f3] overflow-hidden rounded-2xl border border-[#dce2e8] bg-white">
            {locations.map((node) => (
              <li key={node.id}>
                <Link
                  to="/inventory/l/$locationId"
                  params={{ locationId: node.id }}
                  className="flex min-h-14 items-center gap-3 px-4 py-2 active:bg-[#f5f7f9]"
                >
                  <span className="min-w-0 flex-1 break-words font-medium">{node.path}</span>
                  <ChevronRight className="size-4 shrink-0 text-[#8a96a3]" aria-hidden="true" />
                </Link>
              </li>
            ))}
          </ul>
        </section>
      )}
      <section aria-labelledby="found-items">
        <h2 id="found-items" className="mb-2 text-sm font-semibold">
          Items
        </h2>
        {items && items.length > 0 ? (
          <ul className="space-y-2.5">
            {items.map((item) => {
              const places = item.locations.filter((entry) => isPositive(entry.quantity));
              return (
                <li
                  key={item.inventoryItemId}
                  className="overflow-hidden rounded-2xl border border-[#dce2e8] bg-white"
                >
                  <div className="px-4 pb-2 pt-3">
                    <ItemFacts item={item} />
                  </div>
                  <ul className="divide-y divide-[#edf0f3] border-t border-[#edf0f3] text-sm">
                    {places.map((entry) => (
                      <li key={entry.locationId}>
                        <Link
                          to="/inventory/l/$locationId"
                          params={{ locationId: entry.locationId }}
                          className="flex min-h-11 items-center justify-between gap-3 px-4 py-2 active:bg-[#f5f7f9]"
                        >
                          <span className="min-w-0 break-words">{entry.path}</span>
                          <span className="shrink-0 font-semibold tabular-nums">
                            {quantityWithUnit(entry.quantity, item.unit)}
                          </span>
                        </Link>
                      </li>
                    ))}
                    {isPositive(item.unassignedQuantity) && (
                      <li className="flex min-h-11 items-center justify-between gap-3 px-4 py-2 text-[#174a75]">
                        Not put away yet
                        <span className="font-semibold tabular-nums">
                          {quantityWithUnit(item.unassignedQuantity, item.unit)}
                        </span>
                      </li>
                    )}
                    {places.length === 0 && !isPositive(item.unassignedQuantity) && (
                      <li className="px-4 py-2.5 text-[#566376]">None on hand</li>
                    )}
                  </ul>
                </li>
              );
            })}
          </ul>
        ) : (
          <p role="status" className="text-sm text-[#566376]">
            {loading ? "Looking…" : `No item matches "${query.trim()}".`}
          </p>
        )}
      </section>
      <CantFindIt query={query} onAsk={onAskAdmin} />
    </div>
  );
}

export function CabinetsBrowse({
  organizationId,
  focusSearch = false,
}: {
  organizationId: string;
  focusSearch?: boolean;
}) {
  const navigate = useNavigate();
  const [showRemoved, setShowRemoved] = useState(false);
  const [adding, setAdding] = useState(false);
  const [asking, setAsking] = useState<string | null>(null);
  const tree = useLocationTree(organizationId, showRemoved);
  const waiting = useStockSearch(organizationId, { unassignedOnly: true, limit: 50 });
  const search = useStockSearch(organizationId);
  const actions = useCabinetActions(organizationId);
  const nodes = tree.data ?? [];
  const storage = nodes.filter((node) => node.kind === "storage");
  const active = storage.filter((node) => node.active);
  const removed = storage.filter((node) => !node.active);
  const needle = search.query.trim().toLowerCase();
  const open = (locationId: string) =>
    navigate({ to: "/inventory/l/$locationId", params: { locationId } });

  return (
    <div className="space-y-4">
      <header className="pr-16">
        <h1 className="text-[1.7rem] font-semibold tracking-[-0.03em]">Cabinets</h1>
      </header>
      {focusSearch && (
        <p role="status" className="text-sm text-[#566376]">
          There's no camera to scan with here. Search for the location instead.
        </p>
      )}
      <SearchField
        id="cabinets-search"
        label="Find a location or item"
        value={search.query}
        onChange={search.setQuery}
        autoFocus={focusSearch}
      />
      {needle ? (
        <SearchResults
          query={search.query}
          locations={active.filter((node) => node.path.toLowerCase().includes(needle)).slice(0, 8)}
          items={search.rows}
          loading={search.loading}
          onAskAdmin={setAsking}
        />
      ) : (
        <>
          <PutAwayBanner count={waiting.rows?.length ?? 0} />
          {tree.isLoading && <StaffListSkeleton label="Loading locations" rows={4} />}
          {tree.error && (
            <StaffErrorState
              message={staffMessage(tree.error, "That didn't load.")}
              onRetry={() => void tree.refetch()}
            />
          )}
          {tree.data && active.length === 0 && (
            <div className="rounded-2xl border border-dashed border-[#b8c2cd] bg-white px-5 py-8 text-center">
              <p className="font-semibold">Start with a room or cabinet</p>
              <p className="mt-1 text-sm text-[#566376]">
                You can add shelves and bins inside it later.
              </p>
            </div>
          )}
          {active.length > 0 && <LocationTree nodes={active} />}
          {tree.data && (
            <button type="button" onClick={() => setAdding(true)} className={primaryClass}>
              <Plus className="size-5" aria-hidden="true" />
              Add location
            </button>
          )}
          {tree.data && (
            <button
              type="button"
              aria-expanded={showRemoved}
              onClick={() => setShowRemoved((value) => !value)}
              className="min-h-11 w-full text-sm font-semibold text-[#566376]"
            >
              {showRemoved ? "Hide removed locations" : "Show removed locations"}
            </button>
          )}
          {showRemoved && (
            <ul
              aria-label="Removed locations"
              className="divide-y divide-[#edf0f3] overflow-hidden rounded-2xl border border-[#dce2e8] bg-white"
            >
              {removed.map((node) => (
                <li key={node.id}>
                  <Link
                    to="/inventory/l/$locationId"
                    params={{ locationId: node.id }}
                    className="flex min-h-12 items-center px-4 py-2 text-[#4d5b6c]"
                  >
                    {node.path}
                  </Link>
                </li>
              ))}
              {removed.length === 0 && (
                <li className="px-4 py-3 text-sm text-[#566376]">No removed locations.</li>
              )}
            </ul>
          )}
        </>
      )}

      <CabinetSheet open={adding} onClose={() => setAdding(false)} title="Add a location">
        <AddLocationForm
          nodes={nodes}
          parentId={null}
          onCreate={actions.create}
          onPrint={(location) => actions.printLabels([location])}
          onOpen={(location) => void open(location.id)}
          onDone={() => setAdding(false)}
        />
      </CabinetSheet>
      <CabinetSheet
        open={asking !== null}
        onClose={() => setAsking(null)}
        title="Ask an admin to add an item"
      >
        <ItemRequestForm
          initialName={asking ?? ""}
          place={null}
          onSend={(input) => actions.requestItem({ locationId: null, ...input })}
          onDone={() => setAsking(null)}
        />
      </CabinetSheet>
    </div>
  );
}
