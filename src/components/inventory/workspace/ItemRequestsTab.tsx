import { useRef, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Link } from "@tanstack/react-router";
import { useServerFn } from "@tanstack/react-start";
import { AlertCircle, CheckCircle2 } from "lucide-react";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { useStockSearch, type StockSearch } from "@/components/cabinets/useCabinets";
import { formatCountDateTime } from "@/inventory/count-history";
import type { ItemRequestRow } from "@/inventory/item-requests";
import { cabinetsQueryKey, newRequestKey } from "@/inventory/staff-locations";
import { workspaceQueryKey } from "@/inventory/workspace";
import { listItemRequestsFn, resolveItemRequestFn } from "@/lib/inventory-locations.functions";

export const ITEM_REQUEST_LIMIT = 50;

export function useOpenItemRequests(organizationId: string, enabled = true) {
  const list = useServerFn(listItemRequestsFn);
  return useQuery({
    queryKey: [...workspaceQueryKey(organizationId), "item-requests", "open"],
    queryFn: () => list({ data: { organizationId, status: "open", limit: ITEM_REQUEST_LIMIT } }),
    enabled,
  });
}

type Resolving = { row: ItemRequestRow; outcome: "added" | "declined" };
export type ResolveInput = {
  inventoryItemId: string | null;
  addToLocation: boolean;
  note: string;
  requestKey: string;
};

// Phase 7G.1 (G1-D11): items Staff could not find. This never orders anything and creates no
// item by itself: an administrator links an existing item, creates one through the usual
// screens first, or declines with a reason.
export function ItemRequestsTab({
  organizationId,
  isOwner,
}: {
  organizationId: string;
  isOwner: boolean;
}) {
  const client = useQueryClient();
  const list = useServerFn(listItemRequestsFn);
  const resolve = useServerFn(resolveItemRequestFn);
  const open = useOpenItemRequests(organizationId);
  const all = useQuery({
    queryKey: [...workspaceQueryKey(organizationId), "item-requests", "all"],
    queryFn: () => list({ data: { organizationId, status: "all", limit: ITEM_REQUEST_LIMIT } }),
  });
  const [resolving, setResolving] = useState<Resolving | null>(null);
  const search = useStockSearch(organizationId, {
    locationId: resolving?.row.inventoryLocationId ?? undefined,
    enabled: resolving?.outcome === "added",
  });

  if (open.error)
    return (
      <Alert variant="destructive">
        <AlertCircle />
        <AlertTitle>Couldn't load item requests</AlertTitle>
        <AlertDescription>
          {open.error instanceof Error ? open.error.message : "Try again."}
        </AlertDescription>
      </Alert>
    );
  return (
    <>
      <ItemRequestsView
        open={open.data}
        resolved={(all.data ?? []).filter((row) => row.status !== "open")}
        isOwner={isOwner}
        onLink={(row) => {
          search.setQuery(row.requestedName);
          setResolving({ row, outcome: "added" });
        }}
        onDecline={(row) => setResolving({ row, outcome: "declined" })}
      />
      <Dialog open={resolving !== null} onOpenChange={(next) => !next && setResolving(null)}>
        <DialogContent className="max-h-[90dvh] overflow-y-auto">
          {resolving && (
            <ResolveRequestForm
              key={`${resolving.row.id}-${resolving.outcome}`}
              row={resolving.row}
              outcome={resolving.outcome}
              search={search}
              onCancel={() => setResolving(null)}
              onResolve={async (input) => {
                try {
                  await resolve({
                    data: {
                      organizationId,
                      requestId: resolving.row.id,
                      outcome: resolving.outcome,
                      ...input,
                    },
                  });
                } finally {
                  void client.invalidateQueries({ queryKey: workspaceQueryKey(organizationId) });
                  void client.invalidateQueries({ queryKey: cabinetsQueryKey(organizationId) });
                }
                setResolving(null);
              }}
            />
          )}
        </DialogContent>
      </Dialog>
    </>
  );
}

