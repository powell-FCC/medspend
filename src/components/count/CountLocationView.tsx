import { useQuery } from "@tanstack/react-query";
import { useServerFn } from "@tanstack/react-start";
import { useState, type ReactNode } from "react";
import { countErrorKind, nextPinnedCountPage, type PinnedCountPage } from "@/inventory/count";
import { getCountLocationFn, previewCountFn, submitCountFn } from "@/lib/inventory-count.functions";
import { InventoryCountForm } from "@/components/count/InventoryCountForm";
import { CountUnavailable } from "@/components/count/CountUnavailable";
import { StaffErrorState, StaffListSkeleton } from "@/components/staff/StaffStates";

// Loads one location's count page for the active organization and runs the form. The form
// keeps the page it started from: a background refetch never changes its entries or the
// versions it saves against, so stock moved mid-count is still rejected as stale. Reloading
// (after a stale rejection) fetches fresh quantities and versions and starts a new form.
export function CountLocationView({
  organizationId,
  locationId,
  path,
  notice,
  onSaved,
  onDone,
  backLabel,
}: {
  organizationId: string;
  locationId: string;
  path?: string;
  notice?: ReactNode;
  onSaved?: () => void;
  // Where to go after the count, or instead of it.
  onDone: () => void;
  backLabel: string;
}) {
  const getPage = useServerFn(getCountLocationFn);
  const submit = useServerFn(submitCountFn);
  const preview = useServerFn(previewCountFn);
  const query = useQuery({
    queryKey: ["count-location", organizationId, locationId],
    queryFn: () => getPage({ data: { organizationId, locationId } }),
    staleTime: 0,
    gcTime: 0,
    refetchOnWindowFocus: false,
    retry: false,
  });
  const [pinned, setPinned] = useState<PinnedCountPage | null>(null);
  const [reloadRequestedAt, setReloadRequestedAt] = useState<number | null>(null);
  const next = nextPinnedCountPage(
    pinned,
    { page: query.data, loadedAt: query.dataUpdatedAt },
    reloadRequestedAt,
  );
  if (next !== pinned) {
    setPinned(next);
    setReloadRequestedAt(null);
  }
  const reload = () => {
    setReloadRequestedAt(Date.now());
    void query.refetch();
  };

  if (!next) {
    if (query.error) {
      const message =
        query.error instanceof Error ? query.error.message : "Could not load this location.";
      if (countErrorKind(message) === "unavailable" || countErrorKind(message) === "forbidden") {
        return (
          <CountUnavailable
            message="This location isn't in use right now."
            onBack={onDone}
            backLabel={backLabel}
          />
        );
      }
      return <StaffErrorState message={message} onRetry={reload} />;
    }
    return <StaffListSkeleton label="Loading this location's items" rows={4} />;
  }

  return (
    <InventoryCountForm
      key={next.loadedAt}
      page={next.page}
      path={path}
      notice={notice}
      onSubmit={async (lines, requestKey, lineNotes) => {
        const summary = await submit({
          data: { organizationId, locationId, lines, requestKey, lineNotes },
        });
        onSaved?.();
        return summary;
      }}
      onPreview={(lines) => preview({ data: { organizationId, locationId, lines } })}
      onReload={reload}
      onDone={onDone}
      backLabel={backLabel}
    />
  );
}
