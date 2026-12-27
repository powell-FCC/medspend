# Phase 7G.0 — FINAL — APPROVED

## Inventory Operating Model & Architecture Decision Record

- **Repository / baseline:** `powell-FCC/medspend`, main `1e3c59f` (Phase 7F.2), read from a `git archive` of that commit.
- **Phase 7F.3:** PAUSED until operational inventory (through 7G.3) is accepted in production.
- **Revision:** R3 FINAL, 2026-12-07. Supersedes R1 and R2 (same path). Nothing is implemented, committed or deployed.
  - **R3.1, 2026-12-09 (approved post-review refinement of D-2/D-3):** a rejection never restarts the cumulative guard, and an approval restarts only its own direction. See §10 "Cumulative reset (R3.1)". Nothing else changed.
- **Status:** **FINAL — APPROVED** (2026-12-07). The user approved the operating model with two modifications (D-2 explicit rules, D-3 no Admin bypass) and approved D-1, 7G.R before 7G.2, D-6/D-7, D-10/D-11 and Staff opening counts.
  - The contradiction check is in "Approval record" at the end; none remain.
  - Decisions marked *Deferred* keep their stated default until the named phase. They are scheduled confirmations, not contradictions.
  - The 7G.4 implementation specification is a separate document: `phase7g4-count-review-implementation-spec.md`.

**Approved operating model (fixed; not re-litigated here):**
- Staff and Admin create and manage physical locations (rooms, cabinets, shelves, bins).
- Optional nesting, ≤ 6 levels.
- Assignment at zero never manufactures stock.
- Staff issue and print QR labels; scanning opens cabinet contents.
- Staff record use, waste, transfers and counts.
- Every movement is auditable; quantities are never negative.
- QR identity is stable through rename and move.
- Explicit stock units per product.
- Existing stock, counts, labels and financial history are preserved.
- No return to the owner-only model.

### Evidence corrections since R1 (re-read from SQL at `1e3c59f`)

| # | Finding | Evidence |
|---|---|---|
| E1 | **Posted invoices are no longer removed by `delete_invoice_permanently`.** Since 7E it refuses posted documents ("Posted documents must be removed with a recorded reason"). Owners remove them through **`remove_posted_financial_document`**: typed confirmation, a reason of 10–1000 chars, and an append-only snapshot in `financial_document_removals` (header, lines, spend; the PDF is retained). The inventory part still runs the 7A.1 logic, now in `delete_invoice_internal` | `20261117120000_phase7e_budget_analytics.sql:494, 817, 1075` |
| E2 | `delete_invoice_internal`, for posted documents, takes these steps: (a) refuses if a `physical_count` row exists for the item at any location since the receipt; (b) refuses unless **Unassigned** alone holds the receipt quantity; (c) **rewrites `previous_quantity`/`new_quantity` of every surviving adjustment of the item** (org-level running totals) and refuses if history would go negative; (d) **deletes the receipt adjustment rows and price-history rows**; (e) debits Unassigned through the primitive with **no ledger row**. The removal snapshot keeps only *counts* of removed adjustments (`removedAdjustmentCount`), not the rows | same file, `delete_invoice_internal` body; `inventory_reversal` jsonb in `remove_posted_financial_document` |
| E3 | `inventory_adjustments.previous_quantity/new_quantity` are **organization totals**, not location quantities, for located rows too | `apply_inventory_location_delta`, `20261021120000…:479` |
| E4 | `inventory_adjustments` has **no immutability trigger**. Clients cannot write it (no grants), but `service_role` holds ALL and the deletion path UPDATEs and DELETEs rows | `20260807120000…:50–51`, E2 |
| E5 | The quantity primitive refuses a **positive** delta into an archived location but allows a negative one. Archive requires zero stock, so this is unreachable today. New RPCs must still check `active` explicitly | `inventory_apply_balance_delta`, `20261021120000…:406` |
| E6 | `issue_inventory_location_label` locks the location `FOR SHARE`. A per-location label cap therefore needs `FOR UPDATE` to be race-free | `20261027120000…:262` |
| E7 | **Staff counts auto-apply today, in production.** Combined with 7G's zero-stock assignment, any Staff member could *create* stock by counting an assigned zero item upward (0 → 50). Count review is therefore a prerequisite for zero-assignment, not a later nicety | `submit_inventory_count` (`is_org_member`); audit run 17 → 0 accepted |
| E8 | FCC production (7B.4 acceptance record): 9 active items, 17 units recorded in total. **Most physical stock is not in the system at all.** Onboarding will rely on opening counts, not only on put-away from Unassigned | memory of 7B.4 acceptance |

---

## Vocabulary

| Term | Meaning |
|---|---|
| **Admin** | DB role `owner` or `admin`, checked with the existing `is_org_admin()`. Owner-only remains only for purchasing and financial-document actions that are already owner-only (posting, removal); 7G does not change them |
| **Staff** | DB role `staff` |
| **Member** | Active membership (`is_org_member()`). Removed members fail every check |
| **Location** | A row of `inventory_locations`. Types are descriptive |
| **Unassigned** | The existing protected virtual location per org. Never physical, never labeled, never counted |
| **Stock unit** | `inventory_items.unit`; every quantity of that item is in it |
| **Submitted count** | The immutable count session plus lines (observed, system-at-submit, delta) |
| **Pending discrepancy** | A held line: recorded, no stock change yet |
| **Applied adjustment** | The `physical_count` ledger row that changed stock (auto or on approval) |
| **Approved correction** | A pending discrepancy an Admin approved, whose applied adjustment carries the approver |

---

## 1. Role and permission matrix

Every rule is enforced in the DB function, and the server function repeats it. Hiding a button is never the protection.

| Action | Staff | Admin | Safeguard |
|---|---|---|---|
| Create location | ✔ | ✔ | Same-org parent; sibling-unique name; tree lock; idempotency key; event; 50 per user per hour |
| Rename location | ✔ | ✔ | Id unchanged; event (old → new) |
| Nest / move location | ✔ | ✔ | Cycle and depth guard under the org tree lock; event |
| Archive location (empty, no active children) | ✔ | ✔ | Labels suspended; event |
| Archive with stock resolution | ✔ (storage destination) | ✔ (may choose Unassigned) | Atomic transfers `archive_resolution`, then archive |
| Restore location | ✔ | ✔ | Parent must be active |
| Issue / print QR label | ✔ | ✔ | Active storage only; ≤ 10 active labels, enforced `FOR UPDATE` (E6) |
| Revoke / replace labels | ✘ | ✔ | Disables printed labels |
| Assign product (zero stock) | ✔ | ✔ | Creates **no** stock (invariant test); event |
| Unassign product | ✔ (balance 0, no enabled rule) | ✔ (may disable rule) | Event |
| Put-away (Unassigned → storage) | ✔ | ✔ | Existing move primitive; `source='put_away'` |
| Record consumption | ✔ | ✔ | §6 |
| Reverse consumption / transfer | ✔ own, ≤ 15 min | ✔ any | §8 invariants |
| Return unused | ✔ | ✔ | Capped at the 24 h consumption at that location |
| Record waste / damage / expired | ✔ (held above thresholds) | ✔ (flagged above thresholds) | §10 |
| Transfer between storage locations | ✔ | ✔ | §11 |
| Transfer storage → Unassigned | ✘ | ✔ | Hides stock from counts |
| Physical count | ✔ (held by §10 rules) | ✔ (**held by the same §10 rules**; Admins never bypass review) | §9–10 |
| Discrepancy note | ✔ | ✔ | ≤ 500 chars; UI requires it when the preview predicts a hold; the server never refuses a count for a missing note |
| Approve / reject held lines and held adjustments | ✘ | ✔ | A different Admin approves. The submitter may approve their own held line only as a **flagged single-Admin exception** (no other active owner/admin exists; reason required; audited) (§10) |
| Opening balance (direct ledger adjustment) | ✘ (use an opening count → held) | ✔ | Reason `Opening balance`, note required, idempotent |
| Manual correction (±) | ✘ | ✔ | Idempotent (fixes the audited double-apply) |
| Minimum / target rules | ✔ | ✔ | Rule events |
| Review policy / cadence settings | ✘ | ✔ | — |
| Change item stock unit | ✘ | ✔ (total 0 only) | DB guard |
| Location activity (no prices) | ✔ | ✔ | Staff-safe RPC |
| Org activity with prices | ✘ | ✔ | Existing 7B reads |
| Remove posted financial document | ✘ | Owner (unchanged) | §14A |

**Is this sufficient for Staff day-to-day cabinet setup?** Yes. Staff can:
- create and nest locations;
- assign products at zero and set Min/Target;
- print labels;
- put away from Unassigned;
- run an **opening count** on newly assigned items (held for one Admin bulk approval).

The only Admin dependency is approving opening quantities. That is intentional: it is stock entering with no receipt.

**Staff data visibility:** location tree; assigned/stocked items with name, SKU, manufacturer, unit, quantity and Low/Under-review badges; location activity. No prices, vendors, costs or budgets.

---

## 2. Location hierarchy

