import { createFileRoute } from "@tanstack/react-router";
import { CabinetsFrame } from "@/components/cabinets/CabinetsFrame";
import { PutAwayPage } from "@/components/cabinets/PutAwayPage";
import { useActiveOrg } from "@/hooks/use-active-org";

export const Route = createFileRoute("/_authenticated/inventory/put-away")({
  head: () => ({
    meta: [{ title: "Put away — MedSpend" }, { name: "robots", content: "noindex" }],
  }),
  component: PutAway,
});

function PutAway() {
  const { active } = useActiveOrg();
  if (!active) return null;
  return (
    <CabinetsFrame>
      <PutAwayPage key={active.organizationId} organizationId={active.organizationId} />
    </CabinetsFrame>
  );
}
