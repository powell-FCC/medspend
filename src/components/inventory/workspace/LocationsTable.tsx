import { Link } from "@tanstack/react-router";
import { Archive, ArchiveRestore, Lock, MoreHorizontal, Pencil } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import {
  canArchiveWorkspaceLocation,
  countAgeLabel,
  formatWorkspaceDate,
} from "@/inventory/workspace";
import type { WorkspaceLocation } from "@/types/inventory-workspace";

// From md up the rows are a grid: 50.5rem of columns, 5.25rem of gaps and 2rem of padding,
// so 57.75rem in all. That fits a 1024px viewport. Below it the grid scrolls inside the panel
// (like the Items and Stock tables), never the page. Phones keep the card layout.
const columns =
  "md:grid md:grid-cols-[minmax(10rem,2fr)_5.5rem_5.5rem_5.5rem_minmax(9rem,1.5fr)_5.5rem_7rem_2.5rem] md:items-center md:gap-3";
const gridMinWidth = "md:min-w-[57.75rem]";

// Unassigned first and visibly a system location; physical locations after it. Every value
// is factual: there is no count cadence, so no fresh, due or overdue.
export function LocationsTable({
  locations,
  canManage,
  pathOf = (_, name) => name,
  now,
  onRename,
  onArchive,
  onRestore,
}: {
  locations: WorkspaceLocation[];
  canManage: boolean;
  // Where a location sits, "First Team ATR › Cabinet A"; the rows are ordered by it.
  pathOf?: (locationId: string, name: string) => string;
  now?: Date;
  onRename?: (location: WorkspaceLocation) => void;
  onArchive?: (location: WorkspaceLocation) => void;
  onRestore?: (location: WorkspaceLocation) => void;
}) {
  if (!locations.length)
    return (
      <div className="rounded-xl border border-dashed bg-card px-6 py-12 text-center text-sm text-muted-foreground">
        No locations match this filter.
      </div>
    );
  // Unassigned first, then active before archived, each in path order.
  const group = (location: WorkspaceLocation) =>
    location.kind === "unassigned" ? 0 : location.active ? 1 : 2;
  const ordered = locations
    .map((location) => ({ location, path: pathOf(location.id, location.name) }))
    .sort(
      (a, b) =>
        group(a.location) - group(b.location) ||
        a.path.localeCompare(b.path, undefined, { numeric: true, sensitivity: "base" }),
    );
  return (
    <div
      className="overflow-x-auto rounded-xl border bg-card"
      data-testid="locations-table"
      role="region"
      aria-label="Locations"
      tabIndex={0}
    >
      <div className={gridMinWidth}>
        <div
          className={`hidden border-b px-4 py-2 text-xs font-medium text-muted-foreground ${columns}`}
          aria-hidden="true"
        >
          <span>Location</span>
          <span>Status</span>
          <span>Items stocked</span>
          <span>Countable</span>
          <span>Last counted</span>
          <span>Active labels</span>
          <span>Last label issued</span>
          <span />
        </div>
        <ul className="divide-y">
          {ordered.map(({ location, path }) =>
            location.kind === "unassigned" ? (
              <li
                key={location.id}
                data-location-kind="unassigned"
                className={`bg-muted/40 px-4 py-3 ${columns}`}
              >
                <div className="flex min-w-0 flex-wrap items-center gap-2">
                  <Link
                    to="/inventory/locations/$locationId"
                    params={{ locationId: location.id }}
                    className="break-words font-medium hover:underline"
                  >
                    {location.name}
                  </Link>
                  <Badge variant="secondary" className="gap-1">
                    <Lock className="h-3 w-3" />
                    System
                  </Badge>
                </div>
                <p className="mt-1 text-xs text-muted-foreground md:col-span-7 md:mt-0">
                  Not assigned to a physical storage location · {location.stockedItemCount} item
                  {location.stockedItemCount === 1 ? "" : "s"} · Not counted or labeled
                </p>
              </li>
            ) : (
              <StorageRow
                key={location.id}
                location={location}
                path={path}
                canManage={canManage}
                now={now}
                onRename={onRename}
                onArchive={onArchive}
                onRestore={onRestore}
              />
            ),
          )}
        </ul>
      </div>
    </div>
  );
}

