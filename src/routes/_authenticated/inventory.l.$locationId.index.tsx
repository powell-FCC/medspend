import { createFileRoute } from "@tanstack/react-router";
import { CabinetHome } from "@/components/cabinets/CabinetHome";
import { CabinetsFrame } from "@/components/cabinets/CabinetsFrame";
import { useActiveOrg } from "@/hooks/use-active-org";

export const Route = createFileRoute("/_authenticated/inventory/l/$locationId/")({
  head: () => ({
    meta: [{ title: "Cabinet — MedSpend" }, { name: "robots", content: "noindex" }],
  }),
  component: Cabinet,
});

function Cabinet() {
  const { locationId } = Route.useParams();
  const { active } = useActiveOrg();
  if (!active) return null;
  return (
    <CabinetsFrame>
      <CabinetHome
        key={`${active.organizationId}:${locationId}`}
        organizationId={active.organizationId}
        locationId={locationId}
      />
    </CabinetsFrame>
  );
}