| Topic | Decision |
|---|---|
| Columns added to `inventory_locations` | `parent_id uuid NULL` (composite FK `(parent_id, organization_id)`), `location_type text NOT NULL DEFAULT 'other'` (CHECK list in D-10), `created_by uuid NULL`, `archived_at`/`archived_by NULL` |
| Standalone vs nested | A NULL parent is top level. Any type may nest in any type. Unassigned has no parent and no children (trigger) |
| Stable identity | `id` never changes. Labels, balances, counts, transfers, rules and receipts reference `id` |
| Names | Unique among siblings, ignoring case and space. Replaces today's org-wide `inventory_locations_org_name_uq` (D-11). Pickers and lists show the full path |
| Cycles | A trigger walks ancestors and refuses self or descendant. Every create and parent change takes `pg_advisory_xact_lock(hashtextextended('inventory_location_tree:'\|\|org,0))`, so concurrent opposite moves serialize |
| Depth | ≤ 6 levels. Enforced on create and move, including the moved subtree's height |
| Moves | `set_inventory_location_parent`. No quantity changes; children follow |
| Stock at non-leaf | Allowed. Rollups are display-only |
| Archive | Requires no active children. Stock must be resolved (§3) |
| Historical references | Receipts already snapshot names. New count sessions snapshot the location path. Activity shows the current path plus rename history from location events |
| Audit | New append-only `inventory_location_events` (created, renamed, moved, type_changed, archived, restored, product_assigned, product_unassigned, label_issued, labels_revoked, rule_set, rule_disabled), with a guard trigger |

---

## 3. Cabinet creation (four separate acts that never blur)

| Act | What changes | What never changes |
|---|---|---|
| **Create location** | location row and event | any balance, ledger or total |
| **Assign product** | assignment row and event | any balance, ledger or total |
| **Move existing stock** (put-away or transfer) | two balances, one `inventory_transfers` row | org total |
| **Record opening stock** | balance, org total, ledger row (`Opening balance` by Admin, or an approved opening count) | — |

Workflow (Staff or Admin):

| Step | Action | Write path |
|---|---|---|
| 1. Create | Add location → type → name → optional parent | `create_inventory_location` overload (type, parent, request key) |
| 2. Name | ≤ 120 chars, sibling-unique | same |
| 3. Parent | Optional tree picker | same |
| 4. Assign products | Add product → search → multi-select → Assign | `assign_inventory_location_items` |
| 5. Min/target | Per row | `set_inventory_replenishment_rule` (widened; auto-assigns) |
| 6. QR | QR label → Print | `issue_inventory_location_label` (widened, capped, canonical origin) |
| 7. Open | Tree, search or scan | Cabinet Home |
| 8. Rename / reorganize | ⋯ → Rename / Move to / Type | `update_inventory_location`, `set_inventory_location_parent` |
| 9. Archive | ⋯ → Archive. With stock, a resolution sheet picks the destination | `archive_inventory_location(org, loc, destination, request_key)` (atomic) |

**Invariant tests:** after create, assign, unassign, rule set and label issue, the fingerprints of `inventory_location_balances`, `inventory_items.quantity` and `inventory_adjustments` are byte-identical.

---

## 4. Product assignment

- **Registry:** a new `inventory_location_items` (org, location, item, active, assigned/unassigned by and at; unique per location×item; storage only).
- **Why not zero balance rows:** deleting a balance row resets its version, which opens an ABA hole in count staleness.
- **"Expected at location" rule** (replaces `inventory_countable_balances`): an item appears when (assignment active **and** item active) **or** balance > 0.
- **Backfill:** one active assignment per existing storage balance row where the item is active or quantity > 0. This reproduces the 7A.2 countable set exactly; the release check proves equality per location.
- **Auto-assignment:** a 7D rule implies an assignment. Stock arriving by transfer or receipt auto-assigns with event reason `stock_arrived`.
- **Unassign:** refused while balance > 0 or while an enabled rule exists (Staff). Admin may disable the rule in the same action.
- **Callers to re-derive in 7G.1:**
  - 7A.2 `get_inventory_count_location` and `submit_inventory_count`;
  - 7B.1 workspace counts;
  - 7B.4 never-counted;
  - 7B.5 freshness;
  - 7D rows.

  Every one must be proven equal on backfilled data.

---

## 5. QR identity and scanning

| Topic | Decision |
|---|---|
| Identity | Location `id`. A label is a 256-bit random access token (SHA-256 hash stored, unique index). Several labels per location, cap 10 |
| Encoding | `https://app.sport-spend.com/count/<token>` only: no quantities, products, org or user. The `/count/<token>` path is **permanent**, because existing printed labels use it |
| Canonical origin | New labels use a configured `PUBLIC_APP_ORIGIN`, never `window.location.origin` |
| Landing | Resolve (member-only; unchanged) → switch org if needed → **redirect to Cabinet Home** `/inventory/l/$locationId`. Count moves to `/inventory/l/$locationId/count` |
| Auth return | Unchanged (`/auth?redirect=…` plus 15-minute sessionStorage resume) |
| Revoked | "This label has been replaced"; members get a link to the location list |
| Archived location | "This location is archived"; members can Restore |
| Unknown / other org / removed member | The same bare "not available" (verified) |
| Rename / move | Token unaffected; printed text may go stale (D-13) |
| Replacement | Admin atomic Replace (existing `replace_inventory_location_labels`) |
| Staff printing | Issue another label (event-logged, capped). Single label and sheet print |
| Tenant isolation | Every read rechecks membership of the location's org |

### Archive vs revoke

| | **Archive a location** | **Revoke its labels** |
|---|---|---|
| Purpose | The place is retired | A physical sticker is lost, damaged or compromised |
| Location | Inactive, no stock, history kept, restorable | Stays active |
| Labels | Suspended; they work again on restore | Permanently dead; a new label is needed |
| Who | Staff, Admin | Admin |

### Lifecycle verification

| Requirement | How it holds |
|---|---|
| Existing labels valid after migration | The migration does not touch `inventory_location_labels`. Postcheck: every active token hash resolves to the same location id |
| Rename keeps QR | The label references the id |
| Move in hierarchy keeps QR | Same |
| Archived location accepts no consumption | New RPCs require `active` (E5); archive also requires zero stock |
| Stock requires explicit resolution | Plain archive refused; resolution archive is atomic |
| Restore preserves history | Nothing is deleted; history and labels remain |
| Sibling-unique names | Unique index, archived rows included |
| No cycles or duplicate labels under concurrency | Org tree advisory lock plus trigger; unique `token_hash`; the label cap is checked under `FOR UPDATE` |

---

## 6. Consumption semantics

`record_inventory_consumption(org, item, location, quantity, request_key, note)` runs in one transaction:
1. checks membership, that the location is **active storage**, and that the item is active;
2. validates the quantity (> 0, ≤ 6 dp, whole unless `allow_fractional`);
3. checks the idempotency key: same key and same payload replay; same key and a different payload is refused;
4. locks item → location → balance;
5. refuses when the quantity exceeds on-hand;
6. writes the ledger row (`Used` / `consumption`) through the primitive, with the **new location snapshot columns** (§7);
7. returns location quantity, unit, low-stock state and `replayed`.

Replenishment state updates automatically, because 7D computes live from balances.

| Topic | Decision |
|---|---|
| Unit | Stock unit only, shown on every control |
| Rapid repeat | A new key per confirmed submission; the key persists across retries of the same submission; "Use again" |
| Concurrency | Serialized on the item row |
| Negative | Never |
| Short stock | Offer "Record N used (all on hand) and report a discrepancy". This writes consumption of on-hand, a location discrepancy note, and a "Count needed" flag |
| Large use | `qty ≥ max(10, 50% of on-hand)`, or emptying a location from ≥ 5: **note required**, flagged for Admin review afterwards, **not held** (D-4) |
| Offline | Not in 7G (D-8) |
| Not a count | Never writes count rows or checkpoints |
| Return unused | `Returned unused`, +qty, capped at this location's consumption in the last 24 h |

---

## 7. Movement ledger

**There is no parallel ledger.** `inventory_adjustments` holds total-changing events and `inventory_transfers` holds location-changing events, as today. One staff-safe read unions them.

| Logical type | Table | reason / source | Status |
|---|---|---|---|
| Receipt (legacy invoice) | adjustments | `Invoice received` / `invoice` | exists |
| Receipt (8B) | adjustments | `Received` / `purchase_receipt` | future |
| Transfer | transfers | source `manual`, `replenishment`, **`put_away`**, **`archive_resolution`** | exists + 2 new values |
| Consumption | adjustments | **`Used` / `consumption`** | new |
| Return unused | adjustments | **`Returned unused` / `consumption`** | new |
| Waste | adjustments | `Damaged`, `Expired` / `manual` | exists; Staff access new |
| Opening balance | adjustments | **`Opening balance` / `manual`** | new reason |
| Count adjustment | adjustments | `Physical count` / `physical_count` | exists; review linkage new |
| Correction | adjustments | `Correction`, `Manual adjustment` / `manual` | exists; idempotency key required |
| Invoice reversal | adjustments | **`Invoice removed` / `invoice`**, with `reverses_adjustment_id` | new (§14A) |
| Reversal | adjustments / transfers | **`Reversal`**, original source, plus `reverses_adjustment_id` / `reverses_transfer_id` | new |

