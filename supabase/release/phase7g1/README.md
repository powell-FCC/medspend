# Phase 7G.1 release checks

These files check the Phase 7G.1 release (Staff Locations & Cabinet Setup, count rules `count-review-v2`) on production. The release is one migration, `20261214120000_phase7g1_staff_locations.sql`, plus application code. The checks only read; they migrate nothing.

Production is migrated by hand in the Supabase SQL Editor. Never use `supabase db push` (see `../phase7a1/README.md`, "Migration history").

The specification is `docs/inventory/phase7g1-staff-locations-implementation-spec.md`; section 18 lists where the build differs from it. The decisions are in `docs/inventory/phase7g0-inventory-operating-model-adr.md`.

## What the migration does

It changes **no quantity, no item total, no existing balance quantity or version, and writes no adjustment, transfer, count or event**. A check inside the migration compares all of these before and after and rolls everything back if any differs.

- **Locations** can sit inside each other (at most 6 levels) and have a type. Names must be unique among siblings, no longer across the whole organization. `inventory_locations` gains `parent_id`, `location_type`, `created_by`, `archived_at` and `archived_by`. Every existing location stays at the top level with type `other`.
- **3 new tables**, each with RLS enabled, no policies, and only `SELECT` for `service_role`:
  - `inventory_location_items`: which items belong at which location;
  - `inventory_location_events`: append-only setup history;
  - `inventory_item_requests`: Staff "Can't find it?" requests. They never create an item, stock or a purchase.
