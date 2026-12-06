// Phase 7F.2: requester discovery, request intent in the cart, editing, Request Again, labels
// and the price boundary. Pure logic and static checks; the SQL behavior suite covers the RPCs.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import {
  allowedPoliciesFor,
  defaultPolicyFor,
  effectivePolicy,
  INTENT_CHOICE_LABELS,
  INTENT_DISPLAY_LABELS,
  intentProblem,
  requestLineFallbackName,
  requirableCertifications,
  savedPolicyNotice,
  sheetPolicyFor,
  sheetSavePolicy,
  VENDOR_FLEX_UNLINKED_NOTICE,
  type IntentProductIdentity,
} from "../src/supply-requests/request-intent.ts";
import {
  addConceptToCart,
  addProductToCart,
  cartItemFromRequestItem,
  changeCartItemIntent,
  createConceptCartItem,
  createCustomCartItem,
  createStructuredCartItem,
  toSubmissionItem,
  type StaffProductSelection,
  type StructuredStaffRequestCartItem,
} from "../src/supply-requests/staff-request-cart.ts";
import {
  buildRequestAgainLines,
  CERTIFICATION_UNMET_REASON,
  VENDOR_FLEX_UNLINKED_REASON,
  type AvailabilityLookups,
} from "../src/supply-requests/staff-workspace.ts";
import {
  requesterRowSchema,
  splitRequesterRows,
  toRequesterProduct,
  type RequesterRow,
} from "../src/supply-requests/requester-discovery.ts";
import { supplyRequestItemSchema } from "../src/supply-requests/validation.ts";
import { requestItemIsCustom } from "../src/supply-requests/admin-request-inbox.ts";
import type { SupplyRequestItemViewModel } from "../src/supply-requests/staff-dashboard.ts";

