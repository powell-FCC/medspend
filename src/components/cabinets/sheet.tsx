import * as DialogPrimitive from "@radix-ui/react-dialog";
import { AlertCircle, Loader2, Minus, Plus, X } from "lucide-react";
import { useRef, useState, type ReactNode } from "react";
import { staffMessage } from "@/inventory/staff-locations";
import { stepCountQuantity } from "@/inventory/count";

// Shared pieces of the Cabinets sheets: one bottom sheet, 44 px targets, 16 px inputs, and a
// failed save that keeps the sheet open with everything typed in it.

export const inputClass =
  "h-12 w-full min-w-0 rounded-xl border border-[#c9d1da] bg-white px-3.5 text-base text-[#071d38] outline-none placeholder:text-[#6c7785] focus:border-[#b94c00] focus:ring-2 focus:ring-[#d95700]/25";
export const primaryClass =
  "inline-flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-[#b94c00] px-5 py-2.5 text-center font-semibold leading-snug text-white [overflow-wrap:anywhere] active:bg-[#9c4000] disabled:opacity-60";
export const secondaryClass =
  "inline-flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl border border-[#c9d1da] bg-white px-5 py-2.5 text-center font-semibold leading-snug text-[#344256] [overflow-wrap:anywhere] active:bg-[#f2f4f6] disabled:opacity-60";

export function CabinetSheet({
  open,
  onClose,
  title,
  description,
  children,
}: {
  open: boolean;
  onClose: () => void;
  title: string;
  description?: string;
  children: ReactNode;
}) {
  return (
    <DialogPrimitive.Root open={open} onOpenChange={(next) => !next && onClose()}>
      <DialogPrimitive.Portal>
        <DialogPrimitive.Overlay className="fixed inset-0 z-50 bg-[#071d38]/45" />
        <DialogPrimitive.Content
          className="fixed inset-x-0 bottom-0 z-50 mx-auto flex max-h-[92dvh] w-full max-w-lg flex-col rounded-t-3xl bg-white text-[#071d38] shadow-2xl outline-none sm:bottom-6 sm:rounded-3xl"
          // Radix links the description itself; without one, say so explicitly.
          {...(description ? {} : { "aria-describedby": undefined })}
          data-cabinet-sheet
        >
          <div className="flex items-start gap-3 px-5 pb-2 pt-4">
            <div className="min-w-0 flex-1 pt-1.5">
              <DialogPrimitive.Title className="break-words text-lg font-semibold leading-snug">
                {title}
              </DialogPrimitive.Title>
              {description && (
                <DialogPrimitive.Description className="mt-0.5 text-sm text-[#566376]">
                  {description}
                </DialogPrimitive.Description>
              )}
            </div>
            <DialogPrimitive.Close
              className="-mr-2 flex size-11 shrink-0 items-center justify-center rounded-xl text-[#566376] active:bg-[#eef1f4]"
              aria-label="Close"
            >
              <X className="size-5" aria-hidden="true" />
            </DialogPrimitive.Close>
          </div>
          <div className="min-h-0 flex-1 overflow-y-auto overscroll-contain px-5 pt-2">
            {/* A footer brings its own bottom space, so nothing scrolls into view under it. */}
            <div className="pb-[max(1.25rem,env(safe-area-inset-bottom))] has-[[data-sheet-footer]]:pb-0">
              {children}
            </div>
          </div>
        </DialogPrimitive.Content>
      </DialogPrimitive.Portal>
    </DialogPrimitive.Root>
  );
}

// The confirm area stays in the thumb zone while a long sheet scrolls behind it.
export function SheetFooter({ children }: { children: ReactNode }) {
  return (
    <div
      data-sheet-footer
      className="sticky bottom-0 -mx-5 mt-4 space-y-2 border-t border-[#edf0f3] bg-white px-5 pb-[max(1.25rem,env(safe-area-inset-bottom))] pt-3"
    >
      {children}
    </div>
  );
}

export function SheetError({ message }: { message: string | null }) {
  if (!message) return null;
  return (
    <p
      role="alert"
      className="flex items-start gap-2 rounded-xl border border-[#f1c8cc] bg-[#fff5f5] px-3.5 py-2.5 text-sm text-[#8d2d39]"
    >
      <AlertCircle className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
      <span className="min-w-0 [overflow-wrap:anywhere]">{message}</span>
    </p>
  );
}

export function SubmitButton({
  busy,
  disabled,
  children,
  type = "submit",
  onClick,
}: {
  busy: boolean;
  disabled?: boolean;
  children: ReactNode;
  type?: "submit" | "button";
  onClick?: () => void;
}) {
  return (
    <button type={type} disabled={busy || disabled} onClick={onClick} className={primaryClass}>
      {busy && <Loader2 className="size-4 shrink-0 animate-spin" aria-hidden="true" />}
      <span>{children}</span>
    </button>
  );
}

// One save at a time. A second tap before React disables the button does nothing.
export function useSubmit() {
  const running = useRef(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const run = async (action: () => Promise<void>, fallback = "That didn't save. Try again.") => {
    if (running.current) return;
    running.current = true;
    setBusy(true);
    setError(null);
    try {
      await action();
    } catch (cause) {
      setError(staffMessage(cause, fallback));
    } finally {
      running.current = false;
      setBusy(false);
    }
  };
  return { busy, error, setError, run };
}

export function QuantityField({
  id,
  label,
  value,
  unit,
  onChange,
  error,
}: {
  id: string;
  label: string;
  value: string;
  unit: string;
  onChange: (value: string) => void;
  error?: string | null;
}) {
  return (
    <div>
      <label htmlFor={id} className="mb-1.5 block text-sm font-semibold">
        {label} <span className="font-normal text-[#566376]">({unit})</span>
      </label>
      <div className="flex items-center rounded-xl border border-[#c9d1da] bg-white focus-within:border-[#b94c00] focus-within:ring-2 focus-within:ring-[#d95700]/25">
        <button
          type="button"
          aria-label={`Less: ${label}`}
          onClick={() => onChange(stepCountQuantity(value, -1))}
          className="flex size-12 shrink-0 items-center justify-center rounded-l-xl active:bg-[#eef1f4]"
        >
          <Minus className="size-4" aria-hidden="true" />
        </button>
        <input
          id={id}
          type="text"
          inputMode="decimal"
          autoComplete="off"
          value={value}
          onChange={(event) => onChange(event.target.value)}
          aria-invalid={error ? true : undefined}
          aria-describedby={error ? `${id}-error` : undefined}
          className="h-12 w-full min-w-0 bg-transparent text-center text-lg font-semibold tabular-nums outline-none"
        />
        <button
          type="button"
          aria-label={`More: ${label}`}
          onClick={() => onChange(stepCountQuantity(value, 1))}
          className="flex size-12 shrink-0 items-center justify-center rounded-r-xl active:bg-[#eef1f4]"
        >
          <Plus className="size-4" aria-hidden="true" />
        </button>
      </div>
      {error && (
        <p id={`${id}-error`} className="mt-1.5 text-sm text-[#8d2d39]">
          {error}
        </p>
      )}
    </div>
  );
}
