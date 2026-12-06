// Phase 7F.2: request intent, how much discretion a requester gives the buyer. The database
// (replace_supply_request_items and supply_request_items_identity_check) is the authority;
// these helpers only choose what the UI offers and refuse contradictions before submit.
//
// Nothing here infers concept membership, certifications or equivalence. Concepts come from
// catalog_product_concepts (server rows); certifications from the requester RPCs.

export const SUBSTITUTION_POLICIES = [
  "exact",
  "vendor_may_vary",
  "approved_alternatives",
  "concept_only",
] as const;

export type SubstitutionPolicy = (typeof SUBSTITUTION_POLICIES)[number];

export type ConceptRef = { id: string; name: string };

// What the requester chooses (composer wording).
export const INTENT_CHOICE_LABELS: Record<SubstitutionPolicy, string> = {
  exact: "Exact product only",
  vendor_may_vary: "Same product, vendor may vary",
  approved_alternatives: "Preferred product, alternatives allowed",
  concept_only: "Concept only",
};

export const INTENT_CHOICE_DESCRIPTIONS: Record<SubstitutionPolicy, string> = {
  exact: "Only this product.",
  vendor_may_vary: "This exact product from any approved vendor.",
  approved_alternatives:
    "This product is preferred. A different product from the same group may be approved instead.",
  concept_only: "Any approved product from this group.",
};

// What reviewers and requesters see on a saved line (short badges).
export const INTENT_DISPLAY_LABELS: Record<SubstitutionPolicy, string> = {
  exact: "Exact product",
  vendor_may_vary: "Vendor may vary",
  approved_alternatives: "Alternatives allowed",
  concept_only: "Any approved product",
};

export const CERTIFICATION_RECHECK_NOTE =
  "Certifications reflect the catalog today and are checked again when the request is fulfilled.";

export function isSubstitutionPolicy(value: unknown): value is SubstitutionPolicy {
  return typeof value === "string" && (SUBSTITUTION_POLICIES as readonly string[]).includes(value);
}

export function intentDisplayLabel(policy: SubstitutionPolicy | null | undefined): string | null {
  return policy ? INTENT_DISPLAY_LABELS[policy] : null;
}

// The product a line names, as the writer sees it.
export type IntentProductIdentity = {
  productId: string | null;
  inventoryItemId: string | null;
  vendorProductId: string | null;
  catalogVendorProductId: string | null;
  catalogProductId: string | null;
  // The exact catalog product the identity resolves to (catalogProductId itself, or the
  // organization product's proven catalog link). Null when the product has none.
  exactCatalogProductId: string | null;
  // Concepts linked to that exact catalog product (catalog_product_concepts).
  concepts: ConceptRef[];
  // Certifications that exact catalog product holds today.
  certificationCodes: string[];
};

// Which policies the UI may offer for a selected product. Legacy behaviour (null, read as
// exact) stays the default for an organization product and for a single vendor listing;
// broader flexibility is opt-in. A catalog product chosen across vendors starts as exact.
// "Vendor may vary" needs a proven exact catalog product: without one, another vendor's item
// cannot be shown to be the same product (names, SKUs and manufacturers prove nothing).
export function allowedPoliciesFor(
  identity: IntentProductIdentity,
): Array<SubstitutionPolicy | null> {
  const alternatives: SubstitutionPolicy[] =
    identity.exactCatalogProductId && identity.concepts.length > 0 ? ["approved_alternatives"] : [];
  if (identity.productId === null && identity.catalogProductId !== null) {
    return ["exact", "vendor_may_vary", ...alternatives];
  }
  // A catalog-linked organization product, or one vendor's listing of a proven catalog product.
  if (identity.exactCatalogProductId !== null) {
    return [null, "vendor_may_vary", ...alternatives];
  }
  // An unlinked organization product, a product-less inventory item or an unlinked listing
  // has no proven exact product to vary: exact (legacy) only.
  return [null];
}

// The choice the options sheet starts on for a saved intent. A stored "exact" on an
// organization product or a single listing (required certifications store it) is the same
// "Exact product only" choice those products offer as null; effectivePolicy stores "exact"
// again while certifications are required. Any other saved policy is shown as saved, even
// when it can no longer be chosen, so it is never rewritten without the requester acting.
export function sheetPolicyFor(
  identity: IntentProductIdentity,
  policy: SubstitutionPolicy | null,
): SubstitutionPolicy | null {
  const allowed = allowedPoliciesFor(identity);
  return policy === "exact" && !allowed.includes("exact") && allowed.includes(null) ? null : policy;
}

// The policy the sheet saves for its choice. "Exact product only" shown for a saved "exact"
// stays "exact" (same meaning), so opening and saving the sheet never rewrites the record.
export function sheetSavePolicy(
  saved: SubstitutionPolicy | null,
  chosen: SubstitutionPolicy | null,
): SubstitutionPolicy | null {
  return chosen === null && saved === "exact" ? "exact" : chosen;
}