### Schema additions

- **`inventory_adjustments`:**
  - `reverses_adjustment_id` (self-FK, unique when not null);
  - `note`;
  - **`location_previous_quantity`, `location_new_quantity`** (nullable for pre-7G rows; required for new rows): the location-level snapshot, never rewritten (E3);
  - **`approved_by`, `approved_at`**;
  - extended CHECKs.
- **`inventory_transfers`:** `reverses_transfer_id`, `note`, extended source CHECK.

### Immutability

- Today there is no trigger (E4). Add a guard trigger:
  - **no UPDATE and no DELETE** on either ledger;
  - the only exceptions are cascades from organization or item deletion.
- This guard is **only possible after §14A replaces the deletion rewrite**, so it ships with 7G.R.

---

## 8. Undo and reversals

`reverse_inventory_adjustment(org, adjustment_id, request_key, note)` and `reverse_inventory_transfer(org, transfer_id, request_key, note)`.

### Invariants (each is a test)

1. **Existing original.** The id must exist in the caller's org and be of a reversible type: `Used`, `Returned unused`, `Damaged`, `Expired`, `Opening balance` (Admin), `Correction`/`Manual adjustment` (Admin), and transfers. Never `Physical count`, `Invoice received`, `Invoice removed` or `Reversal`.
2. **Authorized.**
   - Staff: original `created_by = caller`, `now() - created_at ≤ 15 min` (D-5), and the original type is Staff-recordable.
   - Admin: any eligible row.
   - Removed members: none.
3. **Idempotent.** The request key replays. Unique `reverses_*_id` gives at most one reversal per original, so concurrent attempts produce exactly one.
4. **Not already reversed.** Enforced by the unique index plus an explicit check with a clear message.
5. **Both preserved.** The original is never updated; the reversal is a new row linked by id.
6. **Never negative.** The reversal goes through the primitive, so a balance below 0 is refused.
7. **Count baselines respected.** Refused if any **applied** count line for the same item at an affected location was submitted after the original. The count already absorbed reality, so reversing would double-correct. Also refused while a **pending** count line for that item and location exists that was submitted after the original.
8. **Subsequent movements, for transfers.** Lock item, then both locations, then both balances (the existing order). The destination must still hold ≥ qty, and the source must be active (an archived source cannot receive). Both checks run on current balances.
9. **Provenance and timing.** The reversal records its own actor, time, note and request key; the original keeps its own. Activity shows "Used 3 by A at 10:41 · reversed by B at 10:50".

### Does a later routine movement alone block undo?

**No. Validity is judged on resulting balances, not on "nothing happened since".** Stock is fungible within an item×location, so:
- **Reversing a consumption** (stock goes back up) is safe after later consumption, waste or transfers. Only rule 7 (a later count) blocks it.
- **Reversing a transfer A→B** needs B to still hold the quantity (rule 8). If later use at B left too little, it is refused with "Only N left at B".
- **Reversing an opening balance or return** (stock goes down) needs enough on-hand.

Reversing a reversal is not allowed: re-enter the original instead.

---

## 9. Physical counts and discrepancy review

- **Shape:** the count stays a full snapshot of one storage location over the "expected at location" set, with the existing version and staleness checks.
- **Four separately preserved records:**

  | Record | Table |
  |---|---|
  | Observation | `inventory_count_lines`, immutable, unchanged |
  | Evaluation | `inventory_count_line_evaluations`: one per line, append-only. Holds the outcome (`auto_applied` \| `held`), `rule_version`, `rule_codes[]`, the rule inputs including cumulative context, and the counter's note |
  | Decision | `inventory_count_line_decisions`: at most one per held line, append-only. Holds `approved` \| `rejected` \| `superseded`, decided by and at, reason, exception flag |
  | Applied adjustment | The `physical_count` row in `inventory_adjustments`, linked by `inventory_count_line_id` (existing one-row-per-line index) |

  The effective state is derived: `auto_applied`, `pending` (held with no decision), `approved`, `rejected` or `superseded`. Full schema in the 7G.4 spec.

### On submit (one transaction)

| Line outcome | Effect |
|---|---|
| Within thresholds (zero-delta included) | Applied as today: `physical_count` row, version bump. State `auto_applied` |
| Over thresholds (§10), any counter including Admins | Line recorded; **no balance change and no ledger row**, but the balance `version` is bumped (a zero delta through the primitive) so open count pages go stale. State `pending`; the item at that location shows "Under review" |

Other effects of submission:
- The session counts for freshness (7B.5).
- Pending lines create no invoice-removal checkpoint until applied.

### Approval

- Applies **the discrepancy as a delta** (`counted − system_at_submit`) against today's balance, refused if the result would be < 0 ("Recount needed").
- Records the applied adjustment with `approved_by`/`approved_at`.
- Reason: delta, not absolute, so use and moves recorded between submission and review are not erased.

### Other outcomes

- **Rejection:** no stock change; the item is flagged "Recount requested".
- **Superseded:** a later count of the same item and location, whatever its result, marks older pending lines `superseded`.

### Review queue

- Lives at `/inventory?tab=review` (Admin).
- Groups by location and shows system, counted, delta, %, rule codes, counter, note, and the last 5 movements.
- Actions:
  - Approve or Reject;
  - Approve all in a session, which skips the approver's own lines;
  - "Approve as single-Admin exception" (own lines only, when eligible, reason required).

---

## 10. Approval thresholds (FINAL: approved explicit rules, `count-review-v1`; amended by 7G.1 as `count-review-v2`, DV-9/DV-10)

**Approach:** hybrid. Fixed explicit rules plus a cumulative guard. **Not organization-configurable in V1.** Every evaluation stores `rule_version` and `rule_codes`, so a later policy change never reinterprets history.

**Applies to every counter.** Staff, admin and owner counts are held by the same rules (D-3). Rule **O** is worded for Staff counts in the user's decision; because D-3 forbids Admin bypass, it applies to every counter. This is the stricter reading and is consistent with both decisions.

Let `s` be the system quantity at the location at submission, `c` the counted quantity and `d = c − s`. Lines with `d = 0` always auto-apply.

| Code | Rule (any one holds the line) |
|---|---|
| **L1** loss | `d < 0` and `−d ≥ 3` |
| **L2** relative loss | `d < 0` and `−d ≥ 2` and `−d ≥ 0.25 × s` |
| **Z** zeroing | `c = 0` and `s ≥ 2` |
| **G** gain | `d > 0` and `d ≥ 3` |
| **O** stock from zero | `s = 0` and `c > 0` (any amount): an opening count, never auto-applied |
| **CL** cumulative loss | `d < 0` and `−d + PriorLoss ≥ 3` |
| **CG** cumulative gain | `d > 0` and `d + PriorGain ≥ 3` |
| **U** stock still in Unassigned *(`count-review-v2` only; 7G.1, DV-9)* | `d > 0` and the item's Unassigned balance `> 0` at submission (read under the item lock) |

The cumulative terms are defined precisely in the 7G.4 spec §4:
- They cover only auto-applied evaluated lines for the same item at the same location.
- The window is the trailing 30 days.
- The count restarts only at an **approved reconciliation, in its own direction** (R3.1 below). A rejection or a supersession never restarts it.
- Losses and gains are summed separately and gross, so interleaving a gain cannot hide a loss.

#### Cumulative reset (R3.1, approved 2026-12-09)

The independent review of PR #32 found that R3's "restart after the latest approval **or rejection**" let one Admin drift stock alone: two small losses auto-apply, the third is held, the Admin rejects their own held line (allowed, §10 "Approval authority"), and the rejection restarted the guard. Repeating the cycle moved 19 → 12 in four rounds with no second person. That contradicts D-3 ("Admins never bypass"). The user approved this refinement of D-2/D-3:

- **A rejection never restarts the cumulative guard**, whoever rejects: the counter, another Admin, or the only Admin. A rejected line changed no stock and never counts toward a sum, and the auto-applied lines before it keep counting until they leave the 30-day window.
- **A supersession never restarts it** (unchanged).
- **An approval restarts only its own direction.** An approved loss closes the auto-applied losses submitted before it; an approved gain closes the earlier gains. An approved gain never clears accumulated losses, and an approved loss never clears accumulated gains, because the approver reviewed one direction only. The flagged single-Admin exceptional approval is an approval and behaves the same way.
- Thresholds, the 30-day window, gross directional sums and "auto-applied lines only" are unchanged.
- Rejection keeps its full evidence: the observation, the evaluation, the decision, the reviewer, the time and the reason. Earlier auto-applied adjustments and the review history are untouched.

**Residual (accepted, unchanged by R3.1):** below review, up to just under 3 units of loss (and separately of gain) per item and location can auto-apply in any 30 days, in pieces of any size.

### Required examples

| s → c | d | Rules fired | Result |
|---|---|---|---|
| 20 → 19 | −1 | — (CL: 1 < 3) | **Auto-apply** |
| 20 → 16 | −4 | L1, CL | **Held** |
| 20 → 14 | −6 | L1, L2, CL | **Held** |
| 4 → 1 | −3 | L1, L2, CL | **Held** |
| 3 → 0 | −3 | L1, L2, Z, CL | **Held** |
| 17 → 0 | −17 | L1, L2, Z, CL | **Held** |
| 0 → 5 | +5 | G, O, CG | **Held** |
| 10 → 20 | +10 | G, CG | **Held** |

