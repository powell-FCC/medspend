# Phase 7G.4: Counts & Reconciliation — Implementation Specification

- **Status:** IMPLEMENTED on branch `feature/inventory-count-review-7g4` (one PR; not merged, not deployed). The specification below is kept as approved; §13 lists every place the build differs from it, and why. §4 carries the approved post-review refinement R3.1 (2026-12-09): a rejection never restarts the cumulative guard, and an approval restarts only its own direction.
- **Governing record:** `phase7g0-inventory-operating-model-adr.md` (Phase 7G.0 FINAL — APPROVED, 2026-12-07), §9–10 and D-1/D-2/D-3.
- **Baseline:** `powell-FCC/medspend` main `1e3c59f`. All file and function references below were read at that commit.
- **Build location:**
  - branch `feature/inventory-count-review-7g4` from main;
  - one migration, `supabase/migrations/20261208120000_phase7g4_inventory_count_review.sql`;
  - release folder `supabase/release/phase7g4/`.

## 0. Goal and boundaries

- **Goal:** stop any counter (Staff or Admin) from changing stock by a material or unexplained amount without review by a different Admin, while ordinary small corrections keep applying instantly.
- **Locations:** built on today's **flat** `inventory_locations`. Every new row is keyed by `inventory_location_id`, with no name- or flatness-dependent logic, so 7G.1 nesting needs no rework.
- **Unchanged:** QR labels, `/count` routes, the countable-item rule, balance versioning, staleness, idempotency hash and Unassigned rules. Every other quantity path (moves, adjustments, invoice posting and removal, 7D) is untouched.

---

## 1. Database schema

### 1.1 `inventory_count_line_evaluations`

The evaluation record: exactly one per count line submitted after 7G.4, append-only.

| Column | Type | Notes |
|---|---|---|
| `id` | uuid PK | `gen_random_uuid()` |
| `organization_id` | uuid NOT NULL | FK `organizations` ON DELETE CASCADE |
| `count_line_id` | uuid NOT NULL | **UNIQUE** |
| `count_session_id` | uuid NOT NULL | |
| `inventory_item_id` | uuid NOT NULL | |
| `inventory_location_id` | uuid NOT NULL | |
| `submitted_at` | timestamptz NOT NULL | = session `submitted_at` (`clock_timestamp()` at submit) |
| `counted_by` | uuid NULL | FK `auth.users` ON DELETE SET NULL |
| `counter_role` | `org_role` NOT NULL | role at submission (owner/admin/staff) |
| `system_quantity` | numeric NOT NULL | = line `previous_quantity` (CHECK ≥ 0) |
| `counted_quantity` | numeric NOT NULL | = line `counted_quantity` |
| `delta` | numeric NOT NULL | CHECK `delta = counted_quantity − system_quantity` |
| `outcome` | text NOT NULL | CHECK in (`auto_applied`, `held`) |
| `rule_version` | text NOT NULL | `'count-review-v1'` |
| `rule_codes` | text[] NOT NULL | subset of {L1, L2, Z, G, O, CL, CG}. Empty ⇔ `auto_applied` (CHECK) |
| `prior_loss` / `prior_gain` | numeric NOT NULL | cumulative inputs (§4), ≥ 0 |
| `window_start` | timestamptz NOT NULL | `submitted_at − 30 days` |
| `loss_reset_at` | timestamptz NULL | latest `decided_at` of an **approved loss** line for the item×location, or NULL (R3.1) |
| `gain_reset_at` | timestamptz NULL | latest `decided_at` of an **approved gain** line for the item×location, or NULL (R3.1) |
| `prior_line_ids` | uuid[] NOT NULL | the evaluated lines that formed `prior_*` (each nonzero; unchanged recounts add nothing) |
| `counter_note` | text NULL | ≤ 500 chars |
| `location_label_snapshot` | text NOT NULL | location name now. 7G.1 writes the path. The column name is deliberately not "name" |
| `applied_adjustment_id` | uuid NULL | Set at insert for `auto_applied` (the existing `physical_count` row); NULL for `held`. FK `inventory_adjustments(id)` |
| `created_at` | timestamptz NOT NULL DEFAULT now() | |

Constraints:
- **FKs:**
  - `(count_line_id, inventory_item_id, inventory_location_id)` → `inventory_count_lines(id, inventory_item_id, inventory_location_id)` (existing unique index `inventory_count_lines_identity_uq`), ON DELETE CASCADE;
  - `(count_session_id, organization_id, inventory_location_id)` → `inventory_count_sessions(id, organization_id, inventory_location_id)` (existing `inventory_count_sessions_identity_uq`), ON DELETE CASCADE;
  - `(inventory_item_id, organization_id)` → `inventory_items` ON DELETE CASCADE;
  - `(inventory_location_id, organization_id)` → `inventory_locations`.
- **CHECKs:**
  - `outcome = 'auto_applied'` ⇔ `cardinality(rule_codes) = 0` ⇔ `applied_adjustment_id IS NOT NULL`;
  - `delta <> 0 OR outcome = 'auto_applied'`.
- **Indexes:**
  - `(organization_id, inventory_item_id, inventory_location_id, submitted_at DESC) WHERE outcome = 'auto_applied'` (cumulative);
  - `(organization_id, submitted_at DESC, id) WHERE outcome = 'held'` (queue);
  - `(inventory_location_id) WHERE outcome = 'held'` (archive guard, count page).

### 1.2 `inventory_count_line_decisions`

The decision record: at most one per held line, append-only.

| Column | Type | Notes |
|---|---|---|
| `id` | uuid PK | |
| `organization_id` | uuid NOT NULL | FK CASCADE |
| `evaluation_id` | uuid NOT NULL | **UNIQUE**; FK → evaluations ON DELETE CASCADE |
| `count_line_id` | uuid NOT NULL | **UNIQUE** (a second guard against double decisions) |
| `inventory_item_id`, `inventory_location_id` | uuid NOT NULL | Denormalized; composite FK to the evaluation identity |
| `decision` | text NOT NULL | CHECK in (`approved`, `rejected`, `superseded`) |
| `decided_by` | uuid NULL | FK `auth.users` ON DELETE SET NULL. For `superseded`, the later counter |
| `decided_at` | timestamptz NOT NULL | `clock_timestamp()` |
| `reason` | text NULL | ≤ 500. **Required (≥ 10) when `exceptional_self_approval`** |
| `exceptional_self_approval` | boolean NOT NULL DEFAULT false | CHECK: true only when `decision = 'approved'` |
| `superseded_by_line_id` | uuid NULL | Required ⇔ `decision = 'superseded'` |
| `applied_adjustment_id` | uuid NULL | Required ⇔ `decision = 'approved'`; FK `inventory_adjustments(id)`; UNIQUE |
| `balance_before` / `balance_after` | numeric NULL | Location balance at application. Required ⇔ `approved`; CHECK `balance_after = balance_before + applied_delta`, `balance_after ≥ 0` |
| `applied_delta` | numeric NULL | = evaluation `delta`. Required ⇔ `approved` |
| `request_key` | text NULL | ≤ 200. Required for approved/rejected; NULL for superseded |
| `request_hash` | text NULL | sha256 hex; required with `request_key` |
| `created_at` | timestamptz NOT NULL DEFAULT now() | |

