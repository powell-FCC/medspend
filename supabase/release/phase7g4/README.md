# Phase 7G.4 release checks

These scripts check the Phase 7G.4 release (Inventory Count Review & Reconciliation, rule set `count-review-v1`) on production. The release is one migration, `20261208120000_phase7g4_inventory_count_review.sql`, plus application code. The check scripts are read-only and migrate nothing themselves.

Production is migrated by hand in the Supabase SQL Editor. Never use `supabase db push` (see `../phase7a1/README.md`, "Migration history").

The governing records are `docs/inventory/phase7g0-inventory-operating-model-adr.md` (FINAL — APPROVED, R3) and `docs/inventory/phase7g4-count-review-implementation-spec.md`, which lists every deviation from the spec.

## What the migration does

It writes no row and changes no quantity, version, ledger row, count, label, rule, receipt or removal record. An in-migration postcheck hashes all of them before and after and rolls everything back if anything differs.

- **2 new tables**, both with RLS enabled, no policies, and only `SELECT` for `service_role`. No client reads or writes them directly. Both are append-only: a trigger refuses `UPDATE` and `DELETE`.
  - `inventory_count_line_evaluations`: one row per count line submitted from now on. It records the system quantity, the counted quantity, the difference, the rules that fired (`L1 L2 Z G O CL CG`), the 30-day cumulative look-back and the outcome (`auto_applied` or `held`).
  - `inventory_count_line_decisions`: at most one row per held line, one of:
    - `approved`, with the ledger row, the applied difference and the balance before and after;
    - `rejected` (shown to people as "recount requested");
    - `superseded` (by a later count of the same item at the same location).
- **15 new functions:**
  - 8 granted to `authenticated` (and `service_role`), each SECURITY DEFINER and checking the caller's role first:
    - `submit_inventory_count(uuid, uuid, jsonb, text, jsonb)`: the new application's count, with counter notes;
    - `preview_inventory_count`;
    - `decide_inventory_count_lines`;
    - `list_inventory_count_review_queue`;
    - `get_inventory_count_review_summary`;
    - `get_inventory_count_review_summaries`;
    - `list_inventory_count_review_history`;
    - `list_my_inventory_count_reviews`.
  - 7 internal, with no client EXECUTE:
    - `inventory_count_submit` (the one count path both submit signatures call);
    - `inventory_count_review_evaluate`;
    - `inventory_count_decision_replay`;
    - `inventory_count_line_state`;
    - `inventory_count_line_applied`;
    - `tg_guard_inventory_count_review`;
    - `tg_check_inventory_count_decision`.
- **6 replaced functions** (same signature, same grants):
  - `submit_inventory_count(uuid, uuid, jsonb, text)`, the deployed application's signature: it now calls the shared count path with holds **disallowed** (see "Old application" below);
  - `inventory_count_summary`;
  - `get_inventory_count_location`: adds each line's review state and a pending-review count;
  - `tg_guard_inventory_location`: a location with a held line cannot be archived;
  - `list_inventory_count_history`;
  - `get_inventory_count_session`.
  - The two history reads keep their signatures and columns and only add fields. Their correction counts and summaries report applied corrections only, so no screen, old or new, can show a held difference as a completed adjustment. For counts submitted before 7G.4 every value is unchanged (the release check compares them byte for byte).

Replacing a function takes a brief lock on that function only; creating the tables locks nothing that exists. No table is rewritten or scanned beyond the integrity hash.

### count-review-v1 in one paragraph

