import { keepPreviousData, useQuery, useQueryClient } from "@tanstack/react-query";
import { useServerFn } from "@tanstack/react-start";
import { useEffect, useRef, useState } from "react";
import {
  printableLabelsHtml,
  printHtml,
  qrLabelSvg,
  type PrintableLabel,
} from "@/inventory/labels";
import { countLabelUrl } from "@/inventory/count";
import { publicAppOrigin } from "@/inventory/public-origin";
import { cabinetsQueryKey, staffMessage, type LocationType } from "@/inventory/staff-locations";
import { workspaceQueryKey } from "@/inventory/workspace";
import { issueLocationLabelFn } from "@/lib/inventory-count.functions";
import {
  addLocationItemsFn,
  bringBackLocationFn,
  createLocationFn,
  getLocationHomeFn,
  listLocationEventsFn,
  listLocationTreeFn,
  moveLocationFn,
  putAwayStockFn,
  removeLocationFn,
  removeLocationItemFn,
  requestItemFn,
  searchStockFn,
  updateLocationFn,
} from "@/lib/inventory-locations.functions";
import {
  setReplenishmentRuleEnabledFn,
  setReplenishmentRuleFn,
} from "@/lib/inventory-replenishment.functions";
import type { StockSearch } from "./item-forms";

export type { StockSearch };

const LOAD_FAILED = "That didn't load. Try again.";

export function useLocationTree(organizationId: string, includeArchived = false) {
  const list = useServerFn(listLocationTreeFn);
  return useQuery({
    queryKey: [...cabinetsQueryKey(organizationId), "tree", includeArchived],
    queryFn: () => list({ data: { organizationId, includeArchived } }),
  });
}

export function useLocationHome(organizationId: string, locationId: string) {
  const get = useServerFn(getLocationHomeFn);
  return useQuery({
    queryKey: [...cabinetsQueryKey(organizationId), "home", locationId],
    queryFn: () => get({ data: { organizationId, locationId } }),
    retry: false,
  });
}

export function useLocationEvents(organizationId: string, locationId: string, enabled: boolean) {
  const list = useServerFn(listLocationEventsFn);
  return useQuery({
    queryKey: [...cabinetsQueryKey(organizationId), "events", locationId],
    queryFn: () => list({ data: { organizationId, locationId, limit: 10 } }),
    enabled,
  });
}

export function useStockSearch(
  organizationId: string,
  options: {
    locationId?: string;
    unassignedOnly?: boolean;
    limit?: number;
    enabled?: boolean;
  } = {},
): StockSearch & { refetch: () => void } {
  const [query, setQuery] = useState("");
  const [settled, setSettled] = useState("");
  useEffect(() => {
    const timer = window.setTimeout(() => setSettled(query.trim()), 250);
    return () => window.clearTimeout(timer);
  }, [query]);
  const search = useServerFn(searchStockFn);
  const { locationId, unassignedOnly = false, limit = 25, enabled = true } = options;
  const result = useQuery({
    queryKey: [
      ...cabinetsQueryKey(organizationId),
      "search",
      locationId ?? null,
      unassignedOnly,
      limit,
      settled,
    ],
    queryFn: () =>
      search({ data: { organizationId, query: settled, locationId, unassignedOnly, limit } }),
    placeholderData: keepPreviousData,
    enabled,
  });
  return {
    query,
    setQuery,
    rows: result.data,
    loading: result.isFetching,
    error: result.error ? staffMessage(result.error, LOAD_FAILED) : null,
    refetch: () => void result.refetch(),
  };
}

// One item with everywhere it is kept, for its sheet.
export function useItemStock(
  organizationId: string,
  item: { inventoryItemId: string; name: string } | null,
) {
  const search = useServerFn(searchStockFn);
  return useQuery({
    queryKey: [...cabinetsQueryKey(organizationId), "item", item?.inventoryItemId],
    queryFn: async () => {
      const rows = await search({
        data: { organizationId, query: item!.name.slice(0, 100), limit: 50 },
      });
      return rows.find((row) => row.inventoryItemId === item!.inventoryItemId) ?? null;
    },
    enabled: item !== null,
  });
}

