import { CheckCircle2, Printer } from "lucide-react";
import { useRef, useState } from "react";
import {
  createLocationLabel,
  defaultChildType,
  isPositive,
  LOCATION_TYPES,
  locationTypeLabel,
  newRequestKey,
  nextLocationName,
  parentChoices,
  quantityWithUnit,
  removeLocationLabel,
  stockDestinations,
  type LocationHome,
  type LocationNode,
  type LocationType,
} from "@/inventory/staff-locations";
import { LocationPicker } from "./LocationPicker";
import {
  inputClass,
  secondaryClass,
  SheetError,
  SheetFooter,
  SubmitButton,
  useSubmit,
} from "./sheet";

export function TypeChips({
  value,
  onChange,
}: {
  value: LocationType;
  onChange: (type: LocationType) => void;
}) {
  return (
    <fieldset>
      <legend className="mb-1.5 text-sm font-semibold">What is it?</legend>
      <div className="flex flex-wrap gap-2" role="radiogroup" aria-label="What is it?">
        {LOCATION_TYPES.map((type) => (
          <button
            key={type}
            type="button"
            role="radio"
            aria-checked={value === type}
            onClick={() => onChange(type)}
            className={`min-h-11 min-w-11 rounded-full border px-4 text-sm font-semibold ${value === type ? "border-[#b94c00] bg-[#fff1e6] text-[#8a3b00]" : "border-[#c9d1da] bg-white text-[#344256]"}`}
          >
            {type === "other" ? "Other" : locationTypeLabel(type)}
          </button>
        ))}
      </div>
    </fieldset>
  );
}

export interface CreatedLocation {
  id: string;
  name: string;
  path: string;
}