### Further reference cases

| s → c | Result |
|---|---|
| 20 → 18 | auto |
| 6 → 4 | held (L2) |
| 8 → 6 | held (L2: 2 ≥ 2.0) |
| 9 → 7 | auto (2 < 2.25) |
| 2 → 1 | auto |
| 2 → 0 | held (L2, Z) |
| 1 → 0 | auto |
| 0 → 1 | held (O) |
| 5 → 7 | auto |
| 200 → 197 | held (L1) |

### Bypass check

Same item and location within 30 days, no review in between:

| Count | Result | Running loss |
|---|---|---|
| 20 → 19 | auto | 1 |
| 19 → 18 | auto | 2 |
| 18 → 17 | **held (CL)** | 3 |

- Interleaving gains (−1, +1, −1, +1, −1) holds the third loss.
- Recounting while a line is pending is evaluated against the unchanged system quantity, and the older pending line becomes `superseded`. A recount can be held again but can never sneak through.

### Applying a held line

> **7G.1 amendment (G1-D9, LOCKED 2026-12-11):** a held gain is not approved while the item has Unassigned stock unless it is approved as additional stock (different-Admin rule unchanged, reason ≥ 10 characters, Unassigned quantity recorded), and never once stock moved after the count: any change of the item at the counted location, or any of it leaving Unassigned by any path (strengthened 2026-12-27, DV-13). See the deviation record, entries DV-9 and DV-13. The default resolution is put away → recount → reconcile; additional-stock approval is the exception.

- Approval applies the **observed discrepancy as a delta** (`counted − system_at_submit`) to the current balance, atomically.
- It is refused if the result would be below zero ("Recount needed").
- The full concurrency design is in the 7G.4 spec §6–7.

### Approval authority (D-3, FINAL)

- **Approver:** an active owner/admin **other than the submitter**.
- **Single-Admin exception:** the submitter may approve their own held line only when all of these are true:
  1. they are an active owner/admin;
  2. **no other active owner/admin membership exists in the organization** at decision time;
  3. they pass `exceptional = true` and a reason of 10–500 characters.

  The decision is stored with `exceptional_self_approval = true` and listed in the queue's "Exceptional approvals" history.
- **Rejection:** any active owner/admin, including the submitter. It changes no stock and never restarts the cumulative guard (R3.1).
- **Admins never bypass:** an Admin's own count goes through the same rules and queue.

### Residual paths, accepted and visible, not contradictions

| Path | How it is handled |
|---|---|
| Admin direct opening balance or manual correction | Explicit, Admin-only, reason required, idempotent, listed in Admin activity (approved decision 7) |
| Large Staff consumption (7G.2) | Note required and flagged (D-4, deferred to 7G.2) |
| Staff waste (7G.2) | Evaluated with L1/L2/Z and held. The waste rule version is defined in 7G.2 |

---

## 11. Transfers

**General transfer.** `transfer_inventory_stock(org, item, from, to, qty, request_key, source, note)` is the existing `move_inventory_stock` body (already atomic, idempotent and lock-ordered; verified) with:
- role widening (§1);
- destination rules: an active storage location for Staff, Unassigned for Admin only;
- auto-assignment of the destination;
- new sources.

**Minimal transfer capability in 7G.1:**
- **Put-away:** Unassigned → active storage, Staff and Admin, `source='put_away'`.
- **Admin general move:** the existing owner move, widened to Admin.
- **Archive-resolution transfers.**
- Staff storage↔storage moves come in 7G.3.

**Stock only in Unassigned** has two cases:
- Physically on shelves and legitimately invoiced → **put-away** (not an opening balance).
- Physically present but never invoiced (most FCC stock, E8) → **opening count**: assign at zero, count, the line is held under G, and an Admin bulk-approves it. An Admin may alternatively enter an Admin opening balance.

---

## 12. Canonical units

- **Stock unit:** `inventory_items.unit`, explicit per item. Add `unit_confirmed_at/by`; Admin confirms the unit, and the UI badges unconfirmed items.
- **No implicit conversion.** Case, box, pack, roll and each are distinct.
- **Unit change:** only while the org total is 0. Otherwise use the 7G.5 Admin "restate unit" action (factor; paired, audited adjustments).
- **Conversions:** only at boundaries (receiving / 8B), via `inventory_item_unit_conversions(item, from_unit, factor, confirmed_by/at)`. Never inferred from the vendor or catalog package; the catalog may *suggest* a factor.
- **Interim (7G.1–7G.4):** invoice posting adds quantities as-is into Unassigned. Put-away warns when the last receipt's unit differs from the stock unit ("Received as BX; stock counted in rolls"); the user enters the stock-unit quantity. Residue in Unassigned is resolved by Admin correction.
- **Fractions:** `allow_fractional` per item, default false.

---

## 13. Replenishment

- **7D unchanged in meaning.**
  - Rules become editable by Staff and Admin, audited via location events.
  - Status is computed live, so consumption updates it with no new write.
- **Internal** (central → cabinet): Cabinet Home "Low" badge; a **Restock** action prefilled from the 7D donor JSON (no prices).
  - The badge is in 7G.2. Restock is a Staff transfer, so it is in 7G.3.
  - Until then, Admin uses the existing Replenishment tab and Move.
- **External** (org-wide shortage): "Needs purchasing · short N" for Staff and Admin. No price, no automatic request (D-9).
- **Informational until 7G.5?** Yes. Replenishment needs no new behavior to be correct. 7G.5 adds only unit-aware hints, plus notifications if approved (D-12).

---

## 14. Receiving integration

| Stage | Behavior |
|---|---|
| 7G.1–7G.4 | Stock enters via owner invoice posting → Unassigned. 7C receipts stay metadata. Put-away places stock. No PO dependency |
| 7G.5 | Put-away shows destination hints from `supply_request_receipts` and request lines' `inventory_item_id` (last 30 days). Hints never move stock |
| 8A/8B | The line-level receipt is the stock event at its destination (`purchase_receipt`, converted by the confirmed factor). The invoice for a receipted line reconciles cost only and adds **no** stock. Partial receipts add only what was received |
| Invariant | Each unit of stock enters exactly once: legacy invoice receipt, purchase receipt, approved opening count, or Admin opening balance |

### 14A. Posted-invoice removal and inventory history (decision)

**Current behavior** (E1–E2) is compatible with 7A–7F's owner-only, low-volume ledger. It is **not compatible** with the approved 7G model:

| Concern | Current removal behavior | Problem under 7G |
|---|---|---|
| Staff consumption | Rewrites `previous/new` (org totals) on surviving rows, including future consumption rows | A Staff "Used 3 (20 → 17)" can later read "10 → 7". The record of what the system showed at the time is falsified |
| Transfers / put-away | Receipt reversal is taken **only from Unassigned** | After routine put-away, removing a wrong invoice forces the owner to fake a move back to Unassigned, which records a physical move that never happened |
| Count adjustments | Refused after any later `physical_count` (any location) | Safe, but becomes the common case once counts are routine; there is then no sanctioned way to remove a document whose stock a count already corrected |
| Auditability | Receipt adjustment rows are **deleted**; the Unassigned debit writes **no** ledger row; the removal snapshot stores only a count of removed rows | The inventory ledger can no longer explain how stock arrived and left |
| Posted financial evidence | `financial_document_removals` keeps the header, lines, reason, PDF | Good. Keep it |
| Receiving (8B) | Stock follows the invoice | Under 8B stock follows the receipt, so invoice removal must not touch stock at all |
| Immutability guard (§7) | Requires UPDATE and DELETE on adjustments | Cannot coexist with the guard |

**Target principle (adopted):** posted inventory movements are never deleted or rewritten. Removing a posted document records **explicit reversing movements**, or an explicit "inventory already corrected" decision, linked to the originals and to the removal record.

#### Proposed design, package **7G.R: ledger-preserving document removal**

1. Receipt adjustment rows are **retained**. Their invoice FKs must survive the invoice row's deletion. Two options (D-16):
   - (a) keep the `invoices` row with `removed_at`, excluded from spend by `financial_spend_rows`;
   - (b) delete the invoice row but re-point retained receipt rows to `financial_document_removals.id`.

   Recommendation: **(b)**. 7E already treats the removal record as durable evidence, and (b) leaves 7E spend functions untouched.
2. The owner chooses, per affected item:
   - **"Reverse stock"**: pick one or more locations (default Unassigned; any location with stock) and quantities summing to the receipt. Writes `Invoice removed` adjustments with `reverses_adjustment_id`, each never negative.
   - **"Inventory already corrected"**: no stock change. Recorded with the reason in the removal record. Required when a later count covered the item.
3. Running-total rewrite (`previous/new` UPDATE loop) is **removed**. The new location snapshot columns are written once and never changed.
4. The removal snapshot stores the **ids** of retained receipt rows and reversal rows, not just counts.
5. Drafts (never posted) keep today's deletion; they have no inventory rows.
6. The ledger immutability trigger (§7) ships in the same package.

