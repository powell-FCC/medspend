# Phase 7G.1 — Staff Locations & Cabinet Setup

## Implementation audit and build specification

- **Status:** FINAL — APPROVED FOR IMPLEMENTATION (2026-12-11).
  - G1-D1 to G1-D9, G1-D10 (`count-review-v2`) and simplifications S1–S6 were approved and locked by the user.
  - G1-D11 (Staff item request, §17.5) was approved on 2026-12-11.
  - Staff navigation was reconciled with the merged Staff Workspace v2 (§17.3).
  - Built 2026-12-26 on `feature/inventory-staff-locations-7g1`. §18 records what was built differently and the test results. Not merged, migrated to production or deployed.
  - **Amended 2026-12-27 (G1-D9, D9-3):** the independent review of PR 36 found that a held gain could still count the same stock twice when the stock passed through another shelf. The user approved a stronger rule: any movement at the counted location, or any stock leaving Unassigned, after the count needs a recount. See §16.2, §16.3 (C3, C5, C8, C9) and §16.12.
- **Revision:** R2 final, 2026-12-11. R1 (2026-12-10) was the read-only audit draft.
- **Staff experience standard:** the ToteScan replacement standard (§17) governs every Staff screen in this phase.
- **Baseline:** `powell-FCC/medspend` main `92a7784` (Admin Order Prep merge). The tree read was `2bb9e87`, which is byte-identical to `92a7784`. Production: Worker `c4200cdf`. 7G.4 (count review) and the TRUNCATE remediation are released.
- **Authority:** `docs/inventory/phase7g0-inventory-operating-model-adr.md`, FINAL — APPROVED, R3 plus R3.1. Every departure from the ADR is listed in §0 and traced in the ADR's "Phase 7G.1 deviation record" (DV-1 to DV-13, S1–S6).
- **Prior art reused:**
  - 7A.1 quantity primitive and moves;
  - 7A.2 labels and counts;
  - 7B.1 workspace reads;
  - 7D rules;
  - 7G.4 count review and release-package discipline.

---

## 0. Decision record

The user approved and locked all of the following on 2026-12-11, including every documented departure from the Phase 7G.0 ADR:
- G1-D1 to G1-D8 as recommended;
- G1-D9 with components C1–C6;
- G1-D10 (`count-review-v2`, after the compatibility check in §16.10);
- G1-D11 (Staff item request).

The ADR's "Phase 7G.1 deviation record" (appended to `phase7g0-inventory-operating-model-adr.md`) traces each one.

| ID | Decision | Status | ADR relation |
|---|---|---|---|
| **G1-D1** | **Assigning creates a zero balance row.** When an item is assigned to a storage location that has no balance row for it, assignment inserts one with quantity 0 and version 1. It writes no ledger row and leaves the organization total unchanged. The registry `inventory_location_items` stays the authority for membership; the row supplies the count version. Balance rows are never deleted by 7G.1, so a version only ever increases (no ABA). | LOCKED | Departs from the wording of the §3 invariant tests. They are restated as I1 (§5.1). The intent of §3 and §4 (assignment never creates stock) is kept. |
| **G1-D2** | **7G.1c is a separate, small PR after 7G.1 acceptance.** It carries the Admin direct opening balance, the idempotent Admin adjust overload and the unit-change guard. The main 7G.1 PR touches no `inventory_adjustments` schema except G1-D9's insert guard (§16). | LOCKED | Scheduling only (§18). |
| **G1-D3** | **Deferred columns.** `allow_fractional` moves to 7G.2; `unit_confirmed_at/by` moves to 7G.5. | LOCKED | Scheduling only. |
| **G1-D4** | **Count path snapshot is deferred.** The logic of `inventory_count_submit` is unchanged; G1-D10 changes only its version literal. `location_label_snapshot` keeps the leaf name, and screens show the current path. Revisit in 7G.R. | LOCKED | Departs from §2 ("new count sessions snapshot the location path"); deferred. |
| **G1-D5** | **No Staff item creation.** Staff assign existing organization items only. An Admin stocks items from the catalog (`stock_catalog_vendor_product`), or the Owner creates them by hand, **before** Staff cabinet setup. This is an operational prerequisite for FCC: E8 says most physical stock has no inventory item yet. | LOCKED | Consistent. |
| **G1-D6** | **Shared routes.** Cabinet Home is `/inventory/l/$locationId`. `/inventory/l` and `/inventory/put-away` are in both route lists. QR labels: any member issues them; there is a cap of 10 active per location, checked under the location `FOR UPDATE`; issuing is non-idempotent (a token is shown once); the canonical origin is `PUBLIC_APP_ORIGIN`; status values are unchanged; revoke and replace are Admin-only. | LOCKED | Consistent (§5, §17). |
| **G1-D7** | **No unassigning under review.** Unassign is refused while a held count line for that item and location is pending. Archive is already refused while any held line at the location is pending (the 7G.4 guard). | LOCKED | New; fills a gap. Consistent with the 7G.4 archive guard. |
| **G1-D8** | **Legacy archive dates stay empty.** `archived_at` stays NULL for locations archived before 7G.1 and displays as "Archived (date not recorded)". | LOCKED | Minor departure from §15 step 3. |
| **G1-D9** | **Phantom-stock guard, components C1–C6.** No count may increase stock at a storage location while the same item holds stock in Unassigned. This covers both held approvals and automatically applied small gains. The default resolution is **put away existing stock → recount → reconcile**. Approving as additional stock is the documented exception. **Strengthened 2026-12-27:** once stock moved after the count (D9-3), only a recount resolves the line; no approval of any kind does. Full design in §16; integrity verification in §16.11. | LOCKED | Amends the §10 count rules (new rule code `U`) and "Applying a held line". Consistent with §11. |
| **G1-D10** | **Rule version `count-review-v2`.** Every evaluation from the 7G.1 migration onward stores `count-review-v2`. Historical evaluations keep `count-review-v1`; they are append-only and never rewritten. The change is two string literals plus a constraint swap, proven byte-equivalent otherwise (§16.10). | LOCKED (verified safe) | Supersedes the fixed `count-review-v1` label of §10 and D-2 for new evaluations. |
| **G1-D11** | **Staff item request.** When Staff cannot find an item, they send a "Can't find it?" request. It is scoped to the organization and linked to a location when sent from one. It creates **no** item, catalog product, stock balance, purchasing commitment or budget entry. Duplicate open requests are returned, not repeated. The original Staff text is immutable. An Admin resolves it by linking an existing item (created first, if needed, through the existing authorized flows), optionally adding it to that location, or by declining with a note. It is not a procurement path (§17.5). | LOCKED (2026-12-11) | Consistent with DV-5 (item creation stays Admin-controlled). |

### Approved simplifications (locked 2026-12-11)

| ID | Simplification | Effect |
|---|---|---|
| **S1** | No `inventory_location_requests` table. | Most location operations are naturally idempotent. Only location creation keeps an explicit request key, stored on its `created` event under a partial unique index (§3.4). |
| **S2** | No assign-on-approval trigger. | It is redundant: G1-D7 keeps the item assigned while a line is pending. |
| **S3** | No multi-label sheet RPC. | The client prints a sheet by calling `issue_inventory_location_label` once per location; the cap applies to each call. |
| **S4** | `list_countable_inventory_locations` stays unchanged. | The app derives paths from `list_inventory_location_tree`. |
| **S5** | Staff item searches are consolidated into one RPC, `search_inventory_stock` (§4.1). | It replaces three reads with one payload, one allowlist test and one server function. |
| **S6** | The printed-name check (D-13 `printed_name`) is deferred. | No label-table change in 7G.1. Printed text may go stale after a rename, which ADR D-13 accepts. |

---

## 1. Current architecture findings (main `92a7784`)

### 1.1 Locations (`20261021120000_phase7a1_location_aware_inventory.sql`)

| Fact | Evidence |
|---|---|
| `inventory_locations` has `(id, organization_id, name ≤120, description ≤500, kind ∈ {unassigned, storage}, active, created_at, updated_at)`. It has no parent, type, creator or archive actor | `:68–78` |
| Names are **unique per organization** among active and archived rows: `inventory_locations_org_name_uq (organization_id, lower(btrim(name)))` | `:80` |
| There is exactly one Unassigned per org (partial unique index). It is seeded by an `organizations` AFTER INSERT trigger and by `ensure_inventory_unassigned_location` | `:81, :182–221` |
| The guard `tg_guard_inventory_location` refuses: deleting Unassigned; changing org or kind; any change to Unassigned; archiving while any balance ≠ 0. 7G.4 added: archiving while a held count line is undecided | 7A.1 `:225`; replaced 7G.4 `:910` |
| Clients **read** the table through RLS, **owner only** (`inventory_locations_owner_select`); they never write it directly | `:160–171` |
| `create_inventory_location(org, name, description)`, `update_inventory_location(org, loc, name, description)` and `set_inventory_location_active(org, loc, active)` are **owner-only** (`has_org_role(...'owner')`) and take no idempotency key | `:792, :825, :856` |
| `set_inventory_location_active` locks the location `FOR UPDATE` and then its balances, so no move lands between the check and the archive | `:873–883` |
| `public.locations` (org sites and request destinations) is a **different** table. 7G.1 does not touch it | — |

### 1.2 Quantities and ledger

| Fact | Evidence |
|---|---|
| `inventory_apply_balance_delta` is the only writer of balances and `inventory_items.quantity`. A transaction-local flag lets guard triggers through, and a deferred constraint trigger proves `quantity = Σ balances` at commit | 7A.1 `:280–475` |
| Lock order: **item `FOR UPDATE` → location `FOR SHARE` → balance `FOR UPDATE`**. It refuses a positive delta into an archived location; it allows a negative one (E5) | `:425–458` |
| `apply_inventory_location_delta` = primitive + one `inventory_adjustments` row. `previous_quantity`/`new_quantity` are **org totals** (E3) | `:479–511` |
| `move_inventory_stock(org, item, from, to, qty, key, source DEFAULT 'manual')` is **owner-only**. It is idempotent per `(org, key)`; a replay must match item, from, to and qty. It inserts a zero balance row at the destination if missing (version 1). Its lock order is item → both locations `FOR SHARE` in id order → both balances in location-id order | 7D `:177–284` |
| `inventory_transfers.source ∈ {manual, replenishment}` | 7D `:166–168` |
| `adjust_inventory_location_quantity` (owner) has **no idempotency key** (the audited double-apply) | 7A.1 `:591` |
| There is no ledger immutability trigger (E4). Posted-invoice removal rewrites `previous/new` and deletes receipt rows (E1–E2) | 7E `delete_invoice_internal` |
| Invoice removal reverses **only from Unassigned**. When stock has been put away it refuses with "Move N … back to Unassigned before deleting this invoice." | 7E `:661–674` |
| Invoice posting re-activates the item (`active = true`) and adds into Unassigned. It never changes an existing item's `unit` | 7E `:442–455` |

### 1.3 Counts and review (7A.2 plus 7G.4)

| Fact | Evidence |
|---|---|
| **One derivation point:** `inventory_countable_balances(org, loc)` returns *balance rows* at the location where `item.active OR quantity > 0`. Membership is defined by balance rows only; there is no assignment concept | 7A.2 `:232–256` |
| Callers that pick up a redefinition automatically: `inventory_count_submit`, `preview_inventory_count` and `get_inventory_count_location` (7G.4); `list_inventory_workspace_locations` and `get_inventory_workspace_location` (7B.1); `inventory_location_count_freshness` (7B.5) | grep of `inventory_countable_balances` |
| **Inlines the rule (must be replaced):** `get_inventory_overview` (7B.4) re-implements `item_active OR quantity > 0` in a CTE | 7B.4 `:111–115` |
| Count lines require `observed_version > 0`. Submit refuses when the countable set or any version differs ("Inventory changed while you were counting") | 7A.2 `:101–123`; 7G.4 `:569` |
| Held lines (7G.4) bump the version with a zero delta. Archive is refused while a held line is undecided | 7G.4 `:610–619, :941–948` |
| `location_label_snapshot` on evaluations = `_location.name` (the leaf). The review queue returns both the live `location.name` and the snapshot | 7G.4 `:646–652`, queue `:1290–1292` |

### 1.4 QR labels

| Fact | Evidence |
|---|---|
| `inventory_location_labels(token_hash sha256 hex UNIQUE, created_by, revoked_at/by)`. It is revoke-once and never deleted (guard trigger). Clients have no table grant | 7A.2 `:57–72, :193–219` |
| The token is 32 random bytes, base64url (43 chars). Only its hash is stored. **The raw token is returned once and can never be re-shown**, so a reprint means issuing another label | `:288–293`; `LocationLabelsPanel.tsx:164` |
| `issue_inventory_location_label` is **owner-only** and has **no cap**. It locks the location `FOR SHARE` (E6) | `:262–298` |
| `revoke_inventory_location_labels` and `replace_inventory_location_labels` (atomic) are **owner-only** | 7A.2 `:300`; 7B.1 `:452` |
| `resolve_inventory_count_label` is member-only. It returns `available`, `replaced`, `location_unavailable` (archived) or `unavailable`, and **returns no location id for archived locations** | `:367–399` |
| The printed URL is `${window.location.origin}/count/<token>` (not a canonical origin) | `LocationDetailPage.tsx:176`, `count.ts:315` |
| The deployed client maps status to message through a fixed table (`labelMessages[status]`), so **a new status value would render `undefined`** in old tabs | `src/inventory/count.ts:292` |
| `/count/<token>` opens the count form directly, not a Cabinet Home | `count.$token.tsx` |

### 1.5 Replenishment (7D) and receiving (7C)

- Rules `(item, location)` exist on storage locations only, and they create **no balance row**. Rule writes (`set_inventory_replenishment_rule`, `_enabled`) are **owner-only**. Rule reads are `is_org_admin`.
- 7C `list_receiving_destinations` (admin) returns flat `(id, name, kind)`. `supply_request_receipts` snapshot the name and kind; they are metadata and never move stock.

### 1.6 Authorization helpers and frontend

- DB:
  - `is_org_member`;
  - `is_org_admin` = owner or admin;
  - `has_org_role(..., ['owner'])` on every 7A/7B/7D inventory mutation.
- Server: `assertInventoryOwner` guards every inventory mutation server function. `assertInventoryAdmin` exists only for 7G.4 review (`src/inventory/owner-access.ts`).
- Staff cannot read `inventory_items` (7A.2 hardening, admin-only SELECT policy), locations, balances or rules. Staff reach inventory only through member-safe SECURITY DEFINER counts (`get_inventory_count_location`, `list_countable_inventory_locations`).
- Route gate: `ADMIN_ROUTES` includes `/inventory` and `/count`; `STAFF_ROUTES = ['/staff', '/profile', '/count']`. Staff hitting `/inventory…` are bounced to `/staff`. Staff bottom nav: Home · Request · My Requests · Profile.
- The Admin workspace shows "Owner workspace" / "Admin workspace (read-only)" through `access.canManage` (owner only).
- Since the security release, default privileges no longer grant TRUNCATE on new tables. New migrations still `REVOKE ALL` explicitly.

### 1.7 Production facts to re-verify in the precheck (from acceptance records, not re-queried)

- FCC:
  - all stock in Unassigned;
  - 0 replenishment rules;
  - storage locations *First Team ATR*, *FCC2 ATR* and *Academy ATR* (7C);
  - 0 admin memberships (the owner is the only Admin);
  - 9 active items and 17 units at 7B.4 (may have changed).
- Most physical FCC stock is not in the system (E8). Onboarding will be mostly opening counts (rule O), plus put-away of invoiced stock.

---

## 2. Gap analysis against the 7G.0 ADR (7G.1 scope)

| ADR requirement | Current state | Gap / action |
|---|---|---|
| Staff and Admin create, rename, nest and archive (§1) | Owner-only RPCs and server functions | Widen to members; new overloads with request keys; events |
| Optional nesting ≤ 6, cycle-safe, tree lock (§2) | Flat | New columns, a tree trigger and the org advisory lock. The trigger takes the lock itself, so legacy RPCs are covered too |
| Sibling-unique names (D-11) | Org-unique | Swap the index. It is strictly weaker, so it cannot fail on existing data |
| Types incl. `kit` (D-10) | None | `location_type` CHECK |
| Assignment registry; assigning creates no stock (§4) | Membership = balance rows | `inventory_location_items` + backfill + redefine `inventory_countable_balances` + replace `get_inventory_overview`; G1-D1 zero-row materialization |
| Auto-assign on rule / stock arrival (§4) | — | In the rule RPCs, put-away, Admin move, archive-resolution destination and count approval (see §5.6) |
| Unassign rules (§4) | — | Refused while balance > 0, while an enabled rule exists (Staff), or while a held line is pending (G1-D7) |
| Events log (§2) | None | `inventory_location_events`, append-only |
| Idempotent creates, 50 creates/user/hour (§1) | No keys | A request key on the `created` event (S1); natural idempotency elsewhere; rate check against events |
| Labels: members issue, cap 10 `FOR UPDATE`, canonical origin, Admin revoke/replace (§5, D-6) | Owner-only, uncapped, `window.location.origin` | Widen, cap, origin config (`printed_name` deferred, S6) |
| `/count/<token>` → Cabinet Home; archived-label Restore (§5) | Opens the count; archived gives no id | Route change; resolver adds fields **without new status values** |
| Put-away Unassigned → storage, Staff and Admin (§11) | Owner move only | `put_away_inventory_stock` over a shared internal transfer body; `source='put_away'` |
| Admin general move (§11) | Owner | Widen to `is_org_admin` |
| Archive with stock resolution (§3, §5) | Plain archive needs zero stock | `archive_inventory_location(..., destination, key)`, atomic, `source='archive_resolution'`; Unassigned as destination Admin-only (D-7) |
| Member reads: tree, Cabinet Home, no prices (§1, §17) | Staff have only the count page and a flat list | New member-safe reads with a key allowlist |
| 7D rules editable by Staff (§13) | Owner | Widen; auto-assign; events |
| Opening balance, idempotent adjust, unit guard (§18 7G.1) | — | **7G.1c** (G1-D2) |
| `unit_confirmed`, `allow_fractional` | — | **Deferred** (G1-D3) |
| Path snapshot on count sessions (§2) | Leaf snapshot | **Deferred** (G1-D4); display-time path |

