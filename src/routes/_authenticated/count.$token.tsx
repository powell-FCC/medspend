import { createFileRoute, useNavigate } from "@tanstack/react-router";
import { useQuery } from "@tanstack/react-query";
import { useServerFn } from "@tanstack/react-start";
import { useEffect } from "react";
import { useActiveOrg } from "@/hooks/use-active-org";
import { availableLabel, labelUnavailableMessage, removedLocation } from "@/inventory/count";
import { resolveCountLabelFn } from "@/lib/inventory-count.functions";
import { CountUnavailable } from "@/components/count/CountUnavailable";
import { StaffListSkeleton } from "@/components/staff/StaffStates";

export const Route = createFileRoute("/_authenticated/count/$token")({
  head: () => ({
    meta: [{ title: "Inventory count — MedSpend" }, { name: "robots", content: "noindex" }],
  }),
  component: CountLabel,
});

// A scanned QR label. The server resolves the token only for active members of its
// organization; this page then makes that organization active (the person is a member of
// it) and opens what is inside the location, in place of itself. Everyone else sees the same
// generic message.
function CountLabel() {
  const { token } = Route.useParams();
  const navigate = useNavigate();
  const { active, memberships, setActiveOrgId } = useActiveOrg();
  const resolve = useServerFn(resolveCountLabelFn);
  const resolution = useQuery({
    queryKey: ["count-label", token],
    queryFn: () => resolve({ data: { token } }),
    staleTime: 0,
    gcTime: 0,
    retry: false,
  });
  const resolved = availableLabel(resolution.data);
  // A removed location still opens for members: its page says so and offers to bring it back.
  const place = resolved ?? removedLocation(resolution.data);
  const member = place && memberships.some((m) => m.organizationId === place.organizationId);

  useEffect(() => {
    if (!place || !member) return;
    if (active?.organizationId !== place.organizationId) setActiveOrgId(place.organizationId);
    else
      void navigate({
        to: "/inventory/l/$locationId",
        params: { locationId: place.locationId },
        replace: true,
      });
  }, [place, member, active?.organizationId, setActiveOrgId, navigate]);

  const back = () =>
    navigate({ to: active?.role === "staff" || !active ? "/staff" : "/dashboard" });

  if (resolution.isLoading)
    return <StaffListSkeleton label="Opening this inventory location" rows={3} />;
  if (resolution.error) {
    return (
      <CountUnavailable
        message="We couldn't open this label. Check your connection and scan it again."
        onBack={back}
      />
    );
  }
  if (!resolution.data) return null;
  if (!place || !member) {
    const status = resolution.data.status === "available" ? "unavailable" : resolution.data.status;
    return <CountUnavailable message={labelUnavailableMessage(status)} onBack={back} />;
  }
  return <StaffListSkeleton label="Opening this inventory location" rows={3} />;
}
