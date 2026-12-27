import { createFileRoute } from "@tanstack/react-router";
import { CabinetCount } from "@/components/cabinets/CabinetCount";
import { CabinetsFrame } from "@/components/cabinets/CabinetsFrame";
import { useActiveOrg } from "@/hooks/use-active-org";

export const Route = createFileRoute("/_authenticated/inventory/l/$locationId/count")({
  head: () => ({
    meta: [{ title: "Count — MedSpend" }, { name: "robots", content: "noindex" }],
  }),
  component: CountCabinet,
});

function CountCabinet() {
  const { locationId } = Route.useParams();
  const { active } = useActiveOrg();
  if (!active) return null;
  return (
    <CabinetsFrame>
      <CabinetCount
        key={`${active.organizationId}:${locationId}`}
        organizationId={active.organizationId}
        locationId={locationId}
      />
    </CabinetsFrame>
  );
}