// Type and name, nothing else needed. The next step offered is printing its label.
export function AddLocationForm({
  nodes,
  parentId,
  onCreate,
  onPrint,
  onOpen,
  onDone,
  initialCreated = null,
}: {
  nodes: LocationNode[];
  parentId: string | null;
  onCreate: (input: {
    name: string;
    locationType: LocationType;
    parentId: string | null;
    requestKey: string;
  }) => Promise<{ locationId: string; path: string }>;
  onPrint: (location: CreatedLocation) => Promise<void>;
  onOpen: (location: CreatedLocation) => void;
  onDone: () => void;
  initialCreated?: CreatedLocation | null;
}) {
  const typeOf = (id: string | null) => nodes.find((n) => n.id === id)?.locationType ?? null;
  const [parent, setParent] = useState(parentId);
  const [type, setType] = useState<LocationType>(() => defaultChildType(typeOf(parentId)));
  const [name, setName] = useState("");
  const [another, setAnother] = useState(false);
  const [choosingParent, setChoosingParent] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);
  const [created, setCreated] = useState<CreatedLocation | null>(initialCreated);
  const key = useRef(newRequestKey("location"));
  const input = useRef<HTMLInputElement>(null);
  const { busy, error, run } = useSubmit();
  const parentNode = nodes.find((node) => node.id === parent);

  if (created)
    return (
      <div className="space-y-4 text-center" data-testid="location-created">
        <CheckCircle2 className="mx-auto size-10 text-[#1d7a46]" aria-hidden="true" />
        <div role="status">
          <p className="break-words text-lg font-semibold">{created.name} is ready</p>
          <p className="break-words text-sm text-[#566376]">{created.path}</p>
        </div>
        <SheetError message={error} />
        <div className="space-y-2">
          <SubmitButton type="button" busy={busy} onClick={() => run(() => onPrint(created))}>
            <span className="inline-flex items-center gap-2">
              <Printer className="size-4" aria-hidden="true" />
              Print label
            </span>
          </SubmitButton>
          <button type="button" onClick={() => onOpen(created)} className={secondaryClass}>
            Open {created.name}
          </button>
          <button
            type="button"
            onClick={onDone}
            className="min-h-11 w-full text-sm font-semibold text-[#344256]"
          >
            Done
          </button>
        </div>
      </div>
    );

  return (
    <form
      className="space-y-4"
      onSubmit={(event) => {
        event.preventDefault();
        if (!name.trim()) return;
        void run(async () => {
          const result = await onCreate({
            name: name.trim(),
            locationType: type,
            parentId: parent,
            requestKey: key.current,
          });
          key.current = newRequestKey("location");
          if (another) {
            setNotice(`${name.trim()} added`);
            setName(nextLocationName(name));
            input.current?.focus();
          } else setCreated({ id: result.locationId, name: name.trim(), path: result.path });
        });
      }}
    >
      <TypeChips value={type} onChange={setType} />
      <div>
        <label htmlFor="location-name" className="mb-1.5 block text-sm font-semibold">
          Name
        </label>
        <input
          ref={input}
          id="location-name"
          value={name}
          maxLength={120}
          autoComplete="off"
          onChange={(event) => setName(event.target.value)}
          placeholder={`${locationTypeLabel(type)} A`}
          className={inputClass}
        />
      </div>
      {choosingParent ? (
        <LocationPicker
          legend="Inside"
          nodes={parentChoices(nodes, null)}
          value={parent}
          topChoice="Not inside anything"
          onChange={(id) => {
            setParent(id);
            setChoosingParent(false);
          }}
        />
      ) : (
        <p className="flex items-center justify-between gap-3 rounded-xl bg-[#f5f7f9] pl-3.5 text-sm">
          <span className="min-w-0 break-words py-2">
            {parentNode ? (
              <>
                Inside <span className="font-semibold">{parentNode.path}</span>
              </>
            ) : (
              "Not inside anything"
            )}
          </span>
          {parentChoices(nodes, null).length > 0 && (
            <button
              type="button"
              onClick={() => setChoosingParent(true)}
              className="min-h-11 shrink-0 px-3.5 font-semibold text-[#a84300]"
            >
              Change
            </button>
          )}
        </p>
      )}
      <label className="flex min-h-11 items-center gap-3 text-sm">
        <input
          type="checkbox"
          checked={another}
          onChange={(event) => setAnother(event.target.checked)}
          className="size-5 accent-[#b94c00]"
        />
        Add another after this one
      </label>
      {notice && (
        <p role="status" className="text-sm font-medium text-[#1d6b40]">
          {notice}
        </p>
      )}
      <SheetFooter>
        <SheetError message={error} />
        <SubmitButton busy={busy} disabled={!name.trim()}>
          {createLocationLabel(type, name)}
          {parentNode ? ` in ${parentNode.name}` : ""}
        </SubmitButton>
      </SheetFooter>
    </form>
  );
}

export function RenameLocationForm({
  location,
  onSave,
}: {
  location: Pick<LocationHome["location"], "name" | "description" | "locationType">;
  onSave: (input: {
    name: string;
    description: string | null;
    locationType: LocationType;
  }) => Promise<void>;
}) {
  const [type, setType] = useState(location.locationType as LocationType);
  const [name, setName] = useState(location.name);
  const [description, setDescription] = useState(location.description ?? "");
  const { busy, error, run } = useSubmit();
  return (
    <form
      className="space-y-4"
      onSubmit={(event) => {
        event.preventDefault();
        void run(() =>
          onSave({
            name: name.trim(),
            description: description.trim() || null,
            locationType: type,
          }),
        );
      }}
    >
      <div>
        <label htmlFor="rename-location" className="mb-1.5 block text-sm font-semibold">
          Name
        </label>
        <input
          id="rename-location"
          value={name}
          maxLength={120}
          autoComplete="off"
          onChange={(event) => setName(event.target.value)}
          className={inputClass}
        />
      </div>
      <TypeChips value={type} onChange={setType} />
      <div>
        <label htmlFor="location-note" className="mb-1.5 block text-sm font-semibold">
          Note <span className="font-normal text-[#566376]">(optional)</span>
        </label>
        <input
          id="location-note"
          value={description}
          maxLength={500}
          autoComplete="off"
          onChange={(event) => setDescription(event.target.value)}
          placeholder="For example: key at the front desk"
          className={inputClass}
        />
      </div>
      <p className="text-sm text-[#566376]">Printed labels keep working after a new name.</p>
      <SheetFooter>
        <SheetError message={error} />
        <SubmitButton busy={busy} disabled={!name.trim()}>
          Save {name.trim() || location.name}
        </SubmitButton>
      </SheetFooter>
    </form>
  );
}