---

## 3. Database changes (one migration: `2026121xxxxxxx_phase7g1_staff_locations.sql`)

All of it is additive. It writes **no** quantity, version of an existing row, ledger row, transfer, count, label or rule. It reuses the 7G.4 single-transaction preflight, hash snapshot and in-migration postcheck pattern. It creates no temp tables (SQL Editor).

### 3.1 `inventory_locations` (columns)

```
parent_id      uuid NULL        -- FK (parent_id, organization_id) → inventory_locations(id, organization_id)
location_type  text NOT NULL DEFAULT 'other'
               CHECK (location_type IN ('facility','room','cabinet','shelf','bin','cart','bag','fridge','kit','other'))
created_by     uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL
archived_at    timestamptz NULL
archived_by    uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL
CHECK (kind <> 'unassigned' OR (parent_id IS NULL AND location_type = 'other'))
```

Indexes:
- `DROP INDEX inventory_locations_org_name_uq`.
- `CREATE UNIQUE INDEX inventory_locations_sibling_name_uq ON inventory_locations (organization_id, parent_id, lower(btrim(name))) NULLS NOT DISTINCT`. This is PG15+; `NULLS NOT DISTINCT` is already used in 7F.1A. Archived rows are included (ADR §5).
- `CREATE INDEX inventory_locations_parent_idx ON inventory_locations (parent_id) WHERE parent_id IS NOT NULL`.

Name normalization happens on write in the RPCs:
- `regexp_replace(btrim(name), '\s+', ' ', 'g')`.
- The index keeps today's `lower(btrim())`, so existing names never collide on migration.

### 3.2 New trigger `tg_guard_inventory_location_tree`

A **separate** trigger: `BEFORE INSERT OR UPDATE OF parent_id, active, kind`. The 7G.4 `tg_guard_inventory_location` is **not replaced**.

1. Takes `pg_advisory_xact_lock(hashtextextended('inventory_location_tree:' || organization_id, 0))` whenever `parent_id` is set or changed, or `active` changes. Because this lives in the trigger, legacy RPCs serialize too.
2. Unassigned can never have a parent and can never be a parent.
3. The parent must be the same org (the FK covers this), `kind = 'storage'` and `active` (on insert, on re-parent and on restore).
4. **Cycle:** walk `new.parent_id`'s ancestors with a bounded recursive CTE (≤ 7 steps). Refuse if `NEW.id` appears (self or descendant).
5. **Depth:** `depth(parent) + height(subtree of NEW.id) ≤ 6`, where a root has depth 1 and a leaf has height 1.
6. Archive (`active` true → false): refused while any **active** child exists.
7. Restore (false → true): refused while the parent is inactive.
8. Archive stamps `archived_at = now()`, `archived_by = auth.uid()`; restore clears them. The trigger sets these for every path.

### 3.3 `inventory_location_items` (assignment registry)

```
id uuid PK, organization_id uuid NOT NULL → organizations ON DELETE CASCADE,
inventory_location_id uuid NOT NULL, inventory_item_id uuid NOT NULL,
active boolean NOT NULL DEFAULT true,
source text NOT NULL CHECK (source IN ('backfill','manual','rule','stock_arrived')),
assigned_by uuid NULL → auth.users ON DELETE SET NULL, assigned_at timestamptz NOT NULL,
unassigned_by uuid NULL → auth.users ON DELETE SET NULL, unassigned_at timestamptz NULL,
UNIQUE (inventory_location_id, inventory_item_id),
FK (inventory_location_id, organization_id) → inventory_locations,
FK (inventory_item_id, organization_id) → inventory_items ON DELETE CASCADE
```

- **Guard trigger:**
  - identity columns are immutable;
  - insert only for `kind = 'storage'` locations;
  - `active` toggles only through the RPCs: a transaction-local flag, the same pattern as `medspend.inventory_sync`.
- The history of assign and unassign lives in events. The row holds current state only.
- **RLS:** enabled, no policies. `REVOKE ALL` from anon and authenticated; `SELECT` for service_role.

### 3.4 `inventory_location_events` (append-only)

```
id uuid PK, organization_id uuid NOT NULL → organizations ON DELETE CASCADE,
inventory_location_id uuid NOT NULL,   -- FK (loc, org) → inventory_locations
event_type text NOT NULL CHECK (event_type IN ('created','renamed','moved','type_changed','archived',
  'restored','product_assigned','product_unassigned','label_issued','labels_revoked','labels_replaced',
  'rule_set','rule_disabled','rule_enabled','stock_put_away','archive_resolution','receipt_removed')),
inventory_item_id uuid NULL,           -- no FK: history survives item deletion; item_name snapshot below
item_name text NULL,
details jsonb NOT NULL DEFAULT '{}'    -- old/new name, old/new parent id + path, type, label id, quantity, transfer id, reason
actor uuid NULL → auth.users ON DELETE SET NULL,
actor_role public.org_role NULL,
request_key text NULL,                 -- creation idempotency only (S1)
request_hash text NULL,                -- sha256 of the create payload
occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
INDEX (inventory_location_id, occurred_at DESC), INDEX (organization_id, occurred_at DESC),
INDEX (actor, occurred_at DESC) WHERE event_type = 'created'   -- rate limit
UNIQUE INDEX (organization_id, request_key) WHERE event_type = 'created' AND request_key IS NOT NULL
```

The guard refuses UPDATE and DELETE. It makes two exceptions: org-cascade deletion, and the `actor` → NULL set by auth-user deletion (that column only). RLS is enabled with no client grants.

### 3.5 Idempotency without a request table (S1)

| Operation | How a retry is safe |
|---|---|
| Create (6-arg) | The request key and payload hash are stored on the `created` event under a partial unique index. Same key and same hash → the existing location is returned with `replayed: true`. Same key and a different hash → `23505`. The sibling-unique name index is the backstop |
| Rename, type, re-parent | Setting the current value again is a no-op that writes no event |
| Archive, restore | A state. Repeating it is a no-op. Archive resolution replays through its per-item transfer keys (`request_key || ':' || item_id`) |
| Assign, unassign | Per pair. Already in the requested state → no-op, reported as such |
| Put-away | The existing `inventory_transfers (organization_id, idempotency_key)` contract, unchanged |
| Rule set/enable | The existing 7D `_expected_updated_at` contract, unchanged |
| Label issue | Deliberately not idempotent (the token is shown once). The cap bounds double-taps |

### 3.6 Other DDL

- `inventory_transfers.source` CHECK gains `'put_away'` and `'archive_resolution'`. This is a constraint swap with no rewrite; existing rows are `manual` or `replenishment`.
- G1-D9/G1-D10 count-review DDL:
  - the `inventory_count_line_evaluations` CHECKs for rule codes (adds `U`) and version (`v1` or `v2`; `U` only on v2);
  - the decision columns and CHECKs (C4);
  - three triggers (C3, C4, C8) and `inventory_location_balances.last_decreased_at` (C8). Full detail in §16.3 and §16.10.
- `inventory_item_requests` (G1-D11), as in §17.5. `inventory_location_events.event_type` gains `'item_requested'` and `'item_request_resolved'`.
- `inventory_location_labels`:
  - **no schema change** (S6: `printed_name` is deferred);
  - the cap check reuses the existing partial index `inventory_location_labels_active_idx`; no new index.
- Helper `inventory_location_path(_organization_id uuid, _location_id uuid) RETURNS text`:
  - STABLE, SECURITY DEFINER, not client-callable;
  - walks to the root (≤ 6 steps) and joins with " › ".
- Helper `inventory_assert_member(org)` / `inventory_assert_admin(org)` (internal) returns the caller's role. The 7F.2 `requester_assert_member` pattern is the precedent.

### 3.7 Redefined function

`inventory_countable_balances(org, loc)`: **same signature, same columns, same grants (none to clients).**

```sql
SELECT balance.…, item.…
FROM inventory_location_balances balance
JOIN inventory_items item ON …
LEFT JOIN inventory_location_items assigned
  ON assigned.inventory_location_id = balance.inventory_location_id
 AND assigned.inventory_item_id = balance.inventory_item_id AND assigned.active
WHERE balance.organization_id = _org AND balance.inventory_location_id = _loc
  AND ((assigned.id IS NOT NULL AND item.active) OR balance.quantity > 0);
```

Because of G1-D1, every active assignment has a balance row, so the expected set is always balance-backed.

### 3.8 Backfill (inside the migration)

1. For every **storage** balance row with `item.active OR quantity > 0`: one active assignment (`source='backfill'`, `assigned_at = balance.created_at`, `assigned_by NULL`). This reproduces the 7A.2 countable set exactly.
2. For every replenishment rule on a storage location whose item is active (the ADR rule "a rule implies an assignment"): an assignment if none exists. If that pair has no balance row, materialize one (quantity 0, version 1). **FCC has 0 rules**, so expect 0 such rows. The precheck reports the count.
3. No events are written for the backfill. The `source` column says `backfill`.
4. Existing locations keep `parent_id NULL`, `location_type 'other'` and `created_by NULL`. Archived rows keep `archived_at NULL` (G1-D8).

### 3.9 Replaced functions (signature kept, old-app compatible)

| Function | Change |
|---|---|
| `create_inventory_location(uuid, text, text)` | Member. Top level, type `other`, no key, writes a `created` event. The old app still works |
| `update_inventory_location(uuid, uuid, text, text)` | Member. Sibling-unique; `renamed` event |
| `set_inventory_location_active(uuid, uuid, boolean)` | Member. The tree trigger enforces children and parent rules. `archived`/`restored` events. Plain archive still needs zero stock |
| `move_inventory_stock(…7 args)` | `is_org_admin`. Body extracted to the internal `inventory_transfer_internal(org, item, from, to, qty, key, source, actor)`. Auto-assigns the destination when it is storage. Replay semantics unchanged |
| `issue_inventory_location_label(uuid, uuid)` | Member. Locks the location **`FOR UPDATE`**. Cap: refuse with `55000` when active labels ≥ 10. `label_issued` event |
| `revoke_inventory_location_labels`, `replace_inventory_location_labels` | Owner → `is_org_admin`. `labels_revoked`/`labels_replaced` events. Replace runs revoke then issue under the location `FOR UPDATE`, so the cap check sees 0 |
| `resolve_inventory_count_label(text)` | **Same status values.** Adds `locationPath` to `available`. For `location_unavailable` (archived, member-only) adds `archived: true, locationId, locationName`. A label on another org or unknown stays a bare `unavailable` |
| `list_inventory_location_count_status(uuid)` | Owner → `is_org_admin` |
| `set_inventory_replenishment_rule`, `set_inventory_replenishment_rule_enabled` | Owner → member. A rule set or enable auto-assigns (`source='rule'`, materializing the zero row). Events. The stale-screen contract (`55000`, `_expected_updated_at`) is unchanged |
| `get_inventory_overview(uuid, integer)` | Same output keys. The `countable` CTE now uses the assignment rule |
| `list_inventory_location_replenishment_rules(uuid, uuid, integer, text, uuid)` | `is_org_admin` → member (Cabinet Home shows Min/Target). Payload has no prices (verify allowlist) |

**Not replaced:**
- every 7E financial function (`delete_invoice_internal` is unchanged);
- `list_countable_inventory_locations` (S4);
- every 7G.4 function except three:
  - `inventory_count_review_evaluate`, the internal rule implementation, gains rule `U` (G1-D9, §16);
  - `inventory_count_submit` and `preview_inventory_count` each change one literal, `'count-review-v1'` → `'count-review-v2'`, with the rest proven identical (G1-D10, §16.10).

  Both `submit_inventory_count` signatures, `decide_inventory_count_lines` and every review read keep their bodies.

---

## 4. RPCs and authorization

Every function is SECURITY DEFINER with `SET search_path = pg_catalog, public, pg_temp`. EXECUTE is revoked from PUBLIC and anon and granted to authenticated. The role is checked first, then same-org existence. Foreign ids → `P0002` "not found" (no oracle). Stale or retryable conditions → `55000`, never `40001` (PostgREST retries 40001).

### 4.1 New member RPCs (Staff and Admin)

| RPC | Args | Notes |
|---|---|---|
| `create_inventory_location` (overload, **no defaults**) | `org, name, description, parent_id, location_type, request_key` | Rate limit 50 `created` per actor per hour (`55000`). Returns `{locationId, path, replayed}` |
| `update_inventory_location_details` | `org, loc, name, description, location_type, request_key` | Rename and type. Events for each changed field. Unassigned refused |
| `set_inventory_location_parent` | `org, loc, parent_id \| null, request_key` | Tree trigger. `moved` event with old and new path. No quantity effect |
| `archive_inventory_location` | `org, loc, destination_id \| null, request_key` | See §5.5. A destination is needed when stock > 0. Staff: active storage only. Admin: may pick Unassigned |
| `restore_inventory_location` | `org, loc, request_key` | Parent must be active |
| `assign_inventory_location_items` | `org, loc, item_ids uuid[] (1–100), request_key` | Active storage, active items of the same org. Idempotent per pair: already assigned → no-op, reported. Materializes zero rows (G1-D1). One event per new pair |
| `unassign_inventory_location_item` | `org, loc, item, disable_rule boolean, request_key` | Refused if balance > 0, if a held line is pending (G1-D7), or if an enabled rule exists and the caller is Staff or `disable_rule = false`. Admin with `disable_rule = true` disables the rule in the same transaction. The balance row is **never deleted** |
| `put_away_inventory_stock` | `org, item, to_loc, quantity, request_key` | Source is Unassigned. Destination is active storage (not Unassigned). Quantity > 0, ≤ 6 dp, ≤ Unassigned on hand. Calls `inventory_transfer_internal(..., 'put_away')`. Auto-assigns (`stock_arrived`). `stock_put_away` event. Returns `{transferId, unassignedQuantity, locationQuantity, unit, replayed}` |
| `list_inventory_location_tree` | `org, include_archived boolean` | For each node: id, parent_id, name, path, type, kind, active, depth, child_count, assigned_count, stocked_count, under_review_count, last_counted_at, active_label_count. Unassigned is returned as a separate root flagged `kind='unassigned'` with stocked_count |
| `get_inventory_location_home` | `org, loc` | Location (path breadcrumb ids and names, type, active, archived_at, label count, last counted). Direct children (id, name, type, counts). Items (expected set ∪ assigned-inactive-item rows marked archived): item id, name, sku, manufacturer, unit, quantity (exact text), version, assigned, underReview / recountRequested, min/target/enabled, unassigned_on_hand. **No price, vendor, cost or budget fields** |
| `search_inventory_stock` (S5) | `org, q, location_id \| null, unassigned_only boolean, limit ≤ 50, after` | One staff-safe item search for three uses: the Add product picker (`location_id` → `assigned_here`), Put away (`unassigned_only`) and "Where is it?". Per active item: id, name, sku, manufacturer, unit, `assigned_here`, `unassigned_quantity`, `last_receipt_unit` (the last posted `invoice_items.unit_of_measure`, display only, ADR §12 interim warning) and `locations` (path, quantity) for storage locations with stock |
| `list_inventory_location_events` | `org, loc, limit ≤ 50, before` | Setup history for Cabinet Home and Admin. Actor display names via `list_organization_member_identities` |
| `request_inventory_item` (G1-D11) | `org, loc \| null, name, details, request_key` | §17.5. No item, catalog, stock, purchasing or budget write. Duplicate open request → returned. Rate limit 20 per actor per hour |

### 4.2 Admin-only (`is_org_admin`)

- `revoke_inventory_location_labels`, `replace_inventory_location_labels` (D-6).
- `approve_inventory_count_lines_as_additional`, `list_inventory_additional_stock_approvals` (G1-D9 C6).
- `list_inventory_item_requests`, `resolve_inventory_item_request` (G1-D11).
- `move_inventory_stock`, the general move including into Unassigned (D-7).
- `archive_inventory_location` with `destination = Unassigned`.
- `unassign_inventory_location_item` with `disable_rule = true`.
- `list_inventory_location_count_status`.
- Existing `is_org_admin` reads, unchanged.

### 4.3 Unchanged owner-only

