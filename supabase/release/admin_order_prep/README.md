# Admin Order Prep release: requested listing SKUs never change

Migration: `supabase/migrations/20261211120000_admin_order_prep_listing_guard.sql`.
Application: PR #34 (Admin Order Prep). Apply the migration **before** deploying the application. The deployed application works unchanged with it (see "Old application").

## The findings

The independent review of PR #34 reproduced both of these on a disposable database through PostgREST:

- **F1 (data integrity).**
  - **Cause.** A request line stores the listing it was made from (`supply_request_items.vendor_product_id`, `catalog_vendor_product_id`), not SKU text. An organization owner or admin could still `PATCH vendor_products.vendor_sku` through the API, because `vendor_products_admin_all` allows it.
  - **Effect.** Every approved, ordered or received request on that listing then showed the new SKU as verified in Order Prep and in its copied order list.
  - **Already safe.** Foreign keys stopped a referenced listing from being deleted, and request lines were read-only to clients.
- **F2.** `get_supply_request_inventory_identities` returned archived inventory items to owners only. A non-owner admin saw a request line on an archived item as "Requested item", and Order Prep said "No vendor SKU on file".

## What the migration changes

It adds no column, keeps no snapshot and writes no row. It is one transaction. Before `COMMIT` it checks that every row of `vendor_products`, `catalog_vendor_products`, `supply_request_items` and `inventory_items` is unchanged. It is safe to run twice.

### 1. `vendor_products_guard_requested_listing`

This is a `BEFORE UPDATE OF vendor_sku, vendor_id, catalog_vendor_product_id` trigger. Once any request line references an organization listing:

- `vendor_sku` never changes, not even its case or surrounding whitespace;
- `vendor_id` never changes;
- `catalog_vendor_product_id` may only go from NULL to a global listing with the same SKU (case and whitespace ignored). That is exactly what `adopt_catalog_vendor_product` does. The link can never be removed or replaced.

Refusals use SQLSTATE `55000` with a hint: deactivate the listing and create a new one. A listing that no line references can still be corrected freely.

| Column or action on a requested listing | Effect on history | Decision |
|---|---|---|
| `vendor_sku` | The SKU every request on it shows and copies | **Refused** |
| `vendor_id` | The vendor the SKU is grouped and listed under | **Refused** |
| `catalog_vendor_product_id`: removed, or replaced by another listing | The vendor page and verified package shown | **Refused** |
| `catalog_vendor_product_id`: NULL to a same-SKU listing (adoption) | Adds a page and a verified package; the SKU is unchanged | Allowed |
| `organization_id` | — | Already refused by the composite request-line foreign key |
| `product_id` (invoice confirmation and posting re-map it) | None: each line stores its own `product_id`, and its name comes from that | Allowed |
| `package_size`, `unit_of_measure` (invoice posting) | Shown as "(not verified)"; never treated as a verified package | Allowed |
| `active` (unlinking an invoice line deactivates its listing) | None: the requested SKU is still the SKU | Allowed |
| `DELETE` | — | Already refused by `supply_request_items_vendor_product_org_fk` (RESTRICT) |

### 2. `catalog_vendor_products_guard_requested_listing`

This is a `BEFORE UPDATE` trigger. A global listing is "requested" when a line references it directly, or through an organization listing that was adopted from it and is itself requested. For a requested global listing:

- `vendor_sku`, `normalized_vendor_sku`, `catalog_vendor_id` and `catalog_product_id` never change;
- a **verified** package (`package_status`, `package_quantity`, `package_unit`, `package_description`) never changes;
- `listing_url`, availability, price and an unverified package may still change. That includes verifying an unverified package for the first time.

Clients cannot write this table. This trigger covers `service_role` and operator writes. The Henry Schein importer only inserts, and refuses conflicting rows.

### 3. `supply_request_items_lock_requested_listing`

This is a `BEFORE INSERT OR UPDATE OF vendor_product_id, catalog_vendor_product_id, organization_id` trigger. A line takes a **shared** transaction advisory lock on the listing it references, and on the global listing that organization listing was adopted from. A guarded change takes the **exclusive** lock before it looks for lines.

