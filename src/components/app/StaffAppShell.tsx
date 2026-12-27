import { useRouter, useRouterState } from "@tanstack/react-router";
import type { CSSProperties, ReactNode } from "react";
import { supabase } from "@/integrations/supabase/client";
import { useActiveOrg } from "@/hooks/use-active-org";
import { useAuth } from "@/hooks/use-auth";
import { StaffAccountMenu } from "@/components/staff/StaffAccountMenu";
import { StaffBottomNav } from "@/components/staff/StaffBottomNav";
import { StaffCartBar } from "@/components/staff/StaffCartList";
import { StaffCartProvider, useStaffCart } from "@/components/staff/StaffCartProvider";

// The cart belongs to one organization: switching organizations starts a fresh cart.
export function StaffAppShell({ children }: { children: ReactNode }) {
  const { active } = useActiveOrg();
  return (
    <StaffCartProvider key={active?.organizationId ?? "none"}>
      <StaffShellLayout>{children}</StaffShellLayout>
    </StaffCartProvider>
  );
}

function StaffShellLayout({ children }: { children: ReactNode }) {
  const router = useRouter();
  const pathname = useRouterState({ select: (state) => state.location.pathname });
  const { items } = useStaffCart();
  const { user } = useAuth();
  // The request page carries its own review/submit action, and Scan and Cabinets keep their own
  // actions at the bottom; the cart count stays on the Request tab.
  const showCartBar =
    items.length > 0 &&
    pathname !== "/staff/request" &&
    !/^\/(count|inventory)(\/|$)/.test(pathname);
  return (
    <div
      className={`relative min-h-dvh bg-[#f5f7f9] text-[#071d38] ${showCartBar ? "pb-[calc(9.5rem+env(safe-area-inset-bottom))]" : "pb-[calc(5rem+env(safe-area-inset-bottom))]"}`}
      // Bottom bars inside pages sit on top of the navigation.
      style={{ "--app-bottom-nav": "4rem" } as CSSProperties}
      data-shell="staff"
    >
      <main className="mx-auto max-w-2xl px-4 pb-8 pt-[max(1.25rem,env(safe-area-inset-top))] sm:px-6">
        {children}
      </main>
      {showCartBar && <StaffCartBar items={items} />}
      <StaffBottomNav cartCount={items.length} />
      <div className="absolute right-3 top-[max(1rem,env(safe-area-inset-top))] z-30">
        <StaffAccountMenu
          name={user?.user_metadata?.full_name}
          onSignOut={async () => {
            await supabase.auth.signOut();
            router.navigate({ to: "/auth", replace: true });
          }}
        />
      </div>
    </div>
  );
}
