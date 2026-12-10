import { ExternalLink } from "lucide-react";
import { CopyButton } from "@/components/admin/supply-requests/CopyButton";
import type { SupplyRequestStatus } from "@/supply-requests/lifecycle";
import {
  formatVendorOrderList,
  groupOrderPrepLines,
  orderPrepCounts,
  orderPrepStatusNote,
  type OrderPrepGroup,
  type OrderPrepLine,
} from "@/supply-requests/order-prep";
import type { SupplyRequestItemViewModel } from "@/supply-requests/staff-dashboard";
import type { RequestWorkflowProfile } from "@/supply-requests/workflow-profiles";

// Admin Order Prep: compact, scan-and-copy view of one request, grouped by vendor. Read-only.
// No prices, no vendor choice, and copying never places an order.
export function OrderPrepPanel({
  items,
  status,
  workflowProfile,
}: {
  items: readonly SupplyRequestItemViewModel[];
  status: SupplyRequestStatus;
  workflowProfile: RequestWorkflowProfile;
}) {
  const groups = groupOrderPrepLines(items);
  const counts = orderPrepCounts(groups);
  return (
    <div data-testid="order-prep" className="space-y-4">
      <div className="rounded-md border border-[#dfe5eb] bg-[#f8fafc] px-3 py-2 text-xs leading-5 text-[#526174]">
        <p data-testid="order-prep-status" className="font-medium text-[#293e55]">
          {orderPrepStatusNote(status, workflowProfile)}
        </p>
        <p className="mt-0.5">
          {counts.listed} of {counts.total} line{counts.total === 1 ? "" : "s"} have a verified
          vendor SKU. Copying copies text only; it does not place an order.
        </p>
      </div>
      {groups.length === 0 && <p className="text-sm text-[#697687]">This request has no items.</p>}
      {groups.map((group) => (
        <OrderPrepGroupSection key={group.key} group={group} />
      ))}
    </div>
  );
}

function OrderPrepGroupSection({ group }: { group: OrderPrepGroup }) {
  const headingId = `order-prep-${group.key.replace(/[^a-z0-9-]/gi, "-")}`;
  const listed = group.lines.filter((line) => line.kind === "listed").length;
  return (
    <section
      aria-labelledby={headingId}
      data-testid="order-prep-group"
      data-group-kind={group.kind}
      className="rounded-md border border-[#dfe5eb]"
    >
      <header className="flex flex-wrap items-center justify-between gap-2 rounded-t-md border-b border-[#dfe5eb] bg-[#edf1f5] px-3 py-1.5">
        <div className="min-w-0">
          <h4
            id={headingId}
            className="text-sm font-semibold text-[#102a49] [overflow-wrap:anywhere]"
          >
            {group.title}{" "}
            <span className="font-normal text-[#697687]">
              · {group.lines.length} item{group.lines.length === 1 ? "" : "s"}
            </span>
          </h4>
          {group.description && (
            <p className="text-xs leading-5 text-[#697687]">{group.description}</p>
          )}
        </div>
        {group.kind === "vendor" && listed > 0 && (
          <CopyButton
            text={formatVendorOrderList(group)}
            label={`Copy ${group.title} order list: ${listed} item${listed === 1 ? "" : "s"}, tab-separated SKU, product, package, quantity and unit`}
            messageAlign="end"
            copiedMessage={`Copied ${group.title} order list, ${listed} item${listed === 1 ? "" : "s"}`}
          >
            Copy order list
          </CopyButton>
        )}
      </header>
      <ul className="divide-y divide-[#e6ebf0] rounded-b-md bg-white">
        {group.lines.map((line) => (
          <OrderPrepRow key={line.id} line={line} />
        ))}
      </ul>
    </section>
  );
}

// One compact row per line. Desktop: SKU and copy | product with its details on one line |
// quantity and unit. Mobile: SKU, copy and quantity on the first line, the product below.
// Reading order is always SKU, product, quantity; CSS order only moves the quantity up on mobile.
function OrderPrepRow({ line }: { line: OrderPrepLine }) {
  const details = [
    line.manufacturer,
    line.packageDisplay &&
      `Pkg ${line.packageDisplay}${line.packageVerified ? "" : " (not verified)"}`,
    line.kind === "unverified" && line.vendorName && `last invoiced from ${line.vendorName}`,
  ].filter(Boolean);
  return (
    <li
      data-testid="order-prep-line"
      data-line-kind={line.kind}
      className="grid grid-cols-[minmax(0,1fr)_auto] items-center gap-x-3 px-3 py-1 text-sm sm:grid-cols-[12rem_minmax(0,1fr)_auto]"
    >
      <div className="flex min-w-0 items-center gap-1">
        {line.sku ? (
          <>
            <code
              data-testid="order-prep-sku"
              className={
                "select-all break-all font-mono text-sm font-semibold " +
                (line.kind === "listed" ? "text-[#102a49]" : "text-[#7a5a14]")
              }
            >
              {line.sku}
            </code>
            <CopyButton
              text={line.sku}
              label={`Copy SKU ${line.sku} for ${line.name}`}
              copiedMessage={`Copied SKU ${line.sku}`}
            />
            {line.listingUrl && (
              <a
                href={line.listingUrl}
                target="_blank"
                rel="noopener noreferrer"
                className="inline-flex min-h-11 min-w-11 shrink-0 items-center justify-center rounded-md text-[#1f5d99] hover:bg-[#f0f3f6] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#f56600] sm:min-h-8 sm:min-w-8"
              >
                <ExternalLink aria-hidden="true" className="size-4" />
                <span className="sr-only">
                  Open vendor page for {line.name} (opens in a new tab)
                </span>
              </a>
            )}
          </>
        ) : (
          <span
            data-testid="order-prep-no-sku"
            className="inline-flex min-h-8 items-center rounded bg-[#f3f5f7] px-1.5 text-xs font-medium text-[#697687]"
          >
            {line.kind === "custom" ? "Custom · no SKU" : "No verified SKU"}
          </span>
        )}
      </div>
      <p className="order-2 col-span-2 min-w-0 pb-1 leading-5 [overflow-wrap:anywhere] sm:order-none sm:col-span-1 sm:py-1">
        <span className="font-medium text-[#293e55]">{line.name}</span>
        {details.length > 0 && (
          <span data-testid="order-prep-details" className="text-xs text-[#697687]">
            {" · "}
            {details.join(" · ")}
          </span>
        )}
        {line.note && (
          <span
            data-testid="order-prep-note"
            className={
              "block text-xs " + (line.kind === "listed" ? "text-[#526174]" : "text-[#8c4b1f]")
            }
          >
            {line.note}
          </span>
        )}
      </p>
      <div className="order-1 whitespace-nowrap text-right sm:order-none">
        <span className="sr-only">Quantity </span>
        <span data-testid="order-prep-qty" className="font-semibold tabular-nums text-[#293e55]">
          {line.quantity}
        </span>
        <span
          className={"ml-1 text-xs " + (line.unit ? "text-[#697687]" : "italic text-[#8c4b1f]")}
        >
          {line.unit ?? "unit not specified"}
        </span>
      </div>
    </li>
  );
}
