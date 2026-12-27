import { createFileRoute, Link, useNavigate } from "@tanstack/react-router";
import { useCallback, useEffect } from "react";
import { ChevronRight, Search } from "lucide-react";
import { useActiveOrg } from "@/hooks/use-active-org";
import { CabinetsFrame } from "@/components/cabinets/CabinetsFrame";
import { MyCountReviews } from "@/components/count/MyCountReviews";
import { QrScannerView } from "@/components/count/QrScanner";
import { useQrScanner } from "@/count/use-qr-scanner";

export const Route = createFileRoute("/_authenticated/count/")({
  head: () => ({
    meta: [{ title: "Scan — MedSpend" }, { name: "robots", content: "noindex" }],
  }),
  component: Scan,
});

// Scan: the camera opens at once and a label opens what's inside, all in the app. Where there
// is no camera, Cabinets opens with its search ready instead.
function Scan() {
  const navigate = useNavigate();
  const { active } = useActiveOrg();
  const onToken = useCallback(
    (token: string) => navigate({ to: "/count/$token", params: { token } }),
    [navigate],
  );
  const scanner = useQrScanner(onToken, true);
  const noCamera = scanner.state === "unsupported" || scanner.state === "unavailable";
  useEffect(() => {
    if (noCamera) void navigate({ to: "/inventory/l", search: { find: true }, replace: true });
  }, [noCamera, navigate]);

  return (
    <CabinetsFrame>
      <div className="space-y-5">
        <header className="pr-16">
          <h1 className="text-[1.6rem] font-semibold tracking-[-0.03em] text-[#071d38]">Scan</h1>
          <p className="mt-0.5 text-sm text-[#566376]">
            Point at the label on a cabinet, shelf or bag to see what's inside.
          </p>
        </header>
        <QrScannerView
          state={scanner.state}
          videoRef={scanner.videoRef}
          notice={scanner.notice}
          onStart={() => void scanner.start()}
        />
        <Link
          to="/inventory/l"
          className="flex min-h-14 items-center gap-3 rounded-2xl border border-[#dce2e8] bg-white px-4 py-3 font-semibold text-[#071d38] active:bg-[#f5f7f9]"
        >
          <Search className="size-5 shrink-0 text-[#b94c00]" aria-hidden="true" />
          <span className="min-w-0 flex-1">No label? Find it in Cabinets</span>
          <ChevronRight className="size-4 shrink-0 text-[#8a96a3]" aria-hidden="true" />
        </Link>
        {active && <MyCountReviews organizationId={active.organizationId} />}
      </div>
    </CabinetsFrame>
  );
}
