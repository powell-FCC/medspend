-- Phase 7G.4: Inventory count review and reconciliation (count-review-v1).
--
-- Governing records: docs/inventory/phase7g0-inventory-operating-model-adr.md (FINAL —
-- APPROVED, R3) and docs/inventory/phase7g4-count-review-implementation-spec.md.
--
-- A physical count stays a complete, version-checked snapshot of one storage location. What
-- changes is what a submitted line does to stock:
--
--   * Every line submitted from now on is EVALUATED against the fixed rule set
--     count-review-v1. A line that triggers no rule is applied exactly as before (balance,
--     organization total and one physical_count ledger row). A line that triggers any rule is
--     HELD: the observation is recorded, the balance version moves (so other open count pages
--     go stale) but the quantity does not, and no ledger row is written. Every counter is
--     evaluated the same way, owners and admins included.
--
--       L1  loss of 3 or more                     d < 0 and -d >= 3
--       L2  loss of 2 or more that is >= 25%      d < 0 and -d >= 2 and -d >= 0.25 * s
--       Z   counted to zero from 2 or more        c = 0 and s >= 2
--       G   gain of 3 or more                     d > 0 and d >= 3
--       O   stock from zero                       s = 0 and c > 0
--       CL  cumulative loss reaches 3             d < 0 and -d + prior_loss >= 3
--       CG  cumulative gain reaches 3             d > 0 and d + prior_gain >= 3
--
--     s is the system quantity at the location when the count is submitted, c the counted
--     quantity, d = c - s. prior_loss / prior_gain are the gross losses / gains of earlier
--     AUTO-APPLIED evaluated lines for the same item at the same location, submitted in the 30
--     days before this one (window exclusive at its start). Only an APPROVED reconciliation is
--     a checkpoint, and only for its own direction: losses count from the latest approved loss
--     line for that item there, gains from the latest approved gain line. A rejection or a
--     supersession never restarts either sum (post-review refinement of D-2/D-3, 2026-12-09:
--     rejecting a held line must not let small differences start over). Lines submitted
--     before this migration were never evaluated and never count.
--
--   * Four records stay separate and append-only:
--       observation   inventory_count_lines            (unchanged, immutable)
--       evaluation    inventory_count_line_evaluations (one per line, new)
--       decision      inventory_count_line_decisions   (at most one per held line, new)
--       adjustment    inventory_adjustments physical_count row (at submit, or on approval)
--     A line's review state is derived from them: legacy (before 7G.4), auto_applied,
--     pending, approved, rejected (recount requested) or superseded.
--
--   * A later count of the same item at the same location supersedes an older pending line:
--     a 'superseded' decision is appended; the older observation and evaluation stay.
--
--   * decide_inventory_count_lines: owner/admin approve or reject held lines, all-or-nothing.
--     Approval applies the OBSERVED DIFFERENCE (c - s) to today's balance, never the absolute
--     count, and is refused if that would go below zero. An admin can never approve their own
--     held line, except through the flagged single-administrator exception (no other active
--     owner/admin exists, reason of 10-500 characters, stored and listed).
--
-- Old-application safety: submit_inventory_count keeps its four-argument signature for the
-- deployed application, but that path can no longer hold a line: a count that would hold
-- anything is refused (55000, nothing saved) and the person is told to refresh. The new
-- application calls the five-argument overload (with counter notes). Count history keeps its
-- signatures; its correction counts and summaries now report APPLIED corrections only, so no
-- screen, old or new, can present a held difference as a completed adjustment. For counts
-- submitted before this migration every value is unchanged.
--
-- Data: this migration writes no row and changes no quantity, version, ledger row, count,
-- label, rule, receipt or removal record. The in-migration postcheck proves it.

BEGIN;

DO $preflight$
BEGIN
  IF pg_catalog.to_regclass('public.inventory_count_line_evaluations') IS NOT NULL
     OR pg_catalog.to_regclass('public.inventory_count_line_decisions') IS NOT NULL
     OR pg_catalog.to_regprocedure('public.submit_inventory_count(uuid, uuid, jsonb, text, jsonb)') IS NOT NULL
     OR EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                WHERE n.nspname = 'public' AND p.proname IN (
                  'inventory_count_review_evaluate', 'inventory_count_submit', 'inventory_count_line_state',
                  'inventory_count_line_applied', 'preview_inventory_count', 'decide_inventory_count_lines',
                  'inventory_count_decision_replay', 'list_inventory_count_review_queue',
                  'get_inventory_count_review_summary', 'list_inventory_count_review_history',
                  'get_inventory_count_review_summaries', 'list_my_inventory_count_reviews',
                  'tg_guard_inventory_count_review', 'tg_check_inventory_count_decision')) THEN
    RAISE EXCEPTION 'Phase 7G.4 count review objects already exist unexpectedly';
  END IF;
  IF pg_catalog.to_regprocedure('public.submit_inventory_count(uuid, uuid, jsonb, text)') IS NULL
     OR pg_catalog.to_regprocedure('public.inventory_count_summary(uuid, boolean)') IS NULL
     OR pg_catalog.to_regprocedure('public.inventory_count_replay(public.inventory_count_sessions, uuid, text)') IS NULL
     OR pg_catalog.to_regprocedure('public.inventory_countable_balances(uuid, uuid)') IS NULL
     OR pg_catalog.to_regprocedure('public.get_inventory_count_location(uuid, uuid)') IS NULL
     OR pg_catalog.to_regprocedure('public.list_inventory_count_history(uuid, uuid, uuid, boolean, timestamptz, timestamptz, integer, timestamptz, uuid)') IS NULL
     OR pg_catalog.to_regprocedure('public.get_inventory_count_session(uuid, uuid)') IS NULL
     OR pg_catalog.to_regprocedure('public.tg_guard_inventory_location()') IS NULL
     OR pg_catalog.to_regprocedure('public.inventory_apply_balance_delta(uuid, uuid, uuid, numeric)') IS NULL
     OR pg_catalog.to_regprocedure('public.is_org_admin(uuid, uuid)') IS NULL
     OR pg_catalog.to_regprocedure('public.is_org_member(uuid, uuid)') IS NULL
     OR pg_catalog.to_regprocedure('public.list_organization_member_identities(uuid)') IS NULL
     OR pg_catalog.to_regprocedure('public.remove_posted_financial_document(uuid, uuid, timestamptz, text, text)') IS NULL
     OR pg_catalog.to_regclass('public.inventory_count_lines_identity_uq') IS NULL
     OR pg_catalog.to_regclass('public.inventory_count_sessions_identity_uq') IS NULL
     OR pg_catalog.to_regclass('public.inventory_adjustments_count_line_uq') IS NULL THEN
    RAISE EXCEPTION 'Phase 7G.4 requires the Phase 7A.1, 7A.2, 7B.2 and 7E inventory foundations';
  END IF;
  IF EXISTS (SELECT 1 FROM public.inventory_location_balances WHERE quantity < 0) THEN
    RAISE EXCEPTION 'Phase 7G.4 found a negative inventory balance';
  END IF;
END
$preflight$;

-- Business data before this migration, as one hash kept in a transaction-local setting for
-- the in-migration postcheck (no temp table: the SQL Editor path refuses them).
DO $snapshot$
BEGIN
  PERFORM set_config('medspend.phase7g4_data', (SELECT md5(concat_ws('|',
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_items r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.inventory_item_id, r.inventory_location_id), ''))
       FROM public.inventory_location_balances r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_adjustments r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_transfers r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_locations r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_count_sessions r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_count_lines r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_location_labels r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_replenishment_rules r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.supply_request_receipts r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.financial_document_removals r)))), true);
END
$snapshot$;

-- ---------------------------------------------------------------------------------------
-- Evaluations: exactly one per count line submitted from now on.
-- ---------------------------------------------------------------------------------------
CREATE TABLE public.inventory_count_line_evaluations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  count_line_id uuid NOT NULL,
  count_session_id uuid NOT NULL,
  inventory_item_id uuid NOT NULL,
  inventory_location_id uuid NOT NULL,
  submitted_at timestamptz NOT NULL,
  counter_role public.org_role NOT NULL,
  system_quantity numeric NOT NULL CHECK (system_quantity >= 0),
  counted_quantity numeric NOT NULL CHECK (counted_quantity >= 0),
  delta numeric NOT NULL,
  outcome text NOT NULL CHECK (outcome IN ('auto_applied', 'held')),
  rule_version text NOT NULL CHECK (rule_version = 'count-review-v1'),
  rule_codes text[] NOT NULL CHECK (rule_codes <@ ARRAY['L1', 'L2', 'Z', 'G', 'O', 'CL', 'CG']::text[]),
  prior_loss numeric NOT NULL CHECK (prior_loss >= 0),
  prior_gain numeric NOT NULL CHECK (prior_gain >= 0),
  window_start timestamptz NOT NULL,
  loss_reset_at timestamptz,
  gain_reset_at timestamptz,
  prior_line_ids uuid[] NOT NULL,
  counter_note text CHECK (counter_note IS NULL OR (btrim(counter_note) <> '' AND char_length(counter_note) <= 500)),
  location_label_snapshot text NOT NULL,
  applied_adjustment_id uuid REFERENCES public.inventory_adjustments(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT inventory_count_line_evaluations_line_key UNIQUE (count_line_id),
  CONSTRAINT inventory_count_line_evaluations_difference_check CHECK (delta = counted_quantity - system_quantity),
  CONSTRAINT inventory_count_line_evaluations_window_check CHECK (window_start = submitted_at - interval '30 days'),
  CONSTRAINT inventory_count_line_evaluations_review_check CHECK (
    (outcome = 'auto_applied') = (cardinality(rule_codes) = 0)
    AND (outcome = 'auto_applied') = (applied_adjustment_id IS NOT NULL)
    AND (delta <> 0 OR outcome = 'auto_applied')),
  CONSTRAINT inventory_count_line_evaluations_line_fk FOREIGN KEY (count_line_id, inventory_item_id, inventory_location_id)
    REFERENCES public.inventory_count_lines(id, inventory_item_id, inventory_location_id) ON DELETE CASCADE,
  CONSTRAINT inventory_count_line_evaluations_session_fk FOREIGN KEY (count_session_id, organization_id, inventory_location_id)
    REFERENCES public.inventory_count_sessions(id, organization_id, inventory_location_id) ON DELETE CASCADE,
  CONSTRAINT inventory_count_line_evaluations_item_fk FOREIGN KEY (inventory_item_id, organization_id)
    REFERENCES public.inventory_items(id, organization_id) ON DELETE CASCADE,
  CONSTRAINT inventory_count_line_evaluations_location_fk FOREIGN KEY (inventory_location_id, organization_id)
    REFERENCES public.inventory_locations(id, organization_id)
);
CREATE UNIQUE INDEX inventory_count_line_evaluations_identity_uq
  ON public.inventory_count_line_evaluations (id, count_line_id, organization_id, inventory_item_id, inventory_location_id);
CREATE UNIQUE INDEX inventory_count_line_evaluations_adjustment_uq
  ON public.inventory_count_line_evaluations (applied_adjustment_id) WHERE applied_adjustment_id IS NOT NULL;
-- Cumulative look-back for one item at one location.
CREATE INDEX inventory_count_line_evaluations_cumulative_idx
  ON public.inventory_count_line_evaluations (organization_id, inventory_item_id, inventory_location_id, submitted_at DESC)
  WHERE outcome = 'auto_applied';
-- Held lines: the review queue, the archive guard and the count page.
CREATE INDEX inventory_count_line_evaluations_held_org_idx
  ON public.inventory_count_line_evaluations (organization_id, submitted_at DESC, count_line_id)
  WHERE outcome = 'held';
CREATE INDEX inventory_count_line_evaluations_held_location_idx
  ON public.inventory_count_line_evaluations (inventory_location_id, inventory_item_id)
  WHERE outcome = 'held';
CREATE INDEX inventory_count_line_evaluations_session_idx
  ON public.inventory_count_line_evaluations (count_session_id);

