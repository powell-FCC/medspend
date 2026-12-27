import { useQuery } from "@tanstack/react-query";
import { useServerFn } from "@tanstack/react-start";
import { myReviewStateLabel } from "@/inventory/count-review";
import type { MyCountReview } from "@/inventory/count";
import { listMyCountReviewsFn } from "@/lib/inventory-count.functions";

const shortDate = (iso: string) =>
  new Date(iso).toLocaleString(undefined, {
    month: "short",
    day: "numeric",
    hour: "numeric",
    minute: "2-digit",
  });

const stateTone: Record<MyCountReview["state"], string> = {
  pending: "bg-[#fff4e5] text-[#8a3b00]",
  approved: "bg-[#e8f6ee] text-[#1d6b40]",
  rejected: "bg-[#fdecee] text-[#8d2d39]",
  superseded: "bg-[#f1f3f5] text-[#4d5b6c]",
};

// Phase 7G.4: the counter's own differences that went to an administrator, and what happened
// to each. Nothing here shows who reviewed it; a recount request carries its note.
export function MyCountReviews({ organizationId }: { organizationId: string }) {
  const list = useServerFn(listMyCountReviewsFn);
  const query = useQuery({
    queryKey: ["my-count-reviews", organizationId],
    queryFn: () => list({ data: { organizationId, limit: 20 } }),
  });
  if (query.isLoading || query.error || !query.data?.length) return null;
  return (
    <section
      aria-labelledby="my-count-reviews"
      className="space-y-2"
      data-testid="my-count-reviews"
    >
      <h2 id="my-count-reviews" className="text-base font-semibold text-[#071d38]">
        My counts an admin is checking
      </h2>
      <ul className="space-y-2">
        {query.data.map((row) => (
          <li
            key={row.countLineId}
            className="rounded-2xl border border-[#e1e6ec] bg-white p-3.5 text-sm"
            data-my-review-state={row.state}
          >
            <div className="flex items-start justify-between gap-3">
              <div className="min-w-0">
                <p className="break-words font-semibold text-[#071d38]">{row.itemName}</p>
                <p className="text-xs text-[#566376]">
                  {row.locationName} · {shortDate(row.submittedAt)}
                </p>
              </div>
              <span
                className={`shrink-0 rounded-full px-2 py-0.5 text-xs font-medium ${stateTone[row.state]}`}
              >
                {myReviewStateLabel[row.state]}
              </span>
            </div>
            <p className="mt-1 tabular-nums text-[#4d5b6c]">
              Expected {row.systemQuantity} → counted {row.countedQuantity} {row.unit}
            </p>
            {row.reviewNote && (
              <p className="mt-1 rounded-xl bg-[#f6f7f9] px-3 py-2 text-[#344256]">
                “{row.reviewNote}”
              </p>
            )}
          </li>
        ))}
      </ul>
    </section>
  );
}
