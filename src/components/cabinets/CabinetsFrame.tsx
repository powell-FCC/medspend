import type { ReactNode } from "react";
import { useActiveOrg } from "@/hooks/use-active-org";

// The Staff shell already sets the page width and padding; the Admin shell does not.
export function CabinetsFrame({ children }: { children: ReactNode }) {
  const { active } = useActiveOrg();
  return active?.role === "staff" ? (
    <div className="text-[#071d38]">{children}</div>
  ) : (
    <div className="min-h-full bg-[#f5f7f9] text-[#071d38]">
      <div className="mx-auto max-w-2xl px-4 py-6 sm:px-6">{children}</div>
    </div>
  );
}
