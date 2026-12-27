import QRCode from "qrcode";

// Printed QR labels for storage locations. The code holds only the count link
// (<origin>/count/<opaque token>): no organization, user or quantity data.

export async function qrLabelSvg(url: string): Promise<string> {
  return QRCode.toString(url, { type: "svg", errorCorrectionLevel: "M", margin: 2 });
}

const escapeHtml = (value: string) =>
  value.replace(
    /[&<>"']/g,
    (char) =>
      ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[char] as string,
  );

export interface PrintableLabel {
  name: string;
  // Where it is, when it sits inside another location ("First Team ATR").
  within?: string;
  svg: string;
}

// A self-contained page for printing labels, two to a row. Names are escaped; the SVG comes
// from qrLabelSvg, never from user input.
export function printableLabelsHtml(labels: PrintableLabel[]): string {
  const title = labels.length === 1 ? `${escapeHtml(labels[0].name)} QR label` : "QR labels";
  const cards = labels
    .map(
      (label) =>
        `<div class="label">${label.svg}<p class="name">${escapeHtml(label.name)}</p>${
          label.within ? `<p class="within">${escapeHtml(label.within)}</p>` : ""
        }
<p class="hint">Scan to see what's inside</p></div>`,
    )
    .join("");
  return `<!doctype html><html><head><meta charset="utf-8"><title>${title}</title>
<style>
  @page { margin: 12mm; }
  body { font-family: system-ui, -apple-system, sans-serif; margin: 0; display: flex; flex-wrap: wrap; gap: 6mm; justify-content: center; }
  .label { width: 70mm; border: 1px solid #c9d1da; border-radius: 4mm; padding: 6mm; text-align: center; break-inside: avoid; }
  .label svg { width: 56mm; height: 56mm; }
  .name { font-size: 15pt; font-weight: 700; margin: 2mm 0 1mm; word-break: break-word; }
  .within { font-size: 10pt; margin: 0 0 1mm; word-break: break-word; }
  .hint { font-size: 9pt; color: #4d5b6c; margin: 0; }
</style></head><body>${cards}</body></html>`;
}

export const printableLabelHtml = (locationName: string, svg: string) =>
  printableLabelsHtml([{ name: locationName, svg }]);

// Prints a page from a hidden frame, so the app behind it stays where it was.
export function printHtml(html: string): boolean {
  const frame = document.createElement("iframe");
  frame.setAttribute("aria-hidden", "true");
  frame.style.cssText = "position:fixed;width:0;height:0;border:0;right:0;bottom:0";
  document.body.appendChild(frame);
  const target = frame.contentWindow;
  if (!target?.document) {
    frame.remove();
    return false;
  }
  target.document.open();
  target.document.write(html);
  target.document.close();
  target.focus();
  target.print();
  window.setTimeout(() => frame.remove(), 1000);
  return true;
}
