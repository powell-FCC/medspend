// Copies exact text to the clipboard. Uses the async Clipboard API where the page may (secure
// context), and falls back to a hidden, read-only textarea and execCommand("copy") for older
// mobile browsers and non-secure previews. Resolves false when neither works; never throws.
// It touches only the clipboard: no request, catalog or network state.

type ClipboardEnvironment = {
  navigator?: { clipboard?: { writeText?: (text: string) => Promise<void> } };
  isSecureContext?: boolean;
  document?: Document;
};

export async function copyTextToClipboard(
  text: string,
  env: ClipboardEnvironment = globalThis as unknown as ClipboardEnvironment,
): Promise<boolean> {
  const writeText = env.navigator?.clipboard?.writeText;
  if (writeText && env.isSecureContext !== false) {
    try {
      await writeText.call(env.navigator!.clipboard, text);
      return true;
    } catch {
      // Permission refused or no user activation: try the fallback below.
    }
  }
  return legacyCopy(text, env.document);
}

function legacyCopy(text: string, doc: Document | undefined): boolean {
  if (!doc?.body || typeof doc.execCommand !== "function") return false;
  const active = doc.activeElement as HTMLElement | null;
  const area = doc.createElement("textarea");
  area.value = text;
  area.setAttribute("readonly", "");
  area.setAttribute("aria-hidden", "true");
  area.style.position = "fixed";
  area.style.top = "0";
  area.style.left = "-9999px";
  area.style.opacity = "0";
  // Inside the pressed button's container, so a modal's focus trap (the request drawer) keeps
  // the selection instead of pulling focus back out.
  const host = active?.parentElement ?? doc.body;
  host.appendChild(area);
  try {
    area.select();
    area.setSelectionRange(0, text.length);
    return doc.execCommand("copy");
  } catch {
    return false;
  } finally {
    host.removeChild(area);
    // Keep keyboard focus on the button that was pressed.
    active?.focus?.();
  }
}
