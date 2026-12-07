# Phase 7F.2 release checks

These scripts check the Phase 7F.2 release (Requester Product Discovery & Flexible Request UI) on production. The release is one migration, `20261204180000_phase7f2_requester_discovery.sql`, plus application code. The scripts are read-only and migrate nothing themselves.

Production is migrated by hand in the Supabase SQL Editor. Never use `supabase db push` (see `../phase7a1/README.md`, "Migration history").

## What the migration does

No table, column, index, policy, trigger or row changes. The migration is read-only and additive:

- **14 new functions:**
  - 4 requester reads, granted to `authenticated` only. Each is SECURITY DEFINER and checks active membership first:
    - `search_requestable_products`
    - `list_requestable_concept_products`
    - `list_requestable_certification_types`
    - `resolve_request_line_catalog_identities`
  - 10 internal helpers with no client EXECUTE:
    - `requester_product_attributes`, `requester_product_certifications`, `requester_certification_filter`
    - `requester_product_availability`, `requester_product_concepts`, `requester_concept_members`, `requester_product_rows`
    - `requester_assert_member`, `requester_concept_member_rows`, `supply_request_item_display_label`
- **4 replaced functions:** `list_financial_commitments`, `get_budget_purchasing_overview`, `get_budget_lineage` and `notification_request_items`.
  - Each keeps its exact text except one expression. A line with no organization product name and no free text was labelled `'Catalog item'` / `'Item'`. It now gets a display label first, from the first of these that exists:
    1. its catalog product's name;
    2. its listing's catalog product's name;
    3. its inventory item's name;
    4. `<concept> (any approved product)`.
  - Lines that already had a name are labelled exactly as before.
  - The preflight refuses to run unless all four match the reviewed definitions (md5 of their source).
  - `tests/phase7f2-release-files.test.ts` proves each new body is the last deployed body plus only that call.

The request writer (`replace_supply_request_items`), its CHECK constraint and the 7F.1B old-client intent guard are **unchanged**. The new UI sends `substitutionPolicy` on every line, but the guard stays as the database's defense for any older client.

Replacing a function takes a brief lock on that function only; no table is locked or scanned.

### Requester search

`search_requestable_products(org, query, certification_codes DEFAULT NULL, limit DEFAULT 20)` returns concept rows first, then one row per exact product.

- **Built on today's staff search.** It calls `search_supply_request_products_with_signals`, so exact SKU, typo, phrase and token matching, Saved Items, request signals and Phase 7F.1A catalog scoping are exactly today's. The behavior suite compares the two searches on several queries and three organizations.
- **Grouping key.** A row's exact product is, in order:
  1. its listing's catalog product;
  2. else its organization product's validated `catalog_product_id`;
  3. else the listed catalog product.

  Rows with the same exact product are one row. Rows with no proven catalog product stay apart (keyed by organization product or by row), **whatever their names**. Same-name products are never merged.
- **Representative row.** The organization's own product represents its group when it has one, so the request keeps today's identity. A catalog product sold through exactly one eligible listing keeps that listing's identity (legacy request, vendor and SKU visible to admins). A product sold by several vendors becomes the catalog product itself (default `exact`).
- **Vendor details.** When a group spans vendors, `vendor_name` and `reference_code` (SKU) are NULL, and packaging reads "Packaging varies by vendor".
- **No prices.** Rows carry no price, offer, purchase history, account, quote, discount, shipping or spend fact, and no offer table is read. Attributes are limited to the Phase 7F.1A V1 keys with scalar values. The client parses rows with a strict schema, so an unexpected column fails loudly instead of reaching the screen.

### Concepts

