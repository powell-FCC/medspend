import { useQuery } from "@tanstack/react-query";
import { useServerFn } from "@tanstack/react-start";
import { workspaceQueryKey } from "@/inventory/workspace";
import { listLocationTreeFn } from "@/lib/inventory-locations.functions";

// Two cabinets may both have a "Shelf 1" (Phase 7G.1), so the workspace names a location by
// its path: "First Team ATR › Cabinet A › Shelf 1". Falls back to the plain name.
export function useLocationPaths(organizationId: string) {
  const list = useServerFn(listLocationTreeFn);
  const tree = useQuery({
    queryKey: [...workspaceQueryKey(organizationId), "location-tree"],
    queryFn: () => list({ data: { organizationId, includeArchived: true } }),
  });
  const paths = new Map(tree.data?.map((node) => [node.id, node.path]));
  return {
    nodes: tree.data ?? [],
    pathOf: (locationId: string, name: string) => paths.get(locationId) ?? name,
  };
}