export const VENDOR_FLEX_UNLINKED_NOTICE =
  "Saved as “Same product, vendor may vary”. This product is not linked to a catalog product, so another vendor's item cannot be confirmed as the same product and this choice cannot be selected again. The request keeps it until you choose another option and save.";

// Why a saved line's policy cannot be chosen again for its product, or null when it can.
// The saved intent is left as it is; only an explicit choice changes it.
export function savedPolicyNotice(
  identity: IntentProductIdentity,
  policy: SubstitutionPolicy | null,
): string | null {
  const shown = sheetPolicyFor(identity, policy);
  if (shown === null || allowedPoliciesFor(identity).includes(shown)) return null;
  if (shown === "vendor_may_vary" && identity.exactCatalogProductId === null) {
    return VENDOR_FLEX_UNLINKED_NOTICE;
  }
  return `Saved as “${INTENT_CHOICE_LABELS[shown]}”, which is not available for this product now. The request keeps it until you choose another option and save.`;
}

export function defaultPolicyFor(identity: IntentProductIdentity): SubstitutionPolicy | null {
  return identity.catalogProductId !== null && identity.productId === null ? "exact" : null;
}

export function normalizeCertificationCodes(codes: readonly string[] | null | undefined): string[] {
  return [...new Set((codes ?? []).filter((code) => code.trim().length > 0))].sort();
}

export type IntentProblem =
  | "certifications_not_held"
  | "certifications_unprovable"
  | "concept_required"
  | "concept_not_linked"
  | "policy_not_allowed"
  | "too_many_certifications";

export const INTENT_PROBLEM_MESSAGES: Record<IntentProblem, string> = {
  certifications_not_held:
    "This product does not currently meet the required certification. Choose a certified product or remove the requirement.",
  certifications_unprovable:
    "This product has no catalog certification record, so a certification cannot be required for it.",
  concept_required: "Choose the product group alternatives may come from.",
  concept_not_linked: "This product is not part of the selected product group.",
  policy_not_allowed: "That choice is not available for this product.",
  too_many_certifications: "Require at most 10 certifications.",
};

// Contradictions the writer would refuse, caught before submit. Returns null when valid.
export function intentProblem(
  identity: IntentProductIdentity,
  policy: SubstitutionPolicy | null,
  conceptId: string | null,
  requiredCertificationCodes: readonly string[],
): IntentProblem | null {
  if (!allowedPoliciesFor(identity).includes(policy)) return "policy_not_allowed";
  const required = normalizeCertificationCodes(requiredCertificationCodes);
  if (required.length > 10) return "too_many_certifications";
  if (policy === "approved_alternatives") {
    if (!conceptId) return "concept_required";
    if (!identity.concepts.some((concept) => concept.id === conceptId)) return "concept_not_linked";
  }
  if (required.length > 0) {
    if (!identity.exactCatalogProductId) return "certifications_unprovable";
    if (!required.every((code) => identity.certificationCodes.includes(code))) {
      return "certifications_not_held";
    }
  }
  return null;
}

// The policy actually stored. An organization product keeps legacy behaviour (null, read as
// exact); requiring a certification needs a stored policy, and "exact" is the same meaning.
export function effectivePolicy(
  policy: SubstitutionPolicy | null,
  requiredCertificationCodes: readonly string[],
): SubstitutionPolicy | null {
  return policy ?? (requiredCertificationCodes.length > 0 ? "exact" : null);
}

// Certification codes a product may require: only those it currently holds.
export function requirableCertifications(identity: IntentProductIdentity): string[] {
  return identity.exactCatalogProductId
    ? normalizeCertificationCodes(identity.certificationCodes)
    : [];
}

// Server availability words, shown conservatively. None of them claims stock.
export type RequestAvailability = "requestable" | "limited" | "unavailable";

export const AVAILABILITY_LABELS: Record<RequestAvailability, string> = {
  requestable: "Available to request",
  limited: "Limited or unknown availability",
  unavailable: "Unavailable",
};

export function parseAvailability(value: unknown): RequestAvailability {
  return value === "requestable" || value === "limited" ? value : "unavailable";
}

// Last-resort line name when nothing names the line (for example a catalog identity this
// organization can no longer see). Says what kind of line it is instead of "Requested item".
export function requestLineFallbackName(policy: SubstitutionPolicy | null): string {
  if (policy === "concept_only") return "Any approved product (group unavailable)";
  if (policy) return "Catalog product (no longer available)";
  return "Requested item";
}

export type CertificationNames = ReadonlyMap<string, string>;

export function certificationNameMap(
  types: ReadonlyArray<{ code: string; name: string }>,
): CertificationNames {
  return new Map(types.map((type) => [type.code, type.name]));
}

export function certificationLabel(code: string, names: CertificationNames): string {
  return (
    names.get(code) ??
    code
      .split("_")
      .filter(Boolean)
      .map((word) => word[0]!.toUpperCase() + word.slice(1))
      .join(" ")
  );
}