Each line is evaluated on its own, every counter alike (owners and admins included):
- `s` is the system quantity, `c` the counted quantity, `d = c − s`.
- **L1:** `d ≤ −3`.
- **L2:** `−d ≥ 2` and `−d ≥ 25%` of `s`.
- **Z:** `c = 0` from `s ≥ 2`.
- **G:** `d ≥ 3`.
- **O:** `c > 0` from `s = 0`.
- **CL / CG:** this loss or gain, plus earlier auto-applied ones for the same item at the same location, reaches 3. The look-back covers the 30 days before submission. Only an **approval** restarts it, and only in its own direction: an approved loss closes earlier losses, an approved gain earlier gains. A **rejection never restarts it**, whoever rejects, and neither does a later count that replaces a held one (ADR R3.1, approved 2026-12-09 after the PR #32 review).

A line that fires no rule is applied exactly as before. A line that fires any rule is **held**:
- the observation is recorded, and the balance version moves so other open count pages go stale;
- the quantity does not change and no ledger row is written.

An owner or admin approves or rejects held lines. Approval applies the **observed difference** to today's balance (never the absolute count), and it is refused if that would go below zero ("Recount needed"). Nobody approves their own count, except through one flagged exception: when no other active owner or admin exists, with a 10–500 character reason.

## Old application (deployed until the app is merged)

The old app keeps calling the four-argument `submit_inventory_count`. After the migration:

- A count whose lines fire no rule saves **exactly as before** (same result shape, same ledger rows).
- A count where **any** line would be held is **refused whole** with `55000`. The message says: "Some of these differences need an administrator's review, and this version of SportSpend cannot send them for review. Refresh the page to update SportSpend, then save the count again. Nothing was saved." Nothing is recorded, and no stock or version moves.
- Every history, count-page, workspace and activity read keeps working (additive fields only).

So the old app can never apply a difference that needs review, and never strands a held line it cannot show. This does **not** depend on the app deploying quickly: the old app is safe indefinitely. The only cost while it runs is that large differences must wait for the new app. Evidence:
- `supabase/tests/phase7g4_release_check.sh` (old-app steps below);
- `supabase/tests/run_phase7a1_old_app_compat.sh` (the deployed 7A.1-era client, unchanged, PASS);
- the "Old App" shelf in `tests/phase7g4-count-review-integration.test.ts`, through PostgREST;
- section 11 of `supabase/tests/phase7g4_count_review_behavior.sql`.

The new application must **not** deploy before the migration. Its count page calls `preview_inventory_count` and the five-argument submit, and its workspace calls the review reads; none of them exist before the migration.

## How the files work

- Every file here works in the SQL Editor exactly as written: no psql meta-commands.
- `precheck.sql` and `postcheck.sql` are each one read-only DO block of assertions, followed by the shared fingerprint SELECT (`fingerprint.sql`), so the result grid is the full output. They use no transaction control.
  - They are generated from `fingerprint.sql` by `supabase/tests/support/phase7g4_release_generate.mjs`. Never edit them by hand.
  - The DO block asserts every structural row: functions keyed by full signature (body hash, SECURITY DEFINER, grants), overloads, tables, policies, grants, indexes, constraints, triggers, counts, and the stock entry points. A missing, extra or different row stops the file.
  - It also requires every **integrity** row to read 0.
- `rollback.sql` is one transaction (like the migration) and is also generated. See "Rollback".
- The migration creates two tables and enables RLS on both in the same file, so the Editor's "Run and enable RLS" modal must **not** appear. It drops nothing, so no "destructive operations" prompt is expected either. It uses no temp tables, and nothing follows `COMMIT`.

### Fingerprint sections

| Section | What | Asserted |
|---|---|---|
| `function` | every public function whose name mentions inventory, count, transfer, receiving, replenishment, stock, location or adjustment, plus removal, posting and role functions | exact |
| `overloads` | the 7G.4 and replaced names (`submit_inventory_count` 1 → 2) | exact |
| `table` / `policies` / `grants` / `index` / `constraint` / `trigger` | every `inventory_*` table, plus organizations, memberships, profiles, receipts, removals, invoices and invoice items | exact |
| `count` | public functions, tables, indexes, policies and triggers | exact |
| `stock entry point` | every client-callable function that can change stock, directly or through any chain of calls (recursive closure over function bodies) | exact |
| `rows` | whole-row hashes of every inventory, count, label, rule, receipt, removal, organization and membership table, and the two new tables | compared by hand |
| `integrity` | negative balances; negative item totals; item totals ≠ sum of balances; and, once 7G.4 exists, the six review-consistency checks below | must be 0 |
| `review` | evaluations, held lines, decisions by kind (informational) | — |

The review-consistency checks:
1. lines counted since 7G.4 without an evaluation;
2. held lines with a ledger row but no approval;
3. approvals without their exact ledger row;
4. auto-applied lines without their ledger row;
5. decisions on lines that were not held;
6. self-approvals not flagged exceptional.

## Security audit: every stock-changing entry point

After 7G.4 the postcheck lists exactly these 11 client-callable functions that can change stock. All are SECURITY DEFINER and none is callable by `anon`. `tests/phase7g4-release-files.test.ts` pins the set and checks the guard in each body:

| Function | Guard before stock changes | Note |
|---|---|---|
| `adjust_inventory_quantity`, `adjust_inventory_location_quantity` | owner only | manual adjustment |
| `move_inventory_stock` | owner only | moves between locations |
| `receive_invoice_inventory_item`, `post_reviewed_invoice` | owner only | receiving |
| `remove_posted_financial_document`, `delete_invoice_permanently` | owner only | removal (invoice-history boundary: unchanged in 7G.4; 7G.R is not implemented) |
| `stock_catalog_vendor_product` | owner or admin | creates an inventory item at quantity **0**; never changes a quantity |
| `submit_inventory_count` (4 args) | active member | may not hold, so any line needing review refuses the whole count |
| `submit_inventory_count` (5 args) **new** | active member | lines that fire count-review-v1 are held, not applied |
| `decide_inventory_count_lines` **new** | owner or admin; never one's own line except the flagged exception | applies only the observed difference; refuses below zero |

Before 7G.4 the set is the first nine rows (with the four-argument submit applying every line).

**Direct table writes (corrected 2026-12-09).** Client roles *do* hold direct grants on four older inventory tables, inherited from Supabase's default privileges and visible in the `grants` rows:
- `inventory_items`, `inventory_categories` and `inventory_price_history`: `INSERT`, `UPDATE`, `DELETE` (and `TRUNCATE`) for `anon` and `authenticated`;
- `inventory_adjustments`: `UPDATE`, `DELETE` (and `TRUNCATE`), no `INSERT`.

These grants are not what keeps stock safe. Row-level security and triggers restrict their use:
- no policy grants `anon` any write;
- `inventory_items` and `inventory_categories` have only an owner write policy;
- `inventory_items.quantity` can only change through an inventory location mutation (`tg_guard_inventory_item_quantity`), and item totals must equal their balances (the deferred `inventory_items_balance_invariant`);
- `inventory_adjustments` and `inventory_price_history` have no write policy at all, so API writes affect no rows.

The tables that hold stock state themselves, `inventory_location_balances`, `inventory_transfers`, the count tables and both 7G.4 tables, grant clients no write at all. `TRUNCATE` is not governed by RLS. No client path can issue it: PostgREST has no TRUNCATE operation, `pg_graphql` is not installed, and no client-callable function runs it. A separate, coordinated security release removes the client `TRUNCATE` grants after this release's postcheck (see the production runbook). This README's precheck and postcheck pin the grants as they are before that release.

## Order (SQL Editor)

Run each file as its own query: paste the whole file, run it once, and read the result before going on. Run steps 1–3 back to back.

1. **`precheck.sql`**
   - **Success:** a grid of fingerprint rows. Download as `phase7g4_pre.csv`.
   - **STOP on any error.**
     - `Phase 7G.4 objects already exist` means step 2 already ran.
     - `differs from the reviewed state` means production drifted from main `1e3c59f`.
     - `stock integrity` means a negative balance or an item total that disagrees with its balances. Investigate first; the migration also refuses negative balances.
2. **`20261208120000_phase7g4_inventory_count_review.sql`**
   - It is one transaction with a preflight and an in-migration postcheck, so any error rolls the whole file back.
   - The Editor must **not** offer "Run and enable RLS". If it does, stop.
   - **Success:** no error, no rows.
   - **STOP on any error**, then run `precheck.sql` again: it passes with the same rows. A second application is refused (`Phase 7G.4 count review objects already exist unexpectedly`); that means it already committed, so run `postcheck.sql`.
3. **`postcheck.sql`**
   - **Success:** fingerprint rows. Download as `phase7g4_post.csv` and compare them with step 1.
   - **STOP on any error.**
4. **Deploy the application (merge to main).** Not before step 3. Until it deploys, the old app runs safely as described above.

`postcheck.sql` can be run again at any later time. Structure must still match, every integrity row must still read 0, and the `review` rows show how many lines have been held and decided. **Exception:** once the client-TRUNCATE security release has been applied, its `grants` rows for tables whose client grants included `TRUNCATE` no longer match, and the DO block stops there. That difference is expected. Check that release with its own postcheck.

## Expected differences (precheck → postcheck)

- **Changed functions:** the 6 replaced functions, each with a new hash and the same access.
- **New functions:** the 15 above. `overloads | submit_inventory_count` goes 1 → 2; every other 7G.4 name has 1.
- **New table rows:** `table`, `policies` (`none`), `grants` (`service_role=SELECT`), `index` (15), `constraint` and `trigger` (3) rows for the two tables.
- **New stock entry points:** the five-argument `submit_inventory_count` and `decide_inventory_count_lines`.
- **Counts:**
  - functions 249 → 264
  - tables 65 → 67
  - indexes 245 → 260
  - policies 66 (unchanged)
  - triggers 98 → 101
- **Rows:** the two new tables `absent` → `empty`; every other hash identical.
- **Integrity:** the six review checks `absent` → `0`. **Review:** `absent` → `0` / `none`.

Everything else must be identical. Real use between the two checks changes the matching `rows` lines.

## After the deploy (read-only acceptance)

Do not create counts, adjustments, moves or decisions for acceptance. Production inventory transactions must stay real. The first real count that needs review exercises the flow; run `postcheck.sql` again afterwards.

- **Owner/Admin:**
  - Inventory shows a **Review** tab between Counts and Activity. It is empty, and the tab badge shows no count.
  - Review history is empty.
  - Counts, Activity and a past count session load with the same numbers as before.
  - The header reads "Only owners change stock directly; admins review counts."
- **Staff:**
  - The Count page loads, with an empty "My counts sent for review" list.
  - Opening a location shows the count form. **Do not save a count for acceptance.**
- **Single administrator:** if FC Cincinnati has only one active owner/admin, that person's own held counts show the flagged exception (reason required) instead of a normal approval. That is by design.

## Rollback

There are two levels. Choose by whether any count has been evaluated: the `review | evaluations` row of `postcheck.sql`.

1. **Application only (always safe).** Redeploy main without 7G.4. The old app runs against the migrated database exactly as described under "Old application". Held lines stay recorded and wait in the database; an owner/admin can decide them after the app returns. **This is the rollback once any count has been submitted under 7G.4.**
2. **Database (only while `review | evaluations` is 0).** First do level 1. Then run `rollback.sql`.
   - It restores the six replaced functions to their exact pre-7G.4 definitions and comments, read from the reviewed pre-7G.4 database.
   - It then drops the 15 new functions and the two tables (their triggers go with them).
   - The Editor shows its "destructive operations" prompt; that is expected.
   - Then run `precheck.sql`. It must pass, and its rows must equal `phase7g4_pre.csv` (data may differ by real use).

   `rollback.sql` **refuses** once any evaluation or decision exists. After that, restoring the pre-7G.4 functions would make the history reads present held differences as applied corrections. Dropping the tables would also destroy observations, decisions and the audit trail for approvals. So the tables stay, and level 1 is the rollback.

Both levels were validated on 2026-12-07 by `phase7g4_release_check.sh`, and again on 2026-12-09 after the R3.1 correction:
- precheck, migration, postcheck;
- `rollback.sql`, then precheck with a byte-identical fingerprint;
- re-application, then postcheck;
- a held count and an approval;
- `rollback.sql` refused.

## Tests

- `supabase/tests/phase7g4_count_review_behavior.sql` (19 sections, disposable database):
  - the rule matrix and its boundaries (including CL/CG with earlier auto-applied lines and the 30-day window);
  - section 2a (R3.1): a rejection never restarts the cumulative count, whether the counter, another admin or the only admin rejects, over repeated reject-and-recount cycles and fractional losses, for losses and gains; a supersession restarts nothing; an approval restarts only its own direction; rejected-over history still ages out at 30 days; a repeated rejection call is one decision;
  - holds that move the version but not the quantity;
  - supersession;
  - approve and reject, all-or-nothing;
  - the observed difference applied to today's balance;
  - "Recount needed" below zero;
  - self-approval refusal and the single-administrator exception (inactive admins do not count);
  - stale `_expected_versions`;
  - idempotent replay;
  - roles (owner, admin, staff, other organization, removed member, anonymous);
  - grants and RLS;
  - append-only triggers;
  - the archive guard;
  - old-client refusal;
  - history semantics (applied corrections only);
  - invoice removal: a held line is no checkpoint, and an approval is one from its approval time;
  - cascade foreign keys.
- `supabase/tests/phase7g4_mutation_check.sh`: 60 mutants.
  - 57 are killed by behavioral assertions, including seven on the cumulative checkpoint: a rejection resets, a supersession resets, an approved loss or gain resets nothing, an approval resets the other direction, and one checkpoint for both directions.
  - 3 are killed by the review tables' own constraints, and are reported as such:
    - a 31-day window;
    - supersession reaching decided lines;
    - an approval applying the absolute count.
  - A mutant killed only by test setup fails the run.
- `supabase/tests/phase7g4_race_check.sh`: 9 scenarios and 13 cases on concurrent sessions:
  - concurrent approvals;
  - retry replay;
  - approve vs recount, both orders;
  - move vs approve, both orders;
  - exceptional approval vs admin activation, both orders;
  - concurrent held counts;
  - cumulative commit order;
  - batch vs reject;
  - a rejection vs a new count of the same item there, both orders: serialized, and the new small loss is held either way (no reset).
- `tests/phase7g4-count-review-integration.test.ts` (7 tests through PostgREST, `supabase/tests/run_phase7g4_count_review_integration.sh`):
  - the deployed four-argument count saves automatic counts and refuses holds;
  - a staff count held with a note, retried idempotently, and visible as their own;
  - an admin approves from the queue and the counter sees it approved;
  - an owner rejects, and the note reaches the counter;
  - an admin's own count needs another administrator;
  - the only administrator approves their own count exceptionally, with a reason;
  - review tables and internal functions are closed to every client role.
- `tests/phase7g4-count-review.test.ts` (11 tests):
  - rule labels match the database;
  - approval plans and every refusal;
  - counter notes;
  - session lines and the success screen keep held differences apart from corrections;
  - the server functions (five-argument count, preview, and an admin check before every review RPC);
  - the confirmation, count rows, queue card and session view rendered.
- `tests/phase7g4-release-files.test.ts`: migration shape, generated files, rollback order and guard, and the stock-entry-point audit.
- `supabase/tests/phase7g4_release_check.sh`: the SQL Editor flow on a seeded copy (1,100 items, 212 locations, labels, a pre-7G.4 staff count, moves):
  - precheck;
  - postcheck and rollback refused before the migration;
  - induced failure before COMMIT;
  - migration;
  - postcheck;
  - second application and precheck refused;
  - pre/post diff limited to the documented lines;
  - rollback and re-application;
  - the pre-7G.4 count read back unchanged;
  - an old-app held count refused with nothing saved;
  - an old-app small loss applied;
  - a new-app held count approved by another admin, with integrity 0;
  - rollback refused.

## Provenance

- **Hashes:** from a disposable `public.ecr.aws/supabase/postgres:17.6.1.167` migrated from main `1e3c59f`, plus this migration. The main database reproduces the counts recorded for production after 7F.2 (249 / 65 / 245 / 66 / 98). Production itself was not read for this phase.
- **Regenerate** with both databases running: `node supabase/tests/support/phase7g4_release_generate.mjs --pre <port> --post <port>` (`--check` compares without writing).
