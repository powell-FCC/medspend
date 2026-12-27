import { createFileRoute } from "@tanstack/react-router";
import { z } from "zod";
import { CabinetsBrowse } from "@/components/cabinets/CabinetsBrowse";
import { CabinetsFrame } from "@/components/cabinets/CabinetsFrame";
import { useActiveOrg } from "@/hooks/use-active-org";

// find: opened by the scanner when there is no camera, so the search field is ready.
const searchSchema = z.object({ find: z.boolean().optional().catch(undefined) });

export const Route = createFileRoute("/_authenticated/inventory/l/")({
  head: () => ({
    meta: [{ title: "Cabinets — MedSpend" }, { name: "robots", content: "noindex" }],
  }),
  validateSearch: searchSchema,
  component: Cabinets,
});

function Cabinets() {
  const { find } = Route.useSearch();
  const { active } = useActiveOrg();
  if (!active) return null;
  return (
    <CabinetsFrame>
      <CabinetsBrowse
        key={active.organizationId}
        organizationId={active.organizationId}
        focusSearch={find}
      />
    </CabinetsFrame>
  );
}
