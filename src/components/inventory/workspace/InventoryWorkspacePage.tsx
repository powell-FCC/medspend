import { useQuery } from "@tanstack/react-query";
import { useServerFn } from "@tanstack/react-start";
import { AlertCircle } from "lucide-react";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { useActiveOrg } from "@/hooks/use-active-org";
import {
  inventoryWorkspaceAccess,
  workspaceQueryKey,
  type WorkspaceTab,
} from "@/inventory/workspace";
import { getCountReviewSummaryFn } from "@/lib/inventory-review.functions";
import { ActivityPanel } from "./ActivityPanel";
import { CountHistoryPanel } from "./CountHistoryPanel";
import { CountReviewTab } from "./CountReviewTab";
import { InventoryOverviewTab } from "./InventoryOverviewTab";
import { ItemsTab } from "./ItemsTab";
import { LocationsTab } from "./LocationsTab";
import { ITEM_REQUEST_LIMIT, ItemRequestsTab, useOpenItemRequests } from "./ItemRequestsTab";
import { ReplenishmentTab } from "./ReplenishmentTab";

// Phase 7B.1 Inventory workspace. Since 7G.1 owners and admins run locations, labels, moves and
// replenishment; only owners edit items or adjust quantities. Overview (7B.4), Counts (7B.2) and Activity (7B.3: transfers and manual
// adjustments) are read-only for both. Replenishment (7D): rules and a prefilled Move Stock.
// Item requests (7G.1): what Staff could not find. Review (7G.4): owners and admins approve or send back
// large count differences. /inventory opens on Overview.
export function InventoryWorkspacePage({
  tab,
  onTabChange,
}: {
  tab: WorkspaceTab;
  onTabChange: (tab: WorkspaceTab) => void;
}) {
  const { active, loading } = useActiveOrg();
  const access = inventoryWorkspaceAccess(active?.role);
  const getReviewSummary = useServerFn(getCountReviewSummaryFn);
  const reviewSummary = useQuery({
    queryKey: [...workspaceQueryKey(active?.organizationId ?? ""), "count-review", "summary"],
    queryFn: () => getReviewSummary({ data: { organizationId: active!.organizationId } }),
    enabled: Boolean(active && access.canRead),
  });
  const pendingReviews = reviewSummary.data?.pending ?? 0;
  const openRequests =
    useOpenItemRequests(active?.organizationId ?? "", Boolean(active && access.canRead)).data
      ?.length ?? 0;
  if (loading)
    return (
      <div className="mx-auto max-w-7xl px-5 py-12 text-center text-sm text-muted-foreground sm:px-8">
        Loading inventory...
      </div>
    );
  if (!active || !access.canRead)
    return (
      <div className="mx-auto max-w-3xl px-6 py-16">
        <Alert variant="destructive">
          <AlertCircle />
          <AlertTitle>Owner or admin access required</AlertTitle>
          <AlertDescription>
            Only organization owners and admins can view inventory.
          </AlertDescription>
        </Alert>
      </div>
    );
  return (
    <div className="mx-auto max-w-7xl px-5 py-8 sm:px-8" data-page="inventory">
      <div className="flex flex-wrap items-center gap-2">
        <p className="text-sm font-medium text-primary">
          {access.canManage ? "Owner workspace" : "Admin workspace"}
        </p>
      </div>
      <h1 className="mt-1 text-3xl font-semibold tracking-tight">Inventory</h1>
      <p className="mt-2 text-sm text-muted-foreground">
        {access.canManage
          ? "Manage supplies and where they are kept."
          : "Manage where supplies are kept, move stock and review counts. Only owners edit items or adjust quantities."}
      </p>
      <Tabs
        value={tab}
        onValueChange={(value) => onTabChange(value as WorkspaceTab)}
        className="mt-6"
      >
        {/* Eight tabs are wider than a phone. The strip scrolls inside its own box so the page
            never does; where it fits, nothing changes. */}
        <div className="max-w-full overflow-x-auto" data-testid="inventory-tabs-scroller">
          <TabsList>
            <TabsTrigger value="overview">Overview</TabsTrigger>
            <TabsTrigger value="items">Items</TabsTrigger>
            <TabsTrigger value="locations">Locations</TabsTrigger>
            <TabsTrigger value="replenishment">Replenishment</TabsTrigger>
            <TabsTrigger value="counts">Counts</TabsTrigger>
            <TabsTrigger value="review">
              Review
              {pendingReviews > 0 && (
                <span
                  className="ml-1.5 rounded-full bg-primary px-1.5 text-xs tabular-nums text-primary-foreground"
                  data-testid="review-tab-count"
                  aria-label={`${pendingReviews} awaiting review`}
                >
                  {pendingReviews}
                </span>
              )}
            </TabsTrigger>
            <TabsTrigger value="requests">
              Item requests
              {openRequests > 0 && (
                <span
                  className="ml-1.5 rounded-full bg-primary px-1.5 text-xs tabular-nums text-primary-foreground"
                  data-testid="requests-tab-count"
                  aria-label={`${openRequests} open`}
                >
                  {openRequests >= ITEM_REQUEST_LIMIT ? `${ITEM_REQUEST_LIMIT}+` : openRequests}
                </span>
              )}
            </TabsTrigger>
            <TabsTrigger value="activity">Activity</TabsTrigger>
          </TabsList>
        </div>
        <TabsContent value="overview" className="mt-4">
          <InventoryOverviewTab organizationId={active.organizationId} />
        </TabsContent>
        <TabsContent value="items" className="mt-4">
          <ItemsTab
            organizationId={active.organizationId}
            canManage={access.canManage}
            canMove={access.canOperate}
          />
        </TabsContent>
        <TabsContent value="locations" className="mt-4">
          <LocationsTab organizationId={active.organizationId} canManage={access.canOperate} />
        </TabsContent>
        <TabsContent value="replenishment" className="mt-4">
          <ReplenishmentTab organizationId={active.organizationId} canManage={access.canOperate} />
        </TabsContent>
        <TabsContent value="counts" className="mt-4">
          <CountHistoryPanel organizationId={active.organizationId} />
        </TabsContent>
        <TabsContent value="review" className="mt-4">
          <CountReviewTab organizationId={active.organizationId} />
        </TabsContent>
        <TabsContent value="requests" className="mt-4">
          <ItemRequestsTab organizationId={active.organizationId} isOwner={access.canManage} />
        </TabsContent>
        <TabsContent value="activity" className="mt-4">
          <ActivityPanel organizationId={active.organizationId} />
        </TabsContent>
      </Tabs>
    </div>
  );
}
