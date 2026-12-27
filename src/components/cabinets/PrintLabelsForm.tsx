import { Printer } from "lucide-react";
import { useState } from "react";
import type { LocationNode } from "@/inventory/staff-locations";
import { secondaryClass, SheetError, SheetFooter, SubmitButton, useSubmit } from "./sheet";

// Labels for a location and, if wanted, everything inside it. A label's code is known only
// when it is made, so each printing makes new labels; the ones already up keep working.
export function PrintLabelsForm({
  nodes,
  locationId,
  onPrint,
  onReprint,
}: {
  // The location first, then what is inside it.
  nodes: LocationNode[];
  locationId: string;
  onPrint: (locations: LocationNode[]) => Promise<void>;
  onReprint: () => void;
}) {
  const [selected, setSelected] = useState(() => new Set([locationId]));
  const [printed, setPrinted] = useState(0);
  const { busy, error, run } = useSubmit();
  const chosen = nodes.filter((node) => selected.has(node.id));
  const toggle = (id: string) =>
    setSelected((current) => {
      const next = new Set(current);
      if (!next.delete(id)) next.add(id);
      return next;
    });
  if (printed > 0)
    return (
      <div className="space-y-3">
        <p role="status" className="text-sm text-[#344256]">
          {printed === 1 ? "The label is" : `${printed} labels are`} ready in your print window. If
          it didn't open, print again. This uses the same {printed === 1 ? "label" : "labels"}.
        </p>
        <button type="button" onClick={onReprint} className={secondaryClass}>
          <Printer className="size-4" aria-hidden="true" />
          Print again
        </button>
      </div>
    );
  return (
    <form
      className="space-y-4"
      onSubmit={(event) => {
        event.preventDefault();
        void run(async () => {
          await onPrint(chosen);
          setPrinted(chosen.length);
        }, "The label didn't print. Try again.");
      }}
    >
      <p className="text-sm text-[#566376]">
        Stick the label where people can scan it. Scanning shows what's inside. Labels already up
        keep working.
      </p>
      {nodes.length > 1 && (
        <fieldset>
          <legend className="sr-only">Labels to print</legend>
          <div className="mb-1 flex justify-end">
            <button
              type="button"
              onClick={() =>
                setSelected(
                  chosen.length === nodes.length
                    ? new Set([locationId])
                    : new Set(nodes.map((n) => n.id)),
                )
              }
              className="min-h-11 px-2 text-sm font-semibold text-[#a84300]"
            >
              {chosen.length === nodes.length ? "Only this one" : "Choose all"}
            </button>
          </div>
          <ul className="max-h-72 divide-y divide-[#edf0f3] overflow-y-auto rounded-xl border border-[#dce2e8]">
            {nodes.map((node) => (
              <li key={node.id}>
                <label className="flex min-h-12 items-center gap-3 px-3.5 py-2">
                  <input
                    type="checkbox"
                    checked={selected.has(node.id)}
                    onChange={() => toggle(node.id)}
                    className="size-5 shrink-0 accent-[#b94c00]"
                  />
                  <span className="min-w-0 flex-1 break-words text-sm font-medium">
                    {node.path}
                    {node.activeLabelCount > 0 && (
                      <span className="block text-xs font-normal text-[#566376]">
                        Has a label already
                      </span>
                    )}
                  </span>
                </label>
              </li>
            ))}
          </ul>
        </fieldset>
      )}
      <SheetFooter>
        <SheetError message={error} />
        <SubmitButton busy={busy} disabled={chosen.length === 0}>
          {chosen.length === 1
            ? `Print label for ${chosen[0].name}`
            : `Print ${chosen.length} labels`}
        </SubmitButton>
      </SheetFooter>
    </form>
  );
}