// Every Cabinets write. Each refreshes the Staff screens and the Admin workspace.
export function useCabinetActions(organizationId: string) {
  const client = useQueryClient();
  const create = useServerFn(createLocationFn);
  const update = useServerFn(updateLocationFn);
  const move = useServerFn(moveLocationFn);
  const remove = useServerFn(removeLocationFn);
  const bringBack = useServerFn(bringBackLocationFn);
  const addItems = useServerFn(addLocationItemsFn);
  const removeItem = useServerFn(removeLocationItemFn);
  const putAway = useServerFn(putAwayStockFn);
  const requestItem = useServerFn(requestItemFn);
  const issue = useServerFn(issueLocationLabelFn);
  const setRule = useServerFn(setReplenishmentRuleFn);
  const setRuleEnabled = useServerFn(setReplenishmentRuleEnabledFn);
  const lastPrint = useRef<string | null>(null);
  const made = useRef(new Map<string, PrintableLabel>());

  const refresh = async () => {
    await Promise.all([
      client.invalidateQueries({ queryKey: cabinetsQueryKey(organizationId) }),
      client.invalidateQueries({ queryKey: workspaceQueryKey(organizationId) }),
    ]);
  };
  const saved = async <T>(work: Promise<T>): Promise<T> => {
    try {
      return await work;
    } finally {
      // Also after a refusal: it usually means the screen was out of date.
      void refresh();
    }
  };

  return {
    refresh,
    create: (input: {
      name: string;
      locationType: LocationType;
      parentId: string | null;
      requestKey: string;
    }) => saved(create({ data: { organizationId, ...input } })),
    update: (
      locationId: string,
      input: { name: string; description: string | null; locationType: LocationType },
    ) => saved(update({ data: { organizationId, locationId, ...input } })),
    move: (locationId: string, parentId: string | null) =>
      saved(move({ data: { organizationId, locationId, parentId } })),
    remove: (locationId: string, destinationId: string | null, requestKey: string) =>
      saved(remove({ data: { organizationId, locationId, destinationId, requestKey } })),
    bringBack: (locationId: string) => saved(bringBack({ data: { organizationId, locationId } })),
    addItems: (locationId: string, inventoryItemIds: string[]) =>
      saved(addItems({ data: { organizationId, locationId, inventoryItemIds } })),
    removeItem: (locationId: string, inventoryItemId: string, disableRule: boolean) =>
      saved(removeItem({ data: { organizationId, locationId, inventoryItemId, disableRule } })),
    putAway: (input: {
      inventoryItemId: string;
      toLocationId: string;
      quantity: string;
      requestKey: string;
    }) => saved(putAway({ data: { organizationId, ...input } })),
    requestItem: (input: {
      locationId: string | null;
      requestedName: string;
      details: string;
      requestKey: string;
    }) => saved(requestItem({ data: { organizationId, ...input } })),
    setLevels: (input: {
      inventoryItemId: string;
      locationId: string;
      minimumQuantity: number;
      targetQuantity: number;
      expectedUpdatedAt: string | null;
    }) => saved(setRule({ data: { organizationId, ...input } })),
    setLevelsEnabled: (ruleId: string, enabled: boolean, expectedUpdatedAt: string) =>
      saved(setRuleEnabled({ data: { organizationId, ruleId, enabled, expectedUpdatedAt } })),
    // Makes one new label per location, then prints them on one page.
    async printLabels(locations: Array<{ id: string; name: string; path: string }>) {
      try {
        for (const location of locations) {
          // A retry after a failure part-way reuses the labels already made.
          if (made.current.has(location.id)) continue;
          const { token } = await issue({ data: { organizationId, locationId: location.id } });
          made.current.set(location.id, {
            name: location.name,
            within: location.path.slice(0, -location.name.length).replace(/ › $/, "") || undefined,
            svg: await qrLabelSvg(countLabelUrl(publicAppOrigin(), token)),
          });
        }
      } finally {
        void refresh();
      }
      lastPrint.current = printableLabelsHtml(
        locations.map((location) => made.current.get(location.id)!),
      );
      made.current.clear();
      printHtml(lastPrint.current);
    },
    reprint() {
      if (lastPrint.current) printHtml(lastPrint.current);
    },
  };
}