- Invoice post and removal.
- Item create and edit (`saveInventoryItemFn`; also changes the unit).
- `adjust_inventory_location_quantity` and `adjust_inventory_quantity`. These move to Admin plus an idempotent overload in **7G.1c**.
- Categories.
- `set_inventory_count_policy`.

### 4.4 Server functions (TanStack)

- Add `assertInventoryMember` next to `assertInventoryAdmin` in `src/inventory/owner-access.ts`, and rename the file to `access.ts` with a re-export for compatibility.
- New `src/lib/inventory-locations.functions.ts` for the member RPCs. Every handler re-checks the role (Staff or Admin as the table says) **before** the RPC; the DB re-checks again.
- Switch label issue to `assertInventoryMember`; label revoke/replace and move to `assertInventoryAdmin`; rule set/enable to `assertInventoryMember`.
- Server functions never read inventory tables directly for Staff.

---

## 5. Inventory-ledger safety model

### 5.1 Invariants (each is a test)

| # | Invariant |
|---|---|
| I1 | Creating, renaming, typing, re-parenting, restoring, assigning, unassigning, setting a rule or issuing/revoking a label changes **no** `inventory_items.quantity`, **no** balance quantity, **no** existing balance version, **no** `inventory_adjustments` row and **no** `inventory_transfers` row. The only allowed balance change is a new row with quantity 0 and version 1 for a newly assigned pair (G1-D1) |
| I2 | Put-away, archive-resolution and Admin move write only `inventory_transfers` plus two balance changes. The org total is unchanged. No `inventory_adjustments` row |
| I3 | No 7G.1 main-PR path writes `inventory_adjustments`. Adjustments still come only from invoice posting, counts and approvals (7G.4), and owner adjust. G1-D9 adds only a guard on inserting positive `physical_count` rows and two recorded fields on decisions; it writes no ledger row of its own (§16) |
| I4 | Quantities are never negative. Every quantity path goes through `inventory_apply_balance_delta` |
| I5 | No new UI reads `inventory_adjustments.previous_quantity`/`new_quantity` (ADR §14A option B condition) |
| I6 | Every stock-moving RPC is idempotent: same key + same payload replays; a different payload → `23505`; concurrent identical retries → exactly one transfer |
| I7 | The archive-resolution result is either "all stock moved and the location archived" or "nothing" |

### 5.2 Shared transfer body

`inventory_transfer_internal(org, item, from, to, qty, key, source, actor)` is the 7D `move_inventory_stock` body minus the role check, with `source` validated against the new CHECK list. It is not client-callable.
- `move_inventory_stock` = Admin check + internal call.
- `put_away_inventory_stock` = member check + Unassigned-source and storage-destination checks + internal call.
- Archive resolution loops the internal call.

The lock order stays **item → locations `FOR SHARE` (id order) → balances (location-id order)**.

The internal body sets `inventory_transfers.created_at = clock_timestamp()`, read after the item lock is held, rather than the column default `now()` (transaction start). Transfer times are then ordered consistently with count `submitted_at` (also `clock_timestamp()` under the item lock), which G1-D9's put-away-after-count check relies on (§16.4). Replay semantics are unchanged.

### 5.3 Lock order for new tree operations

**org tree advisory lock (trigger) → location `FOR UPDATE`.** No tree operation locks items or balances, except archive (§5.5). Assign takes:
- the location `FOR SHARE` (so archive waits);
- then the items `FOR SHARE` in id order;
- then an upsert into the registry (unique `(loc, item)`).

### 5.4 Interaction with counts (7G.4)

| Event during an open count page | Result |
|---|---|
| Assign or unassign an item | The countable set changes → submit `55000` "Inventory changed…" → reload. Intended |
| Put-away into the location | The balance version moves → stale → reload |
| Re-parent or rename | No effect (id-keyed). The page shows the old name until reload |
| Archive | Submit refused ("not available"). Archive itself is refused while a held line is pending (7G.4 guard) |
| Approval of an opening count (O) at a location | The item stays assigned while its line is pending (G1-D7), so approval needs no auto-assign (S2). G1-D9 (§16) decides whether the approval may apply |

**Onboarding double-count risk.** A Staff member may count, at a cabinet, invoiced stock that is still recorded in Unassigned. Applying that gain would duplicate it. G1-D9 enforces this in the database (§16). The display measures stay as a first layer:
- (a) Cabinet Home shows "N in Unassigned · Put away" on assigned items with Unassigned stock.
- (b) The count Review step shows the preview's `U` code: "N are still in Unassigned. If these came from there, use Put away instead; an admin must check this gain."
- (c) The Admin review queue shows Unassigned on hand for every gain line and the resolution actions of §16.6. The figure comes from a client-side join with the existing admin item-balances read; the 7G.4 review reads are unchanged.

### 5.5 Archive with stock resolution

`archive_inventory_location(org, loc, dest, key)`:
1. Role check. If the location is already archived and every derived transfer key exists, return the stored outcome (replay).
2. Tree advisory lock.
3. Read the item ids with a balance > 0 at `loc`, then lock those **items** `FOR UPDATE` in id order.
4. Lock `loc` `FOR UPDATE`. Re-read the stocked items. If any item is not in the locked set → `55000` "Stock just arrived here; try again", and roll back.
5. Validate:
   - no active children;
   - no pending held line (the 7G.4 guard would refuse anyway, but give a clear message first);
   - when stock exists, `dest` must be active, ≠ `loc` and storage, or Unassigned for an Admin.
6. For each item: `inventory_transfer_internal(org, item, loc, dest, qty, key||':'||item, 'archive_resolution', actor)`. Auto-assign `dest` when it is storage.
7. `UPDATE … SET active = false`. The trigger stamps `archived_*`, and the 7G.4 guard re-checks zero stock.
8. Events: one `archive_resolution` event per item at both locations, then `archived`. A retry replays through the per-item transfer keys, and archiving an already-archived location is a no-op (S1).

Assignments at an archived location stay `active` and dormant. The location is not countable, and a restore brings them back as they were. Rules at an archived location are already "not live" in 7D rows.

### 5.6 Auto-assignment

| Source | Trigger point |
|---|---|
| `rule` | Rule set or enable RPC |
| `stock_arrived` | `inventory_transfer_internal` when the destination is storage (put-away, Admin move, archive resolution) |
| `manual` | Assign RPC |

Each writes a `product_assigned` event with `details.reason`. Re-assigning an inactive row re-activates it.

### 5.7 Posted-invoice removal before 7G.R

Behavior is unchanged. More put-away means more removals refused with "Move N … back to Unassigned". The Admin guidance text (UI help on the removal dialog error) (added 2026-12-27 to `removePostedDocumentFn`) says: "Only move stock back if it is really there. Do not record a move just to remove this document; contact support to correct it." Removals are rare. This is the accepted interim risk of ADR option B.

---

## 6. QR-label model

| Topic | 7G.1 rule |
|---|---|
| Identity | Location `id`. A label = 256-bit token, SHA-256 hash stored. **Existing labels are untouched.** The postcheck proves every active hash resolves to the same location id |
| URL | `${PUBLIC_APP_ORIGIN}/count/<token>`. `PUBLIC_APP_ORIGIN` is a build-time env (`VITE_PUBLIC_APP_ORIGIN`, default `https://app.sport-spend.com`) and **never** `window.location.origin`. Labels printed on a preview Worker therefore still point at production. The scanner keeps accepting tokens from either production host (`countTokenFromScan`) |
| Issue | Any member, active storage only, cap **10 active** per location checked under location `FOR UPDATE`. `label_issued` event |
| Reprint | The token cannot be re-shown, so a reprint means "Print another label" (a new token, which counts toward the cap). At the cap, the UI says "This location has 10 working labels. Ask an admin to replace them." |
| Sheet print | The client calls `issue_inventory_location_label` once per selected location (S3) and builds the printable sheet (A4/Letter grid, 70 mm cells) from `qrLabelSvg`. If a call fails part-way, the labels already issued stay valid and are printed; the rest can be retried |
| Printed text | Leaf name, large, plus the path in small text, plus "Scan to open this location". Detecting a label printed under an old name is deferred (S6, D-13) |
| Revoke / replace | Admin only. Revoke is permanent. Replace is atomic (revoke all + issue one) |
| Archive | Labels are suspended (the resolver gives `location_unavailable` + `archived: true` + id for members). Restore re-enables them |
| Landing | `/count/<token>` → resolve → switch org → **`navigate({ to: '/inventory/l/$locationId', replace: true })`** (Cabinet Home). The count lives at `/inventory/l/$locationId/count`. `/count/location/$locationId` redirects there. The `/count` index (scanner + picker) stays, with a path-aware picker |
| Archived label (member) | "This location is archived." With a Restore button (any member) when the parent is active |
| Unknown / other org / removed member | The same bare "not available" (unchanged) |
| Status values | Unchanged (`available`, `replaced`, `location_unavailable`, `unavailable`). New information goes in extra keys only, so old tabs never show `undefined` |
| Idempotency | Issue is deliberately non-idempotent. The cap bounds double-taps |

---

## 7. Location hierarchy rules

1. **Optional:** NULL parent = top level. Any storage type may nest under any storage type.
2. **Depth ≤ 6**, counting the root as 1, enforced for the whole moved subtree.
3. **Names:** 1–120 chars after whitespace collapse. Unique among siblings, case-insensitive, archived siblings included. "Shelf 1" may exist in many cabinets. Duplicates under one parent → `23505` "There is already a location called X in Y."
4. **Cycles:** refused for self, descendant and under concurrency (the tree lock serializes opposite moves).
5. **Unassigned:** never a parent or child, never renamed, archived or labeled; always shown separately.
6. **Moves** never change quantities, labels, counts, rules or assignments. Children follow.
7. **Stock at non-leaf nodes** is allowed (e.g., a room with a floor case). Rollups are display-only ("12 items in 3 cabinets").
8. **Archive:** no active children. Stock is resolved first (§5.5). No pending held count lines. Archived locations cannot be a parent, a move target or a put-away destination.
9. **Restore:** the parent must be active. Restore the ancestors first (the UI offers "Restore Cabinet A first").
10. **Type** is descriptive. It drives an icon and the default child type in the UI only, never permissions.
11. **Deletion:** none (as today). Locations are archived.

---

## 8. Staff and Admin workflows

| Flow | Who | Steps / RPCs |
|---|---|---|
| Create a room, then a cabinet in it | Staff, Admin | Inventory → Add location → type → name → (parent) → Create. `create_inventory_location` (6-arg) |
| Add shelves fast | Staff, Admin | Cabinet → ⋯ → Add inside → "Shelf" → name, with "Add another" that keeps the sheet open and auto-increments "Shelf 2" |
| Assign products at zero | Staff, Admin | Cabinet → Add product → search → multi-select → Assign. `assign_inventory_location_items`. Rows show **0** and "Not yet counted" |
| Set Min/Target | Staff, Admin | Item row → Min/Target sheet. 7D RPC (widened) |
| Print QR | Staff, Admin | Cabinet → ⋯ → QR label → Print. Or Inventory → select several → Print labels (sheet) |
| Put away invoiced stock | Staff, Admin | Inventory → **Put away (N items)** → item → destination (recent, search, scan) → qty → "Put 12 rolls of Leukotape P in First Team ATR › Cabinet A". `put_away_inventory_stock` |
| Opening count for never-invoiced stock | Staff (held, rule O) → Admin approves | Cabinet → Count → enter → Review shows "N lines need an admin's review" → Submit. Admin → Inventory → Review (7G.4) |
| Rename / move / change type | Staff, Admin | ⋯ → Rename / Move to… (tree picker excluding self and descendants) / Type |
| Archive (empty) | Staff, Admin | ⋯ → Archive → confirm |
| Archive with stock | Staff (to storage), Admin (also Unassigned) | ⋯ → Archive → "Cabinet A holds 3 items. Move them to…" → destination → Confirm. `archive_inventory_location` |
| Restore | Staff, Admin | Show archived → ⋯ → Restore |
| Unassign | Staff (balance 0, no rule), Admin (may disable rule) | Item row → ⋯ → Remove from this location |
| Find an item | Staff, Admin | Cabinets search "leuko" → item → locations with quantities |
| Can't find an item | Staff → Admin | Add items → no match → **Can't find it?** → name prefilled → send. Admin → Inventory → Item requests → create the item (existing flows) → **Mark added** (optionally add it to that cabinet), or **Decline** with a note. `request_inventory_item`, `resolve_inventory_item_request` |
| Resolve a `U` hold | Staff, Admin | Default: put away the stock that is not put away yet → recount the cabinet (the recount replaces the held line). Exception: an Admin chooses **Approve as additional stock** with a reason (§16.6) |
| Revoke / replace labels | Admin | Cabinet → ⋯ → Labels → Replace / Revoke |
| Admin general move | Admin | Existing workspace Move dialog, widened from owner to admin |

---

## 9. Mobile UX specification (375 px first)

### 9.1 Navigation

> §17.3 and §17.4 supersede §9.1–§9.3 where they differ (Scan tab, contents first, bottom action bar, Staff vocabulary).

- **Staff bottom nav:** Home · Request · **Inventory** · My Requests · Profile. That is 5 tabs; the current shell fits 4 at equal width, so verify ≥ 64 px per tab at 375 px.
- Admins reach the same Inventory browse and Cabinet Home from the Admin workspace (a Locations tab row → Cabinet Home) and from a "Cabinets" link in the Admin nav. Admin keeps the existing desktop workspace.
- Routes:

| Route | Contents |
|---|---|
| `/inventory/l` | Browse (tree) |
| `/inventory/l/$locationId` | Cabinet Home |
| `/inventory/l/$locationId/count` | Count |
| `/inventory/put-away` | Put away |

  All four are in both route lists.

### 9.2 Inventory (browse)

Top to bottom:
- a **Scan** button (full width, primary);
- a search box ("Find a location or item");
- a **Put away · N items waiting** banner when Unassigned holds stock;
- a collapsible tree:
  - each row shows the type icon, name, a secondary "12 items · 2 under review" line and a chevron;
  - tapping the row opens Cabinet Home; tapping the disclosure expands it;
- a floating **+ Add location** button.
- Archived locations are hidden behind "Show archived".
- Empty org: "Start with a room or cabinet. You can add shelves and bins inside it later." with one button.

### 9.3 Cabinet Home

- **Header:** breadcrumb path, where each ancestor is a link that truncates from the left ("… › ATR › Cabinet A"). Then the type chip and "Last counted 3 days ago" / "Never counted".
- **Actions row (44 px buttons):**
  - **Count**;
  - **Add product**;
  - **Put away here** (when any assigned item has Unassigned stock);
  - **⋯**: Add inside, Rename, Move, Type, QR label, Archive.
  - (Use, Move and Restock arrive in 7G.2/7G.3; their slots stay hidden, not disabled.)
- **Children first:** cards ("Shelf 1 · 6 items"), horizontally scrollable when > 3.
- **Items:** one row per item with:
  - name (2 lines max) and SKU · manufacturer in small text;
  - right-aligned **big quantity** with the unit ("**12** rolls");
  - badges: *Not yet counted*, *Under review*, *Recount requested*, *Below Min* (computed from rule and balance; display only in 7G.1), *N in Unassigned*.
- Search appears at 8+ items.
- **Never shown to Staff:** prices, vendors, costs, budgets, invoice numbers, org totals across other locations.
- **Setup history** (collapsed): the last 10 location events.

### 9.4 Sheets (bottom sheets, keep values on error)

- **Add location:** type chips (Room, Cabinet, Shelf, Bin, Cart, Bag, Fridge, Kit, Facility, Other) → name → "Inside: <current>" (changeable) → **Create Cabinet A** (the button states the type and name). Checkbox "Add another".
- **Add product:** search (debounced 250 ms, `search_inventory_stock` with `location_id`). Rows have checkboxes, and already-assigned rows are greyed "Already here". Footer: **Assign 3 products to Cabinet A**. Empty result: "**Can't find it?** Ask an admin to add it" → the item request sheet, prefilled (G1-D11, §17.5).
- **Put away:**
  - item → destination → quantity stepper (max = Unassigned on hand);
  - an inline unit warning when `last_receipt_unit ≠ unit`: "Received as BX; stocked in rolls. Enter rolls.";
  - confirm: **Put 12 rolls of Leukotape P in Cabinet A**;
  - success toast: "Cabinet A now has 12 rolls · 8 left in Unassigned".
- **Archive with stock:** a list of what will move. The destination picker excludes this location, its descendants and archived locations; Unassigned shows for Admin only. Confirm: **Move 3 items and archive Cabinet A**.
- **QR label:** a preview of the printed label → **Print** (opens the print page) and "Print several…" → multi-select of locations in this subtree.

### 9.5 Rules

- Touch targets ≥ 44 px.
- No tables under 768 px.
- Every write button states quantity, unit, item and location.
- Errors keep the sheet open with its values and show the server message.
- A camera failure falls back to the location list.
- A request key is created when the sheet opens and reused on retry.

---

## 10. Existing-stock migration strategy

