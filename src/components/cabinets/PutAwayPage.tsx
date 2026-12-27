import { Link } from "@tanstack/react-router";
import { CheckCircle2, ChevronRight } from "lucide-react";
import { useState } from "react";
import { StaffErrorState, StaffListSkeleton } from "@/components/staff/StaffStates";
import { quantityWithUnit, type StockSearchRow } from "@/inventory/staff-locations";
import { putAwayNotice } from "./CabinetHome";
import { ItemFacts, PutAwayForm, SearchField } from "./item-forms";
import { CabinetSheet } from "./sheet";
import { useCabinetActions, useLocationTree, useStockSearch } from "./useCabinets";

const SEARCH_FROM = 8;

export function WaitingItems({
  rows,
  onChoose,
}: {
  rows: StockSearchRow[];
  onChoose: (row: StockSearchRow) => void;
}) {
  return (
    <ul
      aria-label="Items not put away yet"
      className="divide-y divide-[#edf0f3] overflow-hidden rounded-2xl border border-[#dce2e8] bg-white"
    >
      {rows.map((row) => (
        <li key={row.inventoryItemId}>
          <button
            type="button"
            onClick={() => onChoose(row)}
            className="flex min-h-16 w-full items-center gap-3 px-4 py-2.5 text-left active:bg-[#f5f7f9]"
          >
            <span className="min-w-0 flex-1">
              <ItemFacts item={row} />
              {row.locations.length > 0 && (
                <span className="block break-words text-xs text-[#566376]">
                  Kept in {row.locations.map((entry) => entry.path).join(", ")}
                </span>
              )}
            </span>
            <span className="shrink-0 font-semibold tabular-nums">
              {quantityWithUnit(row.unassignedQuantity, row.unit)}
            </span>
            <ChevronRight className="size-4 shrink-0 text-[#8a96a3]" aria-hidden="true" />
          </button>
        </li>
      ))}
    </ul>
  );
}

export function PutAwayPage({ organizationId }: { organizationId: string }) {
  const [chosen, setChosen] = useState<StockSearchRow | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const search = useStockSearch(organizationId, { unassignedOnly: true, limit: 50 });
  const tree = useLocationTree(organizationId);
  const actions = useCabinetActions(organizationId);
  const rows = search.rows;
  const hasLocations = tree.data?.some((node) => node.kind === "storage" && node.active);
  return (
    <div className="space-y-4">
      <header className="pr-14">
        <Link
          to="/inventory/l"
          className="-ml-1 inline-flex min-h-11 items-center px-1 text-sm font-medium text-[#a84300]"
        >
          Cabinets
        </Link>
        <h1 className="text-[1.6rem] font-semibold leading-tight tracking-[-0.03em]">Put away</h1>
        <p className="mt-0.5 text-sm text-[#566376]">Delivered items that need a place.</p>
      </header>
      {notice && (
        <p
          role="status"
          className="rounded-xl bg-[#e8f6ee] px-3.5 py-2.5 text-sm font-medium text-[#1d5b38]"
        >
          {notice}
        </p>
      )}
      {((rows?.length ?? 0) >= SEARCH_FROM || search.query) && (
        <SearchField
          id="put-away-search"
          label="Find an item"
          value={search.query}
          onChange={search.setQuery}
        />
      )}
      {search.error && <StaffErrorState message={search.error} onRetry={search.refetch} />}
      {!rows && search.loading && <StaffListSkeleton label="Loading items" rows={4} />}
      {rows && rows.length > 0 && (
        <WaitingItems
          rows={rows}
          onChoose={(row) => {
            setNotice(null);
            setChosen(row);
          }}
        />
      )}
      {rows?.length === 0 && (
        <div className="rounded-2xl border border-dashed border-[#b8c2cd] bg-white px-5 py-8 text-center">
          <CheckCircle2 className="mx-auto size-8 text-[#1d7a46]" aria-hidden="true" />
          <p className="mt-2 font-semibold">
            {search.query.trim() ? "No waiting item matches." : "Everything is put away"}
          </p>
        </div>
      )}
      <CabinetSheet
        open={chosen !== null}
        onClose={() => setChosen(null)}
        title={chosen ? `Put away ${chosen.name}` : "Put away"}
      >
        {chosen && tree.data && hasLocations && (
          <PutAwayForm
            key={chosen.inventoryItemId}
            item={chosen}
            nodes={tree.data}
            initialLocationId={null}
            onPutAway={async (input) => {
              const result = await actions.putAway({
                inventoryItemId: chosen.inventoryItemId,
                ...input,
              });
              setChosen(null);
              setNotice(putAwayNotice(result));
            }}
          />
        )}
        {chosen && tree.data && !hasLocations && (
          <p className="text-sm text-[#344256]">
            Add a room or cabinet first.{" "}
            <Link to="/inventory/l" className="font-semibold text-[#a84300]">
              Go to Cabinets
            </Link>
          </p>
        )}
      </CabinetSheet>
    </div>
  );
}
