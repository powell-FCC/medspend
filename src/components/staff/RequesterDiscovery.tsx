// Phase 7F.2 requester discovery UI: concept cards, the concept drill-in, the certification
// filter, and the options sheet where a requester chooses how flexible a line is. Nothing
// here shows a price, an offer, a vendor ranking or a recommendation, and nothing says two
// products are interchangeable: "alternatives allowed" only records permission.
import { ArrowLeft, Layers, ShieldCheck, SlidersHorizontal } from "lucide-react";
import { useEffect, useId, useMemo, useState } from "react";
import {
  Sheet,
  SheetContent,
  SheetDescription,
  SheetHeader,
  SheetTitle,
} from "@/components/ui/sheet";
import { StaffErrorState, StaffListSkeleton } from "@/components/staff/StaffStates";
import type { RequesterConceptProductsState } from "@/components/staff/useStaffProductSearch";
import {
  AVAILABILITY_LABELS,
  CERTIFICATION_RECHECK_NOTE,
  INTENT_CHOICE_DESCRIPTIONS,
  INTENT_CHOICE_LABELS,
  INTENT_DISPLAY_LABELS,
  INTENT_PROBLEM_MESSAGES,
  allowedPoliciesFor,
  intentProblem,
  normalizeCertificationCodes,
  requirableCertifications,
  savedPolicyNotice,
  sheetPolicyFor,
  sheetSavePolicy,
  certificationLabel,
  type CertificationNames,
  type IntentProductIdentity,
  type RequestAvailability,
  type SubstitutionPolicy,
} from "@/supply-requests/request-intent";
import {
  PURCHASE_RESTRICTION_LABELS,
  describeAttributes,
  type RequesterCertificationType,
  type RequesterConcept,
  type RequesterProduct,
} from "@/supply-requests/requester-discovery";
import type {
  StaffProductSelection,
  StaffRequestIntent,
} from "@/supply-requests/staff-request-cart";

const chip =
  "inline-flex max-w-full items-center gap-1 rounded-full px-2 py-0.5 text-[0.7rem] font-medium leading-4 [overflow-wrap:anywhere]";

export function CertificationBadges({
  codes,
  names,
}: {
  codes: readonly string[];
  names: CertificationNames;
}) {
  if (codes.length === 0) return null;
  return (
    <>
      {codes.map((code) => (
        <span
          key={code}
          data-badge="certification"
          className={`${chip} bg-[#e9f6ee] text-[#226140]`}
        >
          <ShieldCheck className="size-3" aria-hidden="true" />
          {certificationLabel(code, names)}
        </span>
      ))}
    </>
  );
}

// Only states that need attention are shown; "available to request" is the quiet default.
export function AvailabilityBadge({ availability }: { availability: RequestAvailability }) {
  if (availability === "requestable") return null;
  return (
    <span
      data-badge="availability"
      className={`${chip} ${availability === "limited" ? "bg-[#fff6e5] text-[#7a4b00]" : "bg-[#fff0f1] text-[#8d2d39]"}`}
    >
      {AVAILABILITY_LABELS[availability]}
    </span>
  );
}

// The intent of a saved or cart line, in reviewer words, plus required certifications.
export function IntentSummary({
  policy,
  conceptName,
  requiredCertificationCodes,
  names,
}: {
  policy: SubstitutionPolicy | null | undefined;
  conceptName?: string | null;
  requiredCertificationCodes?: readonly string[] | null;
  names: CertificationNames;
}) {
  const required = normalizeCertificationCodes(requiredCertificationCodes);
  if (!policy && required.length === 0) return null;
  return (
    <span className="mt-1 flex flex-wrap gap-1">
      {policy && (
        <span data-badge="intent" className={`${chip} bg-[#eef3f8] text-[#29384b]`}>
          {INTENT_DISPLAY_LABELS[policy]}
          {policy === "approved_alternatives" && conceptName ? ` · ${conceptName}` : ""}
        </span>
      )}
      {required.map((code) => (
        <span
          key={code}
          data-badge="required-certification"
          className={`${chip} bg-[#e9f6ee] text-[#226140]`}
        >
          <ShieldCheck className="size-3" aria-hidden="true" />
          Requires {certificationLabel(code, names)}
        </span>
      ))}
    </span>
  );
}