1. **No quantity moves in the migration.** All FCC stock stays in Unassigned.
2. **Backfill assignments** (§3.8). The postcheck proves: for every storage location, the new expected set equals the old set from `inventory_countable_balances`, plus live rule pairs (expected 0 in FCC; the precheck reports the exact number).
3. **Existing flat locations** (e.g., First Team ATR, FCC2 ATR, Academy ATR) become top-level `other`. After release, Staff set the types (Room) and create cabinets inside them. There is no automatic restructuring.
4. **Onboarding path after release:**
   - (a) invoiced stock in Unassigned → **Put away**;
   - (b) physical stock never invoiced → assign at zero → **opening count** (held, O) → Admin approves;
   - (c) residue left in Unassigned after put-away (unit mismatch) → Admin correction (owner today; Admin in 7G.1c).
5. **Read-only production precheck** (SQL Editor, before the window). It reports:
   - counts per org: storage and archived locations, balance rows by (qty > 0, item active), rules, rule pairs lacking a balance row, active labels per location (max must be ≤ 10, or the cap is grandfathered: issuing is refused until below the cap, and existing labels are never revoked);
   - any name collision under the new normalization (should be 0, since the new index is weaker);
   - pending held lines;
   - the 7G.4 fingerprint.
6. **In-migration postcheck**, same transaction:
   - item, adjustment, transfer, count, decision, evaluation, rule, receipt and removal hashes identical;
   - balance hash identical **except** the new zero rows, which are listed and verified quantity 0, version 1, each matched to a new assignment;
   - `quantity = Σ balances` for all items;
   - label hash → location map identical;
   - one Unassigned per org;
   - every new function SECURITY DEFINER with the expected grants;
   - no client grants on the new tables and no TRUNCATE.
7. **Rollback** (`rollback.sql`): allowed only while no 7G.1 data exists beyond the backfill (no events, no parent set, no non-`other` type, no requests, no `put_away`/`archive_resolution` transfers, no materialized rows beyond the backfill). After that, rollback is application-only: the old app works against the new schema (§11).

---

## 11. Compatibility risks

| Risk | Impact | Mitigation |
|---|---|---|
| The old app (open tabs, cached bundle) during the window between migration and Worker deploy | Calls old signatures | Every old signature is kept (§3.9). Status values are unchanged. Old count pages keep working, since versions stay positive (G1-D1) |
| The old Admin UI shows flat names after nesting starts | "Shelf 1" ambiguous in old pickers | Nesting happens only through the new app. The release order is migration → deploy within the same window |
| 7G.4 `fingerprint.sql` hashes `inventory_locations` rows (`r::text`) | New columns change the hash | Expected. Re-baseline in the 7G.1 release evidence and document it in the README |
| `list_countable_inventory_locations`, `list_receiving_destinations` | Flat names after nesting | Both stay **unchanged** (S4). The new app decorates them with paths from the tree read |
| G1-D9 new rule code `U` | The deployed 7G.4 app does not know it | Its labels fall back to the raw code (`countReviewRuleLabel` returns `code`), so it shows "U", not `undefined`. The pre-7G.4 four-argument submit refuses a count that holds anything, `U` included, with the existing refresh message. A 7G.4-app approval of a gain blocked by `U` gets the guard's plain-language error. The new app ships in the same window |
| G1-D10 rule version `count-review-v2` | Old and new evaluations carry different labels | Verified in §16.10. No code compares the value; reads pass it through; cumulative sums ignore it; v1 history is kept. The deployed app's review intro shows "Rule set: count-review-v1" until the new app ships (cosmetic) |
| Widening owner → member on `create/update/set_active` | Staff could call the old 3-arg create through the API | That is the intended permission (ADR §1). The old signature writes an event and obeys every trigger. The rate limit applies to both overloads |
| PostgREST overload ambiguity | A call could match two overloads | New overloads have **no defaults** and distinct parameter-name sets. Integration tests call every overload by name |
| Rule writes widened to Staff | Staff can edit an Admin's Min/Target | ADR §13 approves this. Events record it |
| Staff 5th nav tab | Crowding at 320 px | Measure at 320/375. Label text can shrink to 11 px. Icons stay |
| `count.$token` behavior change (count → Cabinet Home) | One more tap to count | Cabinet Home puts **Count** first. Approved in the ADR (§5) |
| The auth `redirect` resume for `/count/<token>` | Must survive the new redirect | The token route still resolves first. Test the sign-in → resume → Cabinet Home path |
| The pre-existing org-deletion bug with count sessions (`tg_guard_inventory_count_history`) | Unchanged | Not fixed here. New guards allow org cascade explicitly |
| Lovable sync | Pushed commits sync to the editor | Branch from main. No force-push. Keep the branch building |
| Cloudflare preview Worker builds point at production Supabase | A preview tab can write production | Do not open preview Workers logged in. QA uses the disposable DB and the isolated Vite harness (memory: `.env.test.local` is production) |

---

## 12. Regression-test plan

### 12.1 SQL behavior (`supabase/tests/phase7g1_staff_locations_behavior.sql`, disposable DB)

- **Hierarchy:**
  - create at the top and nested;
  - sibling duplicate refused, including across case and space and against an archived sibling;
  - the same name under different parents is allowed;
  - depth 6 OK and 7 refused, for both create and moving a subtree of height 3 under depth 4;
  - cycles: self, two-node, deep chain;
  - Unassigned as parent or child refused;
  - archive with an active child refused;
  - restore under an archived parent refused;
  - archived as a parent or move target refused.
- **I1 invariant:** after each of create, rename, type, re-parent, archive (empty), restore, assign, unassign, rule set, label issue, revoke and replace, the hashes of items, adjustments, transfers and existing balances are identical. The only allowed diff is the new zero rows from assignments.
- **Assignment:**
  - creates a zero row only when absent;
  - re-assign re-activates;
  - unassign refused with balance > 0, with a Staff-held rule, or with a pending held line (G1-D7);
  - Admin `disable_rule` works.
- **Expected set:** with assignment + active item, at zero, the item is countable; an archived item with qty > 0 is countable; an unassigned item with qty 0 is not. Backfill equality per location.
- **Put-away:**
  - Unassigned → storage OK;
  - to Unassigned, from storage, or to archived refused;
  - over on-hand refused;
  - fractional ≤ 6 dp;
  - replay and payload-mismatch `23505`;
  - destination auto-assigned;
  - `source='put_away'`;
  - org total unchanged;
  - no adjustment row.
- **Archive resolution:**
  - Staff → storage OK; Staff → Unassigned refused; Admin → Unassigned OK;
  - atomic rollback on a mid-loop failure (induced);
  - a held line pending refuses;
  - `archived_at/by` set.
- **Labels:**
  - Staff issue OK;
  - the 11th refused;
  - Staff revoke/replace refused; Admin OK;
  - the resolver's extra keys; an archived location gives `location_unavailable` + id for members only; other org → `unavailable`.
- **Rules:** Staff set OK; auto-assign; events; the stale `_expected_updated_at` → `55000`.
- **Count interplay:**
  - assign during an open page → stale;
  - an O line's item cannot be unassigned while pending (G1-D7);
  - the 7G.4 suite (`phase7g4_*`) re-runs green. Any fixture that G1-D9 forces to change is listed and reviewed (§16.9); no assertion is weakened.
- **Phantom-stock guard (G1-D9):** every case in §16.9.
- **Rate limit:** the 51st create in an hour is refused.
- **Events:** append-only (UPDATE/DELETE refused); org cascade allowed.
- **Item requests (G1-D11):**
  - create needs a member; a given location must be active storage of the same org; no location is allowed;
  - replay and a payload mismatch with the same key;
  - a duplicate open request (same normalized name, same location or both none) is returned with `duplicate: true` and not inserted. After resolution the same name may be requested again. Two concurrent identical requests → one row (unique index);
  - the original `requested_name` and `details` cannot be changed by any path, including resolution;
  - the 21st in an hour is refused;
  - `added` needs an active item of the same org, and with `add_to_location` assigns it;
  - `declined` needs a note;
  - a second resolution is refused; UPDATE and DELETE are otherwise refused;
  - the I1 hashes (items, catalog products, catalog vendor products, balances, adjustments, transfers, supply requests and their items, budget tables) are unchanged by create and by `declined`. `added` with `add_to_location` changes only the registry and the zero row (G1-D1);
  - no procurement coupling: no foreign key between `inventory_item_requests` and purchasing or budget tables (catalog audit), and the Staff payload has no money fields.
- **Count-review v2 and the phantom-stock guard:** §16.9.

### 12.2 Authorization over real PostgREST (`tests/phase7g1-locations-integration.test.ts`)

- Roles: owner, admin, staff, other-org owner, other-org staff, removed member, non-member, anon.
- Every new and widened RPC × every role, against the matrix in §4.
- Foreign ids → not found.
- Grant audit: no `anon` EXECUTE, and no client privilege on the new tables, including TRUNCATE.
- **Price leakage:** a key allowlist for every member read payload (no `price`, `cost`, `vendor`, `budget`, `invoice`, `last_purchase`).

### 12.3 Races (`supabase/tests/phase7g1_race_check.sh`, two sessions)

- Concurrent opposite re-parents (A→B and B→A) → exactly one succeeds, no cycle.
- Concurrent same-name creates under one parent → one row.
- 20 concurrent label issues → exactly 10 active.
- Archive vs an incoming put-away → either the put-away lands and the archive aborts with `55000`, or the archive commits and the put-away is refused. Never stock at an archived location.
- Archive vs a concurrent child create → serialized by the tree lock.
- Concurrent identical put-away retries → one transfer.
- Put-away vs count submit → no deadlock; the count goes stale.
- G1-D9 races: §16.9.

### 12.4 Mutation and release checks

- `phase7g1_mutation_check.sh`: disable the cycle check, the depth check, the cap `FOR UPDATE`, the Staff Unassigned refusal, the I1 guard and each G1-D9 component (rule `U`, the ledger guard, the put-away-after-count check, the acknowledgment requirement), one at a time. Each mutant must be caught by the suite.
- `phase7g1_release_check.sh`: precheck → migration → postcheck → induced-failure rollback → refused re-application → `rollback.sql` round trip on a fresh DB.
- `tests/phase7g1-release-files.test.ts` pins the checksums.

### 12.5 Existing suites that must stay green

7A.1, 7A.2, 7B.1–7B.5, 7C, 7D, 7E, 7G.4, the admin order prep check, the old-app compatibility test (`phase7a1-old-app-compat.test.ts` plus a new 7G.1 old-signature test), and `npm test` and `npm run build`. The 7G.4 suites run with the §16.7 fixture change and the four v1→v2 assertion updates of §16.10, and nothing else. The known pre-existing failures stay as listed in memory: the Henry Schein fixtures and the 6C.4/7A race scripts on the posted-document message.

### 12.6 UI (Vitest + isolated Vite harness, no production Supabase)

- Pure helpers: path building, tree from flat, depth/cycle client pre-checks, put-away validation, write-button copy, `countLabelUrl` uses the configured origin.
- **Staff standard (§17.6):**
  - a Staff-copy lint over Staff components and strings (§17.2 forbidden terms; no money fields);
  - tap-budget scripts for UA-1 and UA-3 to UA-6 in the harness;
  - target-size, font-size and contrast checks at 320 and 375 px;
  - the action registry hides 7G.2/7G.3 actions while `capabilities` say false;
  - rule `U` labels for Admin and Staff.
- Route gate: Staff reach `/inventory/l…` and `/inventory/put-away` and stay bounced from `/inventory` (the workspace). Admins are never bounced.
- `count.$token` → Cabinet Home redirect, including the auth-resume path.
- 375 px and 320 px layout snapshots: nav, Cabinet Home, sheets.

---

## 13. Implementation sequence (approved order)

0. **Kickoff checks** (no code):
   - G1-D11 is approved, and Staff Workspace v2 is already on main (§17.3), so no decision is pending;
   - re-run the §1.7 production precheck reads.
1. **Branch** `feature/inventory-staff-locations-7g1` from the then-current `main`, in `~/Projects/MedSpend`.
2. **Migration**, one file, in this order:
   1. preflight and snapshot;
   2. DDL (§3.1–3.6, including `inventory_item_requests`);
   3. tree and registry triggers; helpers;
   4. redefined `inventory_countable_balances`;
   5. `inventory_transfer_internal` and the replaced location, label and rule functions;
   6. **count review:**
      - evaluation CHECK swaps (v2, `U`);
      - amended `inventory_count_review_evaluate` (C1);
      - `inventory_count_submit` and `preview_inventory_count` with the v2 literal only;
      - decision columns and CHECKs (C4);
      - triggers C3 and C5;
      - C6 RPC and read;
   7. new location and item-request RPCs;
   8. backfill; grants;
   9. postcheck (including the §16.10 body-equivalence proof and the §16.11 grant audit).