- **Index:** `(organization_id, request_key) WHERE request_key IS NOT NULL` (non-unique: one batch key covers many rows).
- **Index:** `(organization_id, inventory_item_id, inventory_location_id, decided_at DESC) WHERE decision = 'approved'` (checkpoint lookup; rejections are never checkpoints, R3.1).
- A trigger enforces that the referenced evaluation has `outcome = 'held'`.

### 1.3 Derived review state (no stored status column)

| State | Definition |
|---|---|
| `legacy` | count line with no evaluation (submitted before 7G.4; was applied) |
| `auto_applied` | evaluation outcome `auto_applied` |
| `pending` | evaluation `held`, no decision |
| `approved` / `rejected` / `superseded` | the decision row |

An internal SQL function `inventory_count_line_review_state(line_id)` and a view-free join pattern are used by every read, so the state rule lives in one place.

### 1.4 The four preserved records

| Record | Where | Written |
|---|---|---|
| Observation | `inventory_count_lines` (unchanged, immutable) | submit |
| Evaluation (rule version, codes, cumulative inputs, note) | `inventory_count_line_evaluations` | submit |
| Decision | `inventory_count_line_decisions` | decide / supersede |
| Applied adjustment | `inventory_adjustments` (`physical_count`, `inventory_count_line_id`) | submit (auto) or approval |

`inventory_adjustments_count_line_uq` (existing) guarantees **at most one applied adjustment per line, ever**.

### 1.5 Immutability, RLS and grants (pattern of 7A.2 and 7C)

- **Guard trigger** `tg_guard_inventory_count_review_history` on both tables, BEFORE UPDATE OR DELETE:
  - **DELETE** is allowed only when the organization no longer exists, or the line or evaluation parent no longer exists (cascade).
  - **UPDATE** is allowed only for the FK action `counted_by`/`decided_by` → NULL with every other column unchanged. This is the 7C lesson: auth-user deletion must keep working.
  - Everything else raises `42501`.
- **Access:**
  - RLS enabled, **no policies**;
  - `REVOKE ALL … FROM PUBLIC, anon, authenticated, service_role`;
  - `GRANT SELECT … TO service_role`;
  - clients read only through RPCs.
- **Function grants:** every new internal function is revoked from `PUBLIC, anon, authenticated`. Every new client RPC is `REVOKE … FROM PUBLIC, anon; GRANT EXECUTE … TO authenticated`.

### 1.6 Location archive guard

`tg_guard_inventory_location` (7A.1) gains one clause: refuse `active → false` while any **pending** line exists at the location ("Resolve N counts awaiting review at {name} before archiving it", `55000`). It is a trigger, so it also covers 7G.1's future `archive_inventory_location`.

---

## 2. Role permissions

| Capability | Owner | Admin | Staff | Other org / removed / non-member | Anon |
|---|---|---|---|---|---|
| Open count page, submit count (unchanged gate `is_org_member`) | ✔ | ✔ | ✔ | ✘ | ✘ (grant) |
| `preview_inventory_count` | ✔ | ✔ | ✔ | ✘ | ✘ |
| Own counts held by the rules | yes | yes | yes | — | — |
| See "Under review" on the count page | ✔ | ✔ | ✔ (no counter identity, no reason) | ✘ | ✘ |
| `list_inventory_count_review_queue`, `get_inventory_count_review_summary` | ✔ | ✔ | ✘ | ✘ | ✘ |
| Approve a line submitted by someone else | ✔ | ✔ | ✘ | ✘ | ✘ |
| Approve own line | only via the **single-Admin exception** (§5.3) | same | ✘ | ✘ | ✘ |
| Reject (own or other) | ✔ | ✔ | ✘ | ✘ | ✘ |
| Count history and session detail (existing gate `is_org_admin`) | ✔ | ✔ | ✘ | ✘ | ✘ |

- **DB checks:** `is_org_member` / `is_org_admin`, both of which require `active = true`.
- **Server checks:**
  - new `src/inventory/member-access.ts` exporting `assertInventoryAdmin` (owner or admin, active), used by the new review server functions;
  - the existing `assertInventoryOwner` stays on 7B owner paths and is untouched in 7G.4.

---

## 3. Count submission and holding rules

### 3.1 RPC changes

| Function | Change |
|---|---|
| `submit_inventory_count` | **DROP the 4-arg signature and CREATE a 5-arg one** with `_line_notes jsonb DEFAULT NULL` (an object `{ "<itemId>": "note" }`). The old app calls with 4 named args, which PostgREST resolves to this function (precedent: 7D `move_inventory_stock`). Re-grant. Supabase will show its "destructive operation" prompt, which is expected |
| `inventory_count_summary` (internal) | Additive keys: `appliedCount`, `heldCount`, `differenceCount`, `heldItems[]`. **`changedCount` becomes applied non-zero lines only**, so the old app's "Adjusted" tile stays truthful during the deploy window. `differenceCount` carries the observed number (`= session.changed_count`) |
| `inventory_count_replay` | Unchanged logic; returns the new summary |
| `get_inventory_count_location` | Each item gains `underReview` (bool) and `underReviewSince`; the location gains `pendingReviewCount`. Purely additive JSON |
| `list_inventory_count_history` | **DROP and CREATE** with one extra output column `review_summary jsonb` `{autoApplied, pending, approved, rejected, superseded, legacy}`. `correction_summary` now aggregates **applied** changes only (auto-applied + approved lines). `changed_count` and the `_changed_only` filter keep "observed differences" semantics, documented in the UI as "Differences found" |
| `get_inventory_count_session` | Each line gains `review: {state, ruleCodes, ruleVersion, priorLoss, priorGain, counterNote, decision{…}, appliedAdjustmentId}`; the session gains `reviewSummary`. Additive |