- **36 new functions:** 17 for signed-in members (each checks the caller's role first), 12 internal and 7 trigger functions, none of which a client can call.
- **17 replaced functions**, same signature and same grants (listed under "Expected differences").
- **Count rule U.** A count that finds *more* of an item than expected, while some of that item is still in Unassigned, is held for an admin: it may be the same stock counted twice. A trigger on the ledger enforces this for every writer. An admin can approve genuinely extra stock with a recorded reason.
- **Stale counts.** A held gain cannot be approved, not even as extra stock, once the item's stock at that location changed after the count, or any of it left Unassigned, whatever moved it. The message names the places to recount, and a second count here cannot be approved until the other places named have been counted too. A gain is refused when it is saved if the item left Unassigned after the count page was opened. For this, `inventory_location_balances` gains `last_decreased_at`, set by a trigger whenever a balance goes down.

**The backfill** writes only these rows:
- One `inventory_location_items` row (`source = backfill`) for every item a count page lists today. Count pages therefore list the same items after the migration.
- For each Minimum/Target rule whose item has no balance row at that location: one assignment (`source = rule`) and one balance row of quantity 0. Those items appear on that count page for the first time. If production has none, no balance row is added.
- `last_decreased_at` on the Unassigned balance of items that have a gain waiting for review, set to a day after `updated_at`, or to now if that is earlier. **Such gains may need a recount after the migration**: any whose Unassigned stock changed after the count or in the day before it. Losses waiting for review are not affected.

`inventory_locations`, `inventory_location_balances`, `inventory_transfers`, `inventory_count_line_evaluations` and `inventory_count_line_decisions` are altered, which locks each briefly. They are small tables; no large table is rewritten.

### Who can do what after 7G.1

| | Staff | Admin | Owner |
|---|---|---|---|
| Create, rename, move, remove and bring back locations; list items there; put stock away; print labels (at most 10 working ones); set Minimum/Target; ask for an item | yes | yes | yes |
| Move stock between any locations; replace or revoke labels; send a removed location's stock back to Unassigned; approve additional stock; answer item requests | no | yes | yes |
| Adjust quantities; post or remove invoices; create or edit items | no | no | yes |

## Old application (deployed until the app is merged)

Every function signature the deployed application calls is kept, with the same answers. `phase7g1_release_check.sh` runs its create, rename, move, label, preview and count calls against the migrated database.

What people could notice before the new application is live:
- A count gain on an item that still has stock in Unassigned is held. Its rule shows as the code `U`, without an explanation.
- Approving such a line in the old application is refused while the stock is still in Unassigned. The message says to put it away and recount. "Approve as additional stock" exists only in the new application.
- Approving a gain whose stock moved after the count is refused too, with a message naming the places to recount.
- Its count page cannot tell the database when stock left Unassigned. A count that finds *more* of an item is therefore refused for a day after some of that item left Unassigned for another location, unless this location changed later. The message says to refresh the page. Losses, unchanged counts and gains after a put-away to the same location are saved as before. Until the new application is live, refreshing does not help, so keep the time between the migration and the deploy short.
- A count page opened before the migration and saved after it cannot be checked for stock moved before the migration. Run the migration when nobody is counting.
- The review page still says "Rule set: count-review-v1".
- The database already lets Staff manage locations, but the old application has no screens for it.

The old application is safe to run on the migrated database for as long as needed. The new application must **not** deploy before the migration: its Cabinets, Put away, Locations and Review screens call functions that do not exist yet.

## Order (SQL Editor)

Run each file as its own query: paste the whole file, run it once, and read the result before going on. Run steps 1 to 3 back to back.

1. **`precheck.sql`**
   - **Success:** a grid of fingerprint rows. Download as `phase7g1_pre.csv`.
   - **STOP on any error:**
     - `Phase 7G.1 objects already exist`: step 2 already ran.
     - `differs from the reviewed state`: production is not what was reviewed (main `4ebd998`).
     - `stock integrity`: a negative balance, or an item total that disagrees with its balances. Investigate first.
2. **`20261214120000_phase7g1_staff_locations.sql`**
   - SHA-256 `af6494deeecb504198bfb60900b7be2a00c68a9287f6d45306f1099caf6a510d` (`shasum -a 256` on the file you paste). A repository test keeps this line equal to the file.
   - One transaction. Any error rolls the whole file back.
   - The Editor may show its "destructive operations" prompt, because the migration drops one index and replaces three check constraints. That is expected.
   - It must **not** offer "Run and enable RLS". If it does, stop.
   - **Success:** no error, no rows.
   - **On an error**, run `precheck.sql` again: it must pass with the same rows. `Phase 7G.1 preflight: already applied` means the migration had already committed; run `postcheck.sql`.
3. **`postcheck.sql`**
   - **Success:** a grid of fingerprint rows. Download as `phase7g1_post.csv` and compare it with step 1.
   - **STOP on any error.** Do not deploy the application.
4. **Deploy the application** (merge to main). Not before step 3.

`postcheck.sql` can be run again at any later time: the structure must still match and every `integrity` row must still read 0.

**Older postchecks no longer pass after step 2**, because they pin the functions this release replaces. This applies to `../phase7g4/postcheck.sql`, `../admin_order_prep/postcheck.sql` and every earlier one. Use this one instead.

## Expected differences (precheck → postcheck)

- **Counts:**
  - functions 267 → 303
  - tables 67 → 70
  - indexes 260 → 275 (16 new, `inventory_locations_org_name_uq` gone)
  - policies 66 (unchanged)
  - triggers 104 → 111
- **Replaced functions (new hash, same access):**
  - `create_inventory_location` (3 arguments), `update_inventory_location`, `set_inventory_location_active`
  - `move_inventory_stock`
  - `issue_inventory_location_label`, `replace_inventory_location_labels`, `revoke_inventory_location_labels`, `resolve_inventory_count_label`
  - `set_inventory_replenishment_rule`, `set_inventory_replenishment_rule_enabled`
  - `list_inventory_location_count_status`, `get_inventory_overview`, `get_inventory_count_location`
  - `inventory_countable_balances`, `inventory_count_review_evaluate`, `inventory_count_submit`, `preview_inventory_count`
- **Tables:** `inventory_locations`, `inventory_location_balances` and `inventory_count_line_decisions` have new columns; the three new tables appear.
- **Constraints:** new ones on those tables; new definitions for the transfer source, rule code and rule version checks.
- **Stock entry points:** 11 → 18 (next section).
- **Rows:** the three new tables `absent` → a hash or `empty`; new hashes for `inventory_locations` and `inventory_count_line_decisions` because of the new columns. `inventory_location_balances` changes only if the backfill added zero rows for rules. Everything else is identical.
- **Integrity:** the six location checks `absent` → `0`.
- **Setup:** `assignments by source` shows the backfill; `setup events` and `item requests` are 0.

Everything else must be identical. Real use between the two checks also changes the matching `rows` lines.

## Security audit: every stock-changing entry point

The postcheck lists the 18 client-callable functions that can reach a balance row, directly or through another function. All are SECURITY DEFINER and none is callable by `anon`. Ten of the eleven from 7G.4 are unchanged in who may call them (see `../phase7g4/README.md`); `move_inventory_stock` was owner only and now also admits admins. The seven new ones:

| Function | Who | What it can do to stock |
|---|---|---|
| `put_away_inventory_stock` | member | moves from Unassigned to a storage location; the item total never changes |
| `archive_inventory_location` | member (to Unassigned: admin) | moves everything left there to one other location; totals never change |
| `assign_inventory_location_items` | member | creates a balance row of 0 |
| `set_inventory_replenishment_rule` | member | creates a balance row of 0 when the item was not listed there |
| `set_inventory_replenishment_rule_enabled` | member | the same |
| `resolve_inventory_item_request` | admin | creates a balance row of 0 when asked to list the linked item |
| `approve_inventory_count_lines_as_additional` | admin, not one's own count unless the only administrator | applies a held gain, with a recorded reason |

`tests/phase7g1-release-files.test.ts` pins this set and checks that each function verifies the caller before it writes.

## After the deploy

Read-only first: do not create locations, counts, moves or requests just to test.

- **Owner:** Inventory shows an **Item requests** tab, and Locations shows the same locations, stock and labels as before.
- **Admin:** the same, without Adjust.
- **Staff:** the bottom bar reads Home, Request, Scan, Cabinets, My Requests. Cabinets lists the existing locations; opening one shows the items its count page showed before.
- **An existing printed label** opens that location in Cabinets.

The first real cabinet setup is the acceptance test for writes. Run `postcheck.sql` again afterwards: every `integrity` row must read 0.

## Rollback

1. **Application only (always safe).** Redeploy main without 7G.1. The old application runs on the migrated database as described above. Locations, assignments, put-aways and requests made in the meantime are kept. **Once anything has been done under 7G.1, this is the only rollback.** Nested locations then appear as a flat list, and two with the same name inside different rooms look alike.
2. **Database (only while 7G.1 is unused).** First do level 1, then run `rollback.sql`, then `precheck.sql`, which must pass with the rows of `phase7g1_pre.csv`.
   - `rollback.sql` restores the 16 functions, the index and the constraints, removes the zero rows the backfill added, and drops the new tables and functions. The Editor shows its "destructive operations" prompt; that is expected.
   - It **refuses** once any setup event, item request, nested or typed location, put-away, or count under `count-review-v2` exists.

## Tests

| Command | What it covers |
|---|---|
| `supabase/tests/phase7g1_staff_locations_behavior.sql` | behavior, roles, invariants, the phantom-stock guard and item requests (21 sections, disposable database) |
| `supabase/tests/phase7g1_race_check.sh` | 31 concurrent scenarios: put-aways, moves, archives, corrections, counts and approvals |
| `supabase/tests/phase7g1_mutation_check.sh` | 77 deliberate faults, each caught by the behavior suite |
| `supabase/tests/phase7g1_release_check.sh` | this whole procedure on a seeded copy, as the SQL Editor sends it, including the refused runs, rollback and re-application |
| `supabase/tests/run_phase7g1_locations_integration.sh` | the application's own server functions through PostgREST as each role |
| `tests/phase7g1-staff-locations.test.ts`, `tests/phase7g1-release-files.test.ts` | screens, Staff wording, these files |

## Regenerate

`precheck.sql`, `postcheck.sql` and `rollback.sql` are generated. Never edit them by hand. With a database at main `4ebd998` and one with this migration, both on disposable local servers:

```bash
node supabase/tests/support/phase7g1_release_generate.mjs --pre <port>/<database> --post <port>/<database>
```

`--check` compares without writing. Production was not read for this phase. The files are the same whether generated on PostgreSQL 17 or 18.