-- ---------------------------------------------------------------------------------------
-- Decisions: at most one per held line, ever. 'superseded' is written by a later count of
-- the same item at the same location; 'approved' and 'rejected' by an owner or admin.
-- ---------------------------------------------------------------------------------------
CREATE TABLE public.inventory_count_line_decisions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  evaluation_id uuid NOT NULL,
  count_line_id uuid NOT NULL,
  inventory_item_id uuid NOT NULL,
  inventory_location_id uuid NOT NULL,
  decision text NOT NULL CHECK (decision IN ('approved', 'rejected', 'superseded')),
  decided_by uuid NOT NULL REFERENCES auth.users(id),
  decided_at timestamptz NOT NULL,
  reason text CHECK (reason IS NULL OR (btrim(reason) <> '' AND char_length(reason) <= 500)),
  exceptional_self_approval boolean NOT NULL DEFAULT false,
  superseded_by_line_id uuid REFERENCES public.inventory_count_lines(id),
  applied_adjustment_id uuid REFERENCES public.inventory_adjustments(id),
  applied_delta numeric,
  balance_before numeric,
  balance_after numeric,
  request_key text CHECK (request_key IS NULL OR (btrim(request_key) <> '' AND char_length(request_key) <= 200)),
  request_hash text CHECK (request_hash IS NULL OR request_hash ~ '^[0-9a-f]{64}$'),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT inventory_count_line_decisions_evaluation_key UNIQUE (evaluation_id),
  CONSTRAINT inventory_count_line_decisions_line_key UNIQUE (count_line_id),
  CONSTRAINT inventory_count_line_decisions_evaluation_fk
    FOREIGN KEY (evaluation_id, count_line_id, organization_id, inventory_item_id, inventory_location_id)
    REFERENCES public.inventory_count_line_evaluations(id, count_line_id, organization_id, inventory_item_id, inventory_location_id)
    ON DELETE CASCADE,
  CONSTRAINT inventory_count_line_decisions_shape_check CHECK (
    (decision = 'superseded') = (superseded_by_line_id IS NOT NULL)
    AND (decision = 'superseded') = (request_key IS NULL)
    AND (request_key IS NULL) = (request_hash IS NULL)
    AND (decision = 'approved') = (applied_adjustment_id IS NOT NULL)
    AND (decision = 'approved') = (applied_delta IS NOT NULL)
    AND (decision = 'approved') = (balance_before IS NOT NULL)
    AND (decision = 'approved') = (balance_after IS NOT NULL)
    AND (NOT exceptional_self_approval OR (decision = 'approved' AND char_length(btrim(coalesce(reason, ''))) >= 10))),
  CONSTRAINT inventory_count_line_decisions_application_check CHECK (
    balance_after IS NULL OR (balance_before >= 0 AND balance_after >= 0 AND balance_after = balance_before + applied_delta))
);
CREATE UNIQUE INDEX inventory_count_line_decisions_adjustment_uq
  ON public.inventory_count_line_decisions (applied_adjustment_id) WHERE applied_adjustment_id IS NOT NULL;
CREATE INDEX inventory_count_line_decisions_request_idx
  ON public.inventory_count_line_decisions (organization_id, request_key) WHERE request_key IS NOT NULL;
-- The approvals of an item at a location (the cumulative checkpoints; rejections never are).
CREATE INDEX inventory_count_line_decisions_reset_idx
  ON public.inventory_count_line_decisions (organization_id, inventory_item_id, inventory_location_id, decided_at DESC)
  WHERE decision = 'approved';
CREATE INDEX inventory_count_line_decisions_org_decided_idx
  ON public.inventory_count_line_decisions (organization_id, decided_at DESC, id);

-- ---------------------------------------------------------------------------------------
-- RLS and grants. Nobody reads or writes these tables directly; every client goes through
-- the SECURITY DEFINER functions below. Supabase's default privileges grant ALL on new
-- tables, so every grant is taken back first.
-- ---------------------------------------------------------------------------------------
ALTER TABLE public.inventory_count_line_evaluations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_count_line_decisions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.inventory_count_line_evaluations, public.inventory_count_line_decisions
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.inventory_count_line_evaluations, public.inventory_count_line_decisions TO service_role;

-- ---------------------------------------------------------------------------------------
-- Append-only. A review row disappears only with its organization or its count line (an
-- inventory item deletion cascades through count lines); nothing is ever updated.
-- ---------------------------------------------------------------------------------------
CREATE FUNCTION public.tg_guard_inventory_count_review()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF NOT EXISTS (SELECT 1 FROM public.organizations WHERE id = OLD.organization_id)
       OR NOT EXISTS (SELECT 1 FROM public.inventory_count_lines WHERE id = OLD.count_line_id) THEN
      RETURN OLD;
    END IF;
    RAISE EXCEPTION 'Inventory count review history cannot be deleted' USING ERRCODE = '42501';
  END IF;
  RAISE EXCEPTION 'Inventory count review history cannot be changed' USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER inventory_count_line_evaluations_guard BEFORE UPDATE OR DELETE ON public.inventory_count_line_evaluations
  FOR EACH ROW EXECUTE FUNCTION public.tg_guard_inventory_count_review();
CREATE TRIGGER inventory_count_line_decisions_guard BEFORE UPDATE OR DELETE ON public.inventory_count_line_decisions
  FOR EACH ROW EXECUTE FUNCTION public.tg_guard_inventory_count_review();

-- Only held lines are decided, and a superseding line must be a later count of the same item
-- at the same location.
CREATE FUNCTION public.tg_check_inventory_count_decision()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  _evaluation public.inventory_count_line_evaluations%ROWTYPE;
BEGIN
  SELECT * INTO _evaluation FROM public.inventory_count_line_evaluations WHERE id = NEW.evaluation_id;
  IF NOT FOUND OR _evaluation.outcome <> 'held' THEN
    RAISE EXCEPTION 'Only a count line held for review can be decided' USING ERRCODE = '23514';
  END IF;
  IF NEW.decision = 'approved' AND NEW.applied_delta <> _evaluation.delta THEN
    RAISE EXCEPTION 'An approval applies exactly the observed difference' USING ERRCODE = '23514';
  END IF;
  IF NEW.decision = 'superseded' AND NOT EXISTS (
    SELECT 1 FROM public.inventory_count_lines later
    WHERE later.id = NEW.superseded_by_line_id
      AND later.inventory_item_id = _evaluation.inventory_item_id
      AND later.inventory_location_id = _evaluation.inventory_location_id
      AND later.created_at >= _evaluation.submitted_at
      AND later.id <> _evaluation.count_line_id) THEN
    RAISE EXCEPTION 'A count line is superseded only by a later count of the same item at the same location'
      USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER inventory_count_line_decisions_check BEFORE INSERT ON public.inventory_count_line_decisions
  FOR EACH ROW EXECUTE FUNCTION public.tg_check_inventory_count_decision();