### 3.2 `submit_inventory_count` algorithm

Changes from today are in **bold**.

1. Auth, key, location, line parsing and the hash: **byte-identical to 7A.2**. The hash is computed over item, version and quantity only; **notes are not part of the hash**, so a replay with different notes returns the original summary.
2. **Validate `_line_notes`:** an object; keys are item ids present in `_lines`; values are strings ≤ 500 characters after trimming. Otherwise `22023`.
3. Idempotency pre-check, then lock items (`ORDER BY id FOR UPDATE`) and the location `FOR UPDATE`, then the idempotency re-check and the staleness check. Unchanged.
4. Compute `_changed` (observed). Set `_submitted_at := clock_timestamp()`. Insert the session. Unchanged.
5. **Read the caller's role** from `organization_memberships` (active), which is already implied by the check.
6. For each line in item-id order:
   1. insert the count line (unchanged);
   2. **supersede:** for every *pending* evaluation of the same item and location (from earlier sessions), insert a decision `superseded`, with `decided_by = caller` and `superseded_by_line_id = this line`;
   3. **evaluate:** `inventory_count_review_evaluate(org, item, location, s, c, _submitted_at)` → `(held, codes, prior_loss, prior_gain, window_start, loss_reset_at, gain_reset_at, prior_line_ids)` (§3.3, §4);
   4. **if auto:** existing behavior. `inventory_apply_balance_delta(d)`, insert the `physical_count` adjustment, **insert the evaluation `auto_applied` with `applied_adjustment_id`**;
   5. **if held:**
      - `inventory_apply_balance_delta(org, item, location, 0)`: version bump only, no quantity change and **no adjustment row**, so any other open count page goes stale;
      - insert the evaluation `held` with `applied_adjustment_id NULL`.
7. Return the summary.

**Removed-member, other-org and anon refusals are unchanged.**

### 3.3 Rule function `inventory_count_review_evaluate` (internal, STABLE, `count-review-v1`)

Inputs: `s` (system at submit), `c`, `d = c − s`, and the cumulative terms from §4. All arithmetic is exact `numeric`, with no rounding. Codes are evaluated independently, and the line is held if any code fires:

| Code | Condition |
|---|---|
| L1 | `d < 0 AND −d >= 3` |
| L2 | `d < 0 AND −d >= 2 AND −d >= 0.25 * s` |
| Z | `c = 0 AND s >= 2` |
| G | `d > 0 AND d >= 3` |
| O | `s = 0 AND c > 0` |
| CL | `d < 0 AND (−d + prior_loss) >= 3` |
| CG | `d > 0 AND (d + prior_gain) >= 3` |

- `d = 0` → no codes → `auto_applied`. Zero-delta lines are still evaluated rows, so cumulative logic has one uniform source.
- Rules apply to **every counter role**; `counter_role` is recorded but never consulted by the rule.
- **Preview uses the same function** (§3.4), so there is one implementation of the rule.

### 3.4 `preview_inventory_count(org, location, lines jsonb)`

- **Access:** member-only, read-only, no locks, no writes.
- **Validation:** the same as submit except the version check (returns `stale: true` instead of raising).
- **Returns:** per item `{predictedOutcome, ruleCodes}` plus `heldCount`. The UI labels it a prediction.
- **Authority:** submit is the only authority. A prediction can differ if stock moves between preview and submit, and the UI then shows the actual result from the summary.

---

## 4. Cumulative discrepancy protection (precise definition)

