// The address printed on QR labels. A label outlives the browser it was printed from, so it
// never uses the current page's address (a preview or local address would be printed).
export const DEFAULT_PUBLIC_APP_ORIGIN = "https://app.sport-spend.com";

export function publicAppOrigin(
  configured: string | undefined = import.meta.env?.VITE_PUBLIC_APP_ORIGIN,
): string {
  try {
    const url = new URL(configured ?? "");
    if (url.protocol === "https:") return url.origin;
  } catch {
    // Not configured, or not an address: use the default.
  }
  return DEFAULT_PUBLIC_APP_ORIGIN;
}