export function CertificationFilter({
  types,
  selected,
  onChange,
}: {
  types: RequesterCertificationType[];
  selected: string[];
  onChange: (codes: string[]) => void;
}) {
  if (types.length === 0) return null;
  return (
    <fieldset className="mt-3">
      <legend className="sr-only">Only show products with these certifications</legend>
      <div className="flex flex-wrap gap-2">
        {types.map((type) => {
          const on = selected.includes(type.code);
          return (
            <button
              key={type.code}
              type="button"
              aria-pressed={on}
              onClick={() =>
                onChange(
                  on ? selected.filter((code) => code !== type.code) : [...selected, type.code],
                )
              }
              className={`inline-flex min-h-11 items-center gap-1.5 rounded-full border px-3 text-sm font-medium ${
                on
                  ? "border-[#226140] bg-[#e9f6ee] text-[#174a30]"
                  : "border-[#dce2e8] bg-white text-[#3d4b5c]"
              }`}
            >
              <ShieldCheck className="size-4" aria-hidden="true" />
              {type.name}
            </button>
          );
        })}
      </div>
      {selected.length > 0 && (
        <p className="mt-2 text-xs leading-5 text-[#697687]">{CERTIFICATION_RECHECK_NOTE}</p>
      )}
    </fieldset>
  );
}

export function ConceptResults({
  concepts,
  onOpen,
}: {
  concepts: RequesterConcept[];
  onOpen: (concept: RequesterConcept) => void;
}) {
  if (concepts.length === 0) return null;
  return (
    <ul aria-label="Product groups" className="mb-3 space-y-2">
      {concepts.map((concept) => (
        <li key={concept.conceptId}>
          <button
            type="button"
            onClick={() => onOpen(concept)}
            className="flex min-h-14 w-full items-center gap-3 rounded-2xl border border-[#dce3eb] bg-[#f7f9fb] px-4 py-3 text-left active:bg-[#eef2f6]"
          >
            <Layers className="size-5 shrink-0 text-[#526174]" aria-hidden="true" />
            <span className="min-w-0 flex-1">
              <span className="block font-semibold leading-6 text-[#071d38] [overflow-wrap:anywhere]">
                {concept.name}
              </span>
              <span className="block text-xs leading-5 text-[#697687]">
                Product group · {concept.memberProductCount}{" "}
                {concept.memberProductCount === 1 ? "product" : "products"}
              </span>
            </span>
            <AvailabilityBadge availability={concept.availability} />
          </button>
        </li>
      ))}
    </ul>
  );
}

export function ConceptBrowser({
  concept,
  state,
  onBack,
  onRequestAny,
  cartFull,
  renderProduct,
}: {
  concept: RequesterConcept;
  state: RequesterConceptProductsState;
  onBack: () => void;
  onRequestAny: () => void;
  cartFull: boolean;
  renderProduct: (product: RequesterProduct, listed: RequesterProduct[]) => React.ReactNode;
}) {
  const headingId = useId();
  return (
    <section aria-labelledby={headingId}>
      <button
        type="button"
        onClick={onBack}
        className="inline-flex min-h-11 items-center gap-2 py-2 text-sm font-semibold text-[#526174]"
      >
        <ArrowLeft className="size-4" aria-hidden="true" /> Back to search
      </button>
      <div className="rounded-2xl border border-[#dce3eb] bg-[#f7f9fb] p-4">
        <h3
          id={headingId}
          className="text-lg font-semibold text-[#071d38] [overflow-wrap:anywhere]"
        >
          {concept.name}
        </h3>
        <p className="mt-1 text-sm leading-6 text-[#526174]">
          Choose one product, or let the reviewer pick any approved product from this group.
        </p>
        <button
          type="button"
          onClick={onRequestAny}
          disabled={cartFull}
          className="mt-3 inline-flex min-h-11 items-center gap-2 rounded-xl border border-[#f56600] px-3.5 font-semibold text-[#d95700] active:bg-[#fff3ea] disabled:opacity-50"
        >
          Request any approved product
        </button>
      </div>
      <div className="mt-3" aria-live="polite">
        {state.status === "loading" && <StaffListSkeleton label="Loading products" />}
        {state.status === "error" && (
          <StaffErrorState
            message="We couldn't load this group's products."
            onRetry={state.retry}
          />
        )}
        {state.status === "ready" &&
          (state.products.length === 0 ? (
            <p className="rounded-2xl bg-white/70 px-4 py-3 text-sm text-[#697687]">
              No products in this group match your filters.
            </p>
          ) : (
            <ul
              aria-label={`Products in ${concept.name}`}
              className="divide-y divide-[#edf0f3] overflow-hidden rounded-2xl border border-[#e1e6ec] bg-white shadow-[0_4px_18px_rgba(7,29,56,0.04)]"
            >
              {state.products.map((product) => renderProduct(product, state.products))}
            </ul>
          ))}
      </div>
    </section>
  );
}