#### Timing: options A, B and C

| Option | Consequence |
|---|---|
| A: before 7G.1 | Delays all setup. Brings no safety gain: 7G.1 adds no row types that depend on the rewrite (assignment, labels and locations are not ledger rows). Put-away and Admin opening balances behave exactly like today's owner moves and adjustments |
| **B: before 7G.2 consumption** | **Recommended**, matching the user's preference. Consumption is the first high-volume Staff ledger type, and the first whose displayed history the rewrite would falsify. Condition: 7G.1 must not add any code that reads or relies on rewritten `previous/new`; the new UIs read the location snapshot columns only once they exist. **Interim risk in 7G.1/7G.4:** more put-away makes removals refuse more often ("move back to Unassigned"). Mitigation: Admin guidance, "don't fake moves; wait for 7G.R or use Inventory already corrected"; removals are rare |
| C: defer to 7G.5/8B | Consumption history would be rewritable; the immutability guard could not ship; fake moves would accumulate in the audit. **Rejected** |

---

## 15. Existing-data migration

The data migration runs in **7G.1**, plus small additive migrations in 7G.4, 7G.R and 7G.2.

1. **Preflight:** required 7A–7F objects; new objects absent; no negative balances.
2. **Snapshot:** a transaction-local `set_config` capturing:
   - item quantities and units;
   - balances (quantity, version);
   - adjustments;
   - transfers;
   - label token hashes → location;
   - count sessions and lines;
   - rules;
   - receipts;
   - invoice provenance columns;
   - `financial_document_removals`.
3. **Locations:** add columns (parent NULL, type `other`, archived_at = updated_at for archived rows, marked approximate). Swap the unique index org-wide → sibling-wide. Add triggers.
4. **Assignments:** backfill per §4.
5. **Empty new tables:** events. (Review tables come in 7G.4; ledger columns in 7G.R.)
6. **Postcheck (same transaction):**
   - every snapshot is identical;
   - `quantity = SUM(balances)`;
   - the expected set equals the 7A.2 countable set per location;
   - every active label resolves to the same id;
   - one Unassigned per org.
7. **Release discipline:** precheck / migration / postcheck SQL Editor scripts, induced-failure rollback, refused reapplication, old-app compatibility (old signatures retained for one release).
8. **7G.R:** adds nullable ledger columns. It does **not** backfill location snapshots for historical rows; they stay NULL and are displayed as "—". Retained receipt rows are untouched. A removal performed after 7G.R uses the new path.

**No quantity changes in any of these migrations.**

---

## 16. Security model and test plan

- **Layers:**
  - narrow table RLS (unchanged);
  - SECURITY DEFINER RPCs checking `is_org_member` / `is_org_admin` first;
  - server-function rechecks (`assertInventoryMember` / `assertInventoryAdmin`, replacing `assertInventoryOwner` on 7G paths);
  - same-org composite FKs;
  - guard triggers (balances, Unassigned, tree, events, count history, review rows, ledger after 7G.R).
- **Test harnesses:** SQL behavior suites, PostgREST JWT integration (owner, admin, staff, other-org owner and staff, removed member, non-member, anon), mutation checks and two-session race scripts.

| Area | Must prove |
|---|---|
| Staff location creation | Staff and Admin succeed; cross-org parent impossible; rate limit; events; **zero ledger or balance change** |
| Admin location management | Revoke/replace labels, unplace, opening balance, manual correction; Staff refused for each |
| Cross-org | Every new RPC with foreign ids → refused / `unavailable` |
| Removed member | Every member RPC refused; label `unavailable` |
| Anonymous | EXECUTE revoked from PUBLIC/anon on every new function (grant audit query) |
| Duplicate QR token | Unique hash; forced collision refused; label cap holds under 20 concurrent issues |
| Duplicate movement | Key replay for consumption, return, waste, transfer, put-away, reversal, correction, opening balance and count; payload mismatch refused; concurrent identical retries → one row |
| Concurrent consumption | 15 + 15 from 20 → one refused; 100 × 1 from 50 → exactly 50; no deadlock with transfers or counts |
| Negative stock | Every write path refused below zero |
| Cycles | Self, two-node, deep chain, **concurrent opposite moves**, depth 7, Unassigned as parent or child |
| Archive with stock | Plain refused; resolution atomic; mid-way failure rolls back; race with incoming transfer; active children refused; consumption at archived refused |
| Undo/reversal | All nine invariants of §8, including transfer reversal after destination use, and refusal after a later count or while a later count is pending |
| Count approval authority | Staff cannot approve; an Admin cannot approve own lines except through the single-Admin exception (only when no other active owner/admin exists, reason required, flagged); Admin counts held like Staff; delta application; negative refusal; supersede; every §10 example and boundary (losses 2/3, 24.9/25%, Z at s = 1/2, O at c > 0, gains 2/3, cumulative window edges, the directional approval reset and no reset on rejection (R3.1)) |
| Invoice removal (7G.R) | Receipt rows retained; reversal rows linked; no UPDATE of any ledger row; "already corrected" path; refusal on negative; snapshot ids; 7E spend unchanged |
| No price leakage | Staff RPC payload key allowlist |
| Migration | Snapshot equality, countable-set equality, label resolution equality, old-app compatibility |

---

## 17. Mobile UX specification (375 px first)

- **Staff nav:** Home · Request · **Inventory** · My Requests · Profile.
- **Inventory:**
  - Scan button;
  - search over names and paths;
  - collapsible tree with Low and Under-review badges;
  - Add location;
  - **Put away** (when Unassigned holds stock).
- **Cabinet Home** (`/inventory/l/$locationId`):
  - path breadcrumb and last-counted line;
  - actions **Use · Count · Move · Restock · ⋯**;
  - item rows: name, unit, big quantity, badges;
  - search at 8+ items;
  - child locations first;
  - Recent activity (10).

| Flow | Path | Taps | Phase |
|---|---|---|---|
| Create cabinet | Inventory → Add location → Cabinet → name → Create | 4 | 7G.1 |
| Assign item | Cabinet → Add product → search → select → Assign | 4–5 | 7G.1 |
| Print QR | Cabinet → ⋯ → QR label → Print | 3–4 | 7G.1 |
| Put away | Inventory → Put away → item → destination → qty → Confirm | 5 | 7G.1 |
| Count | Scan → Cabinet → Count → adjust → Review (shows "N lines will need Admin review", note) → Submit | 5 | 7G.4 (review), 7G.1 (route) |
| Use supplies | Scan → Cabinet → item → qty → Use | 4–5 | 7G.2 |
| Undo | Toast Undo, or Activity → row → Undo | 1 / 2–3 | 7G.2 |
| Transfer | Cabinet → item → Move → destination (recent / search / scan) → qty → Confirm | 5–6 | 7G.3 |
| Restock | Cabinet → Restock → Confirm | 3 | 7G.3 |

**Rules:**
- ≥ 44 px targets; no tables on phones; no prices.
- Every write button states quantity, unit, item and location in words.
- Errors keep the sheet and its values.
- Camera failure falls back to the location list.

---

## 18. Roadmap (REVISED ORDER)

**Recommended order:** **7G.4 → 7G.1 → 7G.R → 7G.2 → 7G.3 → 7G.5.**

### Dependency evaluation

| Question | Answer |
|---|---|
| Staff put-away in 7G.1 before general Staff transfers? | **Yes, safe.** Same primitive as the existing move (atomic, idempotent, locked); source restricted to Unassigned and destination to active storage; total unchanged. Side effect: more refusals of posted-invoice removal until 7G.R (§14A) |
| Location setup with zero assignments? | **Yes, but only once count review exists** (E7). Otherwise assigning at zero plus a Staff count manufactures stock. **That is why 7G.4 goes first** |
| Consumption needs the invoice-history correction first? | **Yes:** 7G.R before 7G.2 (§14A option B) |
| Count review before consumption? | **Yes**, and before 7G.1. It also closes the existing production hole (Staff 17 → 0) |
| Minimal transfer in 7G.1? | Put-away (Staff/Admin), Admin general move (widened), archive-resolution |
| Replenishment informational until 7G.5? | **Yes** (§13) |

### 7G.4: Counts & Reconciliation (first; built on today's flat locations, keyed by location id so nesting needs no rework)

- **Depends on:** this ADR (FINAL).
- **Specification:** `phase7g4-count-review-implementation-spec.md`.
- **DB (migration):**
  - `inventory_count_line_evaluations` and `inventory_count_line_decisions` (append-only, guarded);
  - internal `inventory_count_review_evaluate` (fixed `count-review-v1`).
  - `inventory_pending_adjustments` is **not** created in 7G.4; it belongs to 7G.2, together with waste.
- **Modified RPCs:**
  - `submit_inventory_count`: split auto/held, version bump on held lines, supersede, notes;
  - `get_inventory_count_location`: `underReview` per item;
  - `inventory_count_summary`: held counts;
  - `list_inventory_count_history` / `get_inventory_count_session`: applied vs held;
  - the archive guard: refuses while pending lines exist.