- Concepts come only from `catalog_product_concepts`. Nothing is inferred from product names and nothing is created from search terms.
- Concepts match the query by name, synonym, prefix or whole word. Queries of 4+ characters also match by word similarity ≥ 0.6.
- At most 3 concepts are shown, each only when the organization can request at least one member (the writer's rule), honoring the certification filter.
- `list_requestable_concept_products` lists a concept's requestable members. An unavailable concept is refused (`P0002`) rather than shown empty.
- Concept membership, counts and availability come from `requester_concept_members`, which applies the writer's eligibility rule in one set-based join from the organization's linked vendors. A concept can hold thousands of products, so nothing checks members one at a time, and the drill-in builds rows only for the page it shows.

### Certifications

- A certification counts only under the writer's rule: active type, active row on that exact catalog product, not expired now. Badges never infer a certification.
- The filter is conjunctive (every code), allows at most 10 active codes, and refuses unknown, retired or NULL codes (`22023`).
- The filter appears in the UI only when `list_requestable_certification_types` returns a type held by a product the organization can request.
- The UI says certifications reflect the catalog today and are **re-checked at fulfillment**. The writer still refuses a line whose product does not hold a required certification.

### Availability

Availability is conservative and never real-time stock:

- **requestable:** at least one eligible listing is not reported `out_of_stock`, `backorder` or `discontinued`;
- **limited:** every eligible listing was reported unavailable;
- **unavailable:** there is no eligible listing (inactive, discontinued, or outside the organization's catalogs).

### Labels and the resolver

`resolve_request_line_catalog_identities` names the catalog products and concepts on saved request lines: name, brand, manufacturer, V1 attributes, certifications, availability and concepts.

- It returns only identities the organization can request today, or that are already on **its own** request lines.
- It accepts at most 100 ids of each kind.
- The app calls it only for flexible lines.

## Requester choices (application)

| Requester choice (composer) | Stored `substitution_policy` | Reviewer label |
|---|---|---|
| Exact product only | `exact` | Exact product |
| Same product, vendor may vary | `vendor_may_vary` | Vendor may vary |
| Preferred product, alternatives allowed | `approved_alternatives` | Alternatives allowed |
| Concept only | `concept_only` | Any approved product |

Safe defaults:

- An organization product, or a single-listing catalog product, stays legacy (`NULL`, read as exact).
- A multi-vendor catalog product defaults to `exact`.
- "Request any approved product" in a concept creates `concept_only`.

Nothing is broadened silently:

- Flexibility is offered only when the line has a proven exact catalog product.
- Alternatives are offered only when that product is linked to the chosen concept.
- A legacy line that requires a certification is stored as `exact` (same meaning).

Editing a request and **Request Again** reload and resend:

- the policy;
- the catalog product;
- the concept;
- the certifications;
- the quantity;
- the note.

A concept-only line never becomes free text. If a requirement can no longer be met, Request Again marks the line unavailable with the reason rather than dropping or broadening it.

Not in this phase:
- Vendor adapters and new catalogs (Klean, Thorne, Momentous, Collins, Medco, Mueller).
- Admin vendor comparison and Purchase Orders (8A).
- Automatic vendor or product substitution.
- Any requester-facing offer data.
- The withdrawn-offer follow-up, deferred to **7F.6**: the requester UI shows no offers, so nothing references a withdrawn one.
- Analytics: no telemetry infrastructure exists, so none was added.

## How the files work

- Every file here works in the SQL Editor exactly as written: no psql meta-commands, no transaction control.
- `precheck.sql` and `postcheck.sql` are each one DO block of assertions followed by the shared fingerprint SELECT (`fingerprint.sql`), so the result grid is the full output.
- The migration creates no table, so the Editor's "Run and enable RLS" modal must not appear. It drops nothing, so no "destructive operations" prompt is expected either.
- `precheck.sql` and `postcheck.sql` are generated from `fingerprint.sql` by `supabase/tests/support/phase7f2_release_generate.mjs`. Never edit them by hand. Their DO blocks assert every structural fingerprint row: a missing, extra or different row stops the file.
- `supabase/tests/phase7f2_release_check.sh` proves all of this on a seeded production-shaped copy, sending each file the way the Editor does. It also checks:
  - the notification label change ('Item' → the catalog product name);
  - requester search for a linked organization (grouped rows, no price-like key);
  - zero rows for organizations with no linked catalog.

## Order (SQL Editor)

Run each file as its own query: paste the whole file, run it once, and read the result before going on. Run steps 1–3 back to back.

1. **`precheck.sql`**
   - **Success:** a grid of fingerprint rows. Download as `phase7f2_pre.csv`.
   - **STOP on any error.** `Phase 7F.2 is already applied` means step 2 already ran. `differs from the reviewed state` means production drifted from main `d0fd776`.
2. **`20261204180000_phase7f2_requester_discovery.sql`**
   - It is one transaction with a preflight, so any error rolls the whole file back.
   - The Editor must **not** offer "Run and enable RLS". If it does, stop.
   - **Success:** no error, no rows.
   - **STOP on any error**, then run `precheck.sql` again: it passes with the same rows. A second application is refused (`Phase 7F.2 is already applied`); that means it already committed, so run `postcheck.sql`.
3. **`postcheck.sql`**
   - **Success:** fingerprint rows. Download as `phase7f2_post.csv` and compare them with step 1.
   - **STOP on any error.**
4. **Deploy the application (merge to main).** The new composer calls the new functions, so the migration must be live first. Until the app deploys, nothing calls them.

## Expected differences (precheck → postcheck)

- **Changed functions:** `list_financial_commitments`, `get_budget_purchasing_overview` and `get_budget_lineage` (`authenticated` + `service_role`), and `notification_request_items` (`service_role` only). Each gets a new hash with the same access and one overload.
- **New functions:** the 14 above, each with one overload. The four reads are granted to `authenticated` only; the ten helpers have no client grant.
- **Counts:**
  - functions 235 → 249
  - tables 65 (unchanged)
  - indexes 245 (unchanged)
  - policies 66 (unchanged)
  - triggers 98 (unchanged)
- **Request intent:** an informational section counting stored lines by policy. The migration writes none, so it is identical before and after.

Everything else must be identical, including every `rows` hash. Real use between the two checks changes the matching `rows` lines.

## After the deploy (read-only acceptance)

Do not create, import, post or edit anything for acceptance.

- **Staff (composer):**
  - Search shows the same products as before, with one row per exact product and no prices.
  - Quick Picks, Saved Items and Frequently requested on the workspace are unchanged.
  - The certification filter appears only if a requestable product holds a certification (FC Cincinnati holds none today, so it should not appear).
  - Concept cards appear only for concepts linked to requestable products.
- **Owner/Admin:**
  - Request detail, the inbox, Budget & Purchasing and notification emails load.
  - Line labels are unchanged for every line that already had a name.
- **Do not open a draft invoice** for acceptance: opening it runs the resolver, which writes.

## Rollback

The migration stores nothing, so rollback is safe at any time. Order matters: the four label functions call `supply_request_item_display_label`, and PostgreSQL records no dependency for a function called inside a function body. Dropping the helper first succeeds silently, and `notification_request_items` and the three budget reads then fail ("function public.supply_request_item_display_label(supply_request_items) does not exist") until they are restored.

1. **Revert the application** (redeploy main without 7F.2). The old app never calls the 14 functions.
2. **Restore the four previous label functions**, before dropping anything. Copy each function's last definition and run it as `CREATE OR REPLACE FUNCTION`:
   - `list_financial_commitments`, `get_budget_purchasing_overview` and `get_budget_lineage` from `20261117120000_phase7e_budget_analytics.sql` (the last definition of each in that file);
   - `notification_request_items` from `20261110120000_phase6c3_request_notifications.sql`.

   `list_financial_commitments` and `notification_request_items` are written there as plain `CREATE FUNCTION`; change that to `CREATE OR REPLACE FUNCTION`, or the statement fails with "already exists". `CREATE OR REPLACE` keeps each function's owner and grants, so do not re-run their `REVOKE`/`GRANT` lines. No later migration before 7F.2 redefines any of the four.
3. **Drop the 14 new functions**, the signed-in reads first:

   ```sql
   DROP FUNCTION public.search_requestable_products(uuid, text, text[], integer);
   DROP FUNCTION public.list_requestable_concept_products(uuid, uuid, text[], integer);
   DROP FUNCTION public.list_requestable_certification_types(uuid);
   DROP FUNCTION public.resolve_request_line_catalog_identities(uuid, uuid[], uuid[]);
   DROP FUNCTION public.requester_concept_member_rows(uuid, uuid, text[], integer);
   DROP FUNCTION public.requester_product_rows(uuid, jsonb, text[]);
   DROP FUNCTION public.requester_concept_members(uuid, uuid[], text[]);
   DROP FUNCTION public.requester_product_concepts(uuid, uuid);
   DROP FUNCTION public.requester_product_availability(uuid, uuid);
   DROP FUNCTION public.requester_certification_filter(text[]);
   DROP FUNCTION public.requester_product_certifications(uuid);
   DROP FUNCTION public.requester_product_attributes(jsonb);
   DROP FUNCTION public.requester_assert_member(uuid);
   DROP FUNCTION public.supply_request_item_display_label(public.supply_request_items);
   ```

   The Editor shows its "destructive operations" prompt for these; that is expected.
4. **Verify:** run `precheck.sql`. It must pass, which proves every definition, grant, `SECURITY DEFINER` flag and count (functions 235) is back to the reviewed pre-7F.2 state. The migration can then be applied again later if needed.

This order was validated on 2026-12-07 on a disposable database built from every migration:
- precheck passed, then 7F.2 was applied and postcheck passed;
- the rollback above was run, with `notification_request_items` working between steps 2 and 3;
- precheck passed again at 235 functions;
- 7F.2 was re-applied and postcheck passed;
- the old order (drop first) broke `notification_request_items` as described.

Lines already saved with intent are 7F.1B data and are unaffected either way.

## Tests

- `supabase/tests/phase7f2_requester_discovery_behavior.sql`, 12 checks plus 9b:
  - **Roles:** owner, admin and staff read; other-organization staff, removed members, outsiders and anonymous are refused.
  - **Grants.**
  - **Grouping, same-name twins and packaging.**
  - **Parity** with today's staff search, plus organization scope.
  - **Concepts**, including synonym-only and typo matches.
  - **Certifications:** expired, inactive row, retired type, conjunctive filter, bad filters.
  - **Availability.**
  - **Price and offer leaks**, and attribute limits.
  - **Resolver scope**, including other organizations' lines and unrequestable concepts.
  - **Submit/edit round-trip** for every policy, the `55000` guard, and uncertified refusal.
  - **Notification labels.**
  - **Business-data fingerprint unchanged.**
- `tests/phase7f2-requester-discovery.test.ts`:
  - labels and safe defaults;
  - contradictions;
  - submission payloads and schema;
  - edit and Request Again round-trips;
  - strict row parsing;
  - static checks that the requester UI never reaches offers or prices.
- `tests/phase7f2-request-line-loader.test.ts`: the real request-line loader and Request Again handler on an in-memory database, for every line type, through Request Again and edit-mode options (certified single listings, linked and unlinked organization products, every policy, legacy free text).
- `tests/phase7f2-release-files.test.ts`: migration and release-file static checks.
- `supabase/tests/phase7f2_mutation_check.sh [<template_db>]`: 27 client mutants and 46 SQL mutants (73 in total). All must be killed. They cover:
  - organization-scope removal;
  - price leaks;
  - duplicate exact-product rows;
  - same-name merges;
  - a dropped policy on edit;
  - dropped certifications;
  - Request Again → free text;
  - a concept treated as a chosen or approved product;
  - a single-listing line losing its catalog product (B1 correction);
  - vendor flexibility offered or kept for an unlinked organization product (B2 correction).
- `supabase/tests/phase7f2_release_check.sh`: the SQL Editor flow on a seeded copy.
- `supabase/tests/phase7f2_benchmark.sh <henry-schein-v28-dir>`: see below.

## Benchmark

`supabase/tests/phase7f2_benchmark.sh` was measured on 2026-12-04 in a local disposable container. These are database times only, as the staff member (no network or PostgREST): p50 / p95 in ms, 5 runs of every query in each battery after a warm-up.

Catalog sizes:
- **9k:** the real Henry Schein v28 catalog plus a second linked vendor re-listing 2,000 of its products.
- **25k / 100k:** synthetic growth; a third of it comes from a vendor the organization links to.
- **Medco scale:** about 250k listings. A further 150k listings come from one linked vendor, half of them re-listing an existing product. No Medco catalog exists; this is an assumed stress size.

The benchmark's concepts are deliberately oversized: "Athletic Tape" holds 9,516 products at 100k. Real concepts are expected to be far narrower.

| Read | 9k | 25k | 100k | Medco scale |
|---|---|---|---|---|
| Today's staff search (baseline) | 8.7 / 14.8 | 19.7 / 30.3 | 28.1 / 83.9 | 130.8 / 204.7 |
| Requester: concept words | 15.9 / 20.1 | 31.2 / 37.4 | 48.4 / 69.7 | 160.5 / 238.1 |
| Requester: exact product words | 10.2 / 20.2 | 27.1 / 34.0 | 31.0 / 49.3 | 142.0 / 178.3 |
| Requester: typos | 18.6 / 21.9 | 36.7 / 42.9 | 50.6 / 75.7 | 200.3 / 225.6 |
| Requester: SKU | 13.4 / 14.5 | 28.1 / 32.4 | 3.5 / 4.4 | 3.7 / 5.0 |
| Requester: NSF certification filter | 15.7 / 18.6 | 31.7 / 38.7 | 72.6 / 81.9 | 201.5 / 269.2 |
| Requester: grouped multi-vendor results (50 rows) | 16.7 / 22.6 | 34.3 / 39.5 | 64.7 / 94.1 | 216.2 / 381.0 |
| Concept drill-in (50 products) | 10.3 / 10.5 | 12.5 / 15.3 | 26.3 / 30.7 | 41.7 / 57.4 |
| Certification types | 0.2 / 0.2 | 0.2 / 0.2 | 0.2 / 0.2 | 0.2 / 0.3 |
| Resolver: 100 products + 6 concepts | 17.6 / 17.6 | 12.0 / 12.1 | 30.5 / 30.7 | 56.6 / 57.7 |

| 10-line submit (9k / Medco scale) | p50 / p95 |
|---|---|
| Legacy listing lines | 0.9 / 1.1 · 0.8 / 1.0 |
| `exact` catalog product | 0.8 / 1.0 · 0.8 / 1.0 |
| `vendor_may_vary` | 0.9 / 1.0 · 0.9 / 1.0 |
| `approved_alternatives` + NSF | 2.2 / 2.6 · 2.6 / 2.7 |
| `concept_only` + NSF (largest concept) | 2.0 / 2.2 · 2.3 / 2.5 |

Notes:
- Requester search is today's staff search plus grouping, concepts and badges. At every size it costs the staff search plus roughly 5–85 ms. The staff search itself dominates at Medco scale and is unchanged by this phase.
- SKU queries get faster at 100k because the synthetic SKU format there matches exactly.
- One Medco-scale concept-word run had a single 1.1 s outlier (max column, not shown). It was not reproducible.
- At every size the benchmark also checks that no exact product or group appears twice and that no row has a price-like column. It also counts multi-vendor grouped rows.
- An earlier version checked concept eligibility once per member. At 100k it measured 311 ms for the drill-in and 400 ms for the resolver. `requester_concept_members` replaced those checks with one set-based join.
- The writer is unchanged. Submit times match 7F.1B.

## Provenance

- **Hashes:** from a disposable `public.ecr.aws/supabase/postgres:17.6.1.167` migrated from main `d0fd776`, plus this migration. The main database reproduces the counts recorded for production after 7F.1B (235 / 65 / 245 / 66 / 98). Production itself was not read for this phase.
- **Regenerate** with both databases running: `node supabase/tests/support/phase7f2_release_generate.mjs --pre <port> --post <port>` (`--check` compares without writing).