REVOKE ALL ON FUNCTION public.tg_guard_inventory_count_review() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.tg_check_inventory_count_decision() FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------------------
-- Derived review state, in one place. outcome NULL means the line predates 7G.4.
-- ---------------------------------------------------------------------------------------
CREATE FUNCTION public.inventory_count_line_state(_outcome text, _decision text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT CASE
    WHEN _outcome IS NULL THEN 'legacy'
    WHEN _outcome = 'auto_applied' THEN 'auto_applied'
    WHEN _decision IS NULL THEN 'pending'
    ELSE _decision END;
$$;

-- Whether a line's difference reached stock: before 7G.4, auto-applied, or approved.
CREATE FUNCTION public.inventory_count_line_applied(_outcome text, _decision text)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT _outcome IS NULL OR _outcome = 'auto_applied' OR _decision IS NOT DISTINCT FROM 'approved';
$$;

-- ---------------------------------------------------------------------------------------
-- count-review-v1. The one implementation of the rule; submit and preview both call it.
-- Exact numeric arithmetic, no rounding. Codes are evaluated independently.
-- ---------------------------------------------------------------------------------------
CREATE FUNCTION public.inventory_count_review_evaluate(
  _organization_id uuid,
  _inventory_item_id uuid,
  _inventory_location_id uuid,
  _system_quantity numeric,
  _counted_quantity numeric,
  _submitted_at timestamptz
)
RETURNS TABLE (
  held boolean,
  rule_codes text[],
  prior_loss numeric,
  prior_gain numeric,
  window_start timestamptz,
  loss_reset_at timestamptz,
  gain_reset_at timestamptz,
  prior_line_ids uuid[]
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_variable
DECLARE
  _loss numeric := greatest(_system_quantity - _counted_quantity, 0);
  _gain numeric := greatest(_counted_quantity - _system_quantity, 0);
  _codes text[] := '{}';
BEGIN
  window_start := _submitted_at - interval '30 days';

  -- Only an approved reconciliation restarts a cumulative sum, and only its own direction:
  -- an approved loss closes the earlier losses, an approved gain the earlier gains. A
  -- rejection never does, whoever rejects (the counter, another administrator or the only
  -- one), and neither does a supersession.
  SELECT max(decision.decided_at) FILTER (WHERE reviewed.delta < 0),
         max(decision.decided_at) FILTER (WHERE reviewed.delta > 0)
  INTO loss_reset_at, gain_reset_at
  FROM public.inventory_count_line_decisions decision
  JOIN public.inventory_count_line_evaluations reviewed ON reviewed.id = decision.evaluation_id
  WHERE decision.organization_id = _organization_id
    AND decision.inventory_item_id = _inventory_item_id
    AND decision.inventory_location_id = _inventory_location_id
    AND decision.decision = 'approved';

  SELECT coalesce(sum(-earlier.delta) FILTER (WHERE earlier.delta < 0), 0),
         coalesce(sum(earlier.delta) FILTER (WHERE earlier.delta > 0), 0),
         coalesce(array_agg(earlier.count_line_id ORDER BY earlier.submitted_at, earlier.count_line_id), '{}')
  INTO prior_loss, prior_gain, prior_line_ids
  FROM public.inventory_count_line_evaluations earlier
  WHERE earlier.organization_id = _organization_id
    AND earlier.inventory_item_id = _inventory_item_id
    AND earlier.inventory_location_id = _inventory_location_id
    AND earlier.outcome = 'auto_applied'
    AND earlier.submitted_at > window_start
    AND earlier.submitted_at < _submitted_at
    AND ((earlier.delta < 0 AND (loss_reset_at IS NULL OR earlier.submitted_at > loss_reset_at))
      OR (earlier.delta > 0 AND (gain_reset_at IS NULL OR earlier.submitted_at > gain_reset_at)));

  IF _loss >= 3 THEN _codes := _codes || 'L1'::text; END IF;
  IF _loss >= 2 AND _loss >= 0.25 * _system_quantity THEN _codes := _codes || 'L2'::text; END IF;
  IF _counted_quantity = 0 AND _system_quantity >= 2 THEN _codes := _codes || 'Z'::text; END IF;
  IF _gain >= 3 THEN _codes := _codes || 'G'::text; END IF;
  IF _system_quantity = 0 AND _counted_quantity > 0 THEN _codes := _codes || 'O'::text; END IF;
  IF _loss > 0 AND _loss + prior_loss >= 3 THEN _codes := _codes || 'CL'::text; END IF;
  IF _gain > 0 AND _gain + prior_gain >= 3 THEN _codes := _codes || 'CG'::text; END IF;

  held := cardinality(_codes) > 0;
  rule_codes := _codes;
  RETURN NEXT;
END;
$$;
REVOKE ALL ON FUNCTION public.inventory_count_review_evaluate(uuid, uuid, uuid, numeric, numeric, timestamptz)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.inventory_count_line_state(text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.inventory_count_line_applied(text, text) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------------------
-- The count. Validation, request hash, idempotency, lock order and staleness are exactly
-- Phase 7A.2's; counter notes are not part of the hash. Per line, in item-id order:
-- record the observation, supersede older pending lines of this item here, evaluate, then
-- either apply (as before) or hold (version moves, quantity does not, no ledger row).
-- _allow_review = false is the deployed application's path: it can never hold a line.
-- ---------------------------------------------------------------------------------------
CREATE FUNCTION public.inventory_count_submit(
  _organization_id uuid,
  _inventory_location_id uuid,
  _lines jsonb,
  _idempotency_key text,
  _line_notes jsonb,
  _allow_review boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _key text := btrim(coalesce(_idempotency_key, ''));
  _element jsonb;
  _item_ids uuid[] := '{}';
  _versions bigint[] := '{}';
  _quantities numeric[] := '{}';
  _raw_quantity text;
  _quantity numeric;
  _hash text;
  _existing public.inventory_count_sessions%ROWTYPE;
  _location public.inventory_locations%ROWTYPE;
  _countable record;
  _countable_count integer;
  _matched integer;
  _submitted_at timestamptz;
  _session_id uuid;
  _line_id uuid;
  _previous numeric;
  _changed integer := 0;
  _result jsonb;
  _i integer;
  _notes jsonb := '{}'::jsonb;
  _note_key text;
  _note_value jsonb;
  _note text;
  _role public.org_role;
  _evaluation record;
  _adjustment_id uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_member(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: organization membership required' USING ERRCODE = '42501';
  END IF;
  IF _key = '' OR char_length(_key) > 200 THEN
    RAISE EXCEPTION 'A count request key is required' USING ERRCODE = '22023';
  END IF;
  IF _inventory_location_id IS NULL THEN
    RAISE EXCEPTION 'Choose an inventory location' USING ERRCODE = '22023';
  END IF;
  IF _lines IS NULL OR jsonb_typeof(_lines) <> 'array' OR jsonb_array_length(_lines) = 0 THEN
    RAISE EXCEPTION 'A count must include every item at the location' USING ERRCODE = '22023';
  END IF;
  IF jsonb_array_length(_lines) > 1000 THEN
    RAISE EXCEPTION 'A count can include at most 1000 items' USING ERRCODE = '22023';
  END IF;

  FOR _element IN
    SELECT value FROM jsonb_array_elements(_lines) ORDER BY value->>'inventoryItemId'
  LOOP
    IF jsonb_typeof(_element) <> 'object'
       OR coalesce(_element->>'inventoryItemId', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       OR coalesce(_element->>'observedVersion', '') !~ '^[1-9][0-9]{0,17}$' THEN
      RAISE EXCEPTION 'Invalid count line' USING ERRCODE = '22023';
    END IF;
    _raw_quantity := btrim(coalesce(_element->>'countedQuantity', ''));
    IF jsonb_typeof(_element->'countedQuantity') NOT IN ('string', 'number') OR _raw_quantity = '' THEN
      RAISE EXCEPTION 'Enter a quantity for every item (0 if there is none)' USING ERRCODE = '22023';
    END IF;
    IF _raw_quantity !~ '^[0-9]{1,10}(\.[0-9]+)?$' THEN
      RAISE EXCEPTION 'Quantities must be zero or more' USING ERRCODE = '22023';
    END IF;
    _quantity := _raw_quantity::numeric;
    IF _quantity > 1000000000 OR scale(trim_scale(_quantity)) > 6 THEN
      RAISE EXCEPTION 'Quantities must be at most 1,000,000,000 with up to six decimal places' USING ERRCODE = '22023';
    END IF;
    IF (_element->>'inventoryItemId')::uuid = ANY (_item_ids) THEN
      RAISE EXCEPTION 'Each item can be counted only once' USING ERRCODE = '22023';
    END IF;
    _item_ids := _item_ids || (_element->>'inventoryItemId')::uuid;
    _versions := _versions || (_element->>'observedVersion')::bigint;
    _quantities := _quantities || trim_scale(_quantity);
  END LOOP;

  -- Counter notes: an object keyed by counted item id; blank notes are dropped.
  IF _line_notes IS NOT NULL AND jsonb_typeof(_line_notes) <> 'null' THEN
    IF jsonb_typeof(_line_notes) <> 'object' THEN
      RAISE EXCEPTION 'Count notes must be keyed by inventory item' USING ERRCODE = '22023';
    END IF;
    FOR _note_key, _note_value IN SELECT key, value FROM jsonb_each(_line_notes) LOOP
      IF _note_key !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
         OR NOT (_note_key::uuid = ANY (_item_ids)) THEN
        RAISE EXCEPTION 'A count note names an item that is not in this count' USING ERRCODE = '22023';
      END IF;
      IF jsonb_typeof(_note_value) NOT IN ('string', 'null') THEN
        RAISE EXCEPTION 'Count notes must be text' USING ERRCODE = '22023';
      END IF;
      _note := nullif(btrim(coalesce(_note_value #>> '{}', '')), '');
      IF char_length(_note) > 500 THEN
        RAISE EXCEPTION 'Count notes can be at most 500 characters' USING ERRCODE = '22023';
      END IF;
      IF _note IS NOT NULL THEN
        _notes := _notes || jsonb_build_object(lower(_note_key), _note);
      END IF;
    END LOOP;
  END IF;

  SELECT encode(extensions.digest(
      _organization_id::text || '|' || _inventory_location_id::text || '|' || string_agg(
        _item_ids[i]::text || ':' || _versions[i]::text || ':' || _quantities[i]::text, ',' ORDER BY _item_ids[i]),
      'sha256'), 'hex')
  INTO _hash
  FROM generate_subscripts(_item_ids, 1) AS i;

  SELECT * INTO _existing FROM public.inventory_count_sessions
  WHERE organization_id = _organization_id AND idempotency_key = _key;
  IF FOUND THEN
    RETURN public.inventory_count_replay(_existing, _inventory_location_id, _hash);
  END IF;

  PERFORM 1 FROM public.inventory_items
  WHERE organization_id = _organization_id AND id = ANY (_item_ids)
  ORDER BY id FOR UPDATE;

  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id
  FOR UPDATE;
  IF NOT FOUND OR _location.kind <> 'storage' OR NOT _location.active THEN
    RAISE EXCEPTION 'This inventory location is not available for counting' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO _existing FROM public.inventory_count_sessions
  WHERE organization_id = _organization_id AND idempotency_key = _key;
  IF FOUND THEN
    RETURN public.inventory_count_replay(_existing, _inventory_location_id, _hash);
  END IF;

  SELECT count(*),
         count(*) FILTER (WHERE EXISTS (
           SELECT 1 FROM generate_subscripts(_item_ids, 1) AS i
           WHERE _item_ids[i] = countable.inventory_item_id AND _versions[i] = countable.version))
  INTO _countable_count, _matched
  FROM public.inventory_countable_balances(_organization_id, _location.id) countable;
  IF _countable_count <> cardinality(_item_ids) OR _matched <> _countable_count THEN
    RAISE EXCEPTION 'Inventory changed while you were counting. Reload this location and confirm the quantities again.'
      USING ERRCODE = '55000';
  END IF;

  SELECT count(*) INTO _changed
  FROM public.inventory_countable_balances(_organization_id, _location.id) countable
  JOIN generate_subscripts(_item_ids, 1) AS i ON _item_ids[i] = countable.inventory_item_id
  WHERE _quantities[i] <> countable.quantity;

  SELECT role INTO _role FROM public.organization_memberships
  WHERE organization_id = _organization_id AND user_id = auth.uid() AND active;

  _submitted_at := clock_timestamp();
  INSERT INTO public.inventory_count_sessions
    (organization_id, inventory_location_id, counted_by, submitted_at, line_count, changed_count,
     idempotency_key, request_hash)
  VALUES (_organization_id, _location.id, auth.uid(), _submitted_at, cardinality(_item_ids), _changed, _key, _hash)
  RETURNING id INTO _session_id;

  FOR _i IN 1 .. cardinality(_item_ids) LOOP
    SELECT * INTO _countable FROM public.inventory_countable_balances(_organization_id, _location.id) countable
    WHERE countable.inventory_item_id = _item_ids[_i];
    _previous := _countable.quantity;

    INSERT INTO public.inventory_count_lines
      (organization_id, count_session_id, inventory_item_id, inventory_location_id, previous_quantity,
       counted_quantity, delta, observed_version, item_name, item_sku, item_unit, created_at)
    VALUES (_organization_id, _session_id, _item_ids[_i], _location.id, _previous, _quantities[_i],
       _quantities[_i] - _previous, _versions[_i], _countable.item_name, _countable.item_sku,
       _countable.item_unit, _submitted_at)
    RETURNING id INTO _line_id;

    -- A later count of this item here ends every older line still awaiting review.
    INSERT INTO public.inventory_count_line_decisions
      (organization_id, evaluation_id, count_line_id, inventory_item_id, inventory_location_id,
       decision, decided_by, decided_at, superseded_by_line_id)
    SELECT pending.organization_id, pending.id, pending.count_line_id, pending.inventory_item_id,
       pending.inventory_location_id, 'superseded', auth.uid(), _submitted_at, _line_id
    FROM public.inventory_count_line_evaluations pending
    WHERE pending.organization_id = _organization_id
      AND pending.inventory_item_id = _item_ids[_i]
      AND pending.inventory_location_id = _location.id
      AND pending.outcome = 'held'
      AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided
                      WHERE decided.evaluation_id = pending.id)
    ORDER BY pending.submitted_at, pending.count_line_id;

    SELECT * INTO _evaluation FROM public.inventory_count_review_evaluate(
      _organization_id, _item_ids[_i], _location.id, _previous, _quantities[_i], _submitted_at);

    IF NOT _evaluation.held THEN
      -- Zero deltas still go through the primitive: the version moves, so any other count
      -- opened before this one is stale, and the ledger row is the invoice-removal checkpoint.
      _result := public.inventory_apply_balance_delta(
        _organization_id, _item_ids[_i], _location.id, _quantities[_i] - _previous);

      INSERT INTO public.inventory_adjustments
        (organization_id, inventory_item_id, inventory_location_id, adjustment_amount, previous_quantity,
         new_quantity, reason, created_by, created_at, source_type, inventory_count_line_id)
      VALUES (_organization_id, _item_ids[_i], _location.id, _quantities[_i] - _previous,
         (_result->>'itemPreviousQuantity')::numeric, (_result->>'itemQuantity')::numeric, 'Physical count',
         auth.uid(), _submitted_at, 'physical_count', _line_id)
      RETURNING id INTO _adjustment_id;
    ELSE
      IF NOT _allow_review THEN
        RAISE EXCEPTION 'Some of these differences need an administrator''s review, and this version of SportSpend cannot send them for review. Refresh the page to update SportSpend, then save the count again. Nothing was saved.'
          USING ERRCODE = '55000';
      END IF;
      -- Held: the quantity stays, the version moves, no ledger row.
      PERFORM public.inventory_apply_balance_delta(_organization_id, _item_ids[_i], _location.id, 0);
      _adjustment_id := NULL;
    END IF;

    INSERT INTO public.inventory_count_line_evaluations
      (organization_id, count_line_id, count_session_id, inventory_item_id, inventory_location_id,
       submitted_at, counter_role, system_quantity, counted_quantity, delta, outcome, rule_version,
       rule_codes, prior_loss, prior_gain, window_start, loss_reset_at, gain_reset_at, prior_line_ids, counter_note,
       location_label_snapshot, applied_adjustment_id)
    VALUES (_organization_id, _line_id, _session_id, _item_ids[_i], _location.id,
       _submitted_at, _role, _previous, _quantities[_i], _quantities[_i] - _previous,
       CASE WHEN _evaluation.held THEN 'held' ELSE 'auto_applied' END, 'count-review-v1',
       _evaluation.rule_codes, _evaluation.prior_loss, _evaluation.prior_gain, _evaluation.window_start,
       _evaluation.loss_reset_at, _evaluation.gain_reset_at, _evaluation.prior_line_ids, _notes->>lower(_item_ids[_i]::text),
       _location.name, _adjustment_id);
  END LOOP;

  RETURN public.inventory_count_summary(_session_id, false);
END;
$$;
REVOKE ALL ON FUNCTION public.inventory_count_submit(uuid, uuid, jsonb, text, jsonb, boolean)
  FROM PUBLIC, anon, authenticated;

-- The deployed application's signature. Same contract as 7A.2 for every count that holds
-- nothing; a count that would hold a line is refused whole (see inventory_count_submit).
CREATE OR REPLACE FUNCTION public.submit_inventory_count(
  _organization_id uuid,
  _inventory_location_id uuid,
  _lines jsonb,
  _idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN public.inventory_count_submit(_organization_id, _inventory_location_id, _lines, _idempotency_key, NULL, false);
END;
$$;

-- The 7G.4 application's signature: the same count, with optional counter notes
-- ({ "<inventoryItemId>": "note" }, at most 500 characters each), and review holds allowed.
CREATE FUNCTION public.submit_inventory_count(
  _organization_id uuid,
  _inventory_location_id uuid,
  _lines jsonb,
  _idempotency_key text,
  _line_notes jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN public.inventory_count_submit(_organization_id, _inventory_location_id, _lines, _idempotency_key,
    coalesce(_line_notes, '{}'::jsonb), true);
END;
$$;
REVOKE ALL ON FUNCTION public.submit_inventory_count(uuid, uuid, jsonb, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_inventory_count(uuid, uuid, jsonb, text) TO authenticated;
REVOKE ALL ON FUNCTION public.submit_inventory_count(uuid, uuid, jsonb, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_inventory_count(uuid, uuid, jsonb, text, jsonb) TO authenticated;

-- The saved-count summary and what a replay returns. Outcomes are as decided at submission,
-- so a replay returns the original result even after a later review:
--   changedCount / appliedCount  lines whose (non-zero) difference was applied at submission
--   heldCount / heldItems        lines held for review
--   differenceCount              every line whose count differed from the system
CREATE OR REPLACE FUNCTION public.inventory_count_summary(_session_id uuid, _replayed boolean)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'sessionId', session.id,
    'locationId', session.inventory_location_id,
    'locationName', location.name,
    'submittedAt', session.submitted_at,
    'lineCount', session.line_count,
    'changedCount', outcome.applied_changed,
    'appliedCount', outcome.applied_changed,
    'heldCount', outcome.held,
    'differenceCount', session.changed_count,
    'heldItems', outcome.held_items,
    'replayed', _replayed)
  FROM public.inventory_count_sessions session
  JOIN public.inventory_locations location ON location.id = session.inventory_location_id
  CROSS JOIN LATERAL (
    SELECT
      (count(*) FILTER (WHERE line.delta <> 0 AND evaluation.outcome IS DISTINCT FROM 'held'))::integer AS applied_changed,
      (count(*) FILTER (WHERE evaluation.outcome = 'held'))::integer AS held,
      coalesce(jsonb_agg(jsonb_build_object(
          'inventoryItemId', line.inventory_item_id,
          'name', line.item_name,
          'unit', line.item_unit,
          'systemQuantity', trim_scale(line.previous_quantity)::text,
          'countedQuantity', trim_scale(line.counted_quantity)::text,
          'difference', trim_scale(line.delta)::text,
          'ruleCodes', to_jsonb(evaluation.rule_codes))
        ORDER BY lower(line.item_name), line.inventory_item_id)
        FILTER (WHERE evaluation.outcome = 'held'), '[]'::jsonb) AS held_items
    FROM public.inventory_count_lines line
    LEFT JOIN public.inventory_count_line_evaluations evaluation ON evaluation.count_line_id = line.id
    WHERE line.count_session_id = session.id
  ) outcome
  WHERE session.id = _session_id;
$$;

-- ---------------------------------------------------------------------------------------
-- Preview: what count-review-v1 would do with these quantities now. Read-only, member-only,
-- never authoritative (stock can move before the count is saved; the save decides).
-- ---------------------------------------------------------------------------------------
CREATE FUNCTION public.preview_inventory_count(
  _organization_id uuid,
  _inventory_location_id uuid,
  _lines jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _location public.inventory_locations%ROWTYPE;
  _element jsonb;
  _raw_quantity text;
  _quantity numeric;
  _item_id uuid;
  _seen uuid[] := '{}';
  _countable record;
  _evaluation record;
  _stale boolean := false;
  _now timestamptz := clock_timestamp();
  _items jsonb := '[]'::jsonb;
  _held integer := 0;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_member(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: organization membership required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id;
  IF NOT FOUND OR _location.kind <> 'storage' OR NOT _location.active THEN
    RAISE EXCEPTION 'This inventory location is not available for counting' USING ERRCODE = 'P0002';
  END IF;
  IF _lines IS NULL OR jsonb_typeof(_lines) <> 'array' OR jsonb_array_length(_lines) = 0
     OR jsonb_array_length(_lines) > 1000 THEN
    RAISE EXCEPTION 'A count must include every item at the location' USING ERRCODE = '22023';
  END IF;

  FOR _element IN
    SELECT value FROM jsonb_array_elements(_lines) ORDER BY value->>'inventoryItemId'
  LOOP
    IF jsonb_typeof(_element) <> 'object'
       OR coalesce(_element->>'inventoryItemId', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       OR coalesce(_element->>'observedVersion', '') !~ '^[1-9][0-9]{0,17}$' THEN
      RAISE EXCEPTION 'Invalid count line' USING ERRCODE = '22023';
    END IF;
    _raw_quantity := btrim(coalesce(_element->>'countedQuantity', ''));
    IF jsonb_typeof(_element->'countedQuantity') NOT IN ('string', 'number')
       OR _raw_quantity !~ '^[0-9]{1,10}(\.[0-9]+)?$' THEN
      RAISE EXCEPTION 'Quantities must be zero or more' USING ERRCODE = '22023';
    END IF;
    _quantity := trim_scale(_raw_quantity::numeric);
    IF _quantity > 1000000000 OR scale(_quantity) > 6 THEN
      RAISE EXCEPTION 'Quantities must be at most 1,000,000,000 with up to six decimal places' USING ERRCODE = '22023';
    END IF;
    _item_id := (_element->>'inventoryItemId')::uuid;
    IF _item_id = ANY (_seen) THEN
      RAISE EXCEPTION 'Each item can be counted only once' USING ERRCODE = '22023';
    END IF;
    _seen := _seen || _item_id;

    SELECT * INTO _countable FROM public.inventory_countable_balances(_organization_id, _location.id) countable
    WHERE countable.inventory_item_id = _item_id;
    IF NOT FOUND THEN
      _stale := true;
      CONTINUE;
    END IF;
    IF _countable.version <> (_element->>'observedVersion')::bigint THEN
      _stale := true;
    END IF;

    SELECT * INTO _evaluation FROM public.inventory_count_review_evaluate(
      _organization_id, _item_id, _location.id, _countable.quantity, _quantity, _now);
    IF _evaluation.held THEN _held := _held + 1; END IF;
    _items := _items || jsonb_build_object(
      'inventoryItemId', _item_id,
      'predictedOutcome', CASE WHEN _evaluation.held THEN 'held' ELSE 'auto_applied' END,
      'ruleCodes', to_jsonb(_evaluation.rule_codes));
  END LOOP;

  IF (SELECT count(*) FROM public.inventory_countable_balances(_organization_id, _location.id)) <> cardinality(_seen) THEN
    _stale := true;
  END IF;

  RETURN jsonb_build_object('ruleVersion', 'count-review-v1', 'stale', _stale, 'heldCount', _held, 'items', _items);
END;
$$;
REVOKE ALL ON FUNCTION public.preview_inventory_count(uuid, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.preview_inventory_count(uuid, uuid, jsonb) TO authenticated;

-- ---------------------------------------------------------------------------------------
-- The count page (members). Unchanged fields plus, per item, the review state of its latest
-- count here: 'pending' (held, awaiting review) or 'recount_requested' (held and rejected).
-- No counter identity and no reason is shown.
-- ---------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_inventory_count_location(_organization_id uuid, _inventory_location_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _location public.inventory_locations%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_member(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: organization membership required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id;
  IF NOT FOUND OR _location.kind <> 'storage' OR NOT _location.active THEN
    RAISE EXCEPTION 'This inventory location is not available for counting' USING ERRCODE = 'P0002';
  END IF;
  RETURN jsonb_build_object(
    'location', jsonb_build_object('id', _location.id, 'name', _location.name,
      'lastCountedAt', (SELECT max(submitted_at) FROM public.inventory_count_sessions
                        WHERE inventory_location_id = _location.id),
      'pendingReviewCount', (SELECT count(*) FROM public.inventory_count_line_evaluations pending
                             WHERE pending.inventory_location_id = _location.id AND pending.outcome = 'held'
                               AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided
                                               WHERE decided.evaluation_id = pending.id))),
    'items', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
          'inventoryItemId', countable.inventory_item_id,
          'name', countable.item_name,
          'sku', countable.item_sku,
          'manufacturer', countable.item_manufacturer,
          'unit', countable.item_unit,
          'quantity', trim_scale(countable.quantity)::text,
          'version', countable.version,
          'archived', NOT countable.item_active,
          'reviewState', review.state,
          'underReview', coalesce(review.state = 'pending', false),
          'reviewSince', review.since)
        ORDER BY lower(countable.item_name), countable.inventory_item_id)
      FROM public.inventory_countable_balances(_organization_id, _location.id) countable
      LEFT JOIN LATERAL (
        SELECT CASE WHEN decided.decision IS NULL THEN 'pending' ELSE 'recount_requested' END AS state,
               coalesce(decided.decided_at, latest.created_at) AS since
        FROM (SELECT line.id, line.created_at FROM public.inventory_count_lines line
              WHERE line.inventory_item_id = countable.inventory_item_id
                AND line.inventory_location_id = _location.id
              ORDER BY line.created_at DESC, line.id DESC LIMIT 1) latest
        JOIN public.inventory_count_line_evaluations evaluation
          ON evaluation.count_line_id = latest.id AND evaluation.outcome = 'held'
        LEFT JOIN public.inventory_count_line_decisions decided ON decided.count_line_id = latest.id
        WHERE decided.decision IS NULL OR decided.decision = 'rejected'
      ) review ON true), '[]'::jsonb)
  );
END;
$$;

-- ---------------------------------------------------------------------------------------
-- Location guard (7A.1) plus one rule: a location with counts awaiting review cannot be
-- archived until they are decided (the review would otherwise have nowhere to apply).
-- ---------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tg_guard_inventory_location()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD.kind = 'unassigned' AND EXISTS (SELECT 1 FROM public.organizations WHERE id = OLD.organization_id) THEN
      RAISE EXCEPTION 'The Unassigned inventory location cannot be deleted' USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
  END IF;

  IF NEW.organization_id IS DISTINCT FROM OLD.organization_id THEN
    RAISE EXCEPTION 'Inventory locations cannot move between organizations' USING ERRCODE = '42501';
  END IF;
  IF NEW.kind IS DISTINCT FROM OLD.kind THEN
    RAISE EXCEPTION 'An inventory location''s kind cannot change' USING ERRCODE = '42501';
  END IF;
  IF OLD.kind = 'unassigned' AND (NEW.name IS DISTINCT FROM OLD.name
      OR NEW.description IS DISTINCT FROM OLD.description OR NEW.active IS DISTINCT FROM OLD.active) THEN
    RAISE EXCEPTION 'The Unassigned inventory location is protected and cannot be changed' USING ERRCODE = '42501';
  END IF;
  IF OLD.active AND NOT NEW.active AND EXISTS (
    SELECT 1 FROM public.inventory_location_balances
    WHERE inventory_location_id = OLD.id AND quantity <> 0
  ) THEN
    RAISE EXCEPTION 'Move all stock out of % before archiving it', OLD.name USING ERRCODE = '55000';
  END IF;
  IF OLD.active AND NOT NEW.active AND EXISTS (
    SELECT 1 FROM public.inventory_count_line_evaluations pending
    WHERE pending.inventory_location_id = OLD.id AND pending.outcome = 'held'
      AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided
                      WHERE decided.evaluation_id = pending.id)
  ) THEN
    RAISE EXCEPTION 'Review the counts awaiting approval at % before archiving it', OLD.name USING ERRCODE = '55000';
  END IF;
  RETURN NEW;
END;
$$;

-- ---------------------------------------------------------------------------------------
-- Count history (owner/admin), same signature as 7B.2. changed_count and
-- correction_summary now describe APPLIED corrections only (before-7G.4 lines, auto-applied
-- lines and approved lines); _changed_only keeps counts with at least one applied
-- correction. For counts submitted before 7G.4 every value is unchanged.
-- ---------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.list_inventory_count_history(
  _organization_id uuid,
  _inventory_location_id uuid DEFAULT NULL,
  _counted_by uuid DEFAULT NULL,
  _changed_only boolean DEFAULT false,
  _submitted_from timestamptz DEFAULT NULL,
  _submitted_before timestamptz DEFAULT NULL,
  _limit integer DEFAULT 50,
  _after_submitted_at timestamptz DEFAULT NULL,
  _after_id uuid DEFAULT NULL
)
RETURNS TABLE (
  count_session_id uuid,
  submitted_at timestamptz,
  inventory_location_id uuid,
  location_name text,
  location_active boolean,
  counted_by uuid,
  counted_by_name text,
  line_count integer,
  changed_count integer,
  correction_summary jsonb
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: owner or admin access required' USING ERRCODE = '42501';
  END IF;
  IF _changed_only IS NULL THEN
    RAISE EXCEPTION 'Choose whether to show only counts with corrections' USING ERRCODE = '22023';
  END IF;
  IF _limit IS NULL OR _limit < 1 OR _limit > 200 THEN
    RAISE EXCEPTION 'Page size must be between 1 and 200' USING ERRCODE = '22023';
  END IF;
  IF (_after_id IS NULL) <> (_after_submitted_at IS NULL) THEN
    RAISE EXCEPTION 'An incomplete page cursor was supplied' USING ERRCODE = '22023';
  END IF;
  IF _submitted_from IS NOT NULL AND _submitted_before IS NOT NULL AND _submitted_from >= _submitted_before THEN
    RAISE EXCEPTION 'The start of the date range must be before its end' USING ERRCODE = '22023';
  END IF;

  RETURN QUERY
  WITH page AS (
    SELECT session.id, session.submitted_at, session.inventory_location_id, session.counted_by,
      session.line_count
    FROM public.inventory_count_sessions session
    WHERE session.organization_id = _organization_id
      AND (_inventory_location_id IS NULL OR session.inventory_location_id = _inventory_location_id)
      AND (_counted_by IS NULL OR session.counted_by = _counted_by)
      AND (NOT _changed_only OR (session.changed_count > 0 AND EXISTS (
        SELECT 1 FROM public.inventory_count_lines line
        LEFT JOIN public.inventory_count_line_evaluations evaluation ON evaluation.count_line_id = line.id
        LEFT JOIN public.inventory_count_line_decisions decided ON decided.count_line_id = line.id
        WHERE line.count_session_id = session.id AND line.delta <> 0
          AND public.inventory_count_line_applied(evaluation.outcome, decided.decision))))
      AND (_submitted_from IS NULL OR session.submitted_at >= _submitted_from)
      AND (_submitted_before IS NULL OR session.submitted_at < _submitted_before)
      AND (_after_id IS NULL OR (session.submitted_at, session.id) < (_after_submitted_at, _after_id))
    ORDER BY session.submitted_at DESC, session.id DESC
    LIMIT _limit
  ),
  applied AS (
    SELECT line.count_session_id, line.item_unit, line.delta
    FROM public.inventory_count_lines line
    LEFT JOIN public.inventory_count_line_evaluations evaluation ON evaluation.count_line_id = line.id
    LEFT JOIN public.inventory_count_line_decisions decided ON decided.count_line_id = line.id
    WHERE line.count_session_id IN (SELECT page.id FROM page) AND line.organization_id = _organization_id
      AND line.delta <> 0
      AND public.inventory_count_line_applied(evaluation.outcome, decided.decision)
  ),
  identities AS (
    SELECT identity.user_id, identity.display_name
    FROM public.list_organization_member_identities(_organization_id) identity
    WHERE identity.user_id IN (SELECT page.counted_by FROM page)
  )
  SELECT page.id, page.submitted_at, page.inventory_location_id, location.name, location.active,
    page.counted_by, coalesce(identities.display_name, 'Former member'), page.line_count,
    (SELECT count(*)::integer FROM applied WHERE applied.count_session_id = page.id),
    coalesce((
      SELECT jsonb_agg(jsonb_build_object(
          'unit', by_unit.unit,
          'changedLines', by_unit.changed_lines,
          'netDelta', by_unit.net_delta,
          'increase', by_unit.increase,
          'decrease', by_unit.decrease)
        ORDER BY by_unit.unit COLLATE "C")
      FROM (
        SELECT applied.item_unit AS unit, count(*)::integer AS changed_lines,
          trim_scale(sum(applied.delta)) AS net_delta,
          trim_scale(coalesce(sum(applied.delta) FILTER (WHERE applied.delta > 0), 0)) AS increase,
          trim_scale(coalesce(sum(applied.delta) FILTER (WHERE applied.delta < 0), 0)) AS decrease
        FROM applied
        WHERE applied.count_session_id = page.id
        GROUP BY applied.item_unit
      ) by_unit), '[]'::jsonb)
  FROM page
  JOIN public.inventory_locations location
    ON location.id = page.inventory_location_id AND location.organization_id = _organization_id
  LEFT JOIN identities ON identities.user_id = page.counted_by
  ORDER BY page.submitted_at DESC, page.id DESC;
END;
$$;

-- ---------------------------------------------------------------------------------------
-- One count (owner/admin), same signature as 7B.2. Compatible keys keep APPLIED meaning:
-- changedCount, correctionSummary and each line's delta count only what reached stock (a
-- held, rejected or superseded line has delta 0). New keys carry the full record:
-- observedDifferenceCount, reviewSummary, and per line observedDelta and review (state,
-- rule version and codes, cumulative inputs, counter note and the decision).
-- ---------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_inventory_count_session(_organization_id uuid, _count_session_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _session public.inventory_count_sessions%ROWTYPE;
  _location public.inventory_locations%ROWTYPE;
  _counted_by_name text;
  _identities jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: owner or admin access required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO _session FROM public.inventory_count_sessions
  WHERE id = _count_session_id AND organization_id = _organization_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Count not found' USING ERRCODE = 'P0002'; END IF;
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _session.inventory_location_id AND organization_id = _organization_id;
  SELECT coalesce(jsonb_object_agg(identity.user_id, identity.display_name), '{}'::jsonb) INTO _identities
  FROM public.list_organization_member_identities(_organization_id) identity;
  _counted_by_name := coalesce(_identities->>(_session.counted_by::text), 'Former member');

  RETURN (
    WITH lines AS (
      SELECT line.*, NOT item.active AS archived_now, evaluation.id AS evaluation_id, evaluation.outcome,
        evaluation.rule_version, evaluation.rule_codes, evaluation.prior_loss, evaluation.prior_gain,
        evaluation.window_start, evaluation.loss_reset_at, evaluation.gain_reset_at, evaluation.counter_note, evaluation.counter_role,
        evaluation.location_label_snapshot, evaluation.applied_adjustment_id AS auto_adjustment_id,
        decided.decision, decided.decided_by, decided.decided_at, decided.reason, decided.exceptional_self_approval,
        decided.applied_adjustment_id AS approval_adjustment_id, decided.applied_delta, decided.balance_before,
        decided.balance_after, decided.superseded_by_line_id,
        (SELECT later.count_session_id FROM public.inventory_count_lines later
         WHERE later.id = decided.superseded_by_line_id) AS superseded_by_session_id,
        public.inventory_count_line_state(evaluation.outcome, decided.decision) AS state,
        public.inventory_count_line_applied(evaluation.outcome, decided.decision) AS applied
      FROM public.inventory_count_lines line
      JOIN public.inventory_items item
        ON item.id = line.inventory_item_id AND item.organization_id = line.organization_id
      LEFT JOIN public.inventory_count_line_evaluations evaluation ON evaluation.count_line_id = line.id
      LEFT JOIN public.inventory_count_line_decisions decided ON decided.count_line_id = line.id
      WHERE line.count_session_id = _session.id AND line.organization_id = _organization_id
    )
    SELECT jsonb_build_object(
      'sessionId', _session.id,
      'submittedAt', _session.submitted_at,
      'locationId', _location.id,
      'locationName', _location.name,
      'locationActive', _location.active,
      'countedBy', _session.counted_by,
      'countedByName', _counted_by_name,
      'lineCount', _session.line_count,
      'changedCount', (SELECT count(*) FROM lines WHERE lines.delta <> 0 AND lines.applied),
      'observedDifferenceCount', _session.changed_count,
      'reviewSummary', jsonb_build_object(
        'legacy', (SELECT count(*) FROM lines WHERE lines.state = 'legacy' AND lines.delta <> 0),
        'autoApplied', (SELECT count(*) FROM lines WHERE lines.state = 'auto_applied' AND lines.delta <> 0),
        'pending', (SELECT count(*) FROM lines WHERE lines.state = 'pending'),
        'approved', (SELECT count(*) FROM lines WHERE lines.state = 'approved'),
        'rejected', (SELECT count(*) FROM lines WHERE lines.state = 'rejected'),
        'superseded', (SELECT count(*) FROM lines WHERE lines.state = 'superseded')),
      'correctionSummary', coalesce((
        SELECT jsonb_agg(jsonb_build_object(
            'unit', by_unit.unit,
            'changedLines', by_unit.changed_lines,
            'netDelta', by_unit.net_delta,
            'increase', by_unit.increase,
            'decrease', by_unit.decrease)
          ORDER BY by_unit.unit COLLATE "C")
        FROM (
          SELECT lines.item_unit AS unit, count(*)::integer AS changed_lines,
            trim_scale(sum(lines.delta)) AS net_delta,
            trim_scale(coalesce(sum(lines.delta) FILTER (WHERE lines.delta > 0), 0)) AS increase,
            trim_scale(coalesce(sum(lines.delta) FILTER (WHERE lines.delta < 0), 0)) AS decrease
          FROM lines
          WHERE lines.delta <> 0 AND lines.applied
          GROUP BY lines.item_unit
        ) by_unit), '[]'::jsonb),
      'lines', coalesce((
        SELECT jsonb_agg(jsonb_build_object(
            'countLineId', lines.id,
            'inventoryItemId', lines.inventory_item_id,
            'name', lines.item_name,
            'sku', lines.item_sku,
            'unit', lines.item_unit,
            'previousQuantity', trim_scale(lines.previous_quantity),
            'countedQuantity', trim_scale(lines.counted_quantity),
            'delta', CASE WHEN lines.applied THEN trim_scale(lines.delta) ELSE 0 END,
            'observedDelta', trim_scale(lines.delta),
            'itemArchivedNow', lines.archived_now,
            'review', jsonb_build_object(
              'state', lines.state,
              'ruleVersion', lines.rule_version,
              'ruleCodes', to_jsonb(lines.rule_codes),
              'priorLoss', trim_scale(lines.prior_loss),
              'priorGain', trim_scale(lines.prior_gain),
              'windowStart', lines.window_start,
              'lossResetAt', lines.loss_reset_at,
              'gainResetAt', lines.gain_reset_at,
              'counterNote', lines.counter_note,
              'counterRole', lines.counter_role,
              'locationLabelSnapshot', lines.location_label_snapshot,
              'appliedAdjustmentId', coalesce(lines.auto_adjustment_id, lines.approval_adjustment_id),
              'decision', CASE WHEN lines.decision IS NULL THEN NULL ELSE jsonb_build_object(
                'decision', lines.decision,
                'decidedBy', lines.decided_by,
                'decidedByName', coalesce(_identities->>(lines.decided_by::text), 'Former member'),
                'decidedAt', lines.decided_at,
                'reason', lines.reason,
                'exceptional', lines.exceptional_self_approval,
                'appliedDelta', trim_scale(lines.applied_delta),
                'balanceBefore', trim_scale(lines.balance_before),
                'balanceAfter', trim_scale(lines.balance_after),
                'supersededByLineId', lines.superseded_by_line_id,
                'supersededBySessionId', lines.superseded_by_session_id) END))
          ORDER BY (lines.delta = 0), lower(lines.item_name), lines.inventory_item_id)
        FROM lines), '[]'::jsonb)
    )
  );
END;
$$;

-- Review state counts for a page of counts (owner/admin), keyed by count session id. Only
-- lines whose count differed from the system are counted.
CREATE FUNCTION public.get_inventory_count_review_summaries(_organization_id uuid, _count_session_ids uuid[])
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: owner or admin access required' USING ERRCODE = '42501';
  END IF;
  IF _count_session_ids IS NULL OR cardinality(_count_session_ids) > 200 THEN
    RAISE EXCEPTION 'Ask for at most 200 counts at a time' USING ERRCODE = '22023';
  END IF;
  RETURN coalesce((
    SELECT jsonb_object_agg(summary.count_session_id, jsonb_build_object(
      'differences', summary.differences, 'legacy', summary.legacy, 'autoApplied', summary.auto_applied,
      'pending', summary.pending, 'approved', summary.approved, 'rejected', summary.rejected,
      'superseded', summary.superseded))
    FROM (
      SELECT line.count_session_id,
        count(*) AS differences,
        count(*) FILTER (WHERE state.value = 'legacy') AS legacy,
        count(*) FILTER (WHERE state.value = 'auto_applied') AS auto_applied,
        count(*) FILTER (WHERE state.value = 'pending') AS pending,
        count(*) FILTER (WHERE state.value = 'approved') AS approved,
        count(*) FILTER (WHERE state.value = 'rejected') AS rejected,
        count(*) FILTER (WHERE state.value = 'superseded') AS superseded
      FROM public.inventory_count_lines line
      LEFT JOIN public.inventory_count_line_evaluations evaluation ON evaluation.count_line_id = line.id
      LEFT JOIN public.inventory_count_line_decisions decided ON decided.count_line_id = line.id
      CROSS JOIN LATERAL (SELECT public.inventory_count_line_state(evaluation.outcome, decided.decision) AS value) state
      WHERE line.organization_id = _organization_id AND line.count_session_id = ANY (_count_session_ids)
        AND line.delta <> 0
      GROUP BY line.count_session_id
    ) summary), '{}'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION public.get_inventory_count_review_summaries(uuid, uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_inventory_count_review_summaries(uuid, uuid[]) TO authenticated;

-- ---------------------------------------------------------------------------------------
-- The review queue (owner/admin): lines awaiting review, newest first, keyset paged on
-- (submitted_at DESC, count_line_id DESC). Each row carries what an approver needs: the
-- observation, the rules that fired and their inputs, the counter and note, today's balance
-- and version at the location, what approval would leave, whether the caller may approve
-- (own lines only through the single-administrator exception) and the last 5 movements of
-- the item at that location. No prices.
-- ---------------------------------------------------------------------------------------
CREATE FUNCTION public.list_inventory_count_review_queue(
  _organization_id uuid,
  _inventory_location_id uuid DEFAULT NULL,
  _limit integer DEFAULT 100,
  _after_submitted_at timestamptz DEFAULT NULL,
  _after_count_line_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _other_admins integer;
  _identities jsonb;
  _rows jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: owner or admin access required' USING ERRCODE = '42501';
  END IF;
  IF _limit IS NULL OR _limit < 1 OR _limit > 200 THEN
    RAISE EXCEPTION 'Page size must be between 1 and 200' USING ERRCODE = '22023';
  END IF;
  IF (_after_submitted_at IS NULL) <> (_after_count_line_id IS NULL) THEN
    RAISE EXCEPTION 'An incomplete page cursor was supplied' USING ERRCODE = '22023';
  END IF;
  SELECT count(*) INTO _other_admins FROM public.organization_memberships membership
  WHERE membership.organization_id = _organization_id AND membership.active
    AND membership.role IN ('owner', 'admin') AND membership.user_id <> auth.uid();
  SELECT coalesce(jsonb_object_agg(identity.user_id, identity.display_name), '{}'::jsonb) INTO _identities
  FROM public.list_organization_member_identities(_organization_id) identity;

  SELECT coalesce(jsonb_agg(row_json ORDER BY sort_at DESC, sort_id DESC), '[]'::jsonb) INTO _rows
  FROM (
    SELECT evaluation.submitted_at AS sort_at, evaluation.count_line_id AS sort_id,
      jsonb_build_object(
        'countLineId', evaluation.count_line_id,
        'countSessionId', evaluation.count_session_id,
        'inventoryItemId', evaluation.inventory_item_id,
        'itemName', line.item_name,
        'sku', line.item_sku,
        'unit', line.item_unit,
        'itemArchivedNow', NOT item.active,
        'inventoryLocationId', evaluation.inventory_location_id,
        'locationName', location.name,
        'locationLabelSnapshot', evaluation.location_label_snapshot,
        'systemQuantity', trim_scale(evaluation.system_quantity)::text,
        'countedQuantity', trim_scale(evaluation.counted_quantity)::text,
        'difference', trim_scale(evaluation.delta)::text,
        'ruleVersion', evaluation.rule_version,
        'ruleCodes', to_jsonb(evaluation.rule_codes),
        'priorLoss', trim_scale(evaluation.prior_loss)::text,
        'priorGain', trim_scale(evaluation.prior_gain)::text,
        'counterNote', evaluation.counter_note,
        'countedBy', session.counted_by,
        'countedByName', coalesce(_identities->>(session.counted_by::text), 'Former member'),
        'counterRole', evaluation.counter_role,
        'submittedAt', evaluation.submitted_at,
        'isOwnSubmission', session.counted_by = auth.uid(),
        'exceptionEligible', session.counted_by = auth.uid() AND _other_admins = 0,
        'currentQuantity', trim_scale(balance.quantity)::text,
        'currentVersion', balance.version,
        'projectedQuantity', trim_scale(balance.quantity + evaluation.delta)::text,
        'wouldGoBelowZero', balance.quantity + evaluation.delta < 0,
        'recentMovements', coalesce((
          SELECT jsonb_agg(jsonb_build_object('kind', movement.kind, 'reason', movement.reason,
              'quantity', trim_scale(movement.quantity)::text, 'at', movement.at) ORDER BY movement.at DESC)
          FROM (
            SELECT movement.* FROM (
              SELECT 'adjustment'::text AS kind, adjustment.reason, adjustment.adjustment_amount AS quantity,
                adjustment.created_at AS at
              FROM public.inventory_adjustments adjustment
              WHERE adjustment.organization_id = _organization_id
                AND adjustment.inventory_item_id = evaluation.inventory_item_id
                AND adjustment.inventory_location_id = evaluation.inventory_location_id
              UNION ALL
              SELECT 'transfer_in', NULL, transfer.quantity, transfer.created_at
              FROM public.inventory_transfers transfer
              WHERE transfer.organization_id = _organization_id
                AND transfer.inventory_item_id = evaluation.inventory_item_id
                AND transfer.to_inventory_location_id = evaluation.inventory_location_id
              UNION ALL
              SELECT 'transfer_out', NULL, -transfer.quantity, transfer.created_at
              FROM public.inventory_transfers transfer
              WHERE transfer.organization_id = _organization_id
                AND transfer.inventory_item_id = evaluation.inventory_item_id
                AND transfer.from_inventory_location_id = evaluation.inventory_location_id
            ) movement
            ORDER BY movement.at DESC LIMIT 5
          ) movement), '[]'::jsonb)) AS row_json
    FROM public.inventory_count_line_evaluations evaluation
    JOIN public.inventory_count_lines line ON line.id = evaluation.count_line_id
    JOIN public.inventory_count_sessions session ON session.id = evaluation.count_session_id
    JOIN public.inventory_items item ON item.id = evaluation.inventory_item_id
    JOIN public.inventory_locations location ON location.id = evaluation.inventory_location_id
    JOIN public.inventory_location_balances balance
      ON balance.inventory_item_id = evaluation.inventory_item_id
     AND balance.inventory_location_id = evaluation.inventory_location_id
    WHERE evaluation.organization_id = _organization_id
      AND evaluation.outcome = 'held'
      AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided
                      WHERE decided.evaluation_id = evaluation.id)
      AND (_inventory_location_id IS NULL OR evaluation.inventory_location_id = _inventory_location_id)
      AND (_after_count_line_id IS NULL
           OR (evaluation.submitted_at, evaluation.count_line_id) < (_after_submitted_at, _after_count_line_id))
    ORDER BY evaluation.submitted_at DESC, evaluation.count_line_id DESC
    LIMIT _limit
  ) page;

  RETURN jsonb_build_object('rows', _rows, 'otherAdministratorCount', _other_admins);
END;
$$;
REVOKE ALL ON FUNCTION public.list_inventory_count_review_queue(uuid, uuid, integer, timestamptz, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_inventory_count_review_queue(uuid, uuid, integer, timestamptz, uuid) TO authenticated;

-- Badge and header numbers for the Review tab (owner/admin).
CREATE FUNCTION public.get_inventory_count_review_summary(_organization_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: owner or admin access required' USING ERRCODE = '42501';
  END IF;
  RETURN (
    WITH pending AS (
      SELECT evaluation.inventory_location_id, session.counted_by
      FROM public.inventory_count_line_evaluations evaluation
      JOIN public.inventory_count_sessions session ON session.id = evaluation.count_session_id
      WHERE evaluation.organization_id = _organization_id AND evaluation.outcome = 'held'
        AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided
                        WHERE decided.evaluation_id = evaluation.id)
    )
    SELECT jsonb_build_object(
      'pending', (SELECT count(*) FROM pending),
      'pendingLocations', (SELECT count(DISTINCT pending.inventory_location_id) FROM pending),
      'ownPending', (SELECT count(*) FROM pending WHERE pending.counted_by = auth.uid()),
      'exceptionalApprovalsLast90Days', (
        SELECT count(*) FROM public.inventory_count_line_decisions decided
        WHERE decided.organization_id = _organization_id AND decided.exceptional_self_approval
          AND decided.decided_at >= now() - interval '90 days'),
      'otherAdministratorCount', (
        SELECT count(*) FROM public.organization_memberships membership
        WHERE membership.organization_id = _organization_id AND membership.active
          AND membership.role IN ('owner', 'admin') AND membership.user_id <> auth.uid()))
  );
END;
$$;
REVOKE ALL ON FUNCTION public.get_inventory_count_review_summary(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_inventory_count_review_summary(uuid) TO authenticated;

-- Review and audit history (owner/admin): every decision, newest first, keyset paged on
-- (decided_at DESC, decision id DESC). _exceptional_only lists single-administrator
-- exceptional approvals only.
CREATE FUNCTION public.list_inventory_count_review_history(
  _organization_id uuid,
  _exceptional_only boolean DEFAULT false,
  _limit integer DEFAULT 50,
  _after_decided_at timestamptz DEFAULT NULL,
  _after_decision_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _identities jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: owner or admin access required' USING ERRCODE = '42501';
  END IF;
  IF _exceptional_only IS NULL OR _limit IS NULL OR _limit < 1 OR _limit > 200 THEN
    RAISE EXCEPTION 'Page size must be between 1 and 200' USING ERRCODE = '22023';
  END IF;
  IF (_after_decided_at IS NULL) <> (_after_decision_id IS NULL) THEN
    RAISE EXCEPTION 'An incomplete page cursor was supplied' USING ERRCODE = '22023';
  END IF;
  SELECT coalesce(jsonb_object_agg(identity.user_id, identity.display_name), '{}'::jsonb) INTO _identities
  FROM public.list_organization_member_identities(_organization_id) identity;

  RETURN coalesce((
    SELECT jsonb_agg(row_json ORDER BY sort_at DESC, sort_id DESC)
    FROM (
      SELECT decided.decided_at AS sort_at, decided.id AS sort_id, jsonb_build_object(
        'decisionId', decided.id,
        'decision', decided.decision,
        'decidedAt', decided.decided_at,
        'decidedBy', decided.decided_by,
        'decidedByName', coalesce(_identities->>(decided.decided_by::text), 'Former member'),
        'reason', decided.reason,
        'exceptional', decided.exceptional_self_approval,
        'appliedDelta', trim_scale(decided.applied_delta)::text,
        'balanceBefore', trim_scale(decided.balance_before)::text,
        'balanceAfter', trim_scale(decided.balance_after)::text,
        'countLineId', decided.count_line_id,
        'countSessionId', evaluation.count_session_id,
        'supersededBySessionId', (SELECT later.count_session_id FROM public.inventory_count_lines later
                                  WHERE later.id = decided.superseded_by_line_id),
        'inventoryItemId', decided.inventory_item_id,
        'itemName', line.item_name,
        'unit', line.item_unit,
        'inventoryLocationId', decided.inventory_location_id,
        'locationName', location.name,
        'systemQuantity', trim_scale(evaluation.system_quantity)::text,
        'countedQuantity', trim_scale(evaluation.counted_quantity)::text,
        'difference', trim_scale(evaluation.delta)::text,
        'ruleCodes', to_jsonb(evaluation.rule_codes),
        'countedBy', session.counted_by,
        'countedByName', coalesce(_identities->>(session.counted_by::text), 'Former member'),
        'submittedAt', evaluation.submitted_at) AS row_json
      FROM public.inventory_count_line_decisions decided
      JOIN public.inventory_count_line_evaluations evaluation ON evaluation.id = decided.evaluation_id
      JOIN public.inventory_count_lines line ON line.id = decided.count_line_id
      JOIN public.inventory_count_sessions session ON session.id = evaluation.count_session_id
      JOIN public.inventory_locations location ON location.id = decided.inventory_location_id
      WHERE decided.organization_id = _organization_id
        AND (NOT _exceptional_only OR decided.exceptional_self_approval)
        AND (_after_decision_id IS NULL OR (decided.decided_at, decided.id) < (_after_decided_at, _after_decision_id))
      ORDER BY decided.decided_at DESC, decided.id DESC
      LIMIT _limit
    ) page), '[]'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION public.list_inventory_count_review_history(uuid, boolean, integer, timestamptz, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_inventory_count_review_history(uuid, boolean, integer, timestamptz, uuid) TO authenticated;

-- A member's own held lines and what happened to them, newest first. Staff-safe: no prices,
-- no reviewer identity; a rejection's reason is shown so the counter knows what to recount.
CREATE FUNCTION public.list_my_inventory_count_reviews(_organization_id uuid, _limit integer DEFAULT 50)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_member(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: organization membership required' USING ERRCODE = '42501';
  END IF;
  IF _limit IS NULL OR _limit < 1 OR _limit > 100 THEN
    RAISE EXCEPTION 'Page size must be between 1 and 100' USING ERRCODE = '22023';
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(row_json ORDER BY sort_at DESC, sort_id DESC)
    FROM (
      SELECT evaluation.submitted_at AS sort_at, evaluation.count_line_id AS sort_id, jsonb_build_object(
        'countLineId', evaluation.count_line_id,
        'state', public.inventory_count_line_state(evaluation.outcome, decided.decision),
        'itemName', line.item_name,
        'unit', line.item_unit,
        'locationId', evaluation.inventory_location_id,
        'locationName', location.name,
        'systemQuantity', trim_scale(evaluation.system_quantity)::text,
        'countedQuantity', trim_scale(evaluation.counted_quantity)::text,
        'difference', trim_scale(evaluation.delta)::text,
        'submittedAt', evaluation.submitted_at,
        'decidedAt', decided.decided_at,
        'reviewNote', CASE WHEN decided.decision = 'rejected' THEN decided.reason END) AS row_json
      FROM public.inventory_count_line_evaluations evaluation
      JOIN public.inventory_count_sessions session ON session.id = evaluation.count_session_id
      JOIN public.inventory_count_lines line ON line.id = evaluation.count_line_id
      JOIN public.inventory_locations location ON location.id = evaluation.inventory_location_id
      LEFT JOIN public.inventory_count_line_decisions decided ON decided.evaluation_id = evaluation.id
      WHERE evaluation.organization_id = _organization_id AND evaluation.outcome = 'held'
        AND session.counted_by = auth.uid()
      ORDER BY evaluation.submitted_at DESC, evaluation.count_line_id DESC
      LIMIT _limit
    ) page), '[]'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION public.list_my_inventory_count_reviews(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_my_inventory_count_reviews(uuid, integer) TO authenticated;

-- ---------------------------------------------------------------------------------------
-- Decide held lines (owner/admin). All-or-nothing over 1-200 lines.
--
--   approve  applies each line's observed difference (counted - system at submission) to the
--            balance as it is now, through the quantity primitive, with one physical_count
--            ledger row created by the approver; refused if any line would go below zero
--            ("Recount needed"). _expected_versions ({ "<countLineId>": <balance version> },
--            optional) makes the approval refuse if stock there moved since the approver
--            looked. An administrator can approve a line they counted themselves only with
--            _exceptional = true, a reason of 10-500 characters, and when no other active
--            owner or admin exists.
--   reject   changes no stock; the item shows "Recount requested". Any owner or admin,
--            including the counter.
--
-- Lock order: inventory items (id order), then locations (id order), then memberships of
-- the organization (shared), then balances through the primitive: the order every count,
-- move and adjustment uses, so nothing deadlocks. Each line must still be pending once the
-- locks are held. The request key replays the same decision and refuses a different one.
-- ---------------------------------------------------------------------------------------
CREATE FUNCTION public.decide_inventory_count_lines(
  _organization_id uuid,
  _count_line_ids uuid[],
  _decision text,
  _reason text,
  _exceptional boolean,
  _request_key text,
  _expected_versions jsonb DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _key text := btrim(coalesce(_request_key, ''));
  _note text := nullif(btrim(coalesce(_reason, '')), '');
  _is_exceptional boolean := coalesce(_exceptional, false);
  _ids uuid[];
  _hash text;
  _line record;
  _blocked text;
  _other_admins integer;
  _balance public.inventory_location_balances%ROWTYPE;
  _result jsonb;
  _adjustment_id uuid;
  _now timestamptz;
  _lines jsonb := '[]'::jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: owner or admin access required' USING ERRCODE = '42501';
  END IF;
  IF _decision IS NULL OR _decision NOT IN ('approve', 'reject') THEN
    RAISE EXCEPTION 'Choose approve or reject' USING ERRCODE = '22023';
  END IF;
  IF _key = '' OR char_length(_key) > 200 THEN
    RAISE EXCEPTION 'A review request key is required' USING ERRCODE = '22023';
  END IF;
  IF char_length(_note) > 500 THEN
    RAISE EXCEPTION 'A review reason can be at most 500 characters' USING ERRCODE = '22023';
  END IF;
  IF _is_exceptional AND _decision <> 'approve' THEN
    RAISE EXCEPTION 'Only an approval can be exceptional' USING ERRCODE = '22023';
  END IF;
  IF _is_exceptional AND char_length(coalesce(_note, '')) < 10 THEN
    RAISE EXCEPTION 'Explain an exceptional approval in at least 10 characters' USING ERRCODE = '22023';
  END IF;
  IF _count_line_ids IS NULL OR cardinality(_count_line_ids) = 0 OR array_position(_count_line_ids, NULL) IS NOT NULL THEN
    RAISE EXCEPTION 'Choose at least one count to review' USING ERRCODE = '22023';
  END IF;
  _ids := ARRAY(SELECT DISTINCT unnest(_count_line_ids) ORDER BY 1);
  IF cardinality(_ids) > 200 THEN
    RAISE EXCEPTION 'Review at most 200 counts at a time' USING ERRCODE = '22023';
  END IF;
  IF _expected_versions IS NOT NULL AND jsonb_typeof(_expected_versions) NOT IN ('object', 'null') THEN
    RAISE EXCEPTION 'Expected versions must be keyed by count line' USING ERRCODE = '22023';
  END IF;

  _hash := encode(extensions.digest(concat_ws('|', _organization_id::text, auth.uid()::text, _decision,
    _is_exceptional::text, coalesce(_note, ''), array_to_string(_ids, ',')), 'sha256'), 'hex');

  IF EXISTS (SELECT 1 FROM public.inventory_count_line_decisions
             WHERE organization_id = _organization_id AND request_key = _key) THEN
    RETURN public.inventory_count_decision_replay(_organization_id, _key, _hash);
  END IF;

  -- Every id must be a held line of this organization. Foreign and unknown ids read the same.
  IF (SELECT count(*) FROM public.inventory_count_line_evaluations evaluation
      WHERE evaluation.organization_id = _organization_id AND evaluation.count_line_id = ANY (_ids)
        AND evaluation.outcome = 'held') <> cardinality(_ids) THEN
    RAISE EXCEPTION 'One or more of these counts is not awaiting review' USING ERRCODE = 'P0002';
  END IF;

  PERFORM 1 FROM public.inventory_items item
  WHERE item.organization_id = _organization_id
    AND item.id IN (SELECT evaluation.inventory_item_id FROM public.inventory_count_line_evaluations evaluation
                    WHERE evaluation.count_line_id = ANY (_ids))
  ORDER BY item.id FOR UPDATE;
  PERFORM 1 FROM public.inventory_locations location
  WHERE location.organization_id = _organization_id
    AND location.id IN (SELECT evaluation.inventory_location_id FROM public.inventory_count_line_evaluations evaluation
                        WHERE evaluation.count_line_id = ANY (_ids))
  ORDER BY location.id FOR UPDATE;
  -- Holds off a concurrent role or membership change until this decision commits, so the
  -- single-administrator check below cannot be overtaken.
  PERFORM 1 FROM public.organization_memberships membership
  WHERE membership.organization_id = _organization_id
  ORDER BY membership.id FOR SHARE;

  IF NOT public.is_org_admin(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: owner or admin access required' USING ERRCODE = '42501';
  END IF;

  -- A concurrent retry of this request committed while we waited for the locks.
  IF EXISTS (SELECT 1 FROM public.inventory_count_line_decisions
             WHERE organization_id = _organization_id AND request_key = _key) THEN
    RETURN public.inventory_count_decision_replay(_organization_id, _key, _hash);
  END IF;

  -- Still pending, now that nothing else can decide or supersede these lines.
  SELECT string_agg(format('%s at %s (%s)', line.item_name, location.name,
      CASE decided.decision WHEN 'approved' THEN 'already approved'
                            WHEN 'rejected' THEN 'already rejected'
                            ELSE 'replaced by a later count' END), '; ' ORDER BY line.item_name, line.id)
  INTO _blocked
  FROM public.inventory_count_line_decisions decided
  JOIN public.inventory_count_lines line ON line.id = decided.count_line_id
  JOIN public.inventory_locations location ON location.id = decided.inventory_location_id
  WHERE decided.count_line_id = ANY (_ids);
  IF _blocked IS NOT NULL THEN
    RAISE EXCEPTION 'These counts are no longer awaiting review: %. Reload the review list.', _blocked
      USING ERRCODE = '55000';
  END IF;

  SELECT count(*) INTO _other_admins FROM public.organization_memberships membership
  WHERE membership.organization_id = _organization_id AND membership.active
    AND membership.role IN ('owner', 'admin') AND membership.user_id <> auth.uid();

  FOR _line IN
    SELECT evaluation.*, session.counted_by, line.item_name, line.item_unit, location.name AS location_name,
      location.active AS location_active
    FROM public.inventory_count_line_evaluations evaluation
    JOIN public.inventory_count_sessions session ON session.id = evaluation.count_session_id
    JOIN public.inventory_count_lines line ON line.id = evaluation.count_line_id
    JOIN public.inventory_locations location ON location.id = evaluation.inventory_location_id
    WHERE evaluation.count_line_id = ANY (_ids)
    ORDER BY evaluation.inventory_item_id, evaluation.count_line_id
  LOOP
    IF _decision = 'reject' THEN
      INSERT INTO public.inventory_count_line_decisions
        (organization_id, evaluation_id, count_line_id, inventory_item_id, inventory_location_id, decision,
         decided_by, decided_at, reason, request_key, request_hash)
      VALUES (_organization_id, _line.id, _line.count_line_id, _line.inventory_item_id, _line.inventory_location_id,
         'rejected', auth.uid(), clock_timestamp(), _note, _key, _hash);
      _lines := _lines || jsonb_build_object('countLineId', _line.count_line_id, 'decision', 'rejected');
      CONTINUE;
    END IF;

    IF _line.counted_by = auth.uid() THEN
      IF NOT _is_exceptional THEN
        RAISE EXCEPTION 'Another administrator must approve your own count of % at %', _line.item_name, _line.location_name
          USING ERRCODE = '42501';
      END IF;
      IF _other_admins > 0 THEN
        RAISE EXCEPTION 'Exceptional approval is available only when you are the organization''s only administrator. Ask another administrator to approve your count of %.', _line.item_name
          USING ERRCODE = '42501';
      END IF;
    ELSIF _is_exceptional THEN
      RAISE EXCEPTION 'Exceptional approval applies only to your own counts' USING ERRCODE = '42501';
    END IF;

    IF NOT _line.location_active THEN
      RAISE EXCEPTION 'Restore % before approving its counts', _line.location_name USING ERRCODE = '55000';
    END IF;

    SELECT * INTO _balance FROM public.inventory_location_balances
    WHERE inventory_item_id = _line.inventory_item_id AND inventory_location_id = _line.inventory_location_id;
    IF _expected_versions IS NOT NULL AND jsonb_typeof(_expected_versions) = 'object'
       AND _expected_versions ? (_line.count_line_id::text)
       AND (_expected_versions->>(_line.count_line_id::text)) IS DISTINCT FROM _balance.version::text THEN
      RAISE EXCEPTION 'Stock of % at % changed since you opened the review. Reload and review it again.',
        _line.item_name, _line.location_name USING ERRCODE = '55000';
    END IF;
    IF _balance.quantity + _line.delta < 0 THEN
      RAISE EXCEPTION 'Recount needed: % at % now has % %, so applying the counted difference of % would go below zero. Reject this count and ask for a recount.',
        _line.item_name, _line.location_name, trim_scale(_balance.quantity), _line.item_unit, trim_scale(_line.delta)
        USING ERRCODE = '55000';
    END IF;

    _result := public.inventory_apply_balance_delta(
      _organization_id, _line.inventory_item_id, _line.inventory_location_id, _line.delta);
    _now := clock_timestamp();
    INSERT INTO public.inventory_adjustments
      (organization_id, inventory_item_id, inventory_location_id, adjustment_amount, previous_quantity,
       new_quantity, reason, created_by, created_at, source_type, inventory_count_line_id)
    VALUES (_organization_id, _line.inventory_item_id, _line.inventory_location_id, _line.delta,
       (_result->>'itemPreviousQuantity')::numeric, (_result->>'itemQuantity')::numeric, 'Physical count',
       auth.uid(), _now, 'physical_count', _line.count_line_id)
    RETURNING id INTO _adjustment_id;

    INSERT INTO public.inventory_count_line_decisions
      (organization_id, evaluation_id, count_line_id, inventory_item_id, inventory_location_id, decision,
       decided_by, decided_at, reason, exceptional_self_approval, applied_adjustment_id, applied_delta,
       balance_before, balance_after, request_key, request_hash)
    VALUES (_organization_id, _line.id, _line.count_line_id, _line.inventory_item_id, _line.inventory_location_id,
       'approved', auth.uid(), _now, _note, _is_exceptional, _adjustment_id, _line.delta,
       _balance.quantity, (_result->>'locationQuantity')::numeric, _key, _hash);

    _lines := _lines || jsonb_build_object('countLineId', _line.count_line_id, 'decision', 'approved',
      'appliedDelta', trim_scale(_line.delta)::text, 'balanceBefore', trim_scale(_balance.quantity)::text,
      'balanceAfter', trim_scale((_result->>'locationQuantity')::numeric)::text,
      'appliedAdjustmentId', _adjustment_id);
  END LOOP;

  RETURN jsonb_build_object('replayed', false, 'decision', _decision, 'exceptional', _is_exceptional,
    'lines', _lines);
END;
$$;

-- Same key: the original outcome when the request is the same, otherwise refused.
CREATE FUNCTION public.inventory_count_decision_replay(_organization_id uuid, _request_key text, _request_hash text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.inventory_count_line_decisions
             WHERE organization_id = _organization_id AND request_key = _request_key
               AND request_hash <> _request_hash) THEN
    RAISE EXCEPTION 'This review request key was already used for a different decision' USING ERRCODE = '23505';
  END IF;
  RETURN (
    SELECT jsonb_build_object('replayed', true,
      'decision', CASE WHEN bool_or(decided.decision = 'approved') THEN 'approve' ELSE 'reject' END,
      'exceptional', bool_or(decided.exceptional_self_approval),
      'lines', jsonb_agg(CASE WHEN decided.decision = 'approved' THEN jsonb_build_object(
          'countLineId', decided.count_line_id, 'decision', 'approved',
          'appliedDelta', trim_scale(decided.applied_delta)::text,
          'balanceBefore', trim_scale(decided.balance_before)::text,
          'balanceAfter', trim_scale(decided.balance_after)::text,
          'appliedAdjustmentId', decided.applied_adjustment_id)
        ELSE jsonb_build_object('countLineId', decided.count_line_id, 'decision', decided.decision) END
        ORDER BY decided.inventory_item_id, decided.count_line_id))
    FROM public.inventory_count_line_decisions decided
    WHERE decided.organization_id = _organization_id AND decided.request_key = _request_key
  );
END;
$$;
REVOKE ALL ON FUNCTION public.inventory_count_decision_replay(uuid, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.decide_inventory_count_lines(uuid, uuid[], text, text, boolean, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.decide_inventory_count_lines(uuid, uuid[], text, text, boolean, text, jsonb) TO authenticated;

COMMENT ON TABLE public.inventory_count_line_evaluations IS
  'Phase 7G.4: count-review-v1 evaluation of every count line submitted since 7G.4 (auto_applied or held). Append-only.';
COMMENT ON TABLE public.inventory_count_line_decisions IS
  'Phase 7G.4: the one decision on a held count line (approved, rejected or superseded). Append-only.';
COMMENT ON FUNCTION public.submit_inventory_count(uuid, uuid, jsonb, text) IS
  'Member physical count (pre-7G.4 signature): complete, version-checked, idempotent, atomic. Refuses any count that would need review.';
COMMENT ON FUNCTION public.submit_inventory_count(uuid, uuid, jsonb, text, jsonb) IS
  'Member physical count with counter notes: lines within count-review-v1 apply; the rest are held for owner/admin review.';
COMMENT ON FUNCTION public.decide_inventory_count_lines(uuid, uuid[], text, text, boolean, text, jsonb) IS
  'Owner/admin: approve (apply the observed difference) or reject held count lines, all-or-nothing and idempotent.';

-- ---------------------------------------------------------------------------------------
-- In-migration postcheck. Any failure rolls the whole migration back.
-- ---------------------------------------------------------------------------------------
DO $postcheck$
DECLARE
  _fn regprocedure;
  _now_hash text;
BEGIN
  SELECT md5(concat_ws('|',
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_items r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.inventory_item_id, r.inventory_location_id), ''))
       FROM public.inventory_location_balances r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_adjustments r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_transfers r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_locations r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_count_sessions r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_count_lines r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_location_labels r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.inventory_replenishment_rules r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.supply_request_receipts r),
    (SELECT md5(coalesce(string_agg(r::text, ',' ORDER BY r.id), '')) FROM public.financial_document_removals r)))
  INTO _now_hash;
  IF _now_hash IS DISTINCT FROM current_setting('medspend.phase7g4_data', true) THEN
    RAISE EXCEPTION 'Phase 7G.4 postcheck: inventory, count, label, rule, receipt or removal data changed';
  END IF;
  IF EXISTS (SELECT 1 FROM public.inventory_count_line_evaluations)
     OR EXISTS (SELECT 1 FROM public.inventory_count_line_decisions) THEN
    RAISE EXCEPTION 'Phase 7G.4 postcheck: the migration must not write review rows';
  END IF;

  FOREACH _fn IN ARRAY ARRAY[
    'public.submit_inventory_count(uuid, uuid, jsonb, text)'::regprocedure,
    'public.submit_inventory_count(uuid, uuid, jsonb, text, jsonb)'::regprocedure,
    'public.preview_inventory_count(uuid, uuid, jsonb)'::regprocedure,
    'public.get_inventory_count_location(uuid, uuid)'::regprocedure,
    'public.list_inventory_count_history(uuid, uuid, uuid, boolean, timestamptz, timestamptz, integer, timestamptz, uuid)'::regprocedure,
    'public.get_inventory_count_session(uuid, uuid)'::regprocedure,
    'public.get_inventory_count_review_summaries(uuid, uuid[])'::regprocedure,
    'public.list_inventory_count_review_queue(uuid, uuid, integer, timestamptz, uuid)'::regprocedure,
    'public.get_inventory_count_review_summary(uuid)'::regprocedure,
    'public.list_inventory_count_review_history(uuid, boolean, integer, timestamptz, uuid)'::regprocedure,
    'public.list_my_inventory_count_reviews(uuid, integer)'::regprocedure,
    'public.decide_inventory_count_lines(uuid, uuid[], text, text, boolean, text, jsonb)'::regprocedure]
  LOOP
    IF NOT has_function_privilege('authenticated', _fn, 'EXECUTE')
       OR has_function_privilege('anon', _fn, 'EXECUTE')
       OR EXISTS (SELECT 1 FROM pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) acl
                  WHERE p.oid = _fn AND acl.grantee = 0 AND acl.privilege_type = 'EXECUTE')
       OR NOT (SELECT prosecdef FROM pg_proc WHERE oid = _fn) THEN
      RAISE EXCEPTION 'Phase 7G.4 postcheck: unexpected security or grants on %', _fn;
    END IF;
  END LOOP;
  FOREACH _fn IN ARRAY ARRAY[
    'public.inventory_count_submit(uuid, uuid, jsonb, text, jsonb, boolean)'::regprocedure,
    'public.inventory_count_review_evaluate(uuid, uuid, uuid, numeric, numeric, timestamptz)'::regprocedure,
    'public.inventory_count_decision_replay(uuid, text, text)'::regprocedure,
    'public.inventory_count_line_state(text, text)'::regprocedure,
    'public.inventory_count_line_applied(text, text)'::regprocedure,
    'public.inventory_count_summary(uuid, boolean)'::regprocedure,
    'public.tg_guard_inventory_count_review()'::regprocedure,
    'public.tg_check_inventory_count_decision()'::regprocedure]
  LOOP
    IF has_function_privilege('authenticated', _fn, 'EXECUTE')
       OR has_function_privilege('anon', _fn, 'EXECUTE') THEN
      RAISE EXCEPTION 'Phase 7G.4 postcheck: internal function % is callable by clients', _fn;
    END IF;
  END LOOP;
  IF has_table_privilege('authenticated', 'public.inventory_count_line_evaluations', 'SELECT')
     OR has_table_privilege('authenticated', 'public.inventory_count_line_decisions', 'SELECT')
     OR has_table_privilege('anon', 'public.inventory_count_line_evaluations', 'SELECT')
     OR has_table_privilege('authenticated', 'public.inventory_count_line_decisions', 'INSERT')
     OR has_table_privilege('service_role', 'public.inventory_count_line_decisions', 'INSERT')
     OR has_table_privilege('service_role', 'public.inventory_count_line_evaluations', 'UPDATE')
     OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.inventory_count_line_evaluations'::regclass)
     OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.inventory_count_line_decisions'::regclass) THEN
    RAISE EXCEPTION 'Phase 7G.4 postcheck: unexpected grants or RLS on review tables';
  END IF;
END
$postcheck$;

COMMIT;