export function MoveLocationForm({
  location,
  nodes,
  onMove,
}: {
  location: Pick<LocationHome["location"], "id" | "name" | "parentId">;
  nodes: LocationNode[];
  onMove: (parentId: string | null) => Promise<void>;
}) {
  const [parent, setParent] = useState<string | null>(location.parentId);
  const { busy, error, run } = useSubmit();
  const target = nodes.find((node) => node.id === parent);
  return (
    <form
      className="space-y-4"
      onSubmit={(event) => {
        event.preventDefault();
        void run(() => onMove(parent));
      }}
    >
      <LocationPicker
        legend={`Put ${location.name} inside`}
        nodes={parentChoices(nodes, location.id)}
        value={parent}
        topChoice="Not inside anything"
        onChange={setParent}
      />
      <p className="text-sm text-[#566376]">Everything inside it moves with it.</p>
      <SheetFooter>
        <SheetError message={error} />
        <SubmitButton busy={busy} disabled={parent === location.parentId}>
          {target ? `Move ${location.name} to ${target.name}` : `Move ${location.name} to the top`}
        </SubmitButton>
      </SheetFooter>
    </form>
  );
}

export function RemoveLocationForm({
  home,
  nodes,
  onRemove,
}: {
  home: LocationHome;
  nodes: LocationNode[];
  onRemove: (destinationId: string | null, requestKey: string) => Promise<void>;
}) {
  const { location } = home;
  const stocked = home.items.filter((item) => isPositive(item.quantity));
  const inside = home.children.filter((child) => child.active);
  const waiting = home.items.some((item) => item.underReview);
  const [destination, setDestination] = useState<string | null>(null);
  const key = useRef(newRequestKey("remove"));
  const { busy, error, run } = useSubmit();

  if (inside.length > 0 || waiting)
    return (
      <p className="rounded-xl bg-[#fff8f2] px-4 py-3 text-sm text-[#6b4a33]">
        {inside.length > 0
          ? `Remove or move what's inside first: ${inside.map((child) => child.name).join(", ")}.`
          : "A count here is waiting for an admin to check. It can be removed after that."}
      </p>
    );
  return (
    <form
      className="space-y-4"
      onSubmit={(event) => {
        event.preventDefault();
        void run(() => onRemove(stocked.length ? destination : null, key.current));
      }}
    >
      {stocked.length > 0 && (
        <>
          <div>
            <p className="text-sm font-semibold">These items move out first</p>
            <ul className="mt-1.5 max-h-40 divide-y divide-[#edf0f3] overflow-y-auto rounded-xl border border-[#dce2e8] text-sm">
              {stocked.map((item) => (
                <li key={item.inventoryItemId} className="flex justify-between gap-3 px-3.5 py-2">
                  <span className="min-w-0 break-words">{item.name}</span>
                  <span className="shrink-0 font-semibold tabular-nums">
                    {quantityWithUnit(item.quantity, item.unit)}
                  </span>
                </li>
              ))}
            </ul>
          </div>
          <LocationPicker
            legend="Move them to"
            nodes={stockDestinations(nodes, {
              excludeSubtreeOf: location.id,
              includeUnassigned: home.capabilities.archiveToUnassigned,
            })}
            value={destination ?? undefined}
            onChange={setDestination}
          />
        </>
      )}
      <p className="text-sm text-[#566376]">
        History is kept. You can bring it back. Its printed labels stop working until then.
      </p>
      <SheetFooter>
        <SheetError message={error} />
        <SubmitButton busy={busy} disabled={stocked.length > 0 && !destination}>
          {removeLocationLabel(location.name, stocked.length)}
        </SubmitButton>
      </SheetFooter>
    </form>
  );
}
