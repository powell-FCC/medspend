import { createFileRoute, redirect } from "@tanstack/react-router";

// Phase 7G.1: counting lives under the location. Old links and bookmarks land there.
export const Route = createFileRoute("/_authenticated/count/location/$locationId")({
  beforeLoad: ({ params }) => {
    throw redirect({
      to: "/inventory/l/$locationId/count",
      params: { locationId: params.locationId },
      replace: true,
    });
  },
});