function Stat({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <div className="flex justify-between gap-2 text-sm md:block">
      <span className="text-xs text-muted-foreground md:hidden">{label}</span>
      <span className="text-right tabular-nums md:text-left">{children}</span>
    </div>
  );
}

function StorageRow({
  location,
  path,
  canManage,
  now,
  onRename,
  onArchive,
  onRestore,
}: {
  location: WorkspaceLocation;
  path: string;
  canManage: boolean;
  now?: Date;
  onRename?: (location: WorkspaceLocation) => void;
  onArchive?: (location: WorkspaceLocation) => void;
  onRestore?: (location: WorkspaceLocation) => void;
}) {
  const archive = canArchiveWorkspaceLocation(location);
  const age = countAgeLabel(location, now);
  return (
    <li data-location-kind="storage" className={`space-y-1.5 px-4 py-3 md:space-y-0 ${columns}`}>
      <div className="flex min-w-0 flex-wrap items-center gap-2">
        <Link
          to="/inventory/locations/$locationId"
          params={{ locationId: location.id }}
          className={`break-words font-medium hover:underline ${location.active ? "" : "text-muted-foreground"}`}
        >
          {path}
        </Link>
        <span className="md:hidden">
          <Badge variant={location.active ? "outline" : "secondary"}>
            {location.active ? "Active" : "Archived"}
          </Badge>
        </span>
      </div>
      <div className="hidden md:block">
        <Badge variant={location.active ? "outline" : "secondary"}>
          {location.active ? "Active" : "Archived"}
        </Badge>
      </div>
      <Stat label="Items stocked">{location.stockedItemCount}</Stat>
      <Stat label="Countable">{location.countableItemCount ?? 0}</Stat>
      <Stat label="Last counted">
        <span className="block">{age}</span>
        {location.lastCountedAt && (
          <span className="block text-xs text-muted-foreground">
            {formatWorkspaceDate(location.lastCountedAt)}
            {location.lastCountedByName ? ` · ${location.lastCountedByName}` : ""}
          </span>
        )}
      </Stat>
      <Stat label="Active labels">{location.activeLabelCount ?? 0}</Stat>
      <Stat label="Last label issued">{formatWorkspaceDate(location.lastLabelIssuedAt)}</Stat>
      <div className="flex justify-end">
        {canManage && (
          <DropdownMenu>
            <DropdownMenuTrigger asChild>
              <Button size="icon" variant="ghost" aria-label={`Actions for ${location.name}`}>
                <MoreHorizontal className="h-4 w-4" />
              </Button>
            </DropdownMenuTrigger>
            <DropdownMenuContent align="end">
              <DropdownMenuItem onClick={() => onRename?.(location)}>
                <Pencil className="mr-2 h-3.5 w-3.5" />
                Rename
              </DropdownMenuItem>
              {location.active ? (
                <DropdownMenuItem
                  disabled={!archive.allowed}
                  title={archive.reason}
                  onClick={() => archive.allowed && onArchive?.(location)}
                >
                  <Archive className="mr-2 h-3.5 w-3.5" />
                  {archive.allowed ? "Archive" : "Archive (move stock out first)"}
                </DropdownMenuItem>
              ) : (
                <DropdownMenuItem onClick={() => onRestore?.(location)}>
                  <ArchiveRestore className="mr-2 h-3.5 w-3.5" />
                  Restore
                </DropdownMenuItem>
              )}
            </DropdownMenuContent>
          </DropdownMenu>
        )}
      </div>
    </li>
  );
}