export function ItemRequestsView({
  open,
  resolved,
  isOwner,
  onLink,
  onDecline,
}: {
  open: ItemRequestRow[] | undefined;
  resolved: ItemRequestRow[];
  isOwner: boolean;
  onLink: (row: ItemRequestRow) => void;
  onDecline: (row: ItemRequestRow) => void;
}) {
  return (
    <div className="space-y-6" data-testid="item-requests">
      <section className="space-y-2">
        <h2 className="text-lg font-semibold">Item requests</h2>
        <p className="max-w-3xl text-sm text-muted-foreground">
          Items Staff looked for and could not find in inventory. These are not purchase requests.
          If the item is new, create it first
          {isOwner ? (
            <>
              {" "}
              on the{" "}
              <Link to="/inventory" search={{ tab: "items" }} className="font-medium underline">
                Items tab
              </Link>
              , or
            </>
          ) : (
            ""
          )}{" "}
          from the{" "}
          <Link to="/products" className="font-medium underline">
            Catalog
          </Link>
          , then come back and link it.
        </p>
      </section>
      {open === undefined ? (
        <p className="text-sm text-muted-foreground">Loading item requests…</p>
      ) : open.length === 0 ? (
        <div className="flex items-center gap-2 rounded-xl border bg-card px-4 py-3 text-sm">
          <CheckCircle2 className="h-4 w-4 text-primary" />
          No open item requests.
        </div>
      ) : (
        <ul className="grid gap-3 lg:grid-cols-2" aria-label="Open item requests">
          {open.map((row) => (
            <li key={row.id} className="space-y-3 rounded-xl border bg-card p-4">
              <div>
                <p className="break-words font-semibold">{row.requestedName}</p>
                {row.details && <p className="break-words text-sm">{row.details}</p>}
                <p className="mt-1 break-words text-sm text-muted-foreground">
                  {row.requestedByName ?? "A former member"} · {formatCountDateTime(row.createdAt)}
                  {row.locationPath && ` · for ${row.locationPath}`}
                </p>
              </div>
              <div className="flex flex-wrap gap-2">
                <Button size="sm" onClick={() => onLink(row)}>
                  Link an item
                </Button>
                <Button size="sm" variant="outline" onClick={() => onDecline(row)}>
                  Decline
                </Button>
              </div>
            </li>
          ))}
        </ul>
      )}
      {resolved.length > 0 && (
        <section className="space-y-2" aria-labelledby="resolved-item-requests">
          <h2 id="resolved-item-requests" className="text-lg font-semibold">
            Resolved
          </h2>
          <ul className="divide-y rounded-xl border bg-card">
            {resolved.map((row) => (
              <li key={row.id} className="px-4 py-3 text-sm">
                <div className="flex flex-wrap items-center gap-2">
                  <span className="break-words font-medium">{row.requestedName}</span>
                  <Badge variant={row.status === "added" ? "default" : "outline"}>
                    {row.status === "added" ? `Added: ${row.resolvedItemName}` : "Declined"}
                  </Badge>
                </div>
                <p className="break-words text-muted-foreground">
                  {row.resolvedByName ?? "A former member"}
                  {row.resolvedAt && ` · ${formatCountDateTime(row.resolvedAt)}`}
                  {row.resolutionNote && ` · “${row.resolutionNote}”`}
                </p>
              </li>
            ))}
          </ul>
        </section>
      )}
    </div>
  );
}

export function ResolveRequestForm({
  row,
  outcome,
  search,
  onCancel,
  onResolve,
}: {
  row: ItemRequestRow;
  outcome: "added" | "declined";
  search: StockSearch;
  onCancel: () => void;
  onResolve: (input: ResolveInput) => Promise<void>;
}) {
  const [itemId, setItemId] = useState<string | null>(null);
  const [addToLocation, setAddToLocation] = useState(row.inventoryLocationId !== null);
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const key = useRef(newRequestKey("resolve-item"));
  const adding = outcome === "added";
  const submit = async (event: React.FormEvent) => {
    event.preventDefault();
    if (busy) return;
    setBusy(true);
    setError("");
    try {
      await onResolve({
        inventoryItemId: adding ? itemId : null,
        addToLocation: adding && addToLocation,
        note: note.trim(),
        requestKey: key.current,
      });
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Could not save.");
      setBusy(false);
    }
  };
  return (
    <form onSubmit={submit} className="space-y-4">
      <DialogHeader>
        <DialogTitle className="break-words">
          {adding ? "Link an item to" : "Decline"} “{row.requestedName}”
        </DialogTitle>
        <DialogDescription>
          {adding
            ? "Choose the inventory item Staff meant. This changes no stock."
            : "The person who asked sees your reason."}
        </DialogDescription>
      </DialogHeader>
      {adding && (
        <div className="space-y-2">
          <Label htmlFor="link-item-search">Inventory item</Label>
          <Input
            id="link-item-search"
            type="search"
            value={search.query}
            onChange={(event) => search.setQuery(event.target.value)}
          />
          <ul
            role="radiogroup"
            aria-label="Matching items"
            className="max-h-60 divide-y overflow-y-auto rounded-md border"
          >
            {search.rows?.map((item) => (
              <li key={item.inventoryItemId} role="none">
                <label className="flex cursor-pointer items-center gap-3 px-3 py-2 text-sm hover:bg-muted">
                  <input
                    type="radio"
                    name="link-item"
                    checked={itemId === item.inventoryItemId}
                    onChange={() => setItemId(item.inventoryItemId)}
                  />
                  <span className="min-w-0">
                    <span className="block break-words font-medium">{item.name}</span>
                    <span className="block text-xs text-muted-foreground">
                      {[item.sku, item.manufacturer, item.unit].filter(Boolean).join(" · ")}
                    </span>
                  </span>
                </label>
              </li>
            ))}
            {!search.rows?.length && (
              <li role="none" className="px-3 py-3 text-sm text-muted-foreground">
                {search.loading ? "Searching…" : "No active item matches."}
              </li>
            )}
          </ul>
          {row.inventoryLocationId && (
            <label className="flex items-center gap-2 text-sm">
              <input
                type="checkbox"
                checked={addToLocation}
                onChange={(event) => setAddToLocation(event.target.checked)}
              />
              <span className="min-w-0 break-words">Also list it in {row.locationPath}</span>
            </label>
          )}
        </div>
      )}
      <div className="space-y-2">
        <Label htmlFor="resolve-note">{adding ? "Note (optional)" : "Reason"}</Label>
        <Textarea
          id="resolve-note"
          value={note}
          maxLength={500}
          onChange={(event) => setNote(event.target.value)}
        />
      </div>
      {error && (
        <p role="alert" className="text-sm text-destructive">
          {error}
        </p>
      )}
      <DialogFooter>
        <Button type="button" variant="outline" disabled={busy} onClick={onCancel}>
          Cancel
        </Button>
        <Button disabled={busy || (adding ? !itemId : !note.trim())}>
          {adding ? "Mark added" : "Decline request"}
        </Button>
      </DialogFooter>
    </form>
  );
}
