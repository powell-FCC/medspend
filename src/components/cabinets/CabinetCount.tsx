import { Link, useNavigate } from "@tanstack/react-router";
import { CountLocationView } from "@/components/count/CountLocationView";
import { isPositive } from "@/inventory/staff-locations";
import { useCabinetActions, useLocationHome } from "./useCabinets";

// Counting from Cabinet Home. Afterwards it goes back there, with fresh quantities.
export function CabinetCount({
  organizationId,
  locationId,
}: {
  organizationId: string;
  locationId: string;
}) {
  const navigate = useNavigate();
  const home = useLocationHome(organizationId, locationId);
  const { refresh } = useCabinetActions(organizationId);
  const waiting = home.data?.items.filter((item) => isPositive(item.unassignedQuantity)).length;
  const back = () =>
    navigate({ to: "/inventory/l/$locationId", params: { locationId }, replace: true });
  return (
    <CountLocationView
      organizationId={organizationId}
      locationId={locationId}
      path={home.data?.location.path}
      onSaved={() => void refresh()}
      onDone={back}
      backLabel={home.data ? `Back to ${home.data.location.name}` : "Back"}
      notice={
        waiting ? (
          <div className="rounded-2xl bg-[#e8f1f9] px-4 pt-3 text-sm text-[#174a75]">
            {waiting} item{waiting === 1 ? "" : "s"} listed here {waiting === 1 ? "has" : "have"}{" "}
            stock that is not put away yet. If it is already on the shelf, put it away before you
            count.
            <Link
              to="/inventory/l/$locationId"
              params={{ locationId }}
              className="flex min-h-11 items-center font-semibold underline"
            >
              Go and put it away
            </Link>
          </div>
        ) : null
      }
    />
  );
}