- **Line first.** A concurrent SKU change waits for the line's transaction to finish, then the guard sees the committed line and refuses.
- **SKU change first.** The line waits for it, then references the committed SKU.

Advisory locks are used, not row locks. Invoice posting, confirmation and unlinking update `product_id`, package and `active`, never a guarded column, so they never wait for a request being submitted. They also cannot deadlock with one, which a `FOR SHARE` row lock would have allowed.

Guarded columns change only in **READ COMMITTED** transactions. That is what PostgREST and the SQL Editor use, and it lets the check see lines committed while it waited. An older REPEATABLE READ or SERIALIZABLE snapshot could miss such a line, so those isolation levels are refused.

### 4. `get_supply_request_inventory_identities`

The signature, result columns, grants, `SECURITY DEFINER` and the membership check are unchanged. One rule widens: an organization admin also receives an **archived** item, but only when a request line of that organization references it.

- **Owners:** unchanged (every archived item).
- **Staff:** unchanged (active items only).
- **Another organization:** still refused (`42501`).
- **Direct reads:** the `inventory_items` policies are unchanged, so an admin's direct read is still active-only.
- **Requesting again:** `staff-workspace.functions.ts` filters to active items whatever the role.

All three trigger functions are `SECURITY DEFINER` with `search_path = public`. They are not executable by `PUBLIC`, `anon` or `authenticated`, and they apply to every role, `service_role` and `postgres` included.

### Does F2 need a migration?

Yes. The archived-item rule is inside a `SECURITY DEFINER` function, and the `inventory_items` RLS policies are the only other read path. A server-side workaround would need the service role in a user request, which the application never uses. Changing that one function body is the smallest scoped fix, so it ships in the same migration.

### Why no request-line SKU snapshot

The constraints are sufficient for every SKU that Order Prep treats as verified:

- Request lines are read-only to clients (RLS, select only).
- Referenced listings cannot be deleted (RESTRICT foreign keys).
- Referenced listings cannot change their SKU, vendor or catalog link (this guard).
- Global listings cannot be written by clients, and their requested SKUs and verified packages are frozen (this guard).

Inventory labels are the exception. They are rewritten by invoice posting, were never verified, and are labelled as such. Keeping their text would be a new requirement (Phase 8A purchasing provenance). A backfill could not recover labels that posting has already rewritten.

## Files

| File | Purpose |
|---|---|
| `precheck.sql` | Read-only. Stops unless all of these hold: Phase 7G.4 and the client-TRUNCATE release are applied; the guard is absent; `get_supply_request_inventory_identities` and every trigger on the three tables match the reviewed definitions; its grants; the operator can create the triggers; no request line references another organization's listing. Then the fingerprint. After the migration it stops with `already applied` |
| `postcheck.sql` | Read-only. The three trigger functions, the new identity function and every trigger on the three tables match the reviewed definitions. No client role can execute a trigger function. The identity function's grants are unchanged. Then the fingerprint |
| `fingerprint.sql` | Read-only SELECT: the 12 related functions (body hash, `SECURITY DEFINER`, who may execute); every trigger on the three tables; API-role grants, RLS and policies on the four tables; integrity counts; row hashes of the four tables |
| `rollback.sql` | Removes the triggers and functions and restores the previous identity function. One transaction; it checks the postcheck state first and the precheck state before `COMMIT`. A second run changes nothing |

`precheck.sql`, `postcheck.sql` and `rollback.sql` are generated by `supabase/tests/support/admin_order_prep_release_generate.sh`. Do not edit them by hand.

## Production sequence (SQL Editor)

Production is migrated by hand in the SQL Editor; never use `supabase db push` (see `../phase7a1/README.md`, "Migration history").

