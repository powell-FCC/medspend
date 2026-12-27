import { Link, useRouterState } from "@tanstack/react-router";
import { ClipboardList, Home, PackagePlus, ScanLine, Warehouse } from "lucide-react";

// Scan sits in the centre and stands out: it is what Staff do most (Phase 7G.1). Profile is in
// the account menu at the top.
const tabs = [
  { to: "/staff", label: "Home", icon: Home, paths: ["/staff"], exact: true },
  { to: "/staff/request", label: "Request", icon: PackagePlus, paths: ["/staff/request"] },
  { to: "/count", label: "Scan", icon: ScanLine, paths: ["/count"], raised: true },
  {
    to: "/inventory/l",
    label: "Cabinets",
    icon: Warehouse,
    paths: ["/inventory/l", "/inventory/put-away"],
  },
  {
    to: "/staff/requests",
    label: "My Requests",
    icon: ClipboardList,
    paths: ["/staff/requests"],
  },
] as const;

export function StaffBottomNav({ cartCount = 0 }: { cartCount?: number }) {
  const pathname = useRouterState({ select: (state) => state.location.pathname });
  return (
    <nav
      className="fixed inset-x-0 bottom-0 z-40 border-t border-[#dfe4ea] bg-white/95 pb-[env(safe-area-inset-bottom)] backdrop-blur-xl"
      aria-label="Staff navigation"
    >
      <div className="mx-auto grid max-w-2xl grid-cols-5 px-1">
        {tabs.map((tab) => {
          const { to, label, icon: Icon, paths } = tab;
          const exact = "exact" in tab;
          const raised = "raised" in tab;
          const active = paths.some(
            (path) => pathname === path || (!exact && pathname.startsWith(`${path}/`)),
          );
          const badge = to === "/staff/request" && cartCount > 0 ? cartCount : null;
          return (
            <Link
              key={to}
              to={to}
              className={`flex min-h-16 min-w-0 flex-col items-center gap-1 rounded-xl text-center text-[0.68rem] font-semibold leading-tight transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#f56600] ${raised ? "justify-end pb-2" : "justify-center"} ${active ? "text-[#b94c00]" : "text-[#5c6878] hover:text-[#071d38]"}`}
              aria-current={active ? "page" : undefined}
            >
              {raised ? (
                <span className="-mt-6 flex size-14 items-center justify-center rounded-full bg-[#f56600] text-white shadow-[0_6px_18px_rgba(245,102,0,0.38)] ring-4 ring-white">
                  <Icon className="size-7" strokeWidth={2.25} aria-hidden="true" />
                </span>
              ) : (
                <span className="relative">
                  <Icon className="size-5" strokeWidth={active ? 2.5 : 2} aria-hidden="true" />
                  {badge !== null && (
                    <span className="absolute -right-2.5 -top-1.5 flex h-4 min-w-4 items-center justify-center rounded-full bg-[#b94c00] px-1 text-[0.6rem] font-bold leading-none text-white">
                      {badge}
                      <span className="sr-only"> items in your request</span>
                    </span>
                  )}
                </span>
              )}
              {label}
            </Link>
          );
        })}
      </div>
    </nav>
  );
}