const read = (path: string) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");
const uuid = (n: number) => `7f200000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const CP = uuid(301);
const CP2 = uuid(302);
const CONCEPT = { id: uuid(901), name: "Creatine Monohydrate" };
const NSF = "nsf_certified_for_sport";

const identity = (overrides: Partial<IntentProductIdentity> = {}): IntentProductIdentity => ({
  productId: null,
  inventoryItemId: null,
  vendorProductId: null,
  catalogVendorProductId: null,
  catalogProductId: null,
  exactCatalogProductId: null,
  concepts: [],
  certificationCodes: [],
  ...overrides,
});

const selection = (overrides: Partial<StaffProductSelection> = {}): StaffProductSelection => ({
  productName: "Momentum Creatine 450 g",
  manufacturer: null,
  vendorName: null,
  vendorSku: null,
  packageDisplay: "",
  specification: null,
  inventoryItemId: null,
  productId: null,
  vendorProductId: null,
  catalogVendorProductId: null,
  ...overrides,
});

const emptyLookups: AvailabilityLookups = {
  products: new Map(),
  inventory: new Map(),
  catalog: new Map(),
  specifications: new Map(),
};

function row(overrides: Partial<RequesterRow> = {}): RequesterRow {
  return {
    result_type: "catalog_product",
    result_key: `catalog-vendor-product:${uuid(401)}`,
    group_key: `catalog-product:${CP}`,
    rank: 1,
    catalog_concept_id: null,
    catalog_product_id: CP,
    product_id: null,
    inventory_item_id: null,
    vendor_product_id: null,
    catalog_vendor_product_id: uuid(401),
    identity_source: "global_catalog",
    display_name: "Momentum Creatine 450 g",
    brand_name: "Momentum",
    manufacturer: null,
    vendor_name: "Alpha",
    variant_detail: null,
    package_display: "450 g",
    package_status: "unknown",
    pack_size: null,
    unit: null,
    attributes: { size: "450 g" },
    certification_codes: [NSF],
    availability: "requestable",
    eligible_listing_count: 1,
    member_product_count: null,
    concepts: [CONCEPT],
    purchase_restriction: null,
    reference_code: "A-1",
    is_saved: false,
    approved_request_count: 0,
    last_approved_at: null,
    purchase_count: 0,
    last_purchased_at: null,
    match_tier: 3,
    ...overrides,
  };
}

test("intent choices use the requester and reviewer wording from the brief", () => {
  assert.deepEqual(INTENT_CHOICE_LABELS, {
    exact: "Exact product only",
    vendor_may_vary: "Same product, vendor may vary",
    approved_alternatives: "Preferred product, alternatives allowed",
    concept_only: "Concept only",
  });
  assert.deepEqual(INTENT_DISPLAY_LABELS, {
    exact: "Exact product",
    vendor_may_vary: "Vendor may vary",
    approved_alternatives: "Alternatives allowed",
    concept_only: "Any approved product",
  });
  // Nothing claims two products are equivalent.
  for (const file of [
    "src/supply-requests/request-intent.ts",
    "src/components/staff/RequesterDiscovery.tsx",
    "src/components/staff/RequestLineIntent.tsx",
  ]) {
    assert.doesNotMatch(read(file), /\bequivalent\b/i, file);
  }
});

test("safe defaults: organization products and single listings stay legacy; catalog products start exact", () => {
  const orgProduct = identity({
    productId: uuid(601),
    exactCatalogProductId: CP,
    concepts: [CONCEPT],
  });
  assert.equal(defaultPolicyFor(orgProduct), null);
  assert.deepEqual(allowedPoliciesFor(orgProduct), [
    null,
    "vendor_may_vary",
    "approved_alternatives",
  ]);

  // No proven catalog product: exact (legacy) only (B2).
  const unlinkedOrgProduct = identity({ productId: uuid(602) });
  assert.deepEqual(allowedPoliciesFor(unlinkedOrgProduct), [null]);

  const catalogProduct = identity({ catalogProductId: CP, exactCatalogProductId: CP });
  assert.equal(defaultPolicyFor(catalogProduct), "exact");
  assert.deepEqual(allowedPoliciesFor(catalogProduct), ["exact", "vendor_may_vary"]);

  const listing = identity({
    catalogVendorProductId: uuid(401),
    exactCatalogProductId: CP,
    concepts: [CONCEPT],
  });
  assert.equal(defaultPolicyFor(listing), null);
  assert.deepEqual(allowedPoliciesFor(listing), [null, "vendor_may_vary", "approved_alternatives"]);

  // A product-less inventory item can only be requested as it is.
  assert.deepEqual(allowedPoliciesFor(identity({ inventoryItemId: uuid(682) })), [null]);

  // One-tap add never broadens.
  assert.equal(
    createStructuredCartItem("k", selection({ productId: uuid(601) }), 1).substitutionPolicy,
    null,
  );
  assert.equal(
    createStructuredCartItem("k", selection({ catalogProductId: CP }), 1).substitutionPolicy,
    "exact",
  );
});

test("B2: vendor flexibility needs a proven catalog product, never names or vendor facts", () => {
  // Unlinked organization product, however catalog-like its own facts are.
  const unlinked = identity({
    productId: uuid(602),
    vendorProductId: uuid(652),
    inventoryItemId: uuid(682),
  });
  assert.deepEqual(allowedPoliciesFor(unlinked), [null]);
  assert.equal(intentProblem(unlinked, "vendor_may_vary", null, []), "policy_not_allowed");
  assert.equal(intentProblem(unlinked, null, null, []), null, "exact/legacy still works");
  assert.equal(defaultPolicyFor(unlinked), null);
  // A product whose name matches a catalog product is still unlinked: the cart has no name path.
  const sameName = createStructuredCartItem(
    "k",
    selection({ productId: uuid(602), productName: "Momentum Creatine 450 g" }),
    1,
  );
  assert.equal(sameName.exactCatalogProductId, null);
  assert.equal(toSubmissionItem(sameName).substitutionPolicy, null);
  assert.equal(toSubmissionItem(sameName).productId, uuid(602));

  // Linked organization product and catalog-product-only lines keep flexibility.
  const linked = identity({ productId: uuid(601), exactCatalogProductId: CP });
  assert.deepEqual(allowedPoliciesFor(linked), [null, "vendor_may_vary"]);
  assert.equal(intentProblem(linked, "vendor_may_vary", null, []), null);
  const catalogOnly = identity({ catalogProductId: CP, exactCatalogProductId: CP });
  assert.deepEqual(allowedPoliciesFor(catalogOnly), ["exact", "vendor_may_vary"]);

  // Legacy free text is unchanged: custom, no intent.
  const custom = toSubmissionItem(createCustomCartItem("c", "Athletic tape", 2));
  assert.equal(custom.freeTextItem, "Athletic tape");
  assert.equal(custom.substitutionPolicy, null);
});

test("B2: a saved vendor-may-vary line on an unlinked product is kept, explained and never downgraded", () => {
  const saved: SupplyRequestItemViewModel = {
    id: uuid(1201),
    productId: uuid(602),
    inventoryItemId: null,
    vendorProductId: null,
    catalogVendorProductId: null,
    name: "House Tape",
    quantity: 3,
    unit: null,
    substitutionPolicy: "vendor_may_vary",
    catalogProductId: null,
    catalogConceptId: null,
    requiredCertificationCodes: [],
    exactCatalogProductId: null,
    concepts: [],
    certificationCodes: [],
  };
  // Edit mode: the cart keeps the saved intent; the sheet explains and needs a choice.
  const item = cartItemFromRequestItem(saved) as StructuredStaffRequestCartItem;
  assert.equal(item.substitutionPolicy, "vendor_may_vary");
  const id = identity({ productId: uuid(602) });
  assert.equal(sheetPolicyFor(id, "vendor_may_vary"), "vendor_may_vary", "not silently changed");
  assert.equal(savedPolicyNotice(id, "vendor_may_vary"), VENDOR_FLEX_UNLINKED_NOTICE);
  assert.equal(intentProblem(id, "vendor_may_vary", null, []), "policy_not_allowed");
  // Untouched, the line submits exactly as saved (no conversion to exact or free text).
  const submitted = toSubmissionItem(item);
  assert.equal(submitted.substitutionPolicy, "vendor_may_vary");
  assert.equal(submitted.productId, uuid(602));
  assert.equal(submitted.freeTextItem, null);
  // Request again: not copied, with the reason; nothing converted.
  const lookups: AvailabilityLookups = {
    products: new Map([
      [
        uuid(602),
        {
          id: uuid(602),
          name: "House Tape",
          unit_of_measure: null,
          manufacturer: null,
          pack_size: null,
          active: true,
          staff_requestable: true,
        },
      ],
    ]),
    inventory: new Map(),
    catalog: new Map(),
    specifications: new Map(),
  };
  const [line] = buildRequestAgainLines([saved], lookups);
  assert.deepEqual(line.availability, {
    status: "unavailable",
    reason: VENDOR_FLEX_UNLINKED_REASON,
  });
  assert.equal(line.selection, null);
  assert.equal(line.freeTextItem, null);
  // The same product saved as legacy/exact is still copied.
  const [legacy] = buildRequestAgainLines([{ ...saved, substitutionPolicy: null }], lookups);
  assert.deepEqual(legacy.availability, { status: "available" });
  // Linked products and listings show no notice; a saved "exact" opens as Exact product only
  // and saves as "exact" again.
  const listing = identity({ catalogVendorProductId: uuid(401), exactCatalogProductId: CP });
  assert.equal(savedPolicyNotice(listing, "exact"), null);
  assert.equal(sheetPolicyFor(listing, "exact"), null);
  assert.equal(sheetSavePolicy("exact", null), "exact");
  assert.equal(sheetSavePolicy(null, null), null);
  assert.equal(sheetSavePolicy("exact", "vendor_may_vary"), "vendor_may_vary");
});

test("certification requirements must be held by the selected product; contradictions are refused", () => {
  const held = identity({
    catalogProductId: CP,
    exactCatalogProductId: CP,
    certificationCodes: [NSF],
  });
  const notHeld = identity({ catalogProductId: CP2, exactCatalogProductId: CP2 });
  assert.equal(intentProblem(held, "exact", null, [NSF]), null);
  assert.equal(intentProblem(notHeld, "exact", null, [NSF]), "certifications_not_held");
  assert.equal(
    intentProblem(identity({ productId: uuid(602) }), null, null, [NSF]),
    "certifications_unprovable",
  );
  assert.deepEqual(requirableCertifications(notHeld), []);
  assert.deepEqual(requirableCertifications(held), [NSF]);
  // approved_alternatives needs a concept the preferred product is linked to.
  const linked = identity({ productId: uuid(601), exactCatalogProductId: CP, concepts: [CONCEPT] });
  assert.equal(intentProblem(linked, "approved_alternatives", null, []), "concept_required");
  assert.equal(intentProblem(linked, "approved_alternatives", uuid(999), []), "concept_not_linked");
  assert.equal(intentProblem(linked, "approved_alternatives", CONCEPT.id, []), null);
  assert.equal(
    intentProblem(identity({ productId: uuid(602) }), "approved_alternatives", CONCEPT.id, []),
    "policy_not_allowed",
  );
  // Requiring a certification on a legacy line stores "exact" (same meaning), never broader.
  assert.equal(effectivePolicy(null, [NSF]), "exact");
  assert.equal(effectivePolicy(null, []), null);
  assert.equal(effectivePolicy("vendor_may_vary", [NSF]), "vendor_may_vary");
});

test("submission always carries substitutionPolicy and sends only the identity the writer accepts", () => {
  const custom = toSubmissionItem(createCustomCartItem("c", "Ice bags", 2));
  assert.ok("substitutionPolicy" in custom);
  assert.equal(custom.substitutionPolicy, null);
  assert.equal(custom.freeTextItem, "Ice bags");

  const legacy = toSubmissionItem(
    createStructuredCartItem(
      "l",
      selection({ productId: uuid(601), vendorProductId: uuid(651) }),
      1,
    ),
  );
  assert.deepEqual(
    [legacy.substitutionPolicy, legacy.productId, legacy.vendorProductId, legacy.catalogProductId],
    [null, uuid(601), uuid(651), null],
  );
  assert.ok("substitutionPolicy" in legacy);

  // Catalog product chosen across vendors: the product itself, no listing.
  const catalog = toSubmissionItem(
    createStructuredCartItem(
      "c",
      selection({ catalogProductId: CP, catalogVendorProductId: uuid(401) }),
      1,
    ),
  );
  assert.deepEqual(
    [
      catalog.substitutionPolicy,
      catalog.catalogProductId,
      catalog.catalogVendorProductId,
      catalog.productId,
    ],
    ["exact", CP, null, null],
  );

  // A single listing that lets the vendor vary becomes the catalog product, never the listing.
  const listing = createStructuredCartItem(
    "s",
    selection({ catalogVendorProductId: uuid(401), exactCatalogProductId: CP }),
    1,
  );
  const vary = toSubmissionItem({ ...listing, substitutionPolicy: "vendor_may_vary" });
  assert.deepEqual([vary.catalogProductId, vary.catalogVendorProductId], [CP, null]);
  const exactListing = toSubmissionItem({ ...listing, requiredCertificationCodes: [NSF] });
  assert.deepEqual(
    [
      exactListing.substitutionPolicy,
      exactListing.catalogVendorProductId,
      exactListing.requiredCertificationCodes,
    ],
    ["exact", uuid(401), [NSF]],
  );

  // Organization product with flexibility: the vendor listing is dropped, the concept kept.
  const org = createStructuredCartItem(
    "o",
    selection({
      productId: uuid(601),
      vendorProductId: uuid(651),
      exactCatalogProductId: CP,
      concepts: [CONCEPT],
    }),
    3,
    {
      substitutionPolicy: "approved_alternatives",
      catalogConceptId: CONCEPT.id,
      conceptName: CONCEPT.name,
      requiredCertificationCodes: [],
    },
  );
  const alt = toSubmissionItem(org);
  assert.deepEqual(
    [
      alt.substitutionPolicy,
      alt.productId,
      alt.vendorProductId,
      alt.catalogConceptId,
      alt.catalogProductId,
    ],
    ["approved_alternatives", uuid(601), null, CONCEPT.id, null],
  );

  const concept = toSubmissionItem(createConceptCartItem("k", CONCEPT, 4, [NSF]));
  assert.deepEqual(
    [
      concept.substitutionPolicy,
      concept.catalogConceptId,
      concept.requiredCertificationCodes,
      concept.freeTextItem,
    ],
    ["concept_only", CONCEPT.id, [NSF], null],
  );

  // Every payload the cart builds passes the server schema.
  for (const item of [custom, legacy, catalog, vary, exactListing, alt, concept]) {
    assert.ok(supplyRequestItemSchema.safeParse(item).success, JSON.stringify(item));
  }
});

test("the server schema refuses contradictory intent shapes", () => {
  const bad = [
    {
      quantity: 1,
      substitutionPolicy: "concept_only",
      catalogConceptId: CONCEPT.id,
      productId: uuid(601),
    },
    { quantity: 1, substitutionPolicy: "approved_alternatives", productId: uuid(601) },
    { quantity: 1, substitutionPolicy: "vendor_may_vary", catalogVendorProductId: uuid(401) },
    {
      quantity: 1,
      substitutionPolicy: "exact",
      catalogProductId: CP,
      catalogConceptId: CONCEPT.id,
    },
    { quantity: 1, substitutionPolicy: null, catalogProductId: CP },
    {
      quantity: 1,
      substitutionPolicy: null,
      productId: uuid(601),
      requiredCertificationCodes: [NSF],
    },
    { quantity: 1, substitutionPolicy: "sometimes", productId: uuid(601) },
    {
      quantity: 1,
      substitutionPolicy: "concept_only",
      catalogConceptId: CONCEPT.id,
      requiredCertificationCodes: Array.from({ length: 11 }, (_, i) => `c${i}`),
    },
  ];
  for (const item of bad)
    assert.equal(supplyRequestItemSchema.safeParse(item).success, false, JSON.stringify(item));
});

test("adding again keeps the chosen intent; changing intent is explicit and per line", () => {
  const base = createStructuredCartItem("a", selection({ productId: uuid(601) }), 1, {
    substitutionPolicy: "vendor_may_vary",
    catalogConceptId: null,
    conceptName: null,
    requiredCertificationCodes: [],
  });
  const again = addProductToCart([base], "b", selection({ productId: uuid(601) }));
  assert.equal(again.length, 1);
  assert.equal((again[0] as StructuredStaffRequestCartItem).substitutionPolicy, "vendor_may_vary");
  assert.equal(again[0]!.quantity, 2);
  const changed = changeCartItemIntent(again, "a", { substitutionPolicy: null });
  assert.equal((changed[0] as StructuredStaffRequestCartItem).substitutionPolicy, null);
  const concepts = addConceptToCart(addConceptToCart([], "c1", CONCEPT), "c2", CONCEPT);
  assert.equal(concepts.length, 1);
  assert.equal(concepts[0]!.quantity, 2);
});

const storedLine = (
  overrides: Partial<SupplyRequestItemViewModel>,
): SupplyRequestItemViewModel => ({
  id: uuid(1),
  productId: null,
  inventoryItemId: null,
  vendorProductId: null,
  catalogVendorProductId: null,
  name: "Momentum Creatine 450 g",
  quantity: 3,
  unit: null,
  ...overrides,
});

test("editing reloads every stored intent field: no dropped policy, certification or concept", () => {
  const cases: SupplyRequestItemViewModel[] = [
    storedLine({
      substitutionPolicy: "exact",
      catalogProductId: CP,
      exactCatalogProductId: CP,
      requiredCertificationCodes: [NSF],
      certificationCodes: [NSF],
    }),
    storedLine({
      substitutionPolicy: "vendor_may_vary",
      productId: uuid(601),
      exactCatalogProductId: CP,
    }),
    storedLine({
      substitutionPolicy: "approved_alternatives",
      productId: uuid(601),
      catalogConceptId: CONCEPT.id,
      conceptName: CONCEPT.name,
      exactCatalogProductId: CP,
      concepts: [CONCEPT],
    }),
    storedLine({
      substitutionPolicy: "concept_only",
      catalogConceptId: CONCEPT.id,
      conceptName: CONCEPT.name,
      name: CONCEPT.name,
      requiredCertificationCodes: [NSF],
    }),
    storedLine({ productId: uuid(602), vendorProductId: uuid(652) }),
    storedLine({ freeTextItem: "Ice bags", name: "Ice bags" }),
  ];
  const sent = cases.map((line) => toSubmissionItem(cartItemFromRequestItem(line)));
  assert.deepEqual(
    sent.map((item) => [
      item.substitutionPolicy,
      item.catalogProductId,
      item.catalogConceptId,
      item.requiredCertificationCodes,
    ]),
    [
      ["exact", CP, null, [NSF]],
      ["vendor_may_vary", null, null, null],
      ["approved_alternatives", null, CONCEPT.id, null],
      ["concept_only", null, CONCEPT.id, [NSF]],
      [null, null, null, null],
      [null, null, null, null],
    ],
  );
  // The concept line is never turned into free text, and every line carries the policy key.
  assert.equal(sent[3]!.freeTextItem, null);
  assert.equal(cartItemFromRequestItem(cases[3]!).kind, "concept");
  for (const item of sent) assert.ok("substitutionPolicy" in item);
});

test("Request Again preserves intent, concept, certifications and quantity; never converts to free text", () => {
  const lines = buildRequestAgainLines(
    [
      storedLine({
        id: "a",
        substitutionPolicy: "exact",
        catalogProductId: CP,
        exactCatalogProductId: CP,
        requiredCertificationCodes: [NSF],
        certificationCodes: [NSF],
        catalogAvailability: "requestable",
      }),
      storedLine({
        id: "b",
        substitutionPolicy: "concept_only",
        catalogConceptId: CONCEPT.id,
        conceptName: CONCEPT.name,
        name: CONCEPT.name,
        requiredCertificationCodes: [NSF],
        catalogAvailability: "limited",
        quantity: 7,
      }),
      storedLine({
        id: "c",
        substitutionPolicy: "exact",
        catalogProductId: CP2,
        exactCatalogProductId: CP2,
        requiredCertificationCodes: [NSF],
        certificationCodes: [],
        catalogAvailability: "requestable",
      }),
      storedLine({
        id: "d",
        substitutionPolicy: "vendor_may_vary",
        catalogProductId: CP,
        exactCatalogProductId: CP,
        catalogAvailability: "unavailable",
      }),
      storedLine({ id: "e", freeTextItem: "Ice bags", name: "Ice bags" }),
    ],
    emptyLookups,
  );
  const [exact, concept, uncertified, gone, custom] = lines;
  assert.equal(exact!.availability.status, "available");
  assert.deepEqual(exact!.intent, {
    substitutionPolicy: "exact",
    catalogConceptId: null,
    conceptName: null,
    requiredCertificationCodes: [NSF],
  });
  assert.equal(exact!.selection?.catalogProductId, CP);
  assert.equal(exact!.freeTextItem, null);
  const rebuilt = toSubmissionItem(
    createStructuredCartItem("x", exact!.selection!, exact!.quantity, exact!.intent!),
  );
  assert.deepEqual(
    [rebuilt.substitutionPolicy, rebuilt.catalogProductId, rebuilt.requiredCertificationCodes],
    ["exact", CP, [NSF]],
  );

  assert.deepEqual(concept!.concept, { id: CONCEPT.id, name: CONCEPT.name });
  assert.equal(concept!.quantity, 7);
  assert.equal(concept!.freeTextItem, null);
  assert.deepEqual(concept!.intent?.requiredCertificationCodes, [NSF]);

  // A product that no longer holds a required certification is listed, not copied or loosened.
  assert.deepEqual(uncertified!.availability, {
    status: "unavailable",
    reason: CERTIFICATION_UNMET_REASON,
  });
  assert.equal(uncertified!.selection, null);
  assert.equal(gone!.availability.status, "unavailable");
  assert.equal(gone!.freeTextItem, null);
  assert.equal(custom!.freeTextItem, "Ice bags");
  assert.equal(custom!.intent, null);
});

test("requester rows: one row per exact product, single listings keep their identity, no price columns", () => {
  const single = toRequesterProduct(row());
  assert.equal(single.catalogProductId, null);
  assert.equal(single.catalogVendorProductId, uuid(401));
  assert.equal(single.exactCatalogProductId, CP);
  assert.equal(single.vendorSku, "A-1");

  const multi = toRequesterProduct(
    row({ eligible_listing_count: 2, vendor_name: null, reference_code: null }),
  );
  assert.equal(multi.catalogProductId, CP);
  assert.equal(multi.catalogVendorProductId, null);
  assert.equal(multi.vendorName, null);

  const results = splitRequesterRows([
    row({ rank: 2 }),
    row({ rank: 3, result_key: "dupe" }),
    row({
      result_type: "concept",
      group_key: `concept:${CONCEPT.id}`,
      rank: -99,
      catalog_concept_id: CONCEPT.id,
      catalog_product_id: null,
      display_name: CONCEPT.name,
      member_product_count: 2,
    }),
  ]);
  assert.equal(results.products.length, 1, "duplicate exact-product rows are dropped");
  assert.deepEqual(results.concepts, [
    {
      conceptId: CONCEPT.id,
      name: CONCEPT.name,
      memberProductCount: 2,
      availability: "requestable",
    },
  ]);

  // A price column is a schema error, not a silent pass-through.
  for (const leak of [
    "unit_price",
    "source_catalog_price",
    "offer_price",
    "discount",
    "shipping",
  ]) {
    assert.equal(requesterRowSchema.safeParse({ ...row(), [leak]: 1 }).success, false, leak);
  }
});

test("catalog-product and concept lines are never shown as custom items, and labels are meaningful", () => {
  assert.equal(
    requestItemIsCustom(storedLine({ catalogProductId: CP, substitutionPolicy: "exact" })),
    false,
  );
  assert.equal(
    requestItemIsCustom(
      storedLine({ catalogConceptId: CONCEPT.id, substitutionPolicy: "concept_only" }),
    ),
    false,
  );
  assert.equal(requestItemIsCustom(storedLine({ freeTextItem: "Ice" })), true);
  assert.notEqual(requestLineFallbackName("concept_only"), "Requested item");
  assert.notEqual(requestLineFallbackName("exact"), "Requested item");
  const server = read("src/lib/supply-requests.functions.ts");
  assert.match(
    server,
    /substitution_policy,catalog_product_id,catalog_concept_id,required_certification_codes/,
  );
  assert.match(server, /resolve_request_line_catalog_identities/);
  assert.match(server, /substitutionPolicy: item\.substitutionPolicy \?\? null/);
});

test("the requester UI never reaches offers, prices or vendor ranking", () => {
  for (const file of [
    "src/components/staff/RequesterDiscovery.tsx",
    "src/components/staff/RequestLineIntent.tsx",
    "src/supply-requests/requester-discovery.ts",
    "src/supply-requests/request-intent.ts",
    "src/routes/_authenticated/staff/request.tsx",
  ]) {
    const text = read(file);
    assert.doesNotMatch(
      text,
      /list_vendor_offers|get_product_offer_context|vendor_offers|price_|PriceContext|formatUSD/,
      file,
    );
    assert.doesNotMatch(text, /\b(cheapest|best price|savings|recommended)\b/i, file);
  }
  // Quick Picks keep the legacy search and identities.
  const workspace = read("src/routes/_authenticated/staff/index.tsx");
  assert.match(workspace, /useStaffProductSearch/);
  assert.doesNotMatch(workspace, /useRequesterProductSearch/);
});