3. **SQL suites** on a disposable DB: 7G.1 behavior, race and mutation, then the 7G.4 suites (with the §16.7 fixture change and the §16.10 assertion updates). Iterate until green.
4. **Release package** `supabase/release/phase7g1/`: README (notes that the 7G.4 postcheck is superseded), precheck, postcheck, fingerprint, rollback. Pin it with the release-files test.
5. **Regenerate** `src/integrations/supabase/types.ts` from the disposable DB (never run prettier on it).
6. **Server functions:** member and admin asserts, `inventory-locations.functions.ts`, item requests, the C6 approval, widened label, rule and move functions.
7. **Staff experience (§17):**
   - action registry and `capabilities`;
   - Cabinet Home (contents first);
   - Scan tab and scan flow;
   - Cabinets browse; sheets (add location → print, add items, put away, can't find it);
   - Staff vocabulary;
   - label print and `PUBLIC_APP_ORIGIN`.
8. **Routes and gate:** `/inventory/l…`, `/inventory/put-away`; `/count/$token` → Cabinet Home; the `/count/location/$id` redirect.
9. **Admin workspace:**
   - Locations tree and paths;
   - Admin label controls;
   - review queue: Unassigned on hand, the `U` label, the three resolution actions, additional-stock history;
   - item-request queue;
   - the Admin Move dialog.
10. **Integration and UI tests** (PostgREST roles, Staff-copy lint, tap budgets, accessibility), build, full `npm test`.
11. **Independent review** (as for 7G.4), then the user's review.
12. **Release** (only when the user says so): precheck → migration → postcheck → merge → Worker deploy → read-only acceptance → live Staff and Admin smoke, including UA-11 and UA-12.
13. **7G.1c** (separate PR, after acceptance):
    - Admin opening balance and idempotent Admin adjust, both adopting the G1-D9 acknowledgment at storage locations;
    - unit-change guard.

## 14. Explicit exclusions

- **7G.2:** consumption, use, return, waste, undo/reversal, the location activity feed of ledger movements, Low/Restock badges as actionable, `allow_fractional`.
- **7G.3:** general Staff storage↔storage transfers, the Restock action, scan-to-destination for transfers, transfer reversal.
- **7G.5:** unit conversions, unit confirmation, restate unit, put-away destination hints from requests/receipts, Needs-purchasing summary, notifications.
- **7G.R:** posted-invoice removal changes, ledger immutability trigger, location snapshot columns on adjustments, count-session path snapshots (G1-D4).
- **7G.1c** (separate PR): Admin opening balance, idempotent Admin adjust, unit-change guard.
- **Other:**
  - Staff creating inventory items (G1-D5);
  - offline mode;
  - multi-item put-away baskets;
  - location deletion;
  - bulk import of a location tree;
  - printing on label printers beyond the browser print dialog;
  - prices, vendors or budgets on any Staff surface;
  - changes to `public.locations`, purchasing, receiving or budgets;
  - fixing the pre-existing org-deletion bug;
  - detecting labels printed under an old name (S6);
  - product-barcode (GTIN) scanning to identify items. Location QR scanning is in scope; item barcodes are a later candidate under the ToteScan standard;
  - notifications for item requests.

---

## 15. PR scope and acceptance gates

### PR 7G.1 (one PR: migration + release package + app)

**Contents:** §3–§9, §12, §16 and §17. Its ledger-table changes are the `inventory_transfers.source` CHECK and G1-D9's insert guard on positive `physical_count` rows. It replaces no 7E function. Of the 7G.4 functions it replaces `inventory_count_review_evaluate` (rule `U`) and, for the version literal only, `inventory_count_submit` and `preview_inventory_count` (§16.10).

### Gates

| Gate | Pass condition |
|---|---|
| G0 Decisions | G1-D1 to G1-D11 and S1–S6 locked (2026-12-11) |
| G1 Build | `npm run build` and `npm test` green (known pre-existing failures listed); SQL behavior, race and mutation suites green on a disposable DB; the 7G.4 suite unchanged and green |
| G2 Invariants | I1–I7 and D9-1 to D9-5 (§16.2) tests pass. Every migration postcheck assertion passes, including backfill set equality and label-resolution equality |
| G3 Security | Role × RPC matrix over PostgREST; grant audit; price-leakage allowlist; cross-org and removed-member refusals |
| G4 Compatibility | Old signatures exercised by the old-app test; old count page submit OK; `/count/<token>` printed labels resolve to the same location |
| G5 Staff standard | §17.6 UA-1 to UA-10 pass in the isolated harness at 320 and 375 px. Screenshots reviewed: Scan → Cabinet Home, Cabinets, Add location → Print, Add items, Can't find it, Put away, Remove location with stock. No prices on Staff screens |
| G6 Independent review | Verdict A or B, with no blocking items |
| G7 Release | Precheck matches the expected production counts; migration + postcheck in the SQL Editor; fingerprint re-baselined; merge; Worker deployed |
| G8 Acceptance (live) | See below |

**G8 acceptance (live):**
- **Staff on a phone:**
  - creates *First Team ATR* (Room) › *Cabinet A* (Cabinet) › *Shelf 1*;
  - assigns *Leukotape P* at 0;
  - sets Min 5 / Target 20;
  - prints a label; scanning it opens **Cabinet Home**;
  - opening-counts 20 of an item with **no** Unassigned stock, which is **held** (O, G, CG);
  - the Owner approves → 20.
- **Phantom guard:** for an item that still has stock in Unassigned:
  - an opening count at a cabinet is held with `U`;
  - a plain approval is refused;
  - Staff put the stock away, then recount; the recount supersedes the held line and applies with no difference;
  - the organization total is unchanged throughout.
- **Staff puts away** invoiced stock from Unassigned. The org total is unchanged and one `put_away` transfer is recorded.
- **Old labels** open Cabinet Home for the same location.
- **Staff standard (live):**
  - UA-11: Cabinet Home within 2 s of a scan;
  - UA-12: first use without help;
  - a "Can't find it" request is resolved by the Owner as added and assigned to the cabinet;
  - the version check: the first live evaluation stores `count-review-v2`, and earlier rows still read `count-review-v1`.
- A **Staff archive** with stock goes to a storage destination; Staff cannot pick Unassigned.
- **Snapshot fingerprints** are otherwise unchanged.

Admin-role (non-owner) live smoke stays pending while production has 0 admin memberships, the same as the 7G.4 closeout. Use the rolled-back SQL impersonation probes for it.

### PR 7G.1c (follow-up, small)

- Opening balance, idempotent Admin adjust, unit guard.
- **G1-D9 extension:** an Admin opening balance or upward correction at a **storage** location while the item has Unassigned stock requires the same additional-stock acknowledgment (§16.7). Corrections **of Unassigned itself** are the §16.6 route B and need none, but a correction that lowers it makes waiting gains of that item stale (D9-3).
- Gates G1–G4 and G6–G7 for those paths, plus the double-apply regression test (same key twice → one row).

---

## 16. G1-D9: Phantom-stock guard (LOCKED 2026-12-11)

### 16.1 Problem and objective

**Phantom stock** is invoiced stock that sits in Unassigned (owned, not yet located) and is physically on a cabinet shelf. If a count at that cabinet adds it as a gain, the organization total counts it twice. Unassigned is never counted, so nothing would ever detect the duplicate.

There are two paths to it today:
- **Held gains.** Rules O and G and CG hold the line; approval adds the difference.
- **Small automatic gains.** A gain of 1–2 that fires no rule is applied at submit. Repeated, these build up duplicates (CG limits the build-up to under 3 per 30 days per item and location, but does not stop it).

**Objective (approved):** no count may increase stock at a storage location while the same item holds stock in Unassigned, unless an Admin explicitly records the increase as additional stock.

### 16.2 Database invariants

| # | Invariant |
|---|---|
| **D9-1** | A `physical_count` adjustment with `adjustment_amount > 0` is written only if, when it is written (the item row is locked), the item's Unassigned balance is 0. The one exception is an approval recorded as additional stock: `additional_stock_acknowledged = true`, a reason of at least 10 characters, and the Unassigned quantity at decision time all stored on the decision. |
| **D9-2** | A count line whose counted quantity exceeds the system quantity is never applied automatically while the item's Unassigned balance is > 0. It is held with rule code `U`. |
| **D9-3** *(strengthened 2026-12-27)* | A held gain is never approved, **with or without the additional-stock acknowledgment**, if after its count was submitted (a) anything changed the item's stock at the counted location, in or out, by any means, even if the changes add up to zero; or (b) any of the item left Unassigned, by any means and to any place. The counted shelf may already include stock now recorded elsewhere, so only a recount can tell. Movements between other locations, movements of other items and deliveries into Unassigned do not make it stale. **The count begins when its page is opened:** a gain is refused at save if any of the item left Unassigned, or the counted location changed, since then. **Recounting only the counted location is not enough** when a refused gain also named other locations: the next gain held there waits until those have been counted. Limits: §16.8 item 4. |
| **D9-4** | Decreases and zero differences are evaluated exactly as under count-review-v1. `U` and D9-3 never apply to them. |
| **D9-5** | No G1-D9 path moves stock, writes a ledger row of its own or changes an existing row. A refusal rolls back the whole submit or decision. |

### 16.3 Components (smallest database-enforced design)

| # | Component | Kind | 7G.4 impact |
|---|---|---|---|
| C1 | **Rule `U`** in `inventory_count_review_evaluate`: if `_gain > 0` and the item's Unassigned balance is > 0, add code `U`. Because the line then has a code, it is held (the existing `held := cardinality(codes) > 0`). The function looks the balance up itself through the org's `kind = 'unassigned'` location. | Replaces one internal function. Same signature, grants and return shape. Two added statements | `inventory_count_submit` (both submit signatures) and `preview_inventory_count` call it as before. Their count rules are unchanged; the version literal changes (§16.10) and each gains the C10 call |
| C2 | The `inventory_count_line_evaluations.rule_codes` CHECK is swapped to allow `U`. | Constraint swap; validates existing rows (small) | Existing rows are unaffected |
| C3 | **Ledger guard**, trigger `inventory_adjustments_unassigned_gain_guard` (function `tg_guard_inventory_count_gain`): `AFTER INSERT ON inventory_adjustments`, only for `source_type = 'physical_count' AND adjustment_amount > 0`. For an approved gain it first calls C5 and refuses with `55000` when the line is stale: "Stock of <item> moved or changed after this count, so approving it could count the same stock twice. Recount <places>; the new count replaces this one." Then, if the item's Unassigned balance is > 0 and the transaction-local setting `medspend.count_additional_stock` is not `'on'`, it raises `55000`: "N <unit> of <item> are still in Unassigned. Put them away (or correct Unassigned) and recount, or approve this count as additional stock." | New trigger. It fires after the row is written, so after the existing `inventory_adjustments_default_location` has set the location; an error still undoes the row (changed from `BEFORE INSERT`, §19.9) | This is the structural backstop for D9-1 and D9-3, for whichever function writes the row, independent of C1. Normally C1 holds such lines, so the automatic path never reaches it. The approval path hits it unless acknowledged |
| C4 | **Decision fields:** `inventory_count_line_decisions` gains `unassigned_quantity numeric NULL` and `additional_stock_acknowledged boolean NOT NULL DEFAULT false`, plus two CHECKs: (1) `NOT additional_stock_acknowledged OR (decision = 'approved' AND applied_delta > 0 AND char_length(btrim(coalesce(reason,''))) >= 10)`; (2) `decision <> 'approved' OR applied_delta <= 0 OR unassigned_quantity IS NOT NULL`, added **`NOT VALID`**. It binds every new gain approval to record the Unassigned quantity without asserting anything about pre-7G.1 rows. | `ADD COLUMN` with a constant default: no rewrite and no UPDATE, so the append-only guard does not fire | Old rows: `NULL` / `false` |
| C5 | **Recount check** `inventory_count_gain_recount(count_line_id, own_changes)`, internal. NULL while the gain is current; otherwise the places to recount. Stale when (a) the balance version at the counted location is not the one the count left (`observed_version + 1`, plus the steps the calling approval itself made), or (b) the item's Unassigned `last_decreased_at` (C8) is at or after the evaluation's `submitted_at`. The places are the counted location, then every storage location the stock can have reached since: from Unassigned, from the counted location, by a correction, or onward from such a place. Stock moved on out of a place that was counted meanwhile is not followed, unless that count found less and the loss was not approved. Places that hold none, or were counted since, are left out (`inventory_uncounted_receivers`); a move between two unrelated locations names neither. A current gain is still refused while such places remain from an earlier **unresolved** gain at this location whose stock had left Unassigned. Unresolved: in the last 30 days, not approved, and no later count here without a gain: "Stock of <item> moved after an earlier count here … Recount <places> first." | New function. It names no other function and no transfer source: only item, place, version and time | The decision trigger `inventory_count_line_decisions_unassigned_gain` (function `tg_check_inventory_count_gain_decision`) now only records the C4 fields; `decide_inventory_count_lines` body unchanged |
| C6 | **Admin RPC** `approve_inventory_count_lines_as_additional(org, count_line_ids, reason, exceptional, request_key, expected_versions)`, `is_org_admin`, plus the Admin read `list_inventory_additional_stock_approvals(org, limit ≤ 50, before)` (item, location path, applied delta, Unassigned quantity, reason, approver, time). The 7G.4 history read stays unchanged. It requires a reason of at least 10 characters, sets `medspend.count_additional_stock = 'on'` for the transaction only, calls `decide_inventory_count_lines(org, ids, 'approve', reason, exceptional, 'additional:' || request_key, expected_versions)`, then resets the setting. | New RPC | Every 7G.4 approval rule is inherited unchanged: a different Admin must approve, the single-Admin flagged exception, expected versions, "Recount needed", all-or-nothing, idempotent replay. The `additional:` key prefix keeps its replays apart from plain approvals |
| C7 | `inventory_transfer_internal` stamps `created_at = clock_timestamp()` (§5.2). | Part of the 7G.1 extraction | Transfer times follow lock order. D9-3 no longer depends on them, except to name the other places to recount |
| C8 | **When Unassigned went down.** `inventory_location_balances.last_decreased_at timestamptz NULL`, set to `clock_timestamp()` by the trigger `inventory_location_balances_stamp_decrease` whenever a balance goes down. | New column and `BEFORE UPDATE` trigger on the one table every stock change goes through | Read from the balance, not from history, because removing a posted invoice deletes its receipt rows and leaves nothing to find. For Unassigned rows of items that already have a gain waiting, the migration sets a day after `updated_at` (at most now), because the true time was not recorded and `updated_at` is a transaction's start: at worst one extra recount |
| C9 | **Admin read** `list_inventory_count_gain_checks(org, count_line_ids ≤ 200)`: for each waiting gain, the Unassigned quantity, the places to recount, and whether this location is one of them. | New read | The review screen says before the click what the database would refuse |
| C10 | **Check at save** `inventory_count_gains_moved(org, location, lines, refuse)`, internal. The count page returns `unassignedLeftAt` per item (C8's time for Unassigned, as text) and the count sends it back as `observedUnassignedLeftAt`. A line with a gain whose value is out of date is refused with `55000`, "Inventory changed while you were counting …", and nothing is saved. | One added field in `get_inventory_count_location`; one added call in `inventory_count_submit`, right after its version check, and in `preview_inventory_count` (reports `stale`). Each is made by an asserted single insertion into the deployed definition | A page without the field (the older application) is refused a gain only when stock left Unassigned within 24 hours, after the counted location's own last change, and not in the same transaction. Replays return the saved result before this check |

**Why the setting cannot be forged:** PostgREST exposes only `public` functions, and `set_config` is not one of them. No public RPC sets `medspend.count_additional_stock` except C6. This is the same trust model as `medspend.inventory_sync` (7A.1).

### 16.4 Lock order and concurrency

No new lock is acquired. Every G1-D9 check reads under locks the 7G.4 and 7A.1 paths already hold:

| Path | Locks already held when the check runs | Check |
|---|---|---|
| Count submit | Every counted item `FOR UPDATE` (id order), then the location `FOR UPDATE` | C10, then C1 reads the Unassigned balance per line; C3 if a gain is applied |
| Approval (`decide…` or C6) | Items `FOR UPDATE`, locations `FOR UPDATE`, memberships `FOR SHARE` | C3 (which asks C5 first) on the adjustment insert, then the C4 fields on the decision insert |
| Invoice posting into Unassigned | The item `FOR UPDATE` (primitive) | — |
| Put-away / Admin move | Item `FOR UPDATE` → locations `FOR SHARE` → balances | — |

Every writer that can change an item's Unassigned balance (posting, put-away, move, owner adjust, invoice removal) holds that item's row lock. So, for the same item:
- the check and the competing write are serialized;
- the Unassigned value read is the committed truth at that point in lock order;
- C5's comparison is consistent, because the submission time and the decrease time are both `clock_timestamp()` taken under the item lock (C8), and balance versions change only under it.

No new lock edges means no new deadlock cycles.

### 16.5 Behavior matrix

| Situation (same item) | Unassigned | Result |
|---|---|---|
| Count, difference 0 | any | Auto-applied (unchanged) |
| Count, loss | any | As before (auto or held by L1/L2/Z/CL) |
| Count, gain of 1–2, no other rule | 0 | Auto-applied (unchanged) |
| Count, gain of 1–2 | > 0 | **Held, `U`** |
| Count, gain ≥ 3 or from 0 | > 0 | Held, `G`/`O`/`CG` **plus `U`** |
| Count, gain ≥ 3 or from 0 | 0 | Held, `G`/`O`/`CG` (unchanged) |
| Approve a held gain, plain | 0 at decision, nothing moved since (D9-3) | Applied (unchanged) |
| Approve a held gain, plain | > 0 at decision | **Refused (C3)**; nothing written |
| Approve as additional (C6) | > 0 at decision, nothing moved since (D9-3) | Applied; decision records the acknowledgment, reason and Unassigned quantity |
| Approve, either way | any of the item left Unassigned after submission: put away here or anywhere else, moved, corrected down, or its invoice removed | **Refused (C5b)**; recount |
| Approve, either way | the item's stock at the counted location changed after submission, in or out | **Refused (C5a)**; recount |
| Approve a held gain | the item moved only between other locations, or another item moved | Not affected |
| Approve a held gain | a delivery came into Unassigned after submission | Plain refused (C3); additional stock possible |
| Bulk approval containing one blocked line | — | Whole batch refused (7G.4 all-or-nothing); the error names the item. The review UI says why each blocked line is blocked and leaves it out of "Approve selected" |
| Save a gain | any of the item left Unassigned after the page was opened | **Refused (C10)**; reload and count again |
| Save a loss or an unchanged count | the same | Saved |
| Approve a second gain here | the first one's refusal also named another location, not counted since | **Refused (C5)** until that location is counted |
| Reject a held gain | any | Unchanged: no stock change, recount requested |
| Recount after a put-away | — | Supersedes the pending line (unchanged); evaluated afresh |

The **pre-7G.4 four-argument submit** refuses a whole count that would hold any line, `U` included. That is the existing behavior for every hold.

### 16.6 Admin resolution workflow

The review queue shows, for each gain line: Unassigned on hand, the notice "N still in Unassigned. Check that this is not the same stock" (whichever rule held the line), and three actions. When the line is stale (D9-3) it shows the places to recount instead, and neither approval is offered.

| Route | When | Steps | Ledger effect |
|---|---|---|---|
| **A. Put away, then recount** (default) | The counted stock is, or may be, the Unassigned stock | 1. Staff or Admin **put away** the Unassigned quantity into the cabinet (or wherever it really is). 2. Staff **recount** the cabinet; the recount supersedes the held line. No Admin decision is needed. Alternatively an Admin **rejects** the line first ("recount requested") | One `put_away` transfer (total unchanged). The recount writes the normal `physical_count` row (usually a difference of 0) |
| **B. Correct Unassigned, then recount** *(amended 2026-12-27)* | Unassigned is wrong: an invoice for goods never received, or unit residue (2 BX recorded, rolls on the shelf) | 1. Owner corrects Unassigned with the existing location adjustment (reason Correction); in 7G.1c an Admin can, idempotently. 2. **Recount.** The correction took stock out of Unassigned after the count, so the held line can no longer be approved: a correction down plus an increase elsewhere is another way to move stock. The new count is evaluated without `U` and approved as usual | One correction adjustment at Unassigned, then the `physical_count` row of the recount |
| **C. Approve as additional stock** | The Unassigned stock is real and elsewhere, nothing moved since the count, and this cabinet's gain is genuinely different stock. It answers "is this the same stock?"; it never makes a stale count current | Another Admin (or the single-Admin flagged exception) uses **Approve as additional stock**, with a reason of at least 10 characters | The approved `physical_count` row. The decision stores `additional_stock_acknowledged`, the reason and the Unassigned quantity. The review history lists these approvals |

None of the routes moves stock because of a count: a put-away is always a separate, explicit act (requirement: "no automatic movement from a count alone"). Each route writes exactly the rows its acts imply, so there are no duplicate ledger entries.

### 16.7 Compatibility with 7G.4 and R3.1

| 7G.4 / R3.1 rule | Effect of G1-D9 |
|---|---|
| Four separate records (observation, evaluation, decision, adjustment) | Unchanged. `U` is an evaluation code; acknowledgment fields sit on the decision |
| Approval applies the observed difference to today's balance; refused below zero | Unchanged. C3 and C5 only add refusals; they never change the amount |
| Different Admin approves; flagged single-Admin exception | Unchanged and inherited by C6 |
| Cumulative CL/CG sums count **auto-applied lines only** | Unchanged. A `U`-held gain never joins `prior_gain`, the same as every other held line. While Unassigned > 0, gains for that item cannot pile up unreviewed |
| R3.1: rejection and supersession never restart a sum; an approval restarts only its own direction | Unchanged. An additional-stock approval is an approval and restarts the gain window only, as any approved gain does |
| Losses and zero differences | Untouched (D9-4) |
| Archive refused while a line is pending; G1-D7 unassign refusal | Unchanged; a `U` line is an ordinary pending line |
| Rule labels in the deployed app | `U` shows as the raw code until the 7G.1 app adds "Stock still in Unassigned" |
| Old submit (4-arg) | Refuses counts that would hold, as today |
| 7G.4 test fixtures (checked 2026-12-11) | **One fixture changes.** `pg_temp.stock` in `phase7g4_count_review_behavior.sql:130–151` builds a zero-stock shelf (`s = 0`) by moving 1 unit in from Unassigned and back out. That leaves **1 unit in Unassigned**, so every `s = 0` matrix case (`0 → 5`, `0 → 1`, …) would gain `U`, and approving it would be refused. Fix: return that unit to a separate fixture shelf instead of Unassigned (a transfer only; the scenario shelf and its version history are unchanged). No assertion changes. The `move_out` scenarios (NEG, EXPECT, BATCH2) test losses, which `U` never affects. The race script's `shelf()` moves all stock out of Unassigned. Integration and TypeScript suites: the `CountReviewRuleCode` union and `COUNT_REVIEW_RULES` gain `U` |
| 7G.4 release package and fingerprint | `supabase/release/phase7g4/*` stays unchanged (its pinned checksums hold). The production fingerprint of `inventory_count_review_evaluate` changes by design and is re-baselined in the 7G.1 release (gate G7). The 7G.4 postcheck's security and grant assertions on that function still hold (SECURITY DEFINER, no client EXECUTE) |

### 16.8 Trade-offs and residual risks

1. **Rule-version label: resolved as `count-review-v2`** (G1-D10, §16.10).
2. **More held lines while Unassigned is non-empty.** Every gain of that item is held, even +1. That is the point, but it means put-away hygiene matters, and leftover unit residue in Unassigned holds gains until corrected (route B). At FCC the only Admin is the Owner, who can correct today; 7G.1c makes Admin corrections idempotent. 7G.1c should follow 7G.1 closely.
3. **Additional-stock approval is a deliberate override.** It is controlled by the 7G.4 different-Admin rule, a mandatory reason, the recorded Unassigned quantity and a visible history. It is not silent.
4. **Stock recorded on the wrong shelf.** The system cannot know that stock put away on paper to shelf B is really on shelf A. D9-3 refuses the old count, names both shelves, and refuses a second gain at A until B is counted too (suite, X3 and X4).
   - Four further limits listed here on 2026-12-27 (small gains, stock moved before the page was opened, a loss at B still waiting, a count saved unchanged) were not accepted. §19 closes them; what is left is in §19.7.
5. **Manual adjustments.** Owner/Admin manual increases at a storage location are explicit, reasoned acts, not count reconciliations. In 7G.1c they adopt the same acknowledgment when Unassigned > 0.
6. **Preview is advisory.** A delivery posted between preview and submit can add `U` at submit. The submit result reports the held lines, as for any hold.

**Was a material rewrite needed?** No. Automatic gains are covered by amending the one internal rule function (C1) that both count paths already call. Submit and preview change only their version literal (§16.10) and gain the C10 call. The decision and review bodies stay as released.

### 16.9 Tests (disposable DB plus PostgREST and two-session races)

- **Automatic gains:**
  - +1 and +2 with Unassigned 0 → auto-applied;
  - with Unassigned > 0 → held `U`, no ledger row, version bumped;
  - a mixed session (loss auto, zero auto, gain `U`) applies the others;
  - the 4-arg submit refuses with the refresh message.
- **Held approvals:**
  - plain approval refused while Unassigned > 0, with nothing written (balances, ledger and decisions hashes identical);
  - approved after route A (put-away + recount supersedes) and after route B (correction, then a recount);
  - route C records the acknowledgment, reason and Unassigned quantity;
  - C6 with reason < 10 refused; C6 by Staff refused; C6 on own line refused unless single-Admin exceptional;
  - C6 replay with the same key returns the same result; key namespaces stay separate from plain decide.
- **D9-3 (section 13 of the suite).** After every scenario the test checks the counted shelf, the other shelf, Unassigned and the organization total; a refused approval, plain or additional, writes nothing.
  - The three reviewed exploits: Unassigned → B → A by Staff removing B; Unassigned → B, then an admin move to A; Unassigned → B, where it stays.
  - Also: straight to A; a longer way round with some left behind; part of Unassigned only; stock leaving A, and leaving and coming back; the same by corrections; an invoice removal, which leaves no history rows.
  - Recounting only A: refused until B is counted, however many counts came between; an approved gain or a matching recount closes the matter, and moves between unrelated shelves do not count (X4, OK7–OK9).
  - Stock leaving Unassigned while the page is open: +2 and +3 gains refused, also when it came back; losses, unchanged counts and replays saved; a delivery in that time only adds `U`.
  - Not affected: put away before the count (here and elsewhere); other items; other shelves; losses; unchanged counts; genuinely additional stock with nothing moved; a later delivery.
- **Bulk approvals:** a batch with one blocked line → whole batch refused, zero rows; the same batch without it → applied.
- **R3.1:**
  - `U`-held gains never enter `prior_gain`;
  - additional-stock approval restarts only the gain window;
  - rejection restarts neither;
  - loss rules unchanged across the full 7G.4 rules matrix (31 cases) re-run.
- **Backstop (C3):** a direct insert of a positive `physical_count` row while Unassigned > 0 is refused. The setting cannot be set through any public RPC except C6 (grant and function audit).
- **Races (two sessions):**
  - submit with a +1 gain vs invoice posting into Unassigned → either posting first (held `U`) or count first (auto-applied, then posting), never auto-applied after Unassigned became positive;
  - approval vs put-away into the same location → serialized, with C5 refusing when the put-away wins;
  - approval (plain and additional) vs put-away elsewhere, an admin move to the shelf, removal of another shelf, and a correction of Unassigned → refused when the movement wins;
  - a correction whose transaction began before the count and waited for it → still counts as later;
  - saving a count vs a put-away elsewhere made after its page was opened → refused;
  - the same movements by corrections, where the shelf that went up is named and must be counted first;
  - approval vs invoice posting → serialized, with C3 refusing when posting wins;
  - 20 concurrent C6 calls on one line → one decision;
  - no deadlock with counts or transfers.
- **Mutants:** remove C1, C3, each half of C5, C8 or the C4 CHECK, one at a time; search only transfers; compare quantities instead of versions; skip C5 for additional stock; forget earlier counts; skip C10, or apply it to losses or deliveries. Each must be caught.
- **Rule version (G1-D10):**
  - every new evaluation stores `count-review-v2`;
  - a pre-migration v1 row is unchanged after the migration;
  - a `U` code on a v1 row is refused by the new CHECK;
  - a +2 auto-applied v1 gain followed by a +1 v2 gain is held `CG` (cumulative continuity across versions);
  - preview returns `ruleVersion = 'count-review-v2'`;
  - the release check proves the function bodies are equivalent (§16.10).

### 16.10 Rule version: `count-review-v2` (G1-D10, verified 2026-12-11)

The user prefers `count-review-v2`, provided the change is small and safe. The audit below finds it is.

**Every reference to the version, at `92a7784`:**

| Where | Use | Effect of v2 |
|---|---|---|
| `inventory_count_line_evaluations` CHECK `rule_version = 'count-review-v1'` (7G.4 migration :139) | Constrains stored values | Swap for `rule_version IN ('count-review-v1','count-review-v2')`. Add CHECK `rule_version = 'count-review-v2' OR NOT ('U' = ANY (rule_codes))`, so `U` can appear only on v2 rows. Existing rows validate unchanged |
| `inventory_count_submit` (:649) | The only writer of evaluations; inserts the literal | `CREATE OR REPLACE`, body identical except this literal |
| `preview_inventory_count` (:838) | Returns `'ruleVersion'` as a literal | `CREATE OR REPLACE`, body identical except this literal |
| Session, queue and history reads (:1099, :1165, :1296) | Pass `evaluation.rule_version` through | None. Each line shows its own stored version; v1 history stays v1 |
| `inventory_count_review_evaluate` prior sums (:388–396) | Do **not** filter on version | Cumulative continuity across the boundary: v1 auto-applied lines still count toward v2 `CL`/`CG`. R3.1 is untouched |
| `tg_check_inventory_count_decision`, decide, replay | No reference | None |
| Other phases' reads (7B.2, 7B.3, 7B.4, 7B.5, 7E) and server functions | No reference (grep) | None |
| `src/inventory/count-review.ts:6` `COUNT_REVIEW_RULE_VERSION` | Shown as text in the review intro (`CountReviewTab.tsx:168`). No comparison anywhere; `ruleVersion` is typed `string` | The new app sets `"count-review-v2"`. The deployed app shows the old label in one sentence until the new app ships (cosmetic) |
| Tests | `tests/phase7g4-count-review.test.ts:144`; SQL `phase7g4_count_review_behavior.sql:322, :805, :836` assert v1 on **new** rows | These four assertions change to v2 because new rows are v2; that is a correction, not a weakening. A new assertion proves pre-existing rows keep v1. TS fixtures at :49, :193, :302 are data only |
| `supabase/release/phase7g4/*` | Pins 7G.4's release-time state (postcheck :74 pins the old CHECK) | Files unchanged; the release-files test still passes. The 7G.4 postcheck is release-time only and is superseded by the 7G.1 postcheck. The 7G.1 release README says so |
| Rollback | — | `rollback.sql` restores the v1 bodies, but keeps the widened CHECK if any v2 row exists: append-only history is never deleted |

**Why the body change is safe (mechanical proof):** the release check and a repository test both verify that, for `inventory_count_submit` and `preview_inventory_count`:
- substituting `'count-review-v2'` → `'count-review-v1'` in the new `pg_get_functiondef` gives the same md5 as the 7G.4 production fingerprint;
- the migration text equals the 7G.4 migration's text for that function under the same substitution.

Security, `search_path`, owner and grants are asserted unchanged. No reconciliation algorithm is rewritten.

**Decision:** use `count-review-v2`. No separate amendment identifier is needed. The effective time is the migration's commit time, recorded in the release evidence, and the first v2 evaluation's `submitted_at` marks it in the data.

### 16.11 Independent integrity verification (2026-12-11, against `92a7784`)

| Requirement | Finding | Evidence |
|---|---|---|
| **Rule U and the guard cover every automatic and reviewed gain** | Only two code paths write `physical_count` adjustments: the auto path of `inventory_count_submit` (7G.4 :639) and the approval path of `decide_inventory_count_lines` (7G.4 :1721). The 7A.2 four-argument submit was replaced by a 7G.4 wrapper (:663). C1 holds automatic gains at evaluation. C3 refuses **every** positive `physical_count` insert while Unassigned > 0 without the flag, whichever function writes it, including future ones. C3 also asks C5, so no positive `physical_count` row is written from a stale line, whichever function writes it | grep of every `INSERT INTO public.inventory_adjustments` with `physical_count` |
| **Ordinary put-away is not blocked** | Put-away, Admin move and archive resolution write `inventory_transfers` and balances only (I2), never `inventory_adjustments`, so C3 never fires. C5 runs only when a held gain is approved. Invoice posting (`invoice`) and owner corrections (`manual`) are outside C3's filter. A put-away into a location with a pending line succeeds; that line then needs a recount (intended) | §5.2, C3 filter |
| **The additional-stock exception cannot be forged** | (1) Only C6 sets `medspend.count_additional_stock`, and only for its own transaction (`set_config(…, true)`), so it vanishes on commit or error. (2) PostgREST exposes only `public` functions; `pg_catalog.set_config` is not callable. Every existing `set_config` call in the migrations uses a literal name, so none sets a caller-chosen setting. (3) Direct writes are impossible: `INSERT` on `inventory_adjustments` is revoked from `anon` and `authenticated` (7A.1 :177); evaluations and decisions have no client grants (7G.4 :245–247); balances and transfers are `SELECT`-only (7A.1 :160–164); TRUNCATE is revoked (20261210). (4) C6 requires `is_org_admin`; Staff and old clients cannot reach it. (5) The decision's acknowledgment is **computed by the decision trigger** from the flag and the live Unassigned balance, never taken from client input | grants and `set_config` audit |
| **Evidence is durable and auditable** | `reason`, `unassigned_quantity` and `additional_stock_acknowledged` are stored on `inventory_count_line_decisions`, which is append-only (7G.4 guard refuses UPDATE/DELETE). The C4 CHECKs bind acknowledgment to an approval with a positive delta and a reason of at least 10 characters, and require the quantity on every new gain approval. The C6 read lists these approvals | C4, 7G.4 guard |
| **Bulk approvals cannot bypass blocked lines** | `decide…` runs one transaction over the whole id list. Any C3 refusal (C5 included) raises and rolls back every line (the 7G.4 batch-atomicity behavior, section 12 of its suite). C6 passes the same list, so the acknowledgment applies only to lines blocked by Unassigned and never overrides C5 | 7G.4 batch test |
| **No duplication under concurrency** | Every writer of an item's Unassigned balance (posting, put-away, move, owner adjust, invoice removal) and both count paths take the item row lock first. Under READ COMMITTED each later statement sees what committed before the lock was granted, so C1, C3 and C5 read the true balances, versions and decrease times. Example: a delivery posted while a +5 gain waits for review makes the approval refuse, because the counted units may be that delivery | §16.4 |
| **Atomic failures** | Every check raises inside the calling function's transaction; no G1-D9 path commits partially. Tests compare full state hashes before and after each refusal | §16.9 |
| **Old clients** | The pre-7G.4 four-argument submit refuses counts that would be held, as today. The deployed 7G.4 app shows `U` as the raw code and the old rule-set sentence. No old RPC can express or set an acknowledgment | §11, §16.7 |
| **7G.4/R3.1 cumulative protections** | Unchanged. `U`-held lines never enter sums; approvals restart only their own direction; rejection and supersession restart nothing; sums ignore the version | §16.7, §16.10 |

### 16.12 Amendment of 2026-12-27: indirect movements

**Finding (independent review of PR 36, F1).** C5 looked for one thing: a transfer from Unassigned straight to the counted shelf. With 8 real units (5 recorded on A, 3 in Unassigned, all on A, counted 8 and held), each of these got past it, and the old +3 was added to a balance that already had it:

| Path after the count | Before | After |
|---|---|---|
| Unassigned → B, then Staff remove B into A | approved; total 11 | refused; total 8 |
| Unassigned → B, then an admin moves B → A | approved; total 11 | refused; total 8 |
| Unassigned → B, where it stays | approved; total 11 | refused; total 8 |

**Cause.** The check followed one route in the history instead of asking whether the count was still current, while the approval adds the counted difference to today's balance.

**Rule approved by the user:** D9-3 as now written. Every stock change goes through `inventory_apply_balance_delta`, which locks the item and raises the balance version by one, so the version answers (a) and the decrease time answers (b) for every present and future path. Rule `U`, `count-review-v2`, the 7G.4 rules and R3.1 are unchanged: an approved gain still adds the counted difference, but only to the balance the count itself left.

**Second review (same day).** An independent review of this amendment confirmed the three paths closed and found four gaps, all fixed here:

| Finding | Fix |
|---|---|
| Stock that left Unassigned after the count page was opened but before the save was not noticed. Total 11 again, and a +2 needed no approval at all | C10: checked at save |
| After "Recount A and B", counting only A gave a new gain that could be approved | C5 remembers the earlier gain and waits for B |
| The migration's backfill used a transaction's start time and could miss a move that overlapped a waiting count | A one-day margin (C8) |
| The message did not name a shelf that went up by a correction | Corrections count as arrivals (C5) |

Its confirmation of those fixes approved them and found that C5's memory was too wide: moves between unrelated shelves, or a gain already resolved by a matching recount, could block a legitimate gain. C5 now follows only stock that can have come from Unassigned or the counted shelf, and forgets a gain once a later count resolved it. The last confirmation found that this stopped too early at a shelf counted as empty whose loss was still open; that is fixed and tested (X10). It also measured one check at 10 ms for 200 moves of one item since the count and 2 s for 3,000, far above real use.

The random concurrent test also showed a deadlock between saving a keep at least / fill up to setting and turning one on. It dates from 7D: `set_inventory_replenishment_rule_enabled` locked the rule before the item. PostgreSQL cancels one of the two, so no data was at risk. 7G.1 opens this function to Staff, so it now locks the item first.

**Cost.** More recounts: any put-away of an item, anywhere, makes its waiting gains stale and its open count pages out of date for a gain. Route B ends in a recount.

## 17. Staff experience: the ToteScan replacement standard

**Source:** the user's ToteScan replacement standard, established 2026-12-11 (no separate standard document exists in the repository; this section is its 7G.1 statement).

**Benchmark:** ToteScan is the usability benchmark for routine Staff work: scan a location and see what is in it. SportSpend must match that simplicity task for task, measured in taps and seconds, and in addition deliver what ToteScan does not:
- purchasing and replenishment (Min/Target, requests, receiving);
- accountability (put-away from deliveries, reviewed counts, the phantom-stock guard, an append-only history).

We benchmark the workflow, not ToteScan's interface. No ToteScan name, artwork or layout is copied.

### 17.1 Principles (apply to every Staff screen in 7G.1)

| # | Principle | 7G.1 rule |
|---|---|---|
| P1 | **Scan → contents** | A scanned label opens Cabinet Home directly. There is no intermediate "label found" screen (the history entry is replaced). The first view shows what is in the location. |
| P2 | **Simple setup** | Creating a location needs a type and a name, nothing else. The success screen offers **Print label** as its primary action. |
| P3 | **Fast identification** | One search box matches name, SKU and manufacturer. Items delivered but not yet put away are listed first. Results show the unit and "Already here". |
| P4 | **Minimal navigation and plain words** | At most two levels below a tab. No administrative terms on Staff screens (§17.2). |
| P5 | **Clear quantity and place** | Every item shows a big quantity with its unit. Every location shows its path. Every write button states quantity, unit, item and location. |
| P6 | **Mobile first, accessible** | 320–375 px first; touch targets ≥ 44 × 44 px; inputs ≥ 16 px (no iOS zoom); WCAG 2.1 AA contrast; primary actions in the bottom of the screen for one-handed use. |
| P7 | **Never a dead end** | When an item cannot be found, "Can't find it?" sends an item request (§17.5). |

### 17.2 Staff vocabulary

| System term | Staff sees |
|---|---|
| Inventory location; storage location | The location's type: Room, Cabinet, Shelf, Bin, … ("Location" when generic) |
| Unassigned | **Not put away yet** |
| Assign / unassign | **Add to this cabinet** / **Remove from this cabinet** |
| Physical count; count session | **Count** |
| Held line; evaluation; rule codes (L1…U) | **Waiting for an admin to check**. Codes are never shown to Staff. `U` reads "Some of this item has not been put away yet" |
| Archive / restore | **Remove location** ("History is kept. You can bring it back.") / **Bring back** |
| Replenishment rule Min / Target | **Keep at least** / **Fill up to** |
| Request key, version, stale | Never shown. A stale submit reads "Someone changed this cabinet. Check the numbers and save again." |

Admin screens keep the precise terms. A Staff-copy lint test enforces this list (§12.6).

### 17.3 Navigation and scan flow

**Findings (2026-12-11, read-only):**
- **Staff Workspace v2 is already in production code.** It was committed as `9242b2a` and merged to main by PR #7 (`5ddfe8a`, 2026-10-20). Main `92a7784` contains it.
- The uncommitted changes in `~/Documents/Projects/MedSpend` (branch `feature/staff-workspace-v2`, at `f640b9e`, 99 commits behind main) are an **earlier draft of that same work**:
  - file times are 2026-10-19 15:32–16:08, before the 21:20 commit;
  - the differences from `9242b2a` are formatting plus a few refinements that the commit made, such as the cart's `initialItems` and the `absolute` sign-out position;
  - `StaffBottomNav.tsx` is identical.
  - They are not pending work and need not land. They were left untouched; discarding them needs the user's say-so.
- **Current Staff nav on main:** 4 tabs: Home · Request · My Requests · Profile. A "Sign out" button sits in the top-right corner. Home has a **Scan Inventory QR** card that links to `/count`.
- **No Scan tab exists.** `docs/staff-workspace-v2.md` already plans one: "Scan Inventory QR … as a bottom-nav tab". 7G.1 delivers that plan, so there is one navigation system, not a second one.

**7G.1 Staff navigation (one system, Scan primary):**
- **Bottom nav (5 tabs, same `StaffBottomNav` component):** Home · Request · **Scan** · Cabinets · My Requests.
  - **Scan** sits in the centre, raised and filled in the brand orange; it is the most prominent target.
  - **Profile** leaves the nav and joins the top-right account control, which becomes an avatar menu (Profile, Sign out) in place of the bare "Sign out".
  - At 375 px each tab is 75 px wide (≥ 64 px).
- **Routes:**

| Tab / entry | Route | Active when |
|---|---|---|
| Scan | `/count`: the existing scanner index, already in both route lists, so old bookmarks keep working. Rebuilt as camera-first; on decode it goes to Cabinet Home | `/count`, `/count/…` |
| Cabinets | `/inventory/l` | `/inventory/l…`, `/inventory/put-away` |
| Printed labels | `/count/<token>` → `/inventory/l/$locationId` (replace) | — |
| Count | `/inventory/l/$locationId/count`. The legacy `/count/location/$id` redirects there | Cabinets |

- **Staff Home:** the existing Scan Inventory QR card stays, now worded "**Scan a cabinet** · See what's inside and count it", and opens the same scanner. The card and the tab are the same action, as the v2 doc planned.
- **Route gate:** `/inventory/l` and `/inventory/put-away` join `STAFF_ROUTES` (G1-D6). `/inventory` (the Admin workspace) stays Admin-only.

- **Scan:** the camera opens immediately. A decoded SportSpend label goes to `/inventory/l/$locationId` with `replace: true`. Other QR codes show "This isn't a SportSpend location label." If the camera is unavailable, Cabinets opens with its search focused.
- **Phone camera:** a printed label opened from the phone's own camera goes to `/count/<token>` → Cabinet Home, surviving the sign-in round trip (G1-D6).
- **Cabinets** (`/inventory/l`): a search box ("Find a location or item"), then a "**N items not put away yet** · Put away" banner when Unassigned holds stock, then the tree, then **+ Add location**.

### 17.4 Cabinet Home: contents first, built to grow

**Layout, top to bottom:**
1. **Header:** location name (large), path breadcrumb (truncated from the left), "Last counted 3 days ago".
2. **Inside here:** one compact row of chips (Shelf 1 · Shelf 2 · +), shown only when there are sub-locations.
3. **Items**, filling the first view: name; big quantity and unit; status chips (Not yet counted · Waiting for an admin to check · Count again · Below "keep at least" · N not put away yet). A search box appears at 8+ items. Empty: "Nothing here yet" with **Add items**.
4. **Bottom action bar** (sticky, thumb zone): **Count** · **Add items** · ⋯ (Add location inside, Print label, Rename, Move, Remove location). **Put away here** joins the bar when an item here has stock not yet put away.

**Tapping an item** opens the item sheet:
- "Here: 12 rolls · Cabinet B: 4 · Not put away yet: 8";
- Keep at least / Fill up to;
- actions: Put away here, Remove from this cabinet.

**Extension contract** (so 7G.2 and 7G.3 add actions without a redesign):

| Seam | 7G.1 | 7G.2 adds | 7G.3 adds |
|---|---|---|---|
| Bottom action bar: an ordered action registry (`id, label, scope cabinet/item, visible(ctx)`); at most 3 primary slots plus ⋯ | Count · Add items · ⋯ | **Use** becomes the first slot | **Move** in ⋯, then Restock |
| Item sheet action list (same registry, item scope) | Put away here · Remove | Use · Return · Waste · Undo | Move to… |
| Item row trailing slot | Status chips | Quick **−1** stepper | — |
| Child routes under `/inventory/l/$locationId/` | `count` | `use` | `move` |
| Read `get_inventory_location_home` | Per item: exact quantity, **version**, unit, assignment, status; plus `capabilities` `{count, addItems, putAway, manageLocation, use:false, move:false}` computed from role server-side | Sets `use:true`; the version feeds optimistic concurrency | Sets `move:true` |

Hidden actions are absent, not disabled, so 7G.1 shows nothing that does not work yet.

### 17.5 "Can't find it?": the Staff item request (G1-D11, APPROVED 2026-12-11)

**Requirement (user, 2026-12-11):**
- Staff can describe an item that is missing from inventory.
- The request belongs to the organization and, where appropriate, to a location.
- Nothing is created automatically: no inventory item, catalog product, balance, purchasing commitment or budget entry.
- Admins resolve it by linking, or creating through the existing authorized workflows, the right inventory item.
- Duplicate submissions are prevented where reasonably possible.
- The original Staff description is preserved.
- The workflow stays lightweight and mobile-first.
- It must **not** become a second procurement request system.

**Options considered:**

| Option | Verdict |
|---|---|
| Reuse the supply-request custom-item line | **No.** It enters purchasing: request commitments, budgets and order prep. "Track what we already have" would read as "buy this" |
| An `item_requested` event on the location | No. It has no resolvable state and gives Admins no queue |
| **A small dedicated request table** | **Approved.** One table, three RPCs. It writes no catalog, item, stock, purchasing or budget row |

**Not procurement, by construction:**
- there is no quantity, vendor, price, urgency, delivery or cost-centre field;
- no foreign key to or from `supply_requests`, order prep or budgets;
- requests never appear in purchasing screens, commitments, digests or Order Prep;
- the Staff sheet says: "This asks an admin to add the item to inventory. To order more of something, use Request."

**Table `inventory_item_requests`:**

```
id uuid PK,
organization_id uuid NOT NULL → organizations ON DELETE CASCADE,
inventory_location_id uuid NULL,      -- FK (loc, org) → inventory_locations; set when asked from a location
requested_name text NOT NULL CHECK (char_length(btrim(requested_name)) BETWEEN 1 AND 200),
details text NULL CHECK (char_length(details) <= 500),     -- brand, size, "about 10 boxes"; free text only
normalized_name text GENERATED ALWAYS AS (lower(regexp_replace(btrim(requested_name), '\s+', ' ', 'g'))) STORED,
status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','added','declined')),
resolved_inventory_item_id uuid NULL, -- FK (item, org) → inventory_items; required when 'added'
resolution_note text NULL CHECK (char_length(resolution_note) <= 500),  -- required when 'declined'
requested_by uuid NULL → auth.users ON DELETE SET NULL,
created_at timestamptz NOT NULL DEFAULT now(),
resolved_by uuid NULL → auth.users ON DELETE SET NULL, resolved_at timestamptz NULL,
request_key text NOT NULL, request_hash text NOT NULL,
UNIQUE (organization_id, request_key),
UNIQUE NULLS NOT DISTINCT (organization_id, inventory_location_id, normalized_name) WHERE status = 'open'
CHECK shape: open ⇒ no resolution fields; added ⇒ item set; declined ⇒ note set; resolved ⇒ resolved_at set
```

- **The original description is preserved.** A guard trigger makes `requested_name`, `details`, `inventory_location_id`, `requested_by`, `created_at` and the key immutable. It allows exactly one transition, `open` → `added`/`declined`, which sets only the resolution columns. It refuses DELETE except the org cascade, and the `auth.users` SET NULL. The Admin's words go in `resolution_note`, never over the Staff text.
- **RLS and grants:** RLS on, no client grants; reads and writes go through RPCs only.

**RPCs:**

| RPC | Who | Behavior |
|---|---|---|
| `request_inventory_item(org, loc \| null, name, details, request_key)` | Member | `loc`, when given, must be an active storage location of the org. Duplicates: same key and payload → replay; same key, different payload → `23505`; an **open request with the same normalized name at the same location (or org-wide when no location)** → that request is returned with `duplicate: true`, nothing inserted. Rate limit: 20 per member per hour (`55000`). Writes an `item_requested` location event when `loc` is set. Returns `{requestId, status, duplicate, replayed}` |
| `list_inventory_item_requests(org, status, limit ≤ 50, before)` | Admin | Original name and details, location path, requester display name, age, resolution |
| `resolve_inventory_item_request(org, id, outcome, item_id \| null, add_to_location boolean, note, request_key)` | Admin | `added`: `item_id` must be an **existing active item of the org**. The Admin creates it first through the existing authorized flows (catalog stocking `stock_catalog_vendor_product`, or Owner item creation); this RPC creates nothing. With `add_to_location` and a request location, it assigns the item there (zero row per G1-D1, `product_assigned` event). `declined`: a note is required. Idempotent by key; a second resolution → `55000` "Already resolved". Writes an `item_request_resolved` event when the request has a location |

**Staff surfaces** (mobile-first, one sheet):
- **Entry points:** the empty state and footer of Add items, and Cabinets search: "**Can't find it?** Ask an admin to add it".
- **Sheet:** "What is it?" (prefilled from the search text) and an optional "Anything that helps (brand, size)". The location is shown and prefilled when the sheet is opened from a cabinet. Confirm: **Ask an admin to add "Leukotape P 38 mm"**.
- **Duplicate:** "Already asked by Jamie on 3 Dec · waiting for an admin". No second row is created.
- **Status:** Cabinet Home shows chips for open requests at that location, and for requests resolved there in the last 7 days ("Added · Leukotape P is now here", or "Not added: <note>").
- **Admin:** an **Item requests** list in the Inventory workspace (badge with the open count), with three actions: Link an item · Create item (opens the existing creation flow and returns) · Decline.

**No stock, no count.** Quantities in `details` are free text. Stock is recorded only after the item exists, by count, put-away or Admin opening balance, so the phantom-stock guard (§16) applies normally.

### 17.6 Usability acceptance criteria (gate G5 harness; G8 live)

| # | Criterion | Measure |
|---|---|---|
| UA-1 | Scan to contents | From Staff Home: **2 taps** (Scan, then point), no intermediate screen. At 375 × 667 the first view shows the location name and ≥ 4 item rows with quantities |
| UA-2 | Phone-camera label | Opens Cabinet Home directly when signed in, and after sign-in when not |
| UA-3 | Create a cabinet and print its label | ≤ **4 taps** plus typing the name, from Cabinets to the print dialog |
| UA-4 | Add 3 items to a cabinet | ≤ **7 taps** plus search text |
| UA-5 | Can't find it | Request sent in ≤ **3 taps** from an empty search, name prefilled |
| UA-6 | Put away a delivery | ≤ **5 taps** plus quantity, from the banner to confirmation |
| UA-7 | Plain words | No forbidden term from §17.2 and no price, vendor, cost, budget or invoice field on any Staff screen (lint test plus payload allowlist) |
| UA-8 | Quantity and place | Every item row shows quantity and unit; every location view shows its path; every write button names quantity, unit, item and location (component tests) |
| UA-9 | Accessibility | Targets ≥ 44 × 44; inputs ≥ 16 px; AA contrast; works at 320 px; labelled controls (automated checks in the harness) |
| UA-10 | No lost input | A failed write keeps the sheet open with its values |
| UA-11 | Speed (live) | Cabinet Home is interactive within 2 s of a scan on a mid-range phone on LTE (G8 measurement) |
| UA-12 | First use without help (live) | A Staff member new to the feature completes scan → contents, create + print, add items, put away and a "Can't find it" request without help (G8) |

### 17.7 Effect on earlier sections

§17.3 and §17.4 supersede the navigation, browse and Cabinet Home layout in §9.1–§9.3 where they differ: the Scan tab, contents first, the bottom action bar, Staff vocabulary. §9.4–§9.5 still apply, with the §17.2 words.

### 17.8 Risks specific to the Staff standard

- **R-1:** Tap budgets are design targets measured in the harness. A failure is a G5 finding, not an automatic redesign trigger.
- **R-2:** Item requests add Admin workload during onboarding. The Admin Inventory tab shows the open count as a badge; there are no notifications in 7G.1.
- **R-3 (resolved 2026-12-11):** Staff Workspace v2 is already merged (PR #7), so there is no ordering conflict. 7G.1 extends the merged nav. The stale draft in the other checkout must never be committed over main; that is a housekeeping item for the user.

---

## 18. As built (2026-12-26, §18.4 and §18.5 updated 2026-12-27)

The migration is `20261214120000_phase7g1_staff_locations.sql`; the release procedure is `supabase/release/phase7g1/README.md`. §3 to §17 describe the build, with these differences.

### 18.1 Differences from this specification

| Area | As built | Why |
|---|---|---|
| Request keys (§4.1) | Assign, unassign, rename, re-parent and rule changes take no request key | Repeating them changes nothing, or they are already protected by the version the user saw |
| Restore | Uses the existing `set_inventory_location_active` | A separate function would do the same |
| Location Min/Target list | `list_inventory_location_replenishment_rules` stays for admins | Staff get the setting for each item from Cabinet Home |
| Move destination | The database still accepts any active location; there is no "not stocked here" state | Stock arriving assigns the item, so the state cannot occur |
| Scan | A scanned label opens `/count/<token>`, which replaces itself with Cabinet Home | Printed labels keep their address, and Back does not return to the scanner |
| Scan without a camera | Opens Cabinets with the search ready | The old picker had the same purpose and was removed |
| Confirmations | Shown in the page, not as a toast | A toast covered the action bar on small phones |
| Cabinet Home, for admins | "Open admin details" in the ⋯ menu | Shortest way to replace labels or move stock |
| Removing an item that has keep at least / fill up to on | Staff are told to turn the setting off first | The database message says to ask an admin, but Staff may turn it off themselves (§4.1) |
| Held gain that may be a delivery, or whose stock moved | "Request recount" is the main button; "Approve" is disabled | The database refuses it |

### 18.2 Known limits

- The Admin stock list of a location still shows an item at 0 after it was taken off the location's list. Staff do not see it, and count pages do not include it.
  - Keeping the balance row is expected: rows are never deleted, and its version orders later counts and moves. No quantity is wrong.
  - Showing it unmarked is a minor usability defect: an admin cannot tell "kept here, none left" from "no longer kept here". `list_inventory_workspace_location_stock` (7B.1) does not return the assignment.
  - Recommended follow-up: return the assignment and hide or label those rows. It is not part of this migration.
- Staff Home, which this phase did not restyle, has two small grey texts and one link below the AA contrast target.
- UA-11 (speed on a real phone) and UA-12 (first use without help) can only be checked live. Camera scanning and printing labels from a phone were not exercised; the label route and the print sheet behind them were.
- A Cloudflare preview of a branch uses the production database, and its address is public. The database still checks every caller, and until the migration runs the new screens cannot load there. Changing this is a setting of the hosting project, not of this branch.

### 18.3 Staff standard, measured (gate G5)

On the real screens and server functions with a local database:

| | Target | Measured |
|---|---|---|
| UA-1 first view at 375 × 667 | name and at least 4 items | 4 complete rows with inner shelves and a status on every row |
| UA-3 create a location and print its label | at most 4 taps | 4 |
| UA-4 add 3 items | at most 7 taps | 5 |
| UA-5 "Can't find it?" | at most 3 taps | 2 after the search |
| UA-6 put away | at most 5 taps | 4 |
| UA-9 targets, input size, contrast, sideways scrolling | none failing | none on the Cabinets, Put away and Count screens at 320 and 375 px |
| UA-10 failed save | nothing lost | the sheet stays open with the text; retrying saves once |

UA-7 (vocabulary and no commercial data) and UA-8 (quantity, unit and place on every write button) are tests in `tests/phase7g1-staff-locations.test.ts`.

### 18.4 Test results

Run on 2026-12-27 with the reconciliation rules of §19, on disposable local databases. "Main" is `4ebd998`.

**Environment.** Docker did not respond, so these runs used a local PostgreSQL 18 with a small stand-in for PostgREST. Production is PostgreSQL 17. The suites must be repeated once on the PostgreSQL 17 image and the real PostgREST before the production migration.

| Check | Result |
|---|---|
| 7G.1 behavior suite, with the three exploits, their variants and the controls (§16.9) | pass; it fails on the migration as first reviewed |
| Reconciliation suite (§19.8) | pass |
| 7G.1 concurrency | 41 of 41 scenarios |
| 7G.1 mutation check | 142 of 142 caught |
| Random concurrent use (8 connections, all roles), then stock, ledger, count and approval checks | 38,920 transactions, 0 violations, no deadlock; about 103,000 on the version before §19 |
| Random use against known physical stock: 60 items of 30 units carried between shelves with and without recording it, counted, approved, rejected and settled | 13,970 transactions: no approval raised an item above 30. Two items stood at 31 or 32 for a while through gains of 1 or 2 applied without review (§19.7). The version before §19 recorded 4 items too high (up to 35) in 19,641. Afterwards honest counts and settling brought all 56 used items to the true quantities on every shelf in one round |
| 7G.1 release check: precheck, induced failure, migration, postcheck, rollback to a byte-identical precheck, re-apply, the deployed application's calls, gains already waiting | pass |
| 7G.4 behavior, concurrency and mutation check on the 7G.1 schema | pass; 13 cases; 57 of 60 caught by assertions, 3 by constraints, as at its release |
| All SQL suites | 42 of 47. `phase5a5_…` and `phase5a8b_…` fail identically on main. `admin_order_prep…`, `phase7b5_…` and `phase7f1a_…` fail only on PostgreSQL 18 (its wording of foreign-key errors and its listing of NOT NULL constraints) |
| `npm test`, with the Henry Schein files present | 1194 tests: 1032 pass, 0 fail, 162 skipped |
| Type check, build | pass |

Without the untracked files in `inputs/` and `outputs/`, 16 Henry Schein catalog tests fail, on main as well.

### 18.5 Integration suites

`npm test` skips these; each has its own script. All were run against the 7G.1 schema.

| Suite | Result |
|---|---|
| 7G.1, including the three exploits and settling through the application's own server functions | 13 of 13 |
| 7G.4; 7A.2; 7B.1; 7D | 7 of 7; 7 of 7; 15 of 15; 6 of 6 |
| Invoice review; 5A.10; 6C.3 | 14 of 14; 6 of 6; 13 of 13 |
| 6B.1 | 3 of 4 or 4 of 4 from run to run. One time budget is missed on this stand-in; main misses one too (request context 288 ms) |
| 7B.2; 7B.3; 7B.4; 7B.5; 7C.0; 7C receiving | 9 of 9; 8 of 8; 5 of 5; 8 of 8; 9 of 9; 5 of 5 |
| 6C.4 | 14 of 15. It deletes a posted invoice directly, which the 7E migration refuses. Main fails it too |
| 7E | 3 of 4. The summary at 250,000 lines misses its 500 ms budget on this stand-in. Main misses it too; the figures reconcile |

Expectations changed because 7G.1 changed the rule, not to obtain a pass:

- **7A.2 (SQL suite):** the exact list of fields on the count page gains `unassignedLeftAt` (C10) and `needsEntry` (R-4). Its zero-stock item, and those of the **7G.4** suite, are made by correcting a unit away instead of moving it to another shelf: a shelf that just received the item and was not counted now holds a gain (R-2).
- **7G.4 (SQL suite):** its direct insert of an evaluation also sets `quantity_confirmed`. The mutation script expects six asserted insertions instead of three.
- **7G.1 suite:** scenarios X3, X4 and X10 end by settling both shelves, and five controls (OK1, OK2, OK7 to OK9) approve a gain as new stock with a reason, because the item is recorded elsewhere.
- **7A.2:** any member may issue a label, so the refusals are now checked with an outsider and another organization's owner. A scanned label also returns the location's path.
- **7B.1:** an admin may now manage locations, labels and moves. The test keeps what is still refused: adjusting quantities, and items and categories. It still checks that nothing changed.
- **7D:** an admin may now set keep at least / fill up to, and move stock. The refusals are checked with another organization's owner and with Staff. The fixture lists its items at their locations, as the migration does. The timestamp check accepts fewer than six decimals.

## 19. Reconciling the same stock at two places (approved by the user 2026-12-27)

### 19.1 Problem

§16 protects against stock that is still in, or just left, Unassigned. The same error exists between two shelves. With 15 units recorded as 5 at A and 10 at B, all of them standing at A, a count finds 10 more at A and 10 fewer at B. Before this section, an admin could approve A alone (total 25), or reject B and approve A (total 25 for good). A gain of 1 or 2 at A was applied without any review.

**Rule:** a gain is never approved on its own while the same item is missing elsewhere without an explanation, and the database never guesses that explanation from quantities. Stock recorded elsewhere is, on its own, no reason to hold or block a gain.

### 19.2 The rules

| # | Rule | Where |
|---|---|---|
| **R-1** | **A counted loss is unsettled until it is dealt with.** It is settled by its approval, or by a later count there that was applied and whose number was stated. Rejection, replacement by a new count, saving the expected number again, and a later higher count that is itself refused settle nothing. It also ends, for good, once the place had no more on record than was counted (a correction, or the stock was moved out). There is no time limit. Stock moved out of a place in doubt takes the doubt along until it is counted where it went, or nothing is left there; the same holds for Unassigned, which ends when it was once empty. **Moving or archiving such stock into Unassigned does not hide it:** while it is there, no gain of the item can be approved, also not as additional stock. While a later higher count there waits for review, the loss is still unsettled: that count is decided first. **There is no exception** (user decision 2026-12-27): when both places were counted short and both have a newer, higher count waiting, neither gain can be approved on its own, whatever reason is given. §19.10 has the ways out | `inventory_open_loss_places` |
| **R-2** | **Rule `M`.** A gain of any size is held when an unsettled loss of the item exists elsewhere, when the counted place is in doubt itself, by its own loss or by stock moved there from such a place (a higher count does not settle it without an admin), or when another place received the item in the last 30 days (from Unassigned, from the counted place, or by a correction) and has not been counted since | `inventory_count_review_evaluate` |
| **R-3** | **A held gain needs an answer when the item is recorded elsewhere**, or was found missing elsewhere in the last 30 days: the same stock (R-5), or new stock with a reason of at least 10 characters. While a loss is unsettled, "new stock" is refused as well. The decision stores the places and quantities on record at that moment (`recorded_elsewhere`), read by the database, with any count there in the last 30 days that found less and was never approved (`shortCount`: the lowest one still below what is on record), even when a later count settled it. The screen shows the same, and says when approving a gain settles an earlier short count of the same place (`doubtHere`) | `tg_guard_inventory_count_gain`, `tg_check_inventory_count_gain_decision` |
| **R-4** | **Stated quantities.** `quantity_confirmed` is true when the counter entered or confirmed the number (a changed number always is), false when there was an open question and the expected number was saved without confirming it, and null for ordinary unchanged lines. False settles nothing. It is an attestation, not proof; the count session holds who and when | `inventory_count_entry_needed`, `inventory_count_confirmation` |
| **R-5** | **Settling both sides.** An admin matches held gains to counted losses of the same item at other places, in one transaction, losses first. The losses are waiting, or were applied in the last 30 days and are not used up. Rejected and replaced losses never qualify. The gains may not exceed the losses. An applied loss is also reduced by every gain applied since then, at any place, that was not matched to a loss, because that gain may have been the same stock. The organization total therefore never rises above what it was before the losses | `reconcile_inventory_count_lines`, `inventory_count_relocations` |

Rule `U`, stale counts (D9-3), the different-admin rule with the flagged single-admin exception, expected versions, all-or-nothing and replay apply to every one of these decisions unchanged. `count-review-v2` keeps its name; it was never released without rule `M`.

### 19.3 What the admin sees

A gain that needs an answer shows **"Where did it come from?"** in place of Approve:

- **Another place** lists the counted losses that can explain it. Choosing them settles both sides.
- **New stock** asks for the reason, and names where else the item is recorded.
- **Not sure yet** leaves the count waiting and explains which place to recount. It writes nothing: an unanswered count is already on record as waiting, and stays there.

Settled matches and new-stock approvals each have a history. Rejecting a loss warns that the stock stays in question until the place is counted again.

### 19.4 What Staff see

Nothing changes for an ordinary count. Only an item with an open question starts empty, with "enter what you see": a place with an unsettled loss, a gain here that is waiting or was sent back, or stock that arrived here while a gain is waiting elsewhere.

### 19.5 What is stored

Everything that can be derived from the count, decision, ledger and transfer records is derived. Two facts cannot be, and one is kept as evidence:

| Stored | Why it cannot be derived |
|---|---|
| `inventory_count_line_evaluations.quantity_confirmed` | Whether a person stated an unchanged number |
| `inventory_count_relocations` (append-only) | That an admin judged a loss and a gain to be the same stock. Equal quantities do not show it |
| `inventory_count_line_decisions.recorded_elsewhere` | What the database had on record elsewhere when it was decided. The screen shows the same list as of when the review was opened |

### 19.6 Locks

No new kind of lock. The settling function locks the item row first, as every stock change does, and then calls the 7G.4 decision function. Within one decision, `decide_inventory_count_lines` now orders an item's losses before its gains.

### 19.7 What remains

1. **A small gain with nothing against it** (+1 or +2, no unsettled loss, no uncounted arrival) is still applied without review, as under 7G.4: under 3 per item, place and 30 days. If the stock came from a shelf nobody has counted, the total is that much too high until that shelf is counted.
2. **Both answers are a person's judgment.** If "new stock" is wrong and the other shelf has not been counted, the total is too high until it is. If a gain is matched to the wrong loss, the total stays within what it was before the losses, but can be too high until the right shelf is counted. The choice, places and reviewer are on record.
3. **An unchanged count is weak evidence.** Saved at a place before any question exists, it counts as having checked recent arrivals there.
4. **More waiting.** After a put-away to B, a small gain at A waits until B is counted, for up to 30 days. A shelf counted short by mistake and then counted one higher than recorded waits for an admin too.
5. **A gain larger than the losses** cannot be split across the two answers. Approve the loss on its own, then the whole gain as new stock with a reason that says which part is new, or recount.
6. **Older losses** rejected before 7G.1 become open questions again if the shelf still has more on record than was counted.
7. A match needs an empty Unassigned for that item, as every gain does.
8. **A gain in between uses up a loss.** After an unmatched gain elsewhere, even an unrelated +1, a loss that was already applied explains that much less. The remaining answer is "new stock" with a reason, or a recount.
9. **The owner's corrections are taken at their word.** Correcting B down and C up, instead of recording a move from B to C, settles B without putting C in doubt. A correction carries the time its request began. If it had to wait for another request on the same item, it can be read as earlier, and a doubt can end too early. That takes two requests on one item in the same moments.
10. **Two places in doubt that both really hold more** need the owner (§19.10). Until then both gains stay waiting and the recorded total is too low.
11. Several gains of one item sent in one "new stock" request can be refused because of the order they are decided in. Nothing is written, and the screen sends one at a time.
12. If Unassigned is never empty after stock in doubt went into it, every shelf that gets the item from there is asked for its number once, and "additional stock" stays refused for that item until Unassigned was empty once.
13. **A typed number settles a loss, also when it equals the record.** That is the recount the rule asks for. It is stored with who and when, and whoever decides the gain is shown the earlier short count. If the typed number is wrong, the total is wrong until the next count.

### 19.8 Tests

`supabase/tests/phase7g1_count_reconciliation_behavior.sql` covers each scenario in the user's brief and checks, for each, the organization total, every place's balance, a rebuild of the balances from the ledger, the decisions, and that a refusal changes nothing. Races s32 to s41 cover different admins on different lines, settling against counts, moves and rejections. Results: §18.4.

### 19.9 Review of this section

An independent adversarial review (verdict C) found four problems, and its re-review two more. All are fixed above and covered by tests:

| Finding | Fix |
|---|---|
| A loss could explain two gains: one approved as new stock, then another matched to the loss. 27 on record, 17 real, 15 before the loss | R-5: unmatched gains since an applied loss reduce it (scenarios ONCE, BITS, EACH) |
| A higher count at B, itself refused, settled B's loss | R-1: only an applied count settles (HIGH, WAIT, OWNUP) |
| Doubt that went through Unassigned never ended, and a corrected loss came back with the next delivery | R-1: it ends for good once the place, or Unassigned, held no more than was counted (AFTER, THRU) |
| Found in the re-review of these fixes: an approval was refused for a doubt that had ended, because the guard ran before the ledger row existed | The guard runs after the row is written (SELFEND) |
| Found in the re-review: while a newer count at B waited, A could be approved without B being mentioned | That count is decided first (HIGH, NEXT). The review's proposal to let two such places through was rejected by the user (§19.10, BOTH) |
| The two history checks slowed down steeply: 26 s for 2,000 moves and 1,000 counts of one item | One pass over the item's history in order (`inventory_item_history`): 10 ms for 3,300 events |

Final verdict: **B, approve with non-blocking notes.** Of its three notes, the source dialog now says which count to decide first, and the order within one "new stock" request is in 19.7. The third, an exception for two places in doubt, was rejected and removed (§19.10).

### 19.10 Two places in doubt: no exception (user decision 2026-12-27)

A reason written by an admin does not establish that more stock exists. A gain is therefore never approved on its own while another place has an unsettled loss of the item, also when both places are in doubt. Settling a gain together with a loss (R-5) stays possible while a third place is open: it cannot raise the total above what it was before the losses.

The reviewer's scenario: 5 at A and 10 at B on record, all 15 at A. A counted 2 and B counted 0, both rejected. Then B counted 13 and A counted 15, both waiting.

| | With the exception | Now |
|---|---|---|
| "New stock" for A | accepted, 25 on record | refused, 15 on record |
| "New stock" for B, both together, plain approval, any admin or the owner | could be accepted | refused |
| B saved unchanged | settled nothing | settles nothing |
| B counted again: 0 | matched | matched: A and B settled together, 15 on record |

The refusal and the review screen name every place to check. **Ways out**, none of which is new:

1. **Count again.** A place counted lower is a loss an admin decides or matches. A place whose typed number is the recorded one is settled. The other place is then decided on its own.
2. **Both really hold more.** Counting cannot settle that, so the owner uses the existing correction (owner only, on the ledger with a reason) to bring one place to its verified number, and the place is counted once more. The correction alone settles nothing. The other gain is then decided as usual.

Every count, rejection and replacement stays on record. The rule-`M` hold for a place in doubt itself (R-2) was added with this decision: before it, a typed count of 11 against 10 on record was applied by itself and settled the loss.

**The review of this change found another way round the rule** (verdict C): an admin moved B's 10 to Unassigned, or archived B into it, and approved A as additional stock: 25 on record, 15 real. Fixed: Unassigned counts as a place in doubt while such stock is in it (PARK, SHUT). The ways out are to put the stock away and count that place, or the owner's correction of Unassigned. The same review led to the notes about earlier short counts, and to holding a higher count at a place that received such stock (MOVEUP).

**Removing an invoice does not end a doubt** (second check, verdict B, one point to fix). R-1 rebuilds what was on record from today's balance and the ledger, and removing a posted invoice deletes its receipt from the ledger. If that delivery had been put away before, Unassigned seemed to have been empty in between, and its doubt ended. Now a trigger on `inventory_adjustments` keeps the removed receipt (`receipt_removed` in the location history: quantity, when received, when removed), and `inventory_item_history` reads it. `delete_invoice_internal` itself is unchanged. Scenarios INVA and INVB, with real posted invoices. Removals from before the migration were not kept.

**Final verdict: B, approve, no finding open** (migration `a78b585c…`). Still outstanding: PostgreSQL 17 and real PostgREST.