- **New RPCs:** `preview_inventory_count`, `list_inventory_count_review_queue`, `decide_inventory_count_lines` (approve/reject, exception path).
- **UI:** the count Review step shows predicted holds and asks for notes; "Under review" badges; Admin Review tab; session detail shows the four records.
- **Permissions:**
  - submit/preview: members;
  - queue: owner/admin;
  - approve: a different owner/admin, or the flagged single-Admin exception;
  - reject: any owner/admin.
- **Tests:** §10 examples and boundaries, cumulative window, directional approval reset and no reset on rejection, approval delta and races, supersede, authority including the single-Admin exception, archive guard, old-app compatibility, mutation suite.
- **Acceptance:**
  - Staff 20 → 19 applies;
  - Staff 17 → 0 is held (stock stays 17);
  - a different Admin approves → 0, or "Recount needed" if stock moved below 17;
  - an Admin's own 17 → 0 is also held;
  - in a single-Admin org that Admin approves with a reason and the decision is flagged;
  - Staff cannot approve;
  - existing QR labels open the same count page.
- **Excludes:** hierarchy, assignment, consumption, waste, configurable thresholds, sensitive items, notifications.

### 7G.1: Staff Locations & Cabinet Setup

> **Superseded in part on 2026-12-11** by the Phase 7G.1 deviation record at the end of this ADR (DV-1 to DV-9, S1–S6). Where the list below differs, the deviation record and the 7G.1 implementation spec govern. In particular, the unit-change guard, `record_opening_balance` and the idempotent adjust overload move to 7G.1c (DV-2), and `unit_confirmed_*` and `allow_fractional` move to 7G.5 and 7G.2 (DV-3).

- **Depends on:** 7G.4.
- **DB (migration plus backfill):**
  - hierarchy columns and triggers, sibling index, tree lock;
  - `inventory_location_items` plus backfill;
  - `inventory_location_events`;
  - "expected at location" function and every re-derived caller (§4);
  - unit-change guard;
  - `unit_confirmed_*`, `allow_fractional`;
  - transfer sources `put_away`, `archive_resolution`.
- **New RPCs:** `create_inventory_location` overload, `set_inventory_location_parent`, `archive_inventory_location` (with resolution), `restore…`, `assign/unassign_inventory_location_items`, member tree and location reads, `put_away_inventory_stock` (wrapper over the move primitive), Admin `record_opening_balance` (idempotent).
- **Modified RPCs:**
  - location update and active (role widening);
  - `issue_inventory_location_label` (members, cap, `FOR UPDATE`);
  - `move_inventory_stock` (Admin);
  - `adjust_inventory_location_quantity` (Admin, idempotency-key overload);
  - 7D rule RPCs (members, auto-assign);
  - `resolve_inventory_count_label` (unchanged; the landing route changes).
- **UI:** Staff Inventory tab, tree, Add/Rename/Move/Archive sheets, Cabinet Home (list, Count, Print, Add product), Put away, `/count/$token` → Cabinet Home, sheet print, canonical origin, Admin controls for owner+admin.
- **Tests:** location, permission, cycle, archive, label, migration, no-stock-created rows of §16.
- **Acceptance:**
  - Staff on a phone creates First Team ATR › Cabinet A, assigns Leukotape P at 0, sets Min 5 / Target 20, prints a label;
  - scanning opens Cabinet Home;
  - Staff opening-counts 20, which is held; Admin approves → 20 (provenance: approved count);
  - Staff puts away invoiced stock from Unassigned;
  - snapshot fingerprints otherwise unchanged;
  - old labels work.
- **Excludes:** consumption, Staff storage↔storage moves, reversal, units restatement.

### 7G.R: Ledger-preserving document removal and ledger immutability

- **Depends on:** 7G.1.
- **DB:**
  - ledger columns (`location_previous/new_quantity`, `reverses_*`, `note`, `approved_*`);
  - extended CHECKs;
  - re-pointing FK for retained receipt rows (D-16);
  - ledger immutability trigger;
  - the primitive writes location snapshots.
- **Modified RPCs:** `delete_invoice_internal` (posted branch) and `remove_posted_financial_document` (per-item choice, location selection, snapshot ids). `delete_invoice_permanently` (drafts) is unchanged.
- **UI:** the owner removal dialog gains the per-item "Reverse stock from…" / "Inventory already corrected" step.
- **Tests:** §16 invoice rows plus a full 7E regression (spend, removals, storage policy) and 6C.1/beta invoice mutation suites.
- **Acceptance:** removing a posted invoice whose stock was put away and partly used records reversal rows at the chosen locations, leaves every prior ledger row byte-identical, and leaves 7E spend figures as before.
- **Excludes:** 8B receipt-driven stock.

### 7G.2: Cabinet Home & Consumption

- **Depends on:** 7G.R.
- **New RPCs:** `record_inventory_consumption`, `record_inventory_return`, `record_inventory_waste` (held per §10 into `inventory_pending_adjustments`), `reverse_inventory_adjustment`, `list_inventory_location_activity`, `list_location_low_stock`.
- **Modified RPCs:** the review queue includes held waste and flagged large use.
- **UI:** Use sheet, Undo, Return, Waste, Recent activity, Low badges, short-stock path; Admin Activity includes the new types.
- **Tests:** consumption, undo, negative, concurrency, replay, invoice-removal interplay, price leakage.
- **Acceptance:**
  - the Leukotape scenario gives 17 with one `Used −3` row, location snapshot 20 → 17, and the actor;
  - replay changes nothing;
  - Staff undo ≤ 15 min → 20 with a linked reversal; undo after a later count refused;
  - 7D below-Minimum flips at < 5.
- **Excludes:** offline, unit picker, notifications.

### 7G.3: Transfers

- **Depends on:** 7G.2 (activity, reversal pattern).
- **New RPC:** `transfer_inventory_stock` (members), `reverse_inventory_transfer`.
- **UI:** Move sheet (recent destinations, scan destination), Restock prefill.
- **Tests:** atomicity, idempotency, races with use, count and archive; Staff → Unassigned refused; transfer reversal invariants.
- **Acceptance:** Staff moves 5 Central → Cabinet A; total unchanged; Restock in 3 taps.
- **Excludes:** multi-item baskets, transfer approvals.

### 7G.5: Units, Receiving & Replenishment Integration

- **Depends on:** 7G.3.
- **DB:** `inventory_item_unit_conversions`, restate-unit RPC, put-away hints read, optional notifications.
- **UI:** confirm unit, conversion at put-away, hints, Needs-purchasing summary.
- **Acceptance:** 2 BX with confirmed box → roll ×12 puts away as 24 rolls, with the factor recorded.
- **Excludes:** POs, 8B receipt stock, auto-purchasing.

### Change classification

| Change | Migration | New RPC | Modified RPC | New UI | Permission | Tests | Backfill |
|---|---|---|---|---|---|---|---|
| Count review (7G.4) | ✔ | ✔ | ✔ submit | ✔ | ✔ | ✔ | — |
| Hierarchy and events (7G.1) | ✔ | ✔ | ✔ location RPCs | ✔ | ✔ | ✔ | — |
| Assignment registry (7G.1) | ✔ | ✔ | ✔ every countable caller | ✔ | ✔ | ✔ | ✔ |
| Label widening, cap, origin (7G.1) | — | — | ✔ issue | ✔ | ✔ | ✔ | — |
| Put-away, Admin move, opening balance (7G.1) | ✔ (CHECK) | ✔ | ✔ move, adjust | ✔ | ✔ | ✔ | — |
| Unit guard (7G.1) | ✔ | — | — | ✔ | ✔ | ✔ | — |
| Ledger columns, immutability, removal (7G.R) | ✔ | — | ✔ removal, primitive | ✔ | — | ✔ | — (NULLs) |
| Consumption, waste, return, reversal (7G.2) | ✔ (CHECK) | ✔ | ✔ queue | ✔ | ✔ | ✔ | — |
| Staff transfers (7G.3) | ✔ (CHECK) | ✔ | — | ✔ | ✔ | ✔ | — |
| Units / receiving (7G.5) | ✔ | ✔ | — | ✔ | ✔ | ✔ | — |

---

## 19. Decision register (FINAL)

The 14 R1 decisions are D-1 to D-14. R2 added D-15 and D-16.