1. Run `precheck.sql`. Download the rows as `admin_order_prep_pre.csv`. **STOP** on any error.
2. Run the migration. The editor shows no "enable RLS" modal: the migration creates no table.
3. Run `postcheck.sql`. Download the rows as `admin_order_prep_post.csv`. **STOP** on any error.
4. Compare the two CSV files (next section).
5. Deploy the application (PR #34).

### Expected differences (precheck → postcheck)

- `function | public.get_supply_request_inventory_identities(uuid, uuid[])`: a new body hash. Grants are unchanged: `authenticated=true anon=false service_role=true public=false`.
- `function | public.tg_guard_requested_vendor_listing()`, `tg_guard_requested_catalog_listing()` and `tg_lock_requested_listing()`: `absent` becomes `… secdef=true authenticated=false anon=false service_role=true public=false`.
- Three new `trigger` rows: `vendor_products.vendor_products_guard_requested_listing`, `catalog_vendor_products.catalog_vendor_products_guard_requested_listing` and `supply_request_items.supply_request_items_lock_requested_listing`, all `enabled=O`.
- Everything else is identical: the other 8 function rows, every existing trigger, `grants`, `policies`, every `integrity` row and every `rows` hash. A `rows` or `integrity` line may change only through real use between the two runs.

The release check proves the migration itself changes none of them. `integrity | request lines whose listing is in another organization (must be 0)` must read 0.

### Other release checks after this one

- **Client-TRUNCATE.** Its `postcheck.sql` still passes (verified): grants are unchanged.
- **Phase 7G.4.** Its `fingerprint.sql` includes `get_supply_request_inventory_identities`, so that one `function` row differs after this release. It already differs on `grants` after the client-TRUNCATE release.

## Old application

The deployed application (main `13a0e7d`) works unchanged with the migration. Verified:

- It never writes `vendor_sku`, `vendor_id` or a catalog link directly. Adoption (NULL to the same SKU) is allowed.
- Invoice posting and confirmation update `product_id`, package, unit and `active`, which stay allowed.
- Request submission and editing gain only a shared advisory lock per listing, which nothing but a guarded change waits for.
- The old admin screen now also receives the archived items of its requests, shown as they are already shown to owners.
- Every existing PostgREST integration runner passes with the migration applied (see the pull request).

## Rollback

Rollback is data-neutral, but it **re-opens F1 and F2**. Use it only if the guard itself breaks something.

1. Run `rollback.sql`. It refuses unless the database is in the postcheck state. It is idempotent.
2. Run `precheck.sql`. It must pass. Its definition, grant and policy rows equal `admin_order_prep_pre.csv`; `rows` and `integrity` lines may differ by real use.

Rollback stays possible while the triggers on the three tables and the identity function are exactly as the postcheck pins them. If a later migration changes them, its checks stop and nothing is changed: regenerate the files then.

## Historical data

- The migration preserves every request line, listing and inventory row; the release check proves the row hashes are identical.
- It cannot detect a SKU that was rewritten **before** the release, because there is no history of listing SKUs.
- This read-only query lists requested listings changed after their earliest request line. It is a hint, not proof: invoice posting also updates `updated_at`.

```sql
SELECT v.id, v.vendor_sku, v.updated_at, min(l.created_at) AS first_requested
FROM public.vendor_products v
JOIN public.supply_request_items l ON l.vendor_product_id = v.id AND l.organization_id = v.organization_id
GROUP BY v.id
HAVING v.updated_at > min(l.created_at)
ORDER BY v.updated_at DESC;
```

## Validation (disposable databases)

- **`supabase/tests/admin_order_prep_release_check.sh`** runs the production sequence on Postgres plus PostgREST:
  - static SQL Editor checks;
  - both findings reproduced through PostgREST and the real admin handler before the migration;
  - the SQL suite failing before the migration;
  - precheck, an induced failure, the migration twice and postcheck;
  - the documented pre/post differences;
  - the client-TRUNCATE postcheck;
  - the SQL suite and the PostgREST integration passing after the migration;
  - two-session races in READ COMMITTED and REPEATABLE READ, and an invoice-style listing update that does not wait for a pending request line;
  - `rollback.sql` twice;
  - the generator reproducing all three files byte for byte.
- **`supabase/tests/admin_order_prep_listing_guard_behavior.sql`**: the rollback-only SQL suite. It covers owner, admin, staff, another organization, `service_role` and `postgres`, the allowed corrections, the archived-identity scopes and the trigger-function grants.
- **`tests/admin-order-prep-integration.test.ts`**: the PostgREST integration, started by the release check.
- **`tests/admin-order-prep-release-files.test.ts`**: static checks.
