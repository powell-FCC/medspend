import { Check, Copy } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { copyTextToClipboard } from "@/lib/clipboard";

// One-click copy of exact text (a SKU or a vendor order list). Read-only: it writes nothing
// but the clipboard. Confirms visibly and to screen readers; on failure it says so, and the
// SKU text beside it stays selectable with one tap (select-all).
export function CopyButton({
  text,
  label,
  copiedMessage,
  children,
  className = "",
  messageAlign = "start",
}: {
  text: string;
  // Accessible name, e.g. "Copy SKU 1234567 for Gauze sponges".
  label: string;
  // Announced after a successful copy, e.g. "Copied SKU 1234567".
  copiedMessage: string;
  // Visible text; omit for an icon-only button.
  children?: React.ReactNode;
  className?: string;
  // Which edge the failure message lines up with; "end" for a button at the right edge.
  messageAlign?: "start" | "end";
}) {
  const [state, setState] = useState<"idle" | "copied" | "failed">("idle");
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  useEffect(
    () => () => {
      if (timer.current) clearTimeout(timer.current);
    },
    [],
  );

  async function copy() {
    const ok = await copyTextToClipboard(text);
    setState(ok ? "copied" : "failed");
    if (timer.current) clearTimeout(timer.current);
    timer.current = setTimeout(() => setState("idle"), ok ? 2000 : 4000);
  }

  const copied = state === "copied";
  return (
    // The failure message floats below the button, so showing it never moves the row.
    <span className="relative inline-flex items-center">
      <button
        type="button"
        onClick={() => void copy()}
        aria-label={label}
        data-copy-text={text}
        className={
          "inline-flex min-h-11 min-w-11 shrink-0 items-center justify-center gap-1.5 rounded-md border px-2 text-xs font-semibold transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#f56600] sm:min-h-8 sm:min-w-8 " +
          (copied
            ? "border-[#9fd0b2] bg-[#eef8f2] text-[#286443]"
            : "border-[#d9e0e7] bg-white text-[#3c4f65] hover:bg-[#f0f3f6]") +
          (className ? " " + className : "")
        }
      >
        {copied ? (
          <Check aria-hidden="true" className="size-4" />
        ) : (
          <Copy aria-hidden="true" className="size-4" />
        )}
        {children && <span>{copied ? "Copied" : children}</span>}
      </button>
      <span
        role="status"
        aria-live="polite"
        className={
          state === "failed"
            ? "absolute top-full z-10 mt-1 whitespace-nowrap rounded border border-[#f0c4ca] bg-white px-1.5 py-0.5 text-xs text-[#a83340] shadow-sm " +
              (messageAlign === "end" ? "right-0" : "left-0")
            : "sr-only"
        }
      >
        {copied ? copiedMessage : state === "failed" ? "Copy failed. Select the text instead." : ""}
      </span>
    </span>
  );
}
