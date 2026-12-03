# Phase 7F.1B release checks

These scripts check the Phase 7F.1B release (Vendor Offers + Request Flexibility) on production. The release is one migration: `20261201120000_phase7f1b_vendor_offers_request_intent.sql`. The scripts are read-only and migrate nothing themselves.

Production is migrated by hand in the Supabase SQL Editor. Never use `supabase db push` (see `../phase7a1/README.md`, "Migration history").

## Four facts that must never be conflated

| Fact | Meaning | Where it lives |
|---|---|---|
| **Historical price** | Actual posted purchase evidence: what the organization paid. | `inventory_price_history` (Phase 6B.1, unchanged) |
| **Vendor offer** | Commercial evidence from a current or source-specific vendor channel. Not a purchase, and not assumed to be current. | `vendor_offers`, `vendor_offer_sources` |
| **Catalog identity** | Which product or listing something is. Never a price. | `catalog_*`, `products`, `vendor_products` |
| **Request intent** | What level of substitution or discretion the requester permits. Never an identity match, a substitution or a vendor choice. | `supply_request_items` |

An offer never creates or changes a price-history row. It never prices a commitment and never appears in Price Intelligence. No existing function reads the new tables.

## How the files work

- Every file here works in the SQL Editor exactly as written: no psql meta-commands, no transaction control.
- `precheck.sql` and `postcheck.sql` are each one DO block of assertions followed by the shared fingerprint SELECT (`fingerprint.sql`), so the result grid is the full output.
- The migration enables RLS on both new tables in the same file, so the Editor's "Run and enable RLS" modal must not appear. The Editor **may** show its separate "destructive operations" prompt, because the migration replaces a CHECK constraint (`DROP CONSTRAINT` then `ADD CONSTRAINT` in one statement) and the existing request-line writer deletes and re-inserts lines during an edit. Neither runs against existing rows during the migration.
- `supabase/tests/phase7f1b_release_check.sh` proves all of this on a seeded production-shaped copy, sending each file the way the Editor does.
- `precheck.sql` and `postcheck.sql` are generated from `fingerprint.sql` by `supabase/tests/support/phase7f1b_release_generate.mjs`. Never edit them by hand. Their DO blocks assert every structural fingerprint row: a missing, extra or different row stops the file.

## What the migration does

It adds two tables, four nullable columns and eight functions. It replaces one CHECK constraint and one function, and adds one CHECK on `catalog_products`. It writes no row and backfills nothing. No existing row is rewritten.

It takes short `ACCESS EXCLUSIVE` locks on `supply_request_items` (27 rows at the 2026-11-24 audit) and `catalog_products` (9,059 rows). Adding the CHECKs scans those rows.

### Vendor offers

- **Access:** both tables have RLS on, no policy, and no privileges for `anon`, `authenticated` or `service_role`. Every offer is organization-confidential, including public retail prices.
- **Reads (owner/admin):** `list_vendor_offers` and `get_product_offer_context`. Each takes exactly one product: an organization product or a catalog product. Staff, removed members, other organizations and anonymous callers are refused.
- **Writes (`service_role` only):** `record_vendor_offers` and `withdraw_vendor_offers`. No other write path exists, not even direct `service_role` table writes. Each import is all or nothing. An optional `_imported_by` must be an active owner or admin. Unknown fields are refused, so a misspelled expiry date cannot become an open-ended offer.
- **Trust boundary:** `service_role` can import for any organization. Server code that calls `record_vendor_offers` must first authorize the caller and choose the organization itself.
- **Listing:** exactly one of `catalog_vendor_product_id` and `vendor_product_id`. A SKU linked to a global listing is stored as that listing. `vendor_product_id` only holds SKUs that were unlinked when imported. Linking one later does not duplicate its offers.
- **Scope:** a global listing is accepted only for a catalog vendor the organization uses (an active linked vendor, the 7F.1A rule).
- **Provenance:** sources are immutable. Offers are append-only, except for a one-way withdrawal with a reason. Raw unit and package text is kept exactly, with no normalization or base-unit conversion.
- **Idempotency:**
  - With a file hash, a source is identified by vendor, type, sha256, effective date and terms. Renaming the file or importing it again later reuses the source and keeps its first `observed_at`.
  - Without a hash, every given field counts, including `observed_at`. A new crawl is therefore a new source, so adapters must reuse the crawl's `observedAt` when they retry.
  - An offer is identified by its source, listing and full content. Importing it again adds nothing and never revives a withdrawn offer. A changed price is a new row.