| ID | Issue | Final decision | Who decided | Must hold before | Status |
|---|---|---|---|---|---|
| D-1 | Execution order | **7G.4 → 7G.1 → 7G.R → 7G.2 → 7G.3 → 7G.5.** 7G.4 is built on flat locations, keyed by location id so nesting needs no rework | User, 2026-12-07 | 7G.4 | **Approved** |
| D-2 | Count thresholds | **Hybrid, explicit rules `count-review-v1`** (§10): losses ≥ 3; losses ≥ 2 and ≥ 25%; zeroing from ≥ 2; gains ≥ 3; any stock from zero; 30-day cumulative loss/gain guard, restarted only by an approval in the same direction, never by a rejection (R3.1, 2026-12-09). Fixed, not configurable in V1. Observation, evaluation, decision and applied adjustment are stored separately. Concurrency and cumulative math are defined in the 7G.4 spec | User (modified R2) | 7G.4 | **Approved** |
| D-3 | Admin counts and self-approval | **Admins follow the same rules. A held line needs a different Admin.** The single-Admin exception applies only when no other active owner/admin exists, needs a reason and is flagged and audited. Rules are never bypassed because the counter is an Admin | User (modified R2) | 7G.4 | **Approved** |
| D-4 | Large consumption | Flag, not hold, with a mandatory note | ADR default | 7G.2 | **Deferred** (default stands; confirm at 7G.2 start) |
| D-5 | Staff undo window | 15 min, plus the §8 invariants | ADR default | 7G.2 | **Deferred** (default stands) |
| D-6 | Label revoke/replace | Admin only | User | 7G.1 | **Approved** |
| D-7 | Moves into Unassigned | Admin only | User | 7G.1 | **Approved** |
| D-8 | Offline | Out of scope for 7G | ADR default | — | **Deferred** (revisit after 7G.2 usage) |
| D-9 | "Start a request" link | Off | ADR default (7D decision) | 7G.5 | **Deferred** |
| D-10 | Location types | facility, room, cabinet, shelf, bin, cart, bag, fridge, **kit**, other; optional nesting | User | 7G.1 | **Approved** |
| D-11 | Names | Unique among siblings | User | 7G.1 | **Approved** |
| D-12 | Low-stock notifications | Defer | ADR default | 7G.5 | **Deferred** |
| D-13 | Printed name after rename | Accept staleness; optional `printed_name` on issue | ADR default | 7G.1 | **Deferred** (default stands; detail settled in 7G.1 spec) |
| D-14 | Glove-type units | Per item by Admin; box recommended | ADR default | 7G.5 | **Deferred** |
| D-15 | Sensitive-item rule | Off in V1 | ADR default | after 7G.2 | **Deferred** |
| D-16 | Retained receipt provenance in 7G.R | (b) re-point to `financial_document_removals` | ADR recommendation | 7G.R | **Deferred** (default stands; confirm in the 7G.R spec) |
| §14A | Posted-invoice history | Traceable receipt history; explicit reversal or "inventory already corrected" events; no rewriting. **7G.R before 7G.2** | User | 7G.2 | **Approved** |
| Opening counts | Staff onboarding | Staff opening counts (rule O) held for Admin approval before stock exists. Direct opening balances are Admin-only | User | 7G.1 (7G.4 already holds rule O) | **Approved** |

## 20. Defaults register (FINAL)

R1 §20 has **15** default rows, not 20; the 20 refers to the ADR's sections. All 15 are listed, with their final disposition.

| # | Default as written in R1 | Final disposition | Rationale | Phase |
|---|---|---|---|---|
| 1 | "Who manages locations, labels (issue), assignment, rules, put-away, counts, use, transfers: Staff and Admin" | **Accept** | Approved model | 7G.1–7G.3 |
| 2 | "Admin-only: revoke/replace labels, unplace to Unassigned, opening balance (direct), manual correction, approvals, review policy, cadence, unit changes" | **Modify** | Approvals follow D-3: a different Admin, or the flagged single-Admin exception. "Review policy" has no V1 setting. Staff opening counts are allowed (held) | 7G.1/7G.4 |
| 3 | "Hierarchy: optional, single tree, depth ≤ 6, sibling-unique names, types descriptive only" | **Accept** (+ `kit`) | D-10/D-11 | 7G.1 |
| 4 | "Assignment: separate registry; never creates stock; backfilled from current balances" | **Accept** | Safe because 7G.4 (rule O) ships first | 7G.1 |
| 5 | "QR: existing tokens and /count/<token> path kept forever; lands on Cabinet Home; canonical origin; ≤ 10 active labels per location" | **Modify** | Cap enforced under `FOR UPDATE`; optional `printed_name` (D-13) | 7G.1 |
| 6 | "Consumption: adjustment Used/consumption, idempotent, ≤ on-hand, never negative, online only, stock unit only" | **Modify** | Active-location check; location snapshot columns; large-use note; only after 7G.R | 7G.2 |
| 7 | "Reversal: linked compensating row; Staff own ≤ 15 min; Admin any; blocked after a later count" | **Modify** | Replaced by the nine invariants of §8 | 7G.2/7G.3 |
| 8 | "Counts: full-location snapshot; small differences auto-apply; large ones held; approval applies the delta" | **Accept** | Plus four separate records and supersede | 7G.4 |
| 9 | "Thresholds: hold if (\|Δ\| ≥ 5 and ≥ 25%) or to-zero (system ≥ 3) or found stock (+5 and +25%); Staff opening balance always held; large use flagged" | **Modify** | Replaced by the user's explicit `count-review-v1` (§10). Opening counts held by rule O for every counter. Large use flagged (D-4, 7G.2) | 7G.4 |
| 10 | "Transfers: member-callable existing move; Staff cannot target Unassigned; put-away is the onboarding path for FCC" | **Modify** | Put-away in 7G.1, general Staff transfers in 7G.3. FCC onboarding = put-away of invoiced stock plus opening counts | 7G.1/7G.3 |
| 11 | "Units: inventory_items.unit canonical; no implicit conversion; unit change only at total 0 or via restatement" | **Accept** | — | 7G.1/7G.5 |
| 12 | "Replenishment: 7D rules editable by Staff/Admin; Staff see Low/Needs purchasing without prices; no auto-purchasing; no notifications" | **Accept** | — | 7G.1–7G.3 |
| 13 | "Receiving: invoice → Unassigned → put-away until 8B; 8B makes the receipt the sole stock event" | **Accept** | Plus §14A/7G.R | 7G.1, 8B |
| 14 | "Migration: additive, quantity-neutral, snapshot-proven, old-app compatible" | **Accept** | Snapshot extended | all |
| 15 | "Execution order: 7G.1 → 7G.2 → 7G.4 → 7G.3 → 7G.5" | **Reject** | D-1 | — |

**Totals:** Accept 7, Modify 7, Reject 1, Defer 0.

## Approval record and contradiction check

**Approved by the user on 2026-12-07:**
- D-1, D-2 (modified), D-3 (modified), §14A with 7G.R before 7G.2, D-6, D-7, D-10, D-11, Staff opening counts;
- the standing principle that Staff and Admin create, organize, rename and manage storage locations, assign products, issue labels, record routine activity and count.

