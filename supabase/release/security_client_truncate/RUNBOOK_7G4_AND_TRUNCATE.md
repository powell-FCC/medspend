# Production runbook: Phase 7G.4 + client-TRUNCATE security release

One coordinated release, in a fixed order. Nothing here has been run against production. Each step needs the operator's go-ahead.

## What is released

| | Pull request | Reviewed head | Contents |
|---|---|---|---|
| 1 | powell-FCC/medspend#32, Phase 7G.4 count review | `293e909dbad136471a26b52c6f73a29540991748` | migration `20261208120000`, app, release files (`supabase/release/phase7g4/`) |
| 2 | Security: revoke client TRUNCATE (stacked on #32) | the head named in its PR after review | migration `20261210120000`, release files (this folder); no app change |

Base: `main` at `1e3c59f` (Phase 7F.2), the state production matches.

### Checksums (SHA-256 of the files at the reviewed heads)

| File | SHA-256 |
|---|---|
| `supabase/migrations/20261208120000_phase7g4_inventory_count_review.sql` | `71573f105009f3a83884e3dfb8f7881df8edfe6028df9f7a5fe1cb6c073d1ac5` (unchanged since `68a27f7`) |
| `supabase/release/phase7g4/precheck.sql` | `35e3793d473f700e87907aca8b16920b9eafacce3a3d2b2a5ebb3f3d80f66013` |
| `supabase/release/phase7g4/postcheck.sql` | `dd1df8d6deacc719fa4851210a9ebc326682a6fc0fd28f92e3e78b14677675f3` |
| `supabase/release/phase7g4/fingerprint.sql` | `93e9409cca56e92876262e9fb4ff7973f097f2cfcd4ac8890c5eef80fe2e1788` |
| `supabase/release/phase7g4/rollback.sql` | `998ad184a5a7045ed3ee9fb502a89f997ad9deab4634b2ae8b16be2026f27254` |
| `supabase/migrations/20261210120000_security_revoke_client_truncate.sql` | `a702f9f931ead4bec8301381e1df8c9bb85abcf172aa04887c32e87861533e78` |
| `supabase/release/security_client_truncate/precheck.sql` | `d5b98a0da8f9a7d3bb26acc88b6c401f54a80a4976c6f190a0ede7bb860949ce` |
| `supabase/release/security_client_truncate/postcheck.sql` | `bdf666ff55ccf5934defaba8b8c6d47a09f93cdef97b6d1ea65dd0c45a1d926f` |
| `supabase/release/security_client_truncate/fingerprint.sql` | `3b511a7438a85ea439e697c5bde6a86b7acee8e6e69f9c0fae23d80d91f46240` |
| `supabase/release/security_client_truncate/rollback.sql` | `1dde1f9f1f3bdd086851731d413bfcc3b4539120854e1d496936da5005b4ee76` |

Before pasting a file, check its checksum (`shasum -a 256 <file>`) at the reviewed commit. Paste the **whole** file into a new SQL Editor query and run it **once**.

## Why this order

- The 7G.4 precheck and postcheck pin the table grants **including** client TRUNCATE. The security release must come after the 7G.4 postcheck.
- The security precheck and migration both **refuse** before 7G.4 (`Phase 7G.4 is not applied`), so the order cannot be inverted by mistake.
- Never apply the security migration before the 7G.4 postcheck unless the 7G.4 fingerprints are regenerated and reviewed again.

Automation cannot reorder this:
- production is migrated only by hand in the SQL Editor;
- no CI or script runs `supabase db push`;
- the SQL Editor does not write `supabase_migrations.schema_migrations`;
- the only CI is the Cloudflare Workers build, which builds the front end from `main` and never touches the database;
- merging to `main` also syncs to Lovable, which does not apply repository migrations (every earlier release was hand-applied this way).

Do **not** run `supabase db push` or apply either migration from Lovable.

## Before you start

- **Time:** a quiet window; FC Cincinnati staff are not counting. Steps 1–6 take a few minutes and run back to back.
- **Supabase:** signed in as the project owner, project `spbtykgpjjfjpmnedzjd`, SQL Editor. Each file is its own new query.
- **Cloudflare:** dashboard open on Workers → `medspend` → Deployments; note the current Worker version (the rollback target).
- **GitHub:** both PRs approved, neither merged; #32 Workers Build check green.
- **Production grants, before the window:** run `security_client_truncate/audit/truncate_audit.sql` (read-only). Its `table` rows show, for `anon` and `authenticated`, which of SELECT, INSERT, UPDATE, DELETE and TRUNCATE each table grants. They must match the values pinned in `security_client_truncate/precheck.sql`. In particular:
  - `inventory_adjustments`: no INSERT for either role;
  - `locations` and `teams`: `authenticated` has no UPDATE or DELETE;
  - `organization_memberships`: `authenticated` has no DELETE.

  A mismatch makes step 4 stop. Regenerate and review the security files before the window instead.
- **Evidence folder:** for the CSVs and notes listed at the end.

## Steps

### Database (SQL Editor). Run steps 1–6 back to back.

| # | Run | Success | Save | STOP if |
|---|---|---|---|---|
| 1 | `supabase/release/phase7g4/precheck.sql` | fingerprint grid; counts functions 249, tables 65, indexes 245, policies 66, triggers 98 | `phase7g4_pre.csv` | any error. `differs from the reviewed state` means drift from `1e3c59f`; `stock integrity` means a negative balance or a total that disagrees with its balances; `already exist` means step 2 already ran |
| 2 | `supabase/migrations/20261208120000_phase7g4_inventory_count_review.sql` | no error, no rows; **no** "Run and enable RLS" prompt | screenshot | any error (the file rolled back whole: run step 1 again, it passes unchanged); the RLS prompt appears |
| 3 | `supabase/release/phase7g4/postcheck.sql` | counts 264 / 67 / 260 / 66 / 101; every `integrity` row 0; `review` rows 0 / none | `phase7g4_post.csv` | any error |
| 3b | `supabase/release/phase7g4/fingerprint.sql` | same rows as step 3 | `phase7g4_post_fingerprint.csv` | differs from step 3 |
| 4 | `supabase/release/security_client_truncate/precheck.sql` | fingerprint grid; `summary \| public tables \| 67`, `client truncate tables \| 29`, `tables not owned by postgres \| 0`, `client truncate tables outside public \| 0`, `policies \| 66`, `phase 7G.4 \| present` | `security_truncate_pre.csv` | any error. `Phase 7G.4 is not applied` means steps 2–3 did not happen; `grants differ` or `default privileges … differ` means production drifted from the audit; `already applied` means step 5 already ran (go to step 6) |
| 5 | `supabase/migrations/20261210120000_security_revoke_client_truncate.sql` | no error, no rows; no RLS prompt | screenshot | any error (rolled back whole) |
| 6 | `supabase/release/security_client_truncate/postcheck.sql` | `client truncate tables \| 0`; every other summary row as in step 4 | `security_truncate_post.csv` | any error |

**Compare step 4 with step 6.** Only these lines may differ:
- `summary | client truncate tables` (29 → 0);
- 29 `acl` rows, where only `anon=` and `authenticated=` lose the letter `D`;
- `default acl | postgres public r`, where the same change applies.

Every `rows`, `policies`, `schema acl` and other `default acl` line must be identical. A `rows` line may differ only if real use happened in between; if one does, confirm that was real activity before continuing.

**Compare step 3b with a fresh `supabase/release/phase7g4/fingerprint.sql` run (save `phase7g4_after_security.csv`).** Exactly 9 `grants` rows differ (`anon` and `authenticated` lose `TRUNCATE`); every `integrity` row is 0. From now on, `phase7g4/postcheck.sql` **stops on these grants rows by design**. Use the fingerprint comparison to re-check 7G.4.

### Merge and deploy

| # | Action | Success | STOP if |
|---|---|---|---|
| 7a | Merge powell-FCC/medspend#32 into `main` (merge commit, no squash, no force) | merge SHA recorded | conflicts or failing checks |
| 7b | Retarget the security PR to `main` if GitHub has not done it; its diff must be only the security commit(s). Merge it | merge SHA recorded | the diff shows anything else |
| 8 | Cloudflare Workers Builds, `medspend` production: one build per merge | the build for the final `main` SHA succeeds; Deployments shows a new Worker version at 100%; the app loads and the bundle name changed from the pre-release one; Metrics shows no new error spike | the build fails (see below) |

### Read-only production acceptance (no writes)

Do not create counts, adjustments, moves, decisions, invoices or requests for acceptance.

1. **Owner / admin**
   - Inventory shows a **Review** tab between Counts and Activity, empty, with no badge. Review history is empty.
   - Counts, Activity and a past count session show the same numbers as before.
   - The header reads "Only owners change stock directly; admins review counts."
2. **Staff**: the Count page loads with an empty "My counts sent for review"; opening a location shows the count form. Do not save.
3. **Purchasing and catalog**: the invoices list and one posted invoice open; the requests list and the new-request product picker load; the catalog pages load.
4. **SQL Editor, read-only**: `security_client_truncate/postcheck.sql` passes again.

Save notes and screenshots. After the first real count needing review, run `security_client_truncate/postcheck.sql` and the 7G.4 fingerprint comparison again.

## If something goes wrong

| Situation | State | Do |
|---|---|---|
| Step 1 or 4 precheck fails | nothing changed | Stop. Investigate the drift. Do not continue |
| **7G.4 migration fails** (step 2) | rolled back whole | Stop. Run step 1 again: it must pass with the same rows. Investigate before any retry |
| **7G.4 migration succeeds but its postcheck fails** (step 3) | 7G.4 objects exist; the old app is still deployed and safe with them | Do **not** run steps 4–7. Save the error and the grid. While `review \| evaluations` reads 0, a full database rollback is available (`phase7g4/rollback.sql`, then `phase7g4/precheck.sql` must equal `phase7g4_pre.csv`); otherwise investigate and fix forward. Decide before merging anything |
| **TRUNCATE migration fails** (step 5) | rolled back whole; 7G.4 is live in the database; client TRUNCATE remains (no API path, as audited) | Stop the security part. Run step 4 again: it must pass unchanged. 7G.4 can still be merged and deployed alone (security gate A allows it), or held: that is a release decision. Do not merge the security PR |
| **TRUNCATE postcheck fails** (step 6) | the migration committed only after its own in-transaction checks passed, so the cause is drift between those checks and the expected state, not a partial revoke | Stop before merging. Save the error. Either investigate and re-check, or run `security_client_truncate/rollback.sql` (re-grants TRUNCATE exactly; idempotent) and then `security_client_truncate/precheck.sql`, which must equal `security_truncate_pre.csv` |
| **Cloudflare deployment fails** (step 8) | the database is fully migrated; the previous Worker (old app) keeps serving and is safe with both changes (old-app compatibility is part of 7G.4's checks; the revoke affects no app path) | Do not roll back the database. Retry the build or fix and redeploy. If a broken version went live, roll back to the noted Worker version in Deployments |
| **A count happens between step 2 and the deploy** | the old app calls the four-argument `submit_inventory_count` | A count with no line needing review saves exactly as before. A count where any line would need review is **refused whole** (`55000`, "…this version of SportSpend cannot send them for review… Nothing was saved."): no stock, version or record changes. After the deploy the staff member refreshes and saves again. Nothing to repair |
| A problem after the deploy | | Application rollback: redeploy the previous Worker version. Always safe; leave the database as is |

## Rollback boundaries (no promises beyond these)

- **Security release:** `rollback.sql` is always mechanically possible and data-neutral, but it re-opens the client-TRUNCATE exposure. It refuses if 7G.4 is not applied.
- **7G.4 database rollback** (`phase7g4/rollback.sql`):
  - Allowed **only while `review | evaluations` reads 0**. It refuses once any count has been evaluated or decided under 7G.4, because the observations, decisions and approval audit trail must not be destroyed.
  - If the security release is applied, run `security_client_truncate/rollback.sql` **first**: the 7G.4 rollback is verified by its precheck, which expects client TRUNCATE.
  - After the first real count under the new app, **there is no database rollback for 7G.4**. Fix forward only.
- **Application:** redeploying the previous Worker version is always safe; held lines wait in the database for the new app.
- **Data:** neither migration changes business data. No rollback restores real activity, and none is needed for it.

## Expected final state

- **Database:**
  - all 7G.4 objects: functions 264, tables 67, indexes 260, policies 66, triggers 101, and every 7G.4 `integrity` row 0;
  - no public table truncatable by `anon` or `authenticated`;
  - the `postgres` default ACL in `public` without client `TRUNCATE`;
  - every other privilege, policy and RLS flag as before;
  - no business-data change from either migration.
- **Code:** `main` contains both merges; Cloudflare serves the 7G.4 app.

## Evidence to save

- CSVs: `phase7g4_pre`, `phase7g4_post`, `phase7g4_post_fingerprint`, `security_truncate_pre`, `security_truncate_post`, `phase7g4_after_security`.
- Screenshots of steps 2 and 5 (success, no RLS prompt).
- The checksums confirmed before each paste.
- Both merge SHAs, the Cloudflare build IDs, the Worker version ID and the bundle name.
- Acceptance notes and screenshots, and the time of each step (UTC).