export function OptionsButton({ name, onClick }: { name: string; onClick: () => void }) {
  return (
    <button
      type="button"
      onClick={onClick}
      aria-label={`Details and options for ${name}`}
      className="flex size-11 items-center justify-center rounded-full text-[#526174] active:bg-[#eef1f4]"
    >
      <SlidersHorizontal className="size-5" aria-hidden="true" />
    </button>
  );
}

// What the options sheet edits.
export type IntentSheetTarget =
  | {
      kind: "product";
      // Product facts (name, attributes, concepts, certifications) for display.
      product: Pick<
        RequesterProduct,
        | "productName"
        | "manufacturer"
        | "vendorName"
        | "vendorSku"
        | "packageDisplay"
        | "specification"
        | "variantDetail"
      > &
        Partial<
          Pick<
            RequesterProduct,
            "brandName" | "attributes" | "availability" | "purchaseRestriction"
          >
        >;
      identity: IntentProductIdentity;
      intent: StaffRequestIntent;
      cartKey: string | null;
      // What is added when this is not yet in the cart.
      selection: StaffProductSelection | null;
    }
  | {
      kind: "concept";
      concept: { id: string; name: string };
      requiredCertificationCodes: string[];
      cartKey: string | null;
    };

export function RequestIntentSheet({
  target,
  certificationTypes,
  names,
  cartFull,
  onClose,
  onSave,
}: {
  target: IntentSheetTarget | null;
  certificationTypes: RequesterCertificationType[];
  names: CertificationNames;
  cartFull: boolean;
  onClose: () => void;
  onSave: (target: IntentSheetTarget, intent: StaffRequestIntent) => void;
}) {
  const open = target !== null;
  const [policy, setPolicy] = useState<SubstitutionPolicy | null>(null);
  const [conceptId, setConceptId] = useState<string | null>(null);
  const [required, setRequired] = useState<string[]>([]);
  const groupName = useId();

  useEffect(() => {
    if (!target) return;
    if (target.kind === "product") {
      setPolicy(sheetPolicyFor(target.identity, target.intent.substitutionPolicy));
      setConceptId(target.intent.catalogConceptId ?? target.identity.concepts[0]?.id ?? null);
      setRequired(target.intent.requiredCertificationCodes);
    } else {
      setPolicy("concept_only");
      setConceptId(target.concept.id);
      setRequired(target.requiredCertificationCodes);
    }
  }, [target]);

  const allowed = useMemo(
    () =>
      target?.kind === "product" ? allowedPoliciesFor(target.identity) : ["concept_only" as const],
    [target],
  );
  const requirable = useMemo(
    () =>
      target?.kind === "product"
        ? requirableCertifications(target.identity)
        : certificationTypes.map((type) => type.code),
    [target, certificationTypes],
  );
  // A saved policy this product can no longer be given (for example "vendor may vary" on an
  // organization product with no catalog link) is explained and kept until the requester
  // explicitly picks another option and saves.
  const savedNotice =
    target?.kind === "product" && target.cartKey
      ? savedPolicyNotice(target.identity, target.intent.substitutionPolicy)
      : null;
  const problem =
    target?.kind === "product"
      ? intentProblem(
          target.identity,
          policy,
          policy === "approved_alternatives" ? conceptId : null,
          required,
        )
      : required.length > 10
        ? "too_many_certifications"
        : null;
  // Certification controls appear only where certification data exists.
  const certificationCodes = normalizeCertificationCodes([
    ...certificationTypes.map((type) => type.code),
    ...required,
  ]);

  function save() {
    if (!target || problem) return;
    const concepts = target.kind === "product" ? target.identity.concepts : [target.concept];
    const chosenConcept =
      policy === "approved_alternatives" || policy === "concept_only"
        ? (concepts.find((concept) => concept.id === conceptId) ?? null)
        : null;
    onSave(target, {
      substitutionPolicy:
        target.kind === "product"
          ? sheetSavePolicy(target.intent.substitutionPolicy, policy)
          : policy,
      catalogConceptId: chosenConcept?.id ?? null,
      conceptName: chosenConcept?.name ?? null,
      requiredCertificationCodes: normalizeCertificationCodes(required),
    });
  }

  const title =
    target?.kind === "product" ? target.product.productName : (target?.concept.name ?? "");
  const product = target?.kind === "product" ? target.product : null;
  const identity = target?.kind === "product" ? target.identity : null;
  const attributeLines = product?.attributes ? describeAttributes(product.attributes) : [];
  const facts = product
    ? [
        product.brandName ?? product.manufacturer,
        product.specification ?? product.variantDetail,
        product.vendorName,
        product.vendorSku ? `SKU ${product.vendorSku}` : null,
        product.packageDisplay && product.packageDisplay.toLowerCase() !== "unknown"
          ? product.packageDisplay
          : null,
      ].filter((value): value is string => !!value)
    : [];

  return (
    <Sheet open={open} onOpenChange={(next) => !next && onClose()}>
      <SheetContent side="bottom" className="max-h-[90dvh] overflow-y-auto rounded-t-3xl">
        <SheetHeader className="text-left">
          <SheetTitle className="[overflow-wrap:anywhere]">{title}</SheetTitle>
          <SheetDescription>
            {target?.kind === "concept"
              ? "Any approved product from this group. The reviewer chooses the product."
              : "Product details and how flexible this request can be."}
          </SheetDescription>
        </SheetHeader>

        {product && (
          <div className="mt-4 space-y-2 text-sm leading-6 text-[#344256]">
            {facts.length > 0 && <p className="[overflow-wrap:anywhere]">{facts.join(" · ")}</p>}
            {attributeLines.length > 0 && (
              <ul className="text-[#526174]">
                {attributeLines.map((line) => (
                  <li key={line}>{line}</li>
                ))}
              </ul>
            )}
            <div className="flex flex-wrap gap-1">
              <CertificationBadges codes={identity?.certificationCodes ?? []} names={names} />
              {product.availability && <AvailabilityBadge availability={product.availability} />}
              {product.purchaseRestriction && (
                <span className={`${chip} bg-[#fff6e5] text-[#7a4b00]`}>
                  {PURCHASE_RESTRICTION_LABELS[product.purchaseRestriction] ??
                    "Restricted purchase"}
                </span>
              )}
            </div>
            {(identity?.certificationCodes.length ?? 0) > 0 && (
              <p className="text-xs text-[#697687]">{CERTIFICATION_RECHECK_NOTE}</p>
            )}
            {(identity?.concepts.length ?? 0) > 0 && (
              <p className="text-xs text-[#697687]">
                Product group: {identity!.concepts.map((concept) => concept.name).join(", ")}
              </p>
            )}
          </div>
        )}

        {savedNotice && (
          <p
            role="status"
            className="mt-4 rounded-xl bg-[#fff6e5] p-3 text-sm leading-6 text-[#7a4b00]"
          >
            {savedNotice}
          </p>
        )}

        {target?.kind === "product" && (allowed.length > 1 || savedNotice) && (
          <fieldset className="mt-5">
            <legend className="text-sm font-semibold text-[#071d38]">
              How flexible is this request?
            </legend>
            <div className="mt-2 space-y-2">
              {allowed.map((option) => {
                const label = INTENT_CHOICE_LABELS[option ?? "exact"];
                const description = INTENT_CHOICE_DESCRIPTIONS[option ?? "exact"];
                const id = `${groupName}-${option ?? "legacy"}`;
                return (
                  <label
                    key={option ?? "legacy"}
                    htmlFor={id}
                    className={`flex min-h-12 cursor-pointer items-start gap-3 rounded-xl border p-3 ${
                      policy === option ? "border-[#071d38] bg-[#f4f7fa]" : "border-[#dce2e8]"
                    }`}
                  >
                    <input
                      id={id}
                      type="radio"
                      name={groupName}
                      checked={policy === option}
                      onChange={() => setPolicy(option)}
                      className="mt-1 size-4 accent-[#071d38]"
                    />
                    <span>
                      <span className="block font-medium text-[#071d38]">{label}</span>
                      <span className="block text-xs leading-5 text-[#697687]">{description}</span>
                    </span>
                  </label>
                );
              })}
            </div>
          </fieldset>
        )}

        {target?.kind === "product" &&
          policy === "approved_alternatives" &&
          target.identity.concepts.length > 0 && (
            <fieldset className="mt-4">
              <legend className="text-sm font-semibold text-[#071d38]">
                Alternatives may come from
              </legend>
              <div className="mt-2 space-y-2">
                {target.identity.concepts.map((concept) => (
                  <label key={concept.id} className="flex min-h-11 items-center gap-3 text-sm">
                    <input
                      type="radio"
                      name={`${groupName}-concept`}
                      checked={conceptId === concept.id}
                      onChange={() => setConceptId(concept.id)}
                      className="size-4 accent-[#071d38]"
                    />
                    {concept.name}
                  </label>
                ))}
              </div>
              <p className="mt-1 text-xs leading-5 text-[#697687]">
                This product stays your first choice. Alternatives are not automatically the same; a
                reviewer decides.
              </p>
            </fieldset>
          )}

        {certificationCodes.length > 0 && (
          <fieldset className="mt-5">
            <legend className="text-sm font-semibold text-[#071d38]">
              Required certifications
            </legend>
            <div className="mt-2 space-y-2">
              {certificationCodes.map((code) => {
                const canRequire = requirable.includes(code);
                const checked = required.includes(code);
                const id = `${groupName}-cert-${code}`;
                return (
                  <div key={code}>
                    <label htmlFor={id} className="flex min-h-11 items-center gap-3 text-sm">
                      <input
                        id={id}
                        type="checkbox"
                        checked={checked}
                        disabled={!canRequire && !checked}
                        onChange={() =>
                          setRequired((current) =>
                            checked
                              ? current.filter((value) => value !== code)
                              : [...current, code],
                          )
                        }
                        className="size-4 accent-[#226140]"
                      />
                      <span className={!canRequire && !checked ? "text-[#9aa3ad]" : ""}>
                        {certificationLabel(code, names)}
                        {!canRequire &&
                          target?.kind === "product" &&
                          " — this product does not have it"}
                      </span>
                    </label>
                  </div>
                );
              })}
            </div>
            <p className="mt-1 text-xs leading-5 text-[#697687]">{CERTIFICATION_RECHECK_NOTE}</p>
          </fieldset>
        )}

        {problem && !(savedNotice && problem === "policy_not_allowed") && (
          <p role="alert" className="mt-4 rounded-xl bg-[#fff0f1] p-3 text-sm text-[#a83340]">
            {INTENT_PROBLEM_MESSAGES[problem]}
          </p>
        )}

        <div className="sticky bottom-0 mt-6 bg-white pb-[env(safe-area-inset-bottom)] pt-2">
          <button
            type="button"
            onClick={save}
            disabled={!!problem || (!target?.cartKey && cartFull)}
            className="flex min-h-12 w-full items-center justify-center rounded-xl bg-[#071d38] px-5 font-semibold text-white active:bg-[#0d2a4d] disabled:bg-[#9aa3ad]"
          >
            {target?.cartKey
              ? "Save changes"
              : target?.kind === "concept"
                ? "Request any approved product"
                : "Add to request"}
          </button>
        </div>
      </SheetContent>
    </Sheet>
  );
}