| Possible conflict | Resolution |
|---|---|
| R2 §1/§9 let an Admin's own count auto-apply as "self-approved" | **Removed.** Admin counts follow §10, and own held lines need a different Admin or the flagged exception |
| The user wrote rule O for "Staff counting"; D-3 says Admins follow the same rules | Applied to every counter (stricter). No conflict |
| R2 §10 scaled thresholds (`max(3, 10%·s)`) | Replaced by the user's fixed rules. High-volume items (200 → 197) are now held; accepted |
| R2 §10 "Staff waste uses L1/L2/Z" | Kept. Waste is defined in 7G.2 with its own rule version |
| R2 §18 7G.4 created `inventory_pending_adjustments` | Moved to 7G.2. 7G.4 holds count lines only |
| "Approvals" in the Admin-only list | Clarified by D-3 |
| Admin direct opening balance and manual correction stay outside count review | User decision 7: explicit, audited and Admin-only. A separate path, not a bypass of count rules |
| Deferred decisions (D-4, D-5, D-8, D-9, D-12–D-16) | Defaults stand until the named phase. Scheduled confirmations, not contradictions |
| R3 §10 "the count restarts after the latest approval or rejection" let one Admin reject their own held line and restart the guard (PR #32 review, 2026-12-09) | **R3.1, approved by the user 2026-12-09:** rejection never restarts the guard; an approval restarts only its own direction. Refinement of D-2/D-3, not a departure |

**No unresolved contradiction remains. Phase 7G.0 is FINAL — APPROVED.**

---

## Phase 7G.1 deviation record (2026-12-11)

**Source:** `docs/inventory/phase7g1-staff-locations-implementation-spec.md` R2, §0 and §16.

**Approval:**
- On 2026-12-11 the user approved and locked, **including the departures below**:
  - G1-D1 to G1-D8 as recommended;
  - simplifications S1–S6;
  - G1-D9 (DV-9, components C1–C6);
  - G1-D10 (DV-10, `count-review-v2`);
  - G1-D11 (DV-11, Staff item request).
- The ToteScan replacement standard (DV-12) was established by the user the same day.

Every entry names the ADR text it changes. Text elsewhere in this ADR that these entries contradict is superseded for 7G.1 and later.

| Entry | 7G.1 decision | ADR text affected | Kind | Status |
|---|---|---|---|---|
| **DV-1** | Assigning an item to a storage location with no balance row creates a balance row with quantity 0 and version 1, with no ledger row and no change to the organization total. Balance rows are never deleted in 7G.1. | §3/§4 invariant tests "assignment creates no balance row"; §16 "no-stock-created" rows | **Departure.** The tests are restated as spec I1: no quantity, ledger or existing-version change; a new zero row is the only allowed balance change. The intent ("assignment never creates stock") is kept | LOCKED |
| **DV-2** | The Admin direct opening balance (`record_opening_balance`), the idempotent `adjust_inventory_location_quantity` overload and the unit-change guard ship in **7G.1c**, a separate small PR after 7G.1 acceptance. | §18 7G.1 DB and RPC lists; decision 7 timing | Scheduling | LOCKED |
| **DV-3** | `allow_fractional` → 7G.2; `unit_confirmed_at/by` → 7G.5. | §18 7G.1 DB list; §12 | Scheduling | LOCKED |
| **DV-4** | Count evaluations keep the leaf-name `location_label_snapshot`; no path snapshot. `inventory_count_submit` is not replaced. Screens show the current path. Revisit in 7G.R. | §2 "new count sessions snapshot the location path" | **Departure (deferral)** | LOCKED |
| **DV-5** | Staff cannot create inventory items in 7G.1. Admin or Owner stocks items before Staff cabinet setup (operational prerequisite). | §4 (consistent) | Clarification | LOCKED |
| **DV-6** | Cabinet Home is `/inventory/l/$locationId`, shared by both roles. Labels: any member issues them; cap of 10 active per location under the location `FOR UPDATE`; issue is non-idempotent; canonical `PUBLIC_APP_ORIGIN`; status values unchanged; Admin-only revoke and replace. | §5, §17, D-6 | Consistent | LOCKED |
| **DV-7** | Unassigning an item is refused while a held count line for that item and location is pending. | §4 (gap) | Addition | LOCKED |
| **DV-8** | Locations archived before 7G.1 keep `archived_at` NULL ("Archived (date not recorded)"). | §15 step 3 | **Minor departure** | LOCKED |
| **S1** | No `inventory_location_requests` table. Creation idempotency uses a request key on the `created` event; other location operations are naturally idempotent; stock moves keep transfer idempotency keys. | §1 "idempotent creates" (mechanism only) | Simplification | LOCKED |
| **S2** | No assign-on-approval trigger (DV-7 keeps the item assigned while its line is pending). | §4 auto-assignment sources (`count_approved` removed) | Simplification | LOCKED |
| **S3** | No multi-location label RPC; the client calls the single issue RPC per location. | §5 sheet print (mechanism only) | Simplification | LOCKED |
| **S4** | `list_countable_inventory_locations` and `list_receiving_destinations` unchanged; the app derives paths. | §18 "every re-derived caller" (narrowed) | Simplification | LOCKED |
| **S5** | Staff item searches consolidated into one member-safe read (`search_inventory_stock`). | §4, §11 read list (mechanism only) | Simplification | LOCKED |
| **S6** | Detecting labels printed under an old name (D-13 `printed_name`) is deferred. | D-13 | **Deferral** | LOCKED |
| **DV-9** | **Phantom-stock guard (G1-D9).** (1) **Rule `U`** added to the §10 rules: a gain is held while the item has Unassigned stock, so small gains no longer auto-apply in that state. (2) **Amends "Applying a held line":** a held gain cannot be approved while the item has Unassigned stock unless an Admin approves it **as additional stock** (D-3 approver rules unchanged; reason ≥ 10 characters; the Unassigned quantity recorded on the append-only decision). It is never approved after stock was put away from Unassigned into that location following the count; a recount is required *(strengthened by DV-13)*. (3) A database guard refuses any positive `physical_count` ledger row while the item has Unassigned stock, outside that acknowledged approval. The acknowledgment is computed in the database and cannot be set by clients. (4) Resolution: **put away → recount → reconcile** (default); correct Unassigned and approve *(DV-13: and recount)*; or approve as additional stock (exception). No count moves stock. | §10 rules table and "Applying a held line"; §11 put-away guidance (consistent) | **Amendment.** R3.1 is unchanged: `U`-held lines never join cumulative sums; any approval, including additional-stock, restarts only its own direction; rejection and supersession restart nothing. Integrity verified (spec §16.11) | **LOCKED** |
| **DV-10** | **Rule version `count-review-v2`.** Every evaluation from the 7G.1 migration onward stores `count-review-v2`; `U` is valid only on v2 rows. Historical evaluations keep `count-review-v1` (append-only, never rewritten). The change is two string literals (submit, preview) plus a constraint swap, proven byte-equivalent otherwise. Cumulative sums span both versions. | §10 heading; D-2 "explicit rules `count-review-v1`" | **Amendment (versioned).** Verified: no code compares the value; reads pass it through; no reporting depends on it (spec §16.10) | **LOCKED** |
| **DV-11** | **Staff item request ("Can't find it?").** Staff describe an item missing from inventory (`inventory_item_requests`). The request is scoped to the organization and linked to a location when sent from one. It creates no item, catalog product, stock balance, purchasing commitment or budget entry. Duplicate open requests are returned, not repeated. The original Staff text is immutable. An Admin links an existing item (created first, if needed, through the existing authorized flows), optionally adds it to that location, or declines with a note. It has no quantity, vendor or price field and no link to supply requests: **not a procurement path**. | §4 (Staff assign existing items); DV-5 | Addition, consistent with DV-5 | **LOCKED** (2026-12-11) |
| **DV-12** | **ToteScan replacement standard for Staff screens** (spec §17): scan → contents with no intermediate screen; simple create and print; fast identification; plain words (Staff vocabulary); clear quantity and place; mobile first and accessible; never a dead end. Cabinet Home has an action registry and server `capabilities` so 7G.2 (Use) and 7G.3 (Move) plug in without a redesign. Measurable usability criteria UA-1 to UA-12 join the acceptance gates. | §17 mobile UX (extends it); §18 7G.1 UI and acceptance | Extension | **ESTABLISHED by the user 2026-12-11** |
| **DV-13** | **Stale counts (amends DV-9, 2026-12-27).** The independent review of PR 36 showed that stock passing through another shelf, or left there, could still be counted twice. A held gain is now refused, plain or as additional stock, once (a) anything changed the item's stock at the counted location after the count, or (b) any of the item left Unassigned after the count, by any path and to any place. Only a recount resolves it. "After the count" means after its page was opened: a gain is refused at save on the same grounds (b). If other locations received the stock meanwhile, a second gain held at the counted location also waits until those have been counted (limits: spec §16.8 item 4). Movements between other locations and of other items do not matter; losses and unchanged counts keep the §10 rules. The database decides from the balance version and a new `last_decreased_at` on the balance (which the count page carries as a marker), not from which function moved the stock. Correcting Unassigned (DV-9, resolution 2) now ends in a recount. | §10 "Applying a held line"; DV-9 (2) and (4) | **Amendment.** Adds refusals only (spec §16.12) | **Approved by the user 2026-12-27** |
| **DV-14** | **The same stock counted at two places (2026-12-27).** (1) A counted loss stays unsettled until it is approved, a later count there that states its number is applied, or the place holds no more on record than was counted; rejection settles nothing. (2) **Rule `M`**: a gain of any size is held while the item has an unsettled loss there or elsewhere, or recently arrived at a place not counted since. (3) A held gain cannot be approved while such a loss exists with no exception: not when both places are in doubt, and not after moving the stock in question to Unassigned (spec §19.10). Only settling it together with a loss (4) is possible. When the item is recorded elsewhere, an Admin must say whether it is the same stock or new stock (reason ≥ 10 characters, places recorded). (4) Same stock: gains and losses are decided together, losses first, and matched on an append-only record; gains may not exceed losses, and a loss is used only once, also by gains approved as new stock. (5) For an item with an open question, the count records whether the number was stated. | §10 rules table and "Applying a held line"; R3.1 (sums unchanged); DV-9 (3); DV-10 (`M` is part of `count-review-v2`) | **Amendment** (spec §19) | **Approved by the user 2026-12-27.** An exception to (3) for two places in doubt, proposed in the review, was **rejected** the same day: a written reason does not establish that stock exists |

**Contradiction check (2026-12-11):**
- D-2 ("fixed, not configurable") is unaffected: `U` is a fixed rule, not a setting. D-2's version label is superseded for new evaluations by DV-10; existing `count-review-v1` history is preserved.
- DV-13 (2026-12-27) only adds refusals. R3.1, rule `U` and `count-review-v2` are unchanged, and it reads versions and times, never `previous_quantity`/`new_quantity`.
- DV-14 (2026-12-27) adds holds, refusals and one way to approve that never raises the total above what it was before the losses. D-3 applies to it unchanged. No count moves stock: a match records that two counted differences are the same stock, and writes only their two ordinary `physical_count` rows.
- D-3 ("Admins never bypass") is kept. Additional-stock approval is an approval under D-3's approver rules, not a bypass, and a count cannot apply it automatically.
- User decision 7 (Admin direct opening balance outside count review) stays. In 7G.1c it adopts the DV-9 acknowledgment when the item has Unassigned stock, so it cannot become a duplicate path.
- §14A option B (no ledger-reading UI) is unaffected: DV-9 reads balances, never `previous_quantity`/`new_quantity`.
- R3.1 is preserved exactly.

- DV-11 keeps item creation Admin-controlled (DV-5) and never touches purchasing.
- DV-12 changes no data rule; it constrains the Staff interface only. Its Scan tab realizes the bottom-nav tab already planned in `docs/staff-workspace-v2.md` (merged in PR #7), so Staff keep one navigation system.

No unresolved contradiction remains.