- **Terms:** free shipping, coupons, volume and quarterly tiers, shipping notes and geographic restrictions are stored as JSON on the source. Nothing is calculated from them.
- **Availability:** the offer's status is what that source told that organization at `observed_at`. The global listing's availability stays separate. Neither is real-time stock.
- **Freshness:** only facts are reported: `observedAt`, `observedAgeDays`, and a `validity` based on stated dates against the UTC date. Its values are `not_yet_effective`, `within_stated_dates`, `open_ended` (started, no end stated), `expired` and `undated`. There is no age threshold. The 6B.1 recency rules stay separate and apply only to purchases.
- **Latest observation:** the newest source per series (listing, type, currency, unit, package, minimum quantity, quote reference). Offers that have not started yet are ranked separately, so a future price list never hides the present one. Expired offers are listed and labelled. Withdrawing the newest offer does not bring an older one back. Conflicting prices from one source are all shown.
- **No ranking:** results are ordered by vendor, never by price. Nothing computes a best, cheapest, saving or recommendation, and no offer type outranks another.

### Price boundary

Global catalog tables are readable by every organization. The import never writes them. A new CHECK refuses price-like top-level keys in `catalog_products.attributes`. It does not inspect nested values or other free text. `source_catalog_price` is kept for compatibility and still has no database guard, only its comment. The fingerprint's `boundary` lines count global prices, and both should be 0.

### Request intent

`supply_request_items_identity_check` defines the allowed shapes, and `replace_supply_request_items` applies the same rules with clear errors. FT = free text, P = `product_id`, I = `inventory_item_id`, VP = `vendor_product_id`, CVP = `catalog_vendor_product_id`, CP = `catalog_product_id`, CC = `catalog_concept_id`, CERT = `required_certification_codes`.

| `substitution_policy` | Product identity | CC | CERT | Meaning |
|---|---|---|---|---|
| NULL (legacy) | FT alone, or any of P / I / VP / CVP as before | – | – | Read as exact |
| `exact` | CP alone, **or** any of P / I / VP / CVP | – | optional | This product. A listing also fixes the vendor; CP alone leaves the vendor to the buyer. |
| `vendor_may_vary` | CP alone, **or** P (optionally with I) | – | optional | This exact product from any approved vendor |
| `approved_alternatives` | CP alone, **or** P (optionally with I) | required | optional | This product is preferred; another in the concept is acceptable |
| `concept_only` | none | required | optional | Any approved product in the concept |

VP and CVP name a vendor, so they are valid only for legacy and exact lines. Free text never carries a policy.

The writer also checks:

- **Scope:** CP needs an active listing from a catalog vendor the organization uses. CC must be active and contain at least one such product. Concepts outside that scope are refused.
- **Alternatives:** the preferred product must be linked to the concept in `catalog_product_concepts`. An organization product uses its `catalog_product_id`. Names are never used, so a local product without that link cannot be `approved_alternatives`.
- **Certifications:** codes must be active `catalog_certification_types` rows; they are stored sorted and distinct, at most 10. Requirements are conjunctive: the product must hold every one, never just any one.
  - **Required certifications constrain the selected exact or preferred product whenever one is present, and must also constrain the eventual fulfilled product.** For `exact`, `vendor_may_vary` and `approved_alternatives`, the writer refuses the line ("The selected product does not meet the required certification requirements.") unless the product holds every required certification.
  - A certification counts only when its type is active, its `catalog_product_certifications` row is active, the row belongs to that exact catalog product, and it has not expired at validation time (`expires_at IS NULL OR expires_at >= now()`).
  - The product checked is the catalog product the line resolves to: CP itself, the organization product's `catalog_product_id`, or the listing's catalog product. Every one of these that is present must qualify. A line that resolves to no catalog product (an unlinked local product or inventory item) cannot prove a certification and is refused. For `vendor_may_vary` the exact product is checked, never a vendor listing or a different product.
  - For `approved_alternatives` the preferred product must qualify. Concept membership only names candidate alternatives and does not make them qualify: fulfilment must verify the product it actually chooses.
  - `concept_only` names no product, so submission does not check it, and does not require the concept to contain a certified product today. Fulfilment and discovery must apply the requirement to the chosen product.
  - The row CHECK validates shape only (where a requirement may appear). Whether a product holds a certification is a fact in other tables, so the writer enforces it. A requirement is checked once, at submit or edit: a certification that later expires does not change the stored request, which is another reason fulfilment must check again.

`required_certification_codes` is a `text[]`, not a child table, so a line and its requirement are always replaced together. Array elements cannot have a foreign key, so the writer validates the codes. Retire a certification type with `active = false`; never delete or rename it.

Nothing resolves a concept to a product or vendor, adopts a product or chooses a substitute. No invoice, price, inventory or notification code reads intent. If a flexible line has no organization product, approving it commits it as `unpriced`.

### Intent guard for older clients

The deployed app does not know about intent. If it edited a request with a concept-only line, it would save that line as **free text**. So when a request already has a line with a policy, every submitted line must include the `substitutionPolicy` key (`null` is allowed). Otherwise the edit is refused (`55000`) and nothing changes. Requests without a policy are edited exactly as before. Cancellation only changes the status and keeps every line.

Submit and edit run in one transaction, so a refused edit leaves the request, its lines and its history unchanged.

## Known limits until a client supports intent

- **Display:** the deployed app never sends a policy, so normal use creates no flexible lines. Any member can still call `submit_supply_request` directly. The app would show a CP or concept-only line as "Requested item", and "Request again" would copy it as free text. Labels in notification emails and commitment lists are generic too. Update these before turning on any flexible request UI.
- **Types:** `src/integrations/supabase/types.ts` is not regenerated. No application code uses the new objects, and that file is hand-curated. Update it with the first code that does.

## Order (SQL Editor)

Run each file as its own query: paste the whole file, run it once, and read the result before going on. Run steps 1–3 back to back.

1. **`precheck.sql`**
   - **Success:** a grid of fingerprint rows. Download as `phase7f1b_pre.csv`. `new data | offers and intent` reads `absent`, and both `boundary` lines should read `0`. Stop and review if either does not.
   - **STOP on any error.** `precheck: Phase 7F.1B objects already exist` means step 2 already ran. `differs from the reviewed state` means production drifted from main `0ec94af`.
2. **`20261201120000_phase7f1b_vendor_offers_request_intent.sql`**
   - It is one transaction with a preflight, so any error rolls the whole file back.
   - The Editor must **not** offer "Run and enable RLS". If it does, stop.
   - **Success:** no error, no rows.
   - **STOP on any error**, then run `precheck.sql` again: it passes with the same rows. A second application is refused (`Phase 7F.1B objects already exist unexpectedly`); that means it already committed, so run `postcheck.sql`.
3. **`postcheck.sql`**
   - **Success:** fingerprint rows. Download as `phase7f1b_post.csv` and compare them with step 1. It also asserts that there are no offers, sources or request lines with intent.
   - **STOP on any error.**
4. **Deploy the application (merge to main).** Application code is unchanged in this phase.

## Expected differences (precheck → postcheck)

- **Changed function:** `replace_supply_request_items` gets a new hash with the same access.
- **New functions:** eight, each with one overload:
  - `record_vendor_offers`, `withdraw_vendor_offers` (`service_role` only);
  - `list_vendor_offers`, `get_product_offer_context` (`authenticated` only; owner/admin checked inside);
  - `vendor_offer_rows`, `vendor_offer_target`, `organization_can_request_catalog_product`, `tg_guard_vendor_offer_evidence` (no client role).
