import { Check, Search } from "lucide-react";
import { useState } from "react";
import type { LocationNode } from "@/inventory/staff-locations";
import { inputClass } from "./sheet";

const SEARCH_FROM = 7;
const SHOWN = 60;

export const nodeLabel = (node: LocationNode) =>
  node.kind === "unassigned" ? "Not put away yet" : node.name;
const within = (node: LocationNode) =>
  node.kind === "storage" && node.path.length > node.name.length
    ? node.path.slice(0, -node.name.length).replace(/ › $/, "")
    : "";

// Chooses one location. Suggestions (where the item already is) come first.
export function LocationPicker({
  legend,
  nodes,
  value,
  onChange,
  suggestedIds = [],
  topChoice,
}: {
  legend: string;
  nodes: LocationNode[];
  value: string | null | undefined;
  onChange: (id: string | null) => void;
  suggestedIds?: string[];
  // A "none" choice, such as "Not inside anything".
  topChoice?: string;
}) {
  const [query, setQuery] = useState("");
  const needle = query.trim().toLowerCase();
  const rank = (node: LocationNode) => (suggestedIds.includes(node.id) ? 0 : 1);
  const matches = nodes
    .filter((node) => !needle || node.path.toLowerCase().includes(needle))
    .sort(
      (a, b) => rank(a) - rank(b) || a.path.localeCompare(b.path, undefined, { numeric: true }),
    );
  const row = (id: string | null, name: string, detail?: string, hint?: string) => {
    const checked = value === id;
    return (
      <li key={id ?? "top"} role="none">
        <button
          type="button"
          role="radio"
          aria-checked={checked}
          onClick={() => onChange(id)}
          className={`flex min-h-12 w-full items-center gap-3 px-3.5 py-2 text-left active:bg-[#f5f7f9] ${checked ? "bg-[#fff4ea]" : ""}`}
        >
          <span className="min-w-0 flex-1">
            <span className="block break-words font-medium">{name}</span>
            {(detail || hint) && (
              <span className="block break-words text-xs text-[#566376]">
                {[detail, hint].filter(Boolean).join(" · ")}
              </span>
            )}
          </span>
          {checked && <Check className="size-5 shrink-0 text-[#b94c00]" aria-hidden="true" />}
        </button>
      </li>
    );
  };
  return (
    <fieldset>
      <legend className="mb-1.5 text-sm font-semibold">{legend}</legend>
      {nodes.length >= SEARCH_FROM && (
        <div className="relative mb-2">
          <Search
            className="pointer-events-none absolute left-3.5 top-1/2 size-4 -translate-y-1/2 text-[#566376]"
            aria-hidden="true"
          />
          <input
            type="search"
            value={query}
            onChange={(event) => setQuery(event.target.value)}
            placeholder="Find a location"
            aria-label="Find a location"
            className={`${inputClass} pl-10`}
          />
        </div>
      )}
      <ul
        role="radiogroup"
        aria-label={legend}
        className="max-h-60 divide-y divide-[#edf0f3] overflow-y-auto rounded-xl border border-[#dce2e8]"
      >
        {topChoice && !needle && row(null, topChoice)}
        {matches
          .slice(0, SHOWN)
          .map((node) =>
            row(
              node.id,
              nodeLabel(node),
              within(node),
              suggestedIds.includes(node.id) ? "Kept here already" : undefined,
            ),
          )}
        {matches.length === 0 && (
          <li role="none" className="px-3.5 py-4 text-center text-sm text-[#566376]">
            No matching location.
          </li>
        )}
      </ul>
      {matches.length > SHOWN && (
        <p className="mt-1.5 text-xs text-[#566376]">Type a name to see more locations.</p>
      )}
    </fieldset>
  );
}