For a candidate line with item `i`, location `l`, organization `o` and submission time `t` (the session's `submitted_at`):

- `W = t − interval '30 days'`. The window is **exclusive** at `W` and inclusive up to `t`.
- **Checkpoints (R3.1, approved post-review refinement of D-2/D-3, 2026-12-09):**
  - `R_loss` = the greatest `decided_at` over `approved` decisions for (`o, i, l`) whose evaluated `delta < 0`, or NULL.
  - `R_gain` = the same over approved lines with `delta > 0`, or NULL.
  - **Rejections never reset**, whoever rejects (the counter, another Admin, the only Admin). A rejected line changed no stock and is never in P.
  - Superseded decisions **do not** reset.
  - An approval resets **only its own direction**: the approver reviewed that loss (or gain) with its earlier same-direction history in front of them, not the other direction. The flagged single-Admin exceptional approval is an approval and behaves the same way.
  - *Before R3.1* a single `R` over approvals **and rejections** reset both directions. The PR #32 review showed one Admin could reject their own held line and restart the guard indefinitely (19 → 12 in four cycles), contradicting D-3.
- `P` = evaluations `e` where all of the following hold:
  - `e.organization_id = o AND e.inventory_item_id = i AND e.inventory_location_id = l`;
  - `e.outcome = 'auto_applied'`;
  - `e.submitted_at > W AND e.submitted_at < t` (strictly earlier sessions);
  - `(e.delta < 0 AND (R_loss IS NULL OR e.submitted_at > R_loss)) OR (e.delta > 0 AND (R_gain IS NULL OR e.submitted_at > R_gain))`;
  - `e.rule_version LIKE 'count-review-v%'`. Legacy lines from before 7G.4 have no evaluation and are excluded by construction.
- `prior_loss = Σ_{e∈P} greatest(0, −e.delta)`; `prior_gain = Σ_{e∈P} greatest(0, e.delta)`.
  - Sums are **gross and directional**: a gain never offsets a loss.
- **Stored** on the evaluation: `prior_loss`, `prior_gain`, `window_start = W`, `loss_reset_at = R_loss`, `gain_reset_at = R_gain`, `prior_line_ids`.

### Scope and properties

- **Scope is item × exact location.** It is not per counter (several people cannot split a loss between them) and not rolled up (7G.1 nesting keeps the same leaf semantics).
- **Approved lines are not in P**, since they are not `auto_applied`. Their decision closes the earlier lines of the same direction instead.
- **Rejected lines** changed no stock, are not in P and **reset nothing** (R3.1). The earlier auto-applied lines keep counting until they leave the window.
- **Pending lines** are not in P. A later count supersedes them.

### Worked examples (no reviews in between)

- **Steady small losses:** t1 20→19 (auto, P = ∅, prior 0) · t2 19→18 (auto, prior_loss 1, CL: 2 < 3) · t3 18→17 (prior_loss 2, CL: 3 ≥ 3 → **held**).
- **Reset after an approved loss:** another Admin approves t3. Then t4 17→16 has no earlier losses after `R_loss` → auto.
- **No reset after a rejection:** an Admin (even the counter) rejects t3 instead. Then t4 18→17 still has prior_loss 2 → **held** (CL). Repeating reject-and-recount never moves stock.
- **Directional:** two small gains auto-apply, then a loss of 3 is approved. A later +1 still has prior_gain 2 → **held** (CG); a later −1 has prior_loss 0 → auto.
- **Window expiry:** t1 at day 0 −1, t2 at day 29 −1, t3 at day 31 −1. At t3, W = day 1, so P = {t2}, prior_loss 1, CL 2 → auto.

### Concurrency

The cumulative read runs **after** submit has locked every counted item row `FOR UPDATE` and the location `FOR UPDATE`. Every writer of evaluations or decisions for (`i, l`) is either:
- `submit_inventory_count`, which takes the same item lock and the same location lock; or
- `decide_inventory_count_lines`, which takes the item lock first (§6).

Under READ COMMITTED each statement takes a fresh snapshot, so the reads see every committed row and no relevant row can commit until this transaction ends. Two counts of the **same item at different locations** do not affect each other's P, but both take that item lock, so they still serialize.

---

## 5. Admin approval and the single-Admin exception

### 5.1 RPCs

**`list_inventory_count_review_queue(org, location NULL, limit 1..200, cursor)`** (owner/admin)
- Returns pending lines, newest first, grouped client-side by location.
- Each row has: item (name, SKU, unit), location (id, label), system, counted, delta, % of system, rule codes, counter (display name and role), submitted at, counter note.
- It also returns:
  - `isOwnSubmission`;
  - `exceptionEligible`, true when own and the caller is the only active owner/admin;
  - the current balance;
  - `projectedAfterApproval = current + delta`;
  - the last 5 movements for the item there, from the existing 7B.3 sources and with no prices.

**`get_inventory_count_review_summary(org)`** (owner/admin)
- Returns `{pending, pendingLocations, exceptionalApprovalsLast90d}` for the tab badge.

**`decide_inventory_count_lines(org, line_ids uuid[], decision text, reason text, exceptional boolean DEFAULT false, request_key text)`** (owner/admin)
- `decision` is `'approve'` or `'reject'`.
- `line_ids` holds 1–200 distinct ids.
- **All-or-nothing.**

### 5.2 Decide algorithm

1. **Auth:** `is_org_admin(org, auth.uid())`, else `42501`.
2. **Validate:**
   - `decision`;
   - `reason` ≤ 500 characters;
   - `request_key` 1–200 characters;
   - `exceptional` true only with `decision = 'approve'`, and then the reason must be ≥ 10 characters.
3. `request_hash = sha256(org | decision | exceptional | btrim(reason) | sorted line_ids)`.
4. **Replay:** if decisions exist with (`org, request_key`):
   - same hash → return the stored outcome with `replayed: true`;
   - otherwise → `23505` "key already used for a different decision".
5. **Load the lines** with their evaluations; every id must belong to `org` and be `held`, else `P0002` (same message for foreign ids).
6. **Lock** the distinct items `ORDER BY id FOR UPDATE`, then the distinct locations `ORDER BY id FOR UPDATE`.
7. **Re-check the replay** (a concurrent identical request may have committed while waiting).
8. **Check each line is still pending** (no decision row). If any is not, refuse with `55000` listing items and their current state ("already approved by X", "superseded by a later count").
9. **Authority, per line** (approve only):
   - If `counted_by = auth.uid()`:
     - require `exceptional = true`;
     - require that **no other** active membership with role in (owner, admin) exists for `org` (`SELECT count(*) … WHERE active AND role IN ('owner','admin') AND user_id <> auth.uid()` = 0);
     - otherwise `42501` "Another administrator must approve your own count" / "Exceptional approval is available only when you are the organization's only administrator".
   - If `counted_by <> auth.uid()` or is NULL (deleted user): `exceptional` must be false ("Exceptional approval applies only to your own counts").
   - **Rejection** has no authority restriction beyond Admin.
10. **Location active**, per line (approve only); else `55000` "Restore {location} first". This is unreachable under the archive guard but kept as a belt-and-braces check.
11. **Apply, per approved line, in (item id, line id) order:**
    - read the current balance `b` (locked by the primitive);
    - require `b + delta ≥ 0`, else `55000` "Recount needed: {item} now has {b}; approving would go below zero" (whole batch rolls back);
    - `inventory_apply_balance_delta(org, item, location, delta)`;
    - insert the `inventory_adjustments` row: `reason 'Physical count'`, `source_type 'physical_count'`, `inventory_count_line_id = line`, `created_by = auth.uid()` (approver), `created_at = clock_timestamp()`, org-level previous/new from the primitive's result;
    - insert the decision `approved` with `applied_adjustment_id`, `balance_before = b`, `balance_after = b + delta`, `applied_delta = delta`, `exceptional_self_approval`, `reason`, `request_key/hash`.
12. **Per rejected line:** insert the decision `rejected`; no stock change.
13. Return `{decided: n, approved: [...], rejected: [...], replayed: false}`.

### 5.3 Single-Admin exception: rules and audit

- Eligible only when the caller is the **sole** active owner/admin at decision time, evaluated under the transaction's snapshot.
- A concurrent promotion of a second Admin committing in the same instant is tolerated. The decision is still flagged and auditable, and this residual is documented.
- **Always recorded:** `exceptional_self_approval = true`, the reason, the approver (who is also the counter) and the time.
- Listed in the queue's "Exceptional approvals" history (summary count, 90 days) and in session detail with an **Exceptional** badge.
- **FC Cincinnati today:** effectively single-Admin (the memory records no legitimate admin). The owner can approve Staff counts normally; the owner's own held counts need the exception path.

---

## 6. Atomic adjustment application

- **One transaction:** the decision row, balance change, version bump, org total and ledger row commit together or not at all. The deferred 7A.1 invariant (`quantity = SUM(balances)`) is re-checked at commit.
- **Delta semantics:** approval applies the observed delta (`c − s`), not the absolute `c`. Movements recorded between submission and approval are preserved. Example: held 17→0; later an Admin move takes 2 out (balance 15); approval of −17 is refused ("Recount needed").
- **Exactly once:**
  - the unique `inventory_adjustments(inventory_count_line_id)`;
  - unique `decisions(count_line_id)` and `(evaluation_id)`;
  - the pending re-check under lock;
  - request-key replay.
- **Invoice-removal checkpoint:**
  - Held lines create no `physical_count` row, so they create no checkpoint.
  - An approved line's row has `created_at` = approval time, so it becomes a checkpoint from then.
  - `delete_invoice_internal` is unchanged.
- **Ledger snapshot:** org-level previous/new, as today. Location snapshots arrive with 7G.R; until then the decision row's `balance_before/after` provides the location view.

---

## 7. Concurrency

| Race | Mechanism | Expected |
|---|---|---|
| Two counts of one location | location `FOR UPDATE`; versions bumped by every line, held lines included | Second → stale `55000` |
| Count vs approval at the same location | both lock items, then the location | Serialized. If the count commits first, the line is superseded and the approval is refused. If the approval commits first, the count's versions are stale |
| Two Admins approve the same line | item lock, pending re-check, unique decision | One succeeds; the other gets "already approved by X" |
| Same approval retried concurrently | item lock, replay re-check (step 7) | One applies; the other replays |
| Approval vs move/adjust of the same item | item lock (moves and adjusts lock the item first) | Serialized; approval sees the post-move balance |
| Approval vs location archive | archive locks the location then balances; approval locks items then the location | No deadlock (archive takes no item lock). Archive refused while pending; approval refused if archived |
| Approval vs invoice removal | both lock the item row | Serialized |
| Batch across several locations | items by id, then locations by id | Deterministic order, no deadlock |
| Cumulative reads | §4 | Consistent under locks |

`phase7g4_race_check.sh` runs each row with two psql sessions (`pg_sleep` holders), following the 7A.2 and 7D scripts.

---

## 8. Existing count and QR compatibility

| Surface | 7G.4 effect |
|---|---|
| QR labels, `resolve_inventory_count_label`, `/count`, `/count/$token`, `/count/location/$id` | **Unchanged.** Labels resolve to the same count page |
| Countable set | Unchanged (`inventory_countable_balances`). 7G.1 later replaces it, and submit must call whatever the "expected at location" function is then |
| Staleness, versions | Unchanged; held lines also bump versions |
| Idempotency hash | Unchanged (old replays still match) |
| Old app during the deploy window | Its 4-arg submit works. Its "Adjusted" tile shows applied lines only (`changedCount` redefined). Held lines are not explained until the new app is live. The window is minutes; FCC counts are rare (cadence OFF) |
| 7B.2 history / session | Updated reads (§3.1); the UI labels observed vs applied |
| 7B.4 overview | Unchanged. Counts still count as counted; the never-counted logic is unaffected |
| 7B.5 freshness | Unchanged. A session with held lines still counts as a count of the location |
| 7D replenishment | Unchanged; uses current balances. Held lines don't move stock. No "under review" in 7D (excluded) |
| Invoice removal (7E) | Unchanged function; checkpoint semantics as in §6 |
| Generated types | `src/integrations/supabase/types.ts`: add 2 tables and the new or changed functions by hand, validated against `supabase gen types` output block by block. **Never run prettier over types.ts** |

### UI changes

- **`src/components/count/InventoryCountForm.tsx`:**
  - the confirm phase calls `previewCountFn` and lists predicted held lines with a required note field (UI-required only);
  - the saved phase shows **Applied N · Sent for review M**, with held items listed: "Stock stays at 17 until an administrator reviews it".
- **`CountLocationView`:** item rows show an **Under review** badge.
- **`/inventory?tab=review`:**
  - new `ReviewTab` (phone cards and a desktop table);
  - Approve, Reject and Approve-all-in-session dialogs;
  - an **Approve as only administrator** dialog shown only when `exceptionEligible`, with a reason field (10–500 characters) and explicit wording;
  - a badge from the summary RPC.
- **Route:** add `review` to the tab enum in `src/routes/_authenticated/inventory.index.tsx`. Update the 7B and 7D tests that pin the tab list. The 7B.4 mobile tab scroll handles the extra tab.
- **`CountSessionView`:** per-line state chips (Auto-applied, Pending, Approved, Approved — exceptional, Rejected, Superseded, Applied before review).
- **Server functions:**
  - `src/lib/inventory-count.functions.ts`: `submitCountFn` gains `lineNotes`; new `previewCountFn`;
  - new `src/lib/inventory-review.functions.ts`: queue, summary and decide, with `assertInventoryAdmin`;
  - the request key for decide is generated when the dialog opens and reused on retry.

---

## 9. Tests, security and mutation coverage

### 9.1 SQL behavior: `supabase/tests/phase7g4_count_review_behavior.sql`

Rollback-only, with `SET CONSTRAINTS ALL IMMEDIATE` before rollback for the deferred invariant.

- **Every ADR example:** 20→19 auto; 20→16, 20→14, 4→1, 3→0, 17→0, 0→5 and 10→20 held, with exact `rule_codes`.
- **Boundaries:**

  | Rule | Cases |
  |---|---|
  | L1 | −2.999999 vs −3 |
  | L2 | −2 at s = 8 (held) vs s = 9 (auto); −1.999999 |
  | Z | s = 1 → 0 auto; s = 2 → 0 held |
  | G | +2.999999 vs +3 |
  | O | 0 → 0.000001 held |
  | zero delta | auto; evaluated row exists |

- **Cumulative:**
  - the three-step nibble;
  - interleaved gains;
  - the window edge at exactly 30 days (excluded) and 30 days − 1 µs (included), using controlled `submitted_at` via separate committed fixtures in the race script, because one transaction shares `now()` (7A.2 lesson);
  - an approval resets only its own direction; no reset after a rejection (own, another Admin's, the only Admin's) or a supersede (R3.1);
  - legacy lines excluded;
  - other locations and other items excluded.
- **Held line effects:**
  - balance unchanged;
  - version bumped;
  - no adjustment row;
  - `underReview` on the count page;
  - summary `changedCount`/`heldCount`.
- **Supersede:** a recount supersedes the older pending line, and the recount is evaluated against the unchanged system quantity.
- **Approve:**
  - applies the delta and writes the adjustment linked to the line;
  - `balance_before/after`;
  - the org total;
  - delta semantics after an intervening move;
  - refused when it would go below zero;
  - refused when superseded or already decided;
  - refused at an archived location.
- **Reject:** no stock change; no reset effect (R3.1).
- **Authority:**
  - Staff refused;
  - Admin approving own refused in a two-Admin org;
  - the exception without `exceptional`, with a short reason, or with another active Admin (admin or owner) refused;
  - the exception in a single-Admin org succeeds and is flagged;
  - `exceptional` on another person's line refused;
  - owner and admin symmetric;
  - a removed Admin refused;
  - a deleted counter user (`counted_by` NULL) approvable by any Admin, with no exception.
- **Admin counts held** by the same rules.
- **Idempotency:** decide replay; same key with a different payload refused; submit replay with different notes returns the original.
- **Archive guard:** refused while pending; allowed after a decision.
- **Immutability:**
  - UPDATE and DELETE of evaluations and decisions refused;
  - an auth-user delete sets `counted_by`/`decided_by` to NULL and succeeds;
  - org delete cascades;
  - item delete cascades.
- **Grants:** an audit query proves no `anon`/`PUBLIC` EXECUTE on new functions and no client table grants.
- **Tenant isolation:** foreign line ids, location and org give the same `P0002` / `42501`.
- **Invoice removal:** after an approved count, `remove_posted_financial_document` refuses as a later count. A held-only line does not block.

### 9.2 Race checks: `supabase/tests/phase7g4_race_check.sh`

Uses its own container and port, following the 55xxx convention. Covers every row of §7, plus 50 parallel decide attempts on 10 lines (exactly 10 decisions) and 100 alternating submit/approve cycles with no deadlock and exact totals.

### 9.3 PostgREST integration: `run_phase7g4_count_review_integration.sh` + `tests/phase7g4-count-review-integration.test.ts`

Real JWTs for:
- owner and admin of org A (two-Admin org);
- staff A;
- the owner of single-Admin org S;
- owner, admin and staff of org B;
- a removed member;
- a signed-in non-member;
- anon.

Every new and changed RPC is called through the API, including the old app's exact 4-arg submit call (compatibility). `PGRST_DB_MAX_ROWS=1000` is set to prove queue paging.

### 9.4 Mutation suite: `supabase/tests/phase7g4_mutation_check.sh <db>`

Each mutant must be killed. Use `concat()`, never `||`, in mutant specs (the 7B.1 lesson).

| # | Mutant |
|---|---|
| 1–7 | Each rule removed individually (L1, L2, Z, G, O, CL, CG) |
| 8 | L1 threshold 3 → 4 |
| 9 | L2 `>= 2` → `>= 3` |
| 10 | L2 0.25 → 0.30 |
| 11 | Z `s >= 2` → `s >= 3` |
| 12 | G `>= 3` → `> 3` |
| 13 | O requires `c >= 2` |
| 14 | Window 30 → 31 days |
| 15 | Window bound `>` → `>=` |
| 16 | Prior includes held/approved lines |
| 17 | Supersede resets the window |
| 18 | Rejection resets the window (the R3.1 finding); an approval resets both directions; an approval resets neither |
| 19 | Net instead of gross sums |
| 20 | Cumulative per counter instead of per item×location |
| 21 | Counter role exempts admins |
| 22 | Held line skips the version bump |
| 23 | Held line applies the balance |
| 24 | Supersede omitted |
| 25 | Approval applies absolute instead of delta |
| 26 | Negative check removed |
| 27 | Pending re-check removed |
| 28 | Self-approval allowed without exception |
| 29 | Exception allowed with another Admin present |
| 30 | Exception ignores the owner as "another Admin" |
| 31 | Reason length check removed |
| 32 | Staff passes the approval role check |
| 33 | Location lock removed from decide |
| 34 | Replay hash ignores the decision type |
| 35 | Archive guard removed |
| 36 | Immutability trigger allows UPDATE |
| 37 | `changedCount` reverts to observed |
| 38 | `preview` writes rows |

### 9.5 Regression

All of these must pass:
- 7A.1–7D behavior and mutation suites;
- 7A.2, 7B.1, 7B.2 and 7B.5 integration;
- 7E removal suites;
- `run_phase7a1_old_app_compat.sh`, extended with a `7g4` run;
- `npm test` (the Henry Schein fixtures caveat applies);
- `npm run build`. Restore `routeTree.gen.ts` only if no route changed; this phase adds none.

### 9.6 UI tests

`tests/phase7g4-count-review.test.ts` covers:
- the count Review step with predicted holds and notes;
- the saved summary (applied vs held);
- the Under-review badge;
- the Review tab (owner, admin, single-Admin exception dialog visibility, Staff never sees the tab);
- session state chips;
- the tab enum;
- 375/768/1280 render in the isolated harness.

The dev app is never run against `.env.test.local`, which is production.

---

## 10. Production migration and release safety

- **One transaction.** The migration is SQL Editor-safe, creates **no temp tables**, and stores the snapshot in a transaction-local `set_config` (7B.3 lesson).
- **Preflight:**
  - the 7A.2/7B.2 objects and the exact 4-arg `submit_inventory_count` exist;
  - the new tables and functions do not;
  - `inventory_count_lines_identity_uq` and `inventory_count_sessions_identity_uq` exist.
- **Snapshot:** row counts and hashes of `inventory_items(id, quantity)`, balances (quantity, version), adjustments, transfers, count sessions, count lines, labels, replenishment rules, `supply_request_receipts` and `financial_document_removals`.
- **Postcheck (in-migration and as a release script):**
  - the snapshot is identical;
  - both new tables are empty;
  - expected function, table and index count deltas;
  - grants audit;
  - unchanged hashes for every function not listed in §3.1 or §1.6.
- **Release folder `supabase/release/phase7g4/`:**
  - `precheck.sql`, `postcheck.sql`, `rollback.sql`, `README.md`;
  - `phase7g4_release_check.sh`: runs the scripts as the SQL Editor sends them (including the "Run and enable RLS" rewrite), an induced failure before COMMIT (byte-identical precheck afterwards), refused reapplication and a pre/post diff.
- **Order:**
  1. user-run precheck;
  2. migration (expect Supabase's destructive prompt for the DROP/CREATE of `submit_inventory_count` and `list_inventory_count_history`);
  3. postcheck;
  4. merge immediately;
  5. auto-deploy;
  6. acceptance.
- **Rollback:** permitted only while **no pending line exists**, which the script checks and refuses otherwise.
  - It restores the 7A.2 `submit_inventory_count`, the 7A.2 summary, the 7B.2 history functions and the 7A.1 location guard bodies byte-for-byte from `1e3c59f`.
  - It leaves the two new tables in place (history is never dropped).
  - If pending lines exist, the path is forward-fix only.
- **Production acceptance:** read-mostly. No artificial production inventory records.
  - Postcheck PASS.
  - The count page loads from an existing label at an active location (FCC's ATRs currently have nothing to count).
  - The Review tab shows 0 for the owner.
  - Staff have no Review tab, and the queue RPC refuses them.
  - Worker logs are clean.
  - The first real held count is verified when FCC's first genuine count occurs.
- **Pre-merge preview:** a Cloudflare preview with a hash-normalized bundle diff limited to the count, review and history chunks.

---

## 11. Explicit exclusions

Not in 7G.4:
- location hierarchy, assignment registry and Cabinet Home (7G.1);
- consumption, waste, returns, reversals and `inventory_pending_adjustments` (7G.2);
- Staff transfers (7G.3);
- ledger immutability and posted-invoice removal changes (7G.R);
- organization-configurable thresholds;
- the sensitive-item rule (D-15);
- value-based thresholds;
- count assignment or tasks, notifications and emails;
- "under review" in 7D or 7B.4;
- per-line partial approval within a line;
- editing a submitted count;
- offline counting;
- any change to QR tokens, labels or `/count` routes;
- any change to 7E financial functions;
- any production data creation for testing.

---

## 12. Acceptance criteria (definition of done)

1. Every §10 ADR example and §9.1 boundary passes in SQL, and through the API for at least the eight required examples.
2. A Staff count of 17 → 0 leaves stock at 17 with "Under review". A different Admin's approval yields 0 with one `physical_count` row linked to the line and a decision row with `balance_before 17 / after 0`.
3. An Admin's own 17 → 0 is held. In a two-Admin org only the other Admin can approve it. In a single-Admin org it is approvable only through the flagged exception with a reason.
4. 20→19→18→17 within 30 days holds the third count (CL). Approving it restarts the loss count; rejecting it restarts nothing (R3.1).
5. Duplicate or concurrent submissions and decisions apply exactly once. All race scenarios pass with no deadlock.
6. Existing labels, count routes, replays and 7B/7D/7E behavior are unchanged apart from the documented read additions. The old-app compatibility run passes.
7. The migration postcheck proves zero data change; the mutation suite kills every mutant; the grants audit is clean.
8. Not met by this document: implementation, branch, PR, deployment. These wait for the user's go-ahead.

---

## 13. Implementation deviations (as built)

Each item names the section it departs from, what was built instead, and why. Anything not listed here was built as specified.

### Signatures and the deploy window

1. **§3.1, §10 order: `submit_inventory_count` is overloaded, not dropped and recreated.**
   - The four-argument function is replaced in place (`CREATE OR REPLACE`, same grants). A new five-argument overload takes `_line_notes jsonb`. PostgREST resolves each call by its named arguments; both resolutions were verified through PostgREST in the integration suite.
   - **The four-argument path cannot hold a line.** If any line would be held, it refuses the whole count with `55000`: "…this version of SportSpend cannot send them for review… Nothing was saved."
   - **Why:** under the specified DROP/CREATE, the deployed app would keep submitting through the new function during the deploy window. It would hold lines it cannot show, and the staff member would see "saved" with no way to tell that nothing reached stock. With the overload:
     - the old app never applies a difference that needs review;
     - it never strands a held line;
     - its small-difference counts keep working;
     - the migration needs no destructive prompt.
   - This removes any reliance on the app deploying quickly.
   - A four-argument count that *applies* can still supersede an older pending line for the same item and location, which is the rule that the latest observation wins.
2. **§3.1: `list_inventory_count_history` keeps its signature and columns.**
   - There is no `review_summary` output column. Review-state counts per session come from a new read, `get_inventory_count_review_summaries(org, session_ids[])`, which the new app calls for the page it shows.
   - **Why:** no DROP, and the deployed app's history read keeps working unchanged.
3. **§3.1: `changed_count` and `_changed_only` describe applied corrections, not observed differences.** This applies to:
   - `changed_count` and `correction_summary` in `list_inventory_count_history`;
   - `changedCount`, `correctionSummary` and each line's `delta` in `get_inventory_count_session`.

   They count only what reached stock:
   - pre-7G.4 lines;
   - auto-applied lines;
   - approved lines.

   Observed values are carried by the new keys: `observedDifferenceCount`, `reviewSummary`, and per line `observedDelta` and `review`.
   - **Why:** the deployed app labels these numbers as corrections or adjustments. Under the spec it would have shown held differences as completed adjustments during the window, and on any later rollback.
   - For counts submitted before 7G.4 every value is byte-identical; the release check compares them.
4. **§3.1: count-page keys.** Each item gains `reviewState`, `underReview` and `reviewSince` (not `underReviewSince`). The location gains `pendingReviewCount`. All are additive.

### Records and integrity

5. **§1.1 / §1.2: no `counted_by` on evaluations, and `decided_by` is NOT NULL** (FK to `auth.users`, no `ON DELETE SET NULL`).
   - The counter is read from `inventory_count_sessions.counted_by`, which 7A.2 already made NOT NULL with a plain FK.
   - So the guard trigger allows no `UPDATE` at all; the spec's "SET NULL" carve-out is unnecessary.
   - **Consequence:** an auth user who has decided a count cannot be hard-deleted. The same is already true of anyone who has counted (7A.2). People leave an organization by membership deactivation, which is unaffected.
   - **Why:** every decision stays attributable. That matters most for exceptional self-approvals, where the approver *is* the audit.
6. **§1.3, §1.5: function names.**
   - The derived state lives in `inventory_count_line_state(outcome, decision)` and `inventory_count_line_applied(…)`. These are pure functions every read calls, in place of `inventory_count_line_review_state(line_id)`.
   - The immutability trigger is `tg_guard_inventory_count_review`.
   - The held-only rule for decisions is `tg_check_inventory_count_decision`.
   - Same rules, one place each.
7. **§1.1 indexes.**
   - The held-location index is `(inventory_location_id, inventory_item_id) WHERE outcome = 'held'`, which also serves supersession.
   - Composite identity unique indexes back the decision → evaluation FK.
   - There are 15 new indexes in total.
8. **§1.2 CHECKs** are stricter than specified:
   - `superseded` ⇔ no request key;
   - approval fields all-or-none;
   - `balance_before ≥ 0`;
   - `window_start = submitted_at − 30 days`.

   The mutation suite reports three mutants as killed by these constraints rather than by behavioral assertions:
   - a 31-day window;
   - supersession reaching decided lines;
   - an approval applying the absolute count.

### Decisions and concurrency

9. **§5.1 / §5.2: `decide_inventory_count_lines` takes `_expected_versions jsonb DEFAULT NULL`** (`{countLineId: balanceVersion}`).
   - The new UI sends the balance versions the approver saw. If stock moved since the queue loaded, the decision is refused ("…changed since you opened the review…") and nothing is decided.
   - **Why:** the spec's below-zero check protects the floor, but not an approver deciding on numbers they no longer see.
10. **§5.2 step 6 / §5.3: lock order is items → locations `FOR UPDATE`, then the organization's owner/admin memberships `FOR SHARE`.**
    - The share lock makes the single-administrator check exact: a concurrent promotion either waits for the approval or is seen by it.
    - This closes the residual the spec accepted in §5.3. The race suite covers both orders.
11. **§5.1 summary shape.**
    - `get_inventory_count_review_summary` returns `{pending, pendingLocations, ownPending, otherAdministratorCount}`.
    - The queue returns `{rows, otherAdministratorCount}`.
    - Exceptional approvals are listed by `list_inventory_count_review_history(…, _exceptional_only => true)` rather than counted for 90 days in the badge.
    - Queue rows name the projection `projectedQuantity` and add `wouldGoBelowZero` and `currentVersion`.
12. **Additional reads** (all owner/admin, except the last):
    - `list_inventory_count_review_history` (approved, rejected and superseded decisions, keyset-paged, with an exceptional-only filter);
    - `get_inventory_count_review_summaries` (item 2);
    - `list_my_inventory_count_reviews(org, limit)`, for **any member**: the caller's own held lines and their outcome, so Staff can see their review status. It returns only the caller's own lines, each with its state and, once decided, the decision and its reason (so a recount request's note reaches the counter).
    - `list_my_inventory_count_reviews` and `list_inventory_count_review_history` return plain JSON arrays.
13. **Naming in the UI:** a `rejected` decision is shown as **"Recount requested"** everywhere (queue, history, the counter's list, session detail). The stored value stays `rejected`.
14. **§2 server checks:** `assertInventoryAdmin` lives in `src/inventory/owner-access.ts`, beside `assertInventoryOwner`, rather than in a new `member-access.ts`. Every review server function calls it before its RPC; the unit suite checks the order.

### Release

15. **§10 rollback: two levels, and `rollback.sql` refuses once any evaluation exists, not only pending lines.**
    - **Level 1:** application-only rollback, always safe, because the old app is safe against the migrated database (item 1). **This is the rollback once anything has been counted under 7G.4.**
    - **Level 2:** `rollback.sql`, only while the review tables are empty. It restores the six replaced functions byte-for-byte, read from the reviewed pre-7G.4 database, and drops the 7G.4 objects, so `precheck.sql` passes again with an identical fingerprint.
    - **Why stricter than "no pending line":**
      - restored pre-7G.4 history reads would present *rejected* and *superseded* differences as applied corrections;
      - counts submitted after a rollback would have no evaluation, which breaks the 7G.4 invariant on re-application;
      - with any review row present, the database is never rolled back and history is never dropped.
16. **§10 release folder** also holds:
    - `fingerprint.sql`, which includes a **stock entry point** section: a recursive closure over function bodies of every client-callable function that can change stock;
    - `integrity` rows that must read 0:
      - no negative balances;
      - item totals equal their balances;
      - six review-consistency checks;
    - a generator, `supabase/tests/support/phase7g4_release_generate.mjs`;
    - `tests/phase7g4-release-files.test.ts`, which pins the audited entry-point set and each one's guard.
17. **§10 pre-merge preview** (Cloudflare preview with a bundle diff) is not part of this PR. It stops at an independently reviewable PR, and deployment waits for the user.

### Review UI

18. **§2 bulk approve refuses a selection that mixes the reviewer's own lines with others'** ("Approve your own counts separately…") instead of skipping the own lines. Found by the PR #32 review. **Why:** nothing is approved that the reviewer did not mean to approve, and an own line can never ride along in a batch; the server refuses own lines anyway.

### Post-review refinement R3.1 (approved by the user, 2026-12-09)

19. **§4 cumulative reset.** This is an approved refinement of ADR D-2/D-3 (ADR §10 "Cumulative reset (R3.1)"), not an unexplained departure.
    - **Finding:** the independent review of PR #32 at `ee7d8b4` (verdict C) showed an Admin could reject their own held line and restart the cumulative guard, drifting stock with no second person.
    - **Rule now:** a rejection never restarts the guard, whoever rejects; a supersession never does; an approval restarts only its own direction (`loss_reset_at`, `gain_reset_at` on the evaluation replace `reset_at`). Thresholds and the 30-day window are unchanged.
    - **Migration change:** the evaluator, the two evaluation columns, the checkpoint index predicate (`decision = 'approved'`), and the `lossResetAt`/`gainResetAt` keys in `get_inventory_count_session` (replacing `resetAt`, which no client read). Nothing has been released, so the migration file itself is corrected.
    - **Tests:** behavior section 2a (cases A–I, losses and gains, the only Admin), race scenario 9 (rejection vs a new count, both orders), seven reset mutants.

### Findings outside 7G.4 (not changed here)

- **Organization deletion with count sessions fails on main.** Deleting an organization cascades to `inventory_count_sessions`. 7A.2's `tg_guard_inventory_count_history` then raises `record "old" has no field "inventory_item_id"` for the session rows, so the cascade aborts. This was found while testing the 7G.4 cascade foreign keys. The 7G.4 tables cascade correctly; section 19 of the behavior suite asserts their FK actions from the catalog. The 7A.2 trigger is untouched.
- **Pre-existing test failures on base `1e3c59f`**, reproduced there unchanged:
  - `run_phase6c4_batch_intake_integration.sh`, `phase7a1_race_check.sh` case 4a and `phase7a2_race_check.sh` case 9 all fail with "Posted documents must be removed with a recorded reason". 7E's removal guard broke these tests' invoice cleanup.
  - The Henry Schein import tests need fixtures that are not in this checkout.
  - `run_phase6b1_price_integration.sh` once exceeded its 1300 ms p95 ceiling (1332 ms) under load and passed on re-run (1096 ms).