- **Tables:** `supply_request_items` gets a new column hash. `vendor_offer_sources` and `vendor_offers` appear with `rls=true`, `policies` `none` and `grants` `none`, plus their indexes, constraints and triggers.
- **Existing tables:**
  - new indexes `supply_request_items_catalog_product_idx` and `supply_request_items_catalog_concept_idx`;
  - changed constraint `supply_request_items_identity_check`;
  - new constraints `supply_request_items_catalog_product_fk`, `supply_request_items_catalog_concept_fk`, `supply_request_items_certification_codes_check` and `catalog_products_attributes_no_price`.
- **Counts:**
  - functions 227 → 235
  - tables 63 → 65
  - indexes 233 → 245
  - policies 66 (unchanged)
  - triggers 96 → 98
- **New data:** `absent` → `offer_sources=0 offers=0 request_lines_with_intent=0`.

Everything else must be identical, including all 38 `rows` hashes (`inventory_price_history` among them). `supply_request_items` is hashed without its new columns, so its existing values are proven byte-identical. Real use between the two checks changes the matching `rows` lines.

## After the deploy (read-only acceptance)

Do not create, import, post or edit anything for acceptance.

- **Staff:** request search, Saved Items and Frequently requested load with the same results as before.
- **Owner:** Catalog, Budget & Purchasing, an already-posted document and Price Intelligence (76 products / 84 observations at the 2026-12-01 closeout) load unchanged. Never open a draft invoice for acceptance: opening it runs the resolver, which writes.

## Rollback

- **Before any intent or offer exists:** follow the rollback steps in the migration header.
- **After that:** lines with a policy do not fit the old CHECK, and offers are confidential evidence. Keep the schema and fix forward.

## Benchmark

`supabase/tests/phase7f1b_benchmark.sh` was measured on 2026-12-01 in a local disposable container. Each figure is from 300 runs after 20 warm-up runs, p50 / p95 in ms.

| Owner read | 10k offers | 100k offers | 1M offers |
|---|---|---|---|
| List: 1 vendor, 1 offer | 0.47 / 0.51 | 0.49 / 0.53 | 0.52 / 0.75 |
| List: ordinary product | 0.48 / 0.52 | 0.65 / 0.69 | 1.84 / 1.94 |
| List: 10 vendors, 500 observations | 5.03 / 5.31 | 4.70 / 5.05 | 4.78 / 5.38 |
| List: 10 vendors with history | 9.76 / 11.10 | 9.36 / 9.79 | 9.70 / 10.98 |
| Read model: 10 vendors | 4.85 / 5.13 | 4.54 / 5.01 | 4.51 / 4.82 |

| 10-line request | 7F.1A | 7F.1B |
|---|---|---|
| Submit legacy lines | 0.60 / 0.69 | 1.23 / 1.49 |
| Edit legacy lines | 0.63 / 0.71 | 1.21 / 1.51 |
| Submit `vendor_may_vary` | – | 1.22 / 1.44 |
| Submit `approved_alternatives` | – | 2.48 / 2.75 |
| Submit `concept_only` (500-product concept) | – | 2.20 / 2.53 |
| Edit `concept_only` | – | 2.40 / 2.81 |

Legacy requests take about twice as long, but the added time is under 1 ms for 10 lines. These are database times only, without network or PostgREST. All 1M offers belong to one organization.

## Provenance

- **Hashes:** from a disposable `public.ecr.aws/supabase/postgres:17.6.1.167` migrated from main `0ec94af`, plus this migration. The main database reproduces the counts recorded for production after 7F.1A (227 / 63 / 233 / 66 / 96). Production itself was not read for this phase.
- **Regenerate** with both databases running: `node supabase/tests/support/phase7f1b_release_generate.mjs --pre <port> --post <port>` (`--check` compares without writing).
