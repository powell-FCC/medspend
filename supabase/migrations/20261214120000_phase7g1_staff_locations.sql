-- Phase 7G.1: Staff Locations & Cabinet Setup.
--
-- Specification: docs/inventory/phase7g1-staff-locations-implementation-spec.md (R2 final);
-- decisions G1-D1..G1-D11 and S1..S6, traced in the 7G.0 ADR deviation record (DV-1..DV-12).
--
-- What this migration does:
--   * Nested storage locations (parent, type, archive stamps), sibling-unique names, a tree guard
--     (no cycles, depth <= 6, archive needs no active children, restore needs an active parent).
--   * The product-assignment registry inventory_location_items. Assigning creates a zero balance
--     row (quantity 0, version 1; G1-D1) so the count page has a version; it never creates stock.
--   * The append-only setup history inventory_location_events.
--   * Staff and admins manage locations, assignments, labels (cap 10) and Min/Target; staff put
--     stock away from Unassigned; archive moves remaining stock in one atomic step.
--   * Staff "Can't find it?" item requests (G1-D11): no item, catalog, stock, purchasing or budget
--     write, ever.
--   * Count review: rule U and count-review-v2 (G1-D9, G1-D10). A gain is held while the item has
--     stock in Unassigned, a database guard refuses any count-driven increase in that state, and
--     an administrator may approve genuinely additional stock with a recorded reason. Once the
--     item's stock moved after the count page was opened, only a recount resolves the gain.
--
-- Not changed: every 7E financial function, list_countable_inventory_locations,
-- list_receiving_destinations, decide_inventory_count_lines and the 7G.4 review reads.
-- inventory_count_submit and preview_inventory_count change only their rule-version literal and
-- gain one call to inventory_count_gains_moved; get_inventory_count_location gains one field. All
-- three are re-created from their own definitions with asserted substitutions.
--
-- Single transaction. Refuses to run twice.

BEGIN;

DO $preflight$
BEGIN
  IF pg_catalog.to_regclass('public.inventory_location_items') IS NOT NULL
     OR pg_catalog.to_regclass('public.inventory_location_events') IS NOT NULL
     OR pg_catalog.to_regclass('public.inventory_item_requests') IS NOT NULL THEN
    RAISE EXCEPTION 'Phase 7G.1 preflight: already applied';
  END IF;
  IF pg_catalog.to_regclass('public.inventory_count_line_decisions') IS NULL
     OR pg_catalog.to_regprocedure('public.inventory_count_review_evaluate(uuid, uuid, uuid, numeric, numeric, timestamptz)') IS NULL THEN
    RAISE EXCEPTION 'Phase 7G.1 preflight: Phase 7G.4 is required';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_constraint
             WHERE conname = 'inventory_count_line_evaluations_rule_version_check'
               AND pg_get_constraintdef(oid) <> 'CHECK ((rule_version = ''count-review-v1''::text))') THEN
    RAISE EXCEPTION 'Phase 7G.1 preflight: unexpected count-review version constraint';
  END IF;
  -- Snapshot for the postcheck: the 7A.2 countable set and the ledger row counts.
  PERFORM pg_catalog.set_config('phase7g1.pre_countable', (
    SELECT coalesce(md5(string_agg(balance.inventory_location_id::text || ':' || balance.inventory_item_id::text, ','
                   ORDER BY balance.inventory_location_id, balance.inventory_item_id)), '')
    FROM public.inventory_location_balances balance
    JOIN public.inventory_locations location ON location.id = balance.inventory_location_id
    JOIN public.inventory_items item ON item.id = balance.inventory_item_id
    WHERE location.kind = 'storage' AND (item.active OR balance.quantity > 0)), true);
  PERFORM pg_catalog.set_config('phase7g1.pre_ledger', (
    SELECT concat_ws('|', (SELECT count(*) FROM public.inventory_adjustments),
      (SELECT count(*) FROM public.inventory_transfers),
      (SELECT md5(coalesce(string_agg(id::text || ':' || quantity::text, ',' ORDER BY id), '')) FROM public.inventory_items),
      (SELECT md5(coalesce(string_agg(inventory_item_id::text || inventory_location_id::text || ':' || quantity::text || ':' || version::text, ','
                  ORDER BY inventory_item_id, inventory_location_id), '')) FROM public.inventory_location_balances))), true);
END
$preflight$;

-- ===========================================================================================
-- 1. Locations: hierarchy columns, sibling-unique names, tree guard.
-- ===========================================================================================

ALTER TABLE public.inventory_locations
  ADD COLUMN parent_id uuid NULL,
  ADD COLUMN location_type text NOT NULL DEFAULT 'other'
    CHECK (location_type IN ('room', 'cabinet', 'shelf', 'bin', 'cart', 'bag', 'fridge', 'kit', 'facility', 'other')),
  ADD COLUMN created_by uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  ADD COLUMN archived_at timestamptz NULL,
  ADD COLUMN archived_by uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  ADD CONSTRAINT inventory_locations_parent_fk
    FOREIGN KEY (parent_id, organization_id) REFERENCES public.inventory_locations (id, organization_id),
  ADD CONSTRAINT inventory_locations_parent_not_self CHECK (parent_id IS NULL OR parent_id <> id),
  ADD CONSTRAINT inventory_locations_unassigned_root CHECK (kind <> 'unassigned' OR parent_id IS NULL),
  -- Archive stamps exist only on archived rows. Rows archived before 7G.1 keep NULL (G1-D8).
  ADD CONSTRAINT inventory_locations_active_unstamped CHECK (NOT active OR (archived_at IS NULL AND archived_by IS NULL));

-- Names are unique among siblings (case and surrounding spaces ignored), archived siblings
-- included, instead of across the whole organization.
DROP INDEX public.inventory_locations_org_name_uq;
CREATE UNIQUE INDEX inventory_locations_sibling_name_uq
  ON public.inventory_locations (organization_id, parent_id, lower(btrim(name))) NULLS NOT DISTINCT;
CREATE INDEX inventory_locations_parent_idx ON public.inventory_locations (parent_id) WHERE parent_id IS NOT NULL;

-- The tree guard. Every insert, re-parent and archive/restore of a location in one organization
-- is serialized by a transaction advisory lock, so two concurrent re-parents can never build a
-- cycle together and an archive cannot race a child being added.
CREATE FUNCTION public.tg_guard_inventory_location_tree()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _parent public.inventory_locations%ROWTYPE;
  _depth integer;
  _height integer;
  _cursor uuid;
  _steps integer := 0;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.parent_id IS NOT DISTINCT FROM OLD.parent_id AND NEW.active = OLD.active THEN
    RETURN NEW;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('medspend.inventory_location_tree:' || NEW.organization_id::text, 0));

  IF NEW.kind = 'unassigned' THEN
    IF NEW.parent_id IS NOT NULL THEN
      RAISE EXCEPTION 'Unassigned cannot be placed inside another location' USING ERRCODE = '22023';
    END IF;
    RETURN NEW;
  END IF;

  -- Archive and restore stamps.
  IF TG_OP = 'UPDATE' AND OLD.active AND NOT NEW.active THEN
    IF EXISTS (SELECT 1 FROM public.inventory_locations child
               WHERE child.parent_id = NEW.id AND child.active) THEN
      RAISE EXCEPTION 'Remove or move the locations inside % first', NEW.name USING ERRCODE = '55000';
    END IF;
    NEW.archived_at := now();
    NEW.archived_by := auth.uid();
  ELSIF TG_OP = 'UPDATE' AND NOT OLD.active AND NEW.active THEN
    NEW.archived_at := NULL;
    NEW.archived_by := NULL;
  END IF;

  IF NEW.parent_id IS NULL THEN
    _depth := 0;
  ELSE
    SELECT * INTO _parent FROM public.inventory_locations
    WHERE id = NEW.parent_id AND organization_id = NEW.organization_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'The parent location was not found' USING ERRCODE = 'P0002';
    END IF;
    IF _parent.kind <> 'storage' THEN
      RAISE EXCEPTION 'Nothing can be placed inside Unassigned' USING ERRCODE = '22023';
    END IF;
    IF NEW.active AND NOT _parent.active THEN
      RAISE EXCEPTION '% is archived. Bring it back first, or choose another location.', _parent.name
        USING ERRCODE = '55000';
    END IF;
    -- Walk up from the new parent: a cycle shows up as reaching this row.
    _cursor := _parent.id;
    _depth := 0;
    WHILE _cursor IS NOT NULL LOOP
      IF _cursor = NEW.id THEN
        RAISE EXCEPTION 'A location cannot be placed inside itself or one of its own sub-locations'
          USING ERRCODE = '22023';
      END IF;
      _depth := _depth + 1;
      _steps := _steps + 1;
      IF _steps > 64 THEN
        RAISE EXCEPTION 'Location tree is malformed' USING ERRCODE = 'XX000';
      END IF;
      SELECT parent_id INTO _cursor FROM public.inventory_locations WHERE id = _cursor;
    END LOOP;
  END IF;

  -- Height of the subtree that moves with this row (1 for a leaf).
  IF TG_OP = 'INSERT' THEN
    _height := 1;
  ELSE
    WITH RECURSIVE subtree AS (
      SELECT id, 1 AS level FROM public.inventory_locations WHERE id = NEW.id
      UNION ALL
      SELECT child.id, subtree.level + 1 FROM public.inventory_locations child
      JOIN subtree ON child.parent_id = subtree.id
      WHERE subtree.level < 64
    )
    SELECT max(level) INTO _height FROM subtree;
  END IF;
  IF _depth + _height > 6 THEN
    RAISE EXCEPTION 'Locations can be nested at most 6 levels deep' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER inventory_locations_tree_guard
  BEFORE INSERT OR UPDATE OF parent_id, active ON public.inventory_locations
  FOR EACH ROW EXECUTE FUNCTION public.tg_guard_inventory_location_tree();

-- ===========================================================================================
-- 2. Assignment registry.
-- ===========================================================================================

CREATE TABLE public.inventory_location_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  inventory_location_id uuid NOT NULL,
  inventory_item_id uuid NOT NULL,
  active boolean NOT NULL DEFAULT true,
  source text NOT NULL CHECK (source IN ('backfill', 'manual', 'rule', 'stock_arrived')),
  assigned_at timestamptz NOT NULL DEFAULT now(),
  assigned_by uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (inventory_location_id, organization_id) REFERENCES public.inventory_locations (id, organization_id),
  FOREIGN KEY (inventory_item_id, organization_id) REFERENCES public.inventory_items (id, organization_id) ON DELETE CASCADE,
  UNIQUE (inventory_location_id, inventory_item_id)
);
CREATE INDEX inventory_location_items_item_idx ON public.inventory_location_items (inventory_item_id);
CREATE INDEX inventory_location_items_org_idx ON public.inventory_location_items (organization_id);

-- Only the 7G.1 functions write the registry (transaction flag, the inventory_sync pattern).
CREATE FUNCTION public.tg_guard_inventory_location_item()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $function$
BEGIN
  IF TG_OP = 'DELETE' THEN
    -- Item deletion and organization deletion cascade; nothing else deletes.
    IF EXISTS (SELECT 1 FROM public.inventory_items WHERE id = OLD.inventory_item_id) THEN
      RAISE EXCEPTION 'Assignments are never deleted; remove the product from the location instead'
        USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.assigned_by IS NULL AND OLD.assigned_by IS NOT NULL
     AND (NEW.id, NEW.organization_id, NEW.inventory_location_id, NEW.inventory_item_id, NEW.active, NEW.source,
          NEW.assigned_at, NEW.updated_at)
         IS NOT DISTINCT FROM
         (OLD.id, OLD.organization_id, OLD.inventory_location_id, OLD.inventory_item_id, OLD.active, OLD.source,
          OLD.assigned_at, OLD.updated_at) THEN
    RETURN NEW;  -- auth user deleted (ON DELETE SET NULL)
  END IF;
  IF coalesce(current_setting('medspend.location_registry', true), '') <> 'on' THEN
    RAISE EXCEPTION 'Product assignments change only through the location functions' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'UPDATE' AND (NEW.organization_id, NEW.inventory_location_id, NEW.inventory_item_id)
                           IS DISTINCT FROM (OLD.organization_id, OLD.inventory_location_id, OLD.inventory_item_id) THEN
    RAISE EXCEPTION 'An assignment cannot move' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'INSERT' AND NOT EXISTS (SELECT 1 FROM public.inventory_locations
                                      WHERE id = NEW.inventory_location_id AND kind = 'storage') THEN
    RAISE EXCEPTION 'Products are assigned to storage locations only' USING ERRCODE = '22023';
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END;
$function$;

CREATE TRIGGER inventory_location_items_guard
  BEFORE INSERT OR UPDATE OR DELETE ON public.inventory_location_items
  FOR EACH ROW EXECUTE FUNCTION public.tg_guard_inventory_location_item();

-- ===========================================================================================
-- 3. Setup history (append-only).
-- ===========================================================================================

CREATE TABLE public.inventory_location_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  inventory_location_id uuid NOT NULL,
  event_type text NOT NULL CHECK (event_type IN (
    'created', 'renamed', 'moved', 'type_changed', 'archived', 'restored', 'product_assigned',
    'product_unassigned', 'label_issued', 'labels_revoked', 'labels_replaced', 'rule_set',
    'rule_disabled', 'rule_enabled', 'stock_put_away', 'archive_resolution', 'item_requested',
    'item_request_resolved', 'receipt_removed')),
  inventory_item_id uuid NULL,  -- no FK: history outlives the item; item_name is the snapshot
  item_name text NULL,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  actor uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  actor_role public.org_role NULL,
  request_key text NULL CHECK (request_key IS NULL OR (btrim(request_key) <> '' AND char_length(request_key) <= 200)),
  request_hash text NULL CHECK (request_hash IS NULL OR request_hash ~ '^[0-9a-f]{64}$'),
  occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  FOREIGN KEY (inventory_location_id, organization_id) REFERENCES public.inventory_locations (id, organization_id),
  CHECK ((request_key IS NULL) = (request_hash IS NULL)),
  CHECK (request_key IS NULL OR event_type = 'created')
);
CREATE INDEX inventory_location_events_location_idx ON public.inventory_location_events (inventory_location_id, occurred_at DESC);
CREATE INDEX inventory_location_events_org_idx ON public.inventory_location_events (organization_id, occurred_at DESC);
CREATE INDEX inventory_location_events_created_by_actor_idx
  ON public.inventory_location_events (actor, occurred_at DESC) WHERE event_type = 'created';
CREATE UNIQUE INDEX inventory_location_events_create_key_uq
  ON public.inventory_location_events (organization_id, request_key) WHERE event_type = 'created' AND request_key IS NOT NULL;

-- Read with every held gain (inventory_item_history); there are few such rows.
CREATE INDEX inventory_location_events_receipt_removed_idx
  ON public.inventory_location_events (inventory_item_id) WHERE event_type = 'receipt_removed';

CREATE FUNCTION public.tg_guard_inventory_location_event()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $function$
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF EXISTS (SELECT 1 FROM public.organizations WHERE id = OLD.organization_id) THEN
      RAISE EXCEPTION 'Location history is append-only' USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
  END IF;
  -- The only update: the actor's account was deleted (ON DELETE SET NULL).
  IF NEW.actor IS NULL AND OLD.actor IS NOT NULL
     AND (to_jsonb(NEW) - 'actor') = (to_jsonb(OLD) - 'actor') THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'Location history is append-only' USING ERRCODE = '42501';
END;
$function$;

CREATE TRIGGER inventory_location_events_guard
  BEFORE UPDATE OR DELETE ON public.inventory_location_events
  FOR EACH ROW EXECUTE FUNCTION public.tg_guard_inventory_location_event();

-- Removing a posted invoice deletes its receipt from the ledger, and always takes the stock out of
-- Unassigned (7A.1). Kept here, so what was on record in between can still be told. Not when the
-- item or the organization itself is deleted.
CREATE FUNCTION public.tg_record_removed_inventory_receipt()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  INSERT INTO public.inventory_location_events
    (organization_id, inventory_location_id, event_type, inventory_item_id, item_name, details, actor, actor_role)
  SELECT OLD.organization_id, unassigned.id, 'receipt_removed', item.id, item.name,
    jsonb_build_object('quantity', trim_scale(OLD.adjustment_amount)::text, 'receivedAt', OLD.created_at), auth.uid(),
    (SELECT membership.role FROM public.organization_memberships membership
     WHERE membership.organization_id = OLD.organization_id AND membership.user_id = auth.uid() AND membership.active)
  FROM public.inventory_items item
  JOIN public.inventory_locations unassigned
    ON unassigned.organization_id = item.organization_id AND unassigned.kind = 'unassigned'
  WHERE item.id = OLD.inventory_item_id AND item.organization_id = OLD.organization_id
    AND EXISTS (SELECT 1 FROM public.organizations WHERE id = OLD.organization_id);
  RETURN OLD;
END;
$function$;
CREATE TRIGGER inventory_adjustments_receipt_removed
  AFTER DELETE ON public.inventory_adjustments
  FOR EACH ROW
  WHEN (OLD.source_type = 'invoice')
  EXECUTE FUNCTION public.tg_record_removed_inventory_receipt();

-- ===========================================================================================
-- 4. Staff item requests (G1-D11). Not a procurement record: no quantity, vendor or price.
-- ===========================================================================================

CREATE TABLE public.inventory_item_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  inventory_location_id uuid NULL,
  requested_name text NOT NULL CHECK (char_length(btrim(requested_name)) BETWEEN 1 AND 200),
  details text NULL CHECK (details IS NULL OR (btrim(details) <> '' AND char_length(details) <= 500)),
  normalized_name text GENERATED ALWAYS AS (lower(regexp_replace(btrim(requested_name), '\s+', ' ', 'g'))) STORED,
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'added', 'declined')),
  resolved_inventory_item_id uuid NULL,
  resolution_note text NULL CHECK (resolution_note IS NULL OR (btrim(resolution_note) <> '' AND char_length(resolution_note) <= 500)),
  requested_by uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  resolved_by uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  resolved_at timestamptz NULL,
  request_key text NOT NULL CHECK (btrim(request_key) <> '' AND char_length(request_key) <= 200),
  request_hash text NOT NULL CHECK (request_hash ~ '^[0-9a-f]{64}$'),
  resolution_key text NULL CHECK (resolution_key IS NULL OR (btrim(resolution_key) <> '' AND char_length(resolution_key) <= 200)),
  FOREIGN KEY (inventory_location_id, organization_id) REFERENCES public.inventory_locations (id, organization_id),
  FOREIGN KEY (resolved_inventory_item_id, organization_id) REFERENCES public.inventory_items (id, organization_id) ON DELETE SET NULL (resolved_inventory_item_id),
  UNIQUE (organization_id, request_key),
  CONSTRAINT inventory_item_requests_shape CHECK (
    (status = 'open') = (resolved_at IS NULL)
    AND (status = 'open') = (resolution_key IS NULL)
    AND (status <> 'open' OR (resolved_inventory_item_id IS NULL AND resolution_note IS NULL AND resolved_by IS NULL))
    AND (status <> 'declined' OR (resolution_note IS NOT NULL AND resolved_inventory_item_id IS NULL)))
);
-- One open request per name and place (organization-wide when no place).
CREATE UNIQUE INDEX inventory_item_requests_open_uq
  ON public.inventory_item_requests (organization_id, inventory_location_id, normalized_name) NULLS NOT DISTINCT
  WHERE status = 'open';
CREATE INDEX inventory_item_requests_org_idx ON public.inventory_item_requests (organization_id, status, created_at DESC);
CREATE INDEX inventory_item_requests_requester_idx ON public.inventory_item_requests (requested_by, created_at DESC);

-- The Staff wording is never edited; a request is resolved exactly once.
CREATE FUNCTION public.tg_guard_inventory_item_request()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $function$
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF EXISTS (SELECT 1 FROM public.organizations WHERE id = OLD.organization_id) THEN
      RAISE EXCEPTION 'Item requests are kept' USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
  END IF;
  IF (NEW.id, NEW.organization_id, NEW.inventory_location_id, NEW.requested_name, NEW.details,
      NEW.created_at, NEW.request_key, NEW.request_hash)
     IS DISTINCT FROM
     (OLD.id, OLD.organization_id, OLD.inventory_location_id, OLD.requested_name, OLD.details,
      OLD.created_at, OLD.request_key, OLD.request_hash) THEN
    RAISE EXCEPTION 'The original request cannot be changed' USING ERRCODE = '42501';
  END IF;
  -- Account deletion and item deletion clear references only.
  IF (to_jsonb(NEW) - 'requested_by' - 'resolved_by' - 'resolved_inventory_item_id')
     = (to_jsonb(OLD) - 'requested_by' - 'resolved_by' - 'resolved_inventory_item_id')
     AND (NEW.requested_by IS NULL OR NEW.requested_by IS NOT DISTINCT FROM OLD.requested_by)
     AND (NEW.resolved_by IS NULL OR NEW.resolved_by IS NOT DISTINCT FROM OLD.resolved_by)
     AND (NEW.resolved_inventory_item_id IS NULL OR NEW.resolved_inventory_item_id IS NOT DISTINCT FROM OLD.resolved_inventory_item_id) THEN
    RETURN NEW;
  END IF;
  IF OLD.status <> 'open' OR NEW.status = 'open' THEN
    RAISE EXCEPTION 'This request was already resolved' USING ERRCODE = '55000';
  END IF;
  IF NEW.requested_by IS DISTINCT FROM OLD.requested_by THEN
    RAISE EXCEPTION 'The original request cannot be changed' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER inventory_item_requests_guard
  BEFORE UPDATE OR DELETE ON public.inventory_item_requests
  FOR EACH ROW EXECUTE FUNCTION public.tg_guard_inventory_item_request();

-- ===========================================================================================
-- 5. Transfers: new sources. Count review: rule U, count-review-v2, decision evidence.
-- ===========================================================================================

ALTER TABLE public.inventory_transfers DROP CONSTRAINT inventory_transfers_source_check;
ALTER TABLE public.inventory_transfers ADD CONSTRAINT inventory_transfers_source_check
  CHECK (source IN ('manual', 'replenishment', 'put_away', 'archive_resolution'));

ALTER TABLE public.inventory_count_line_evaluations DROP CONSTRAINT inventory_count_line_evaluations_rule_codes_check;
ALTER TABLE public.inventory_count_line_evaluations ADD CONSTRAINT inventory_count_line_evaluations_rule_codes_check
  CHECK (rule_codes <@ ARRAY['L1', 'L2', 'Z', 'G', 'O', 'CL', 'CG', 'U', 'M']);
ALTER TABLE public.inventory_count_line_evaluations DROP CONSTRAINT inventory_count_line_evaluations_rule_version_check;
ALTER TABLE public.inventory_count_line_evaluations ADD CONSTRAINT inventory_count_line_evaluations_rule_version_check
  CHECK (rule_version IN ('count-review-v1', 'count-review-v2'));
ALTER TABLE public.inventory_count_line_evaluations ADD CONSTRAINT inventory_count_line_evaluations_rule_u_version_check
  CHECK (rule_version = 'count-review-v2' OR NOT (rule_codes && ARRAY['U', 'M']));
-- What the counter stated about the quantity (R-4). TRUE: they entered or confirmed it (a changed
-- quantity always is). FALSE: an unanswered question about this item here was put to them, and the
-- expected number was saved without confirming it. NULL: an ordinary unchanged line, or a count
-- from before Phase 7G.1. An attestation, not proof: the session says who and when.
ALTER TABLE public.inventory_count_line_evaluations ADD COLUMN quantity_confirmed boolean NULL;
ALTER TABLE public.inventory_count_line_evaluations ADD CONSTRAINT inventory_count_line_evaluations_confirmed_check
  CHECK (rule_version <> 'count-review-v2' OR delta = 0 OR quantity_confirmed IS TRUE);

ALTER TABLE public.inventory_count_line_decisions
  ADD COLUMN unassigned_quantity numeric NULL CHECK (unassigned_quantity IS NULL OR unassigned_quantity >= 0),
  ADD COLUMN additional_stock_acknowledged boolean NOT NULL DEFAULT false,
  ADD COLUMN recorded_elsewhere jsonb NULL CHECK (recorded_elsewhere IS NULL OR jsonb_typeof(recorded_elsewhere) = 'array'),
  ADD CONSTRAINT inventory_count_line_decisions_additional_stock_check CHECK (
    NOT additional_stock_acknowledged
    OR (decision = 'approved' AND applied_delta > 0
        AND (unassigned_quantity > 0 OR jsonb_array_length(recorded_elsewhere) > 0)
        AND char_length(btrim(coalesce(reason, ''))) >= 10));
-- Every gain approval from 7G.1 on records the Unassigned quantity it was decided against, and
-- where else the item was recorded.
-- NOT VALID: binds new rows only and asserts nothing about earlier decisions.
ALTER TABLE public.inventory_count_line_decisions
  ADD CONSTRAINT inventory_count_line_decisions_gain_evidence_check
  CHECK (decision <> 'approved' OR applied_delta <= 0
         OR (unassigned_quantity IS NOT NULL AND recorded_elsewhere IS NOT NULL)) NOT VALID;

-- Which counted loss an administrator matched to which counted gain (R-5): the same stock, found
-- at another place. It cannot be derived: equal quantities do not show that stock moved.
CREATE TABLE public.inventory_count_relocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  inventory_item_id uuid NOT NULL REFERENCES public.inventory_items(id) ON DELETE CASCADE,
  gain_count_line_id uuid NOT NULL REFERENCES public.inventory_count_lines(id) ON DELETE CASCADE,
  loss_count_line_id uuid NOT NULL REFERENCES public.inventory_count_lines(id) ON DELETE CASCADE,
  quantity numeric NOT NULL CHECK (quantity > 0),
  reconciled_by uuid NOT NULL REFERENCES auth.users(id),
  reconciled_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  request_key text NOT NULL CHECK (btrim(request_key) <> '' AND char_length(request_key) <= 200),
  CHECK (gain_count_line_id <> loss_count_line_id),
  UNIQUE (gain_count_line_id, loss_count_line_id)
);
CREATE INDEX inventory_count_relocations_loss_idx ON public.inventory_count_relocations (loss_count_line_id);
CREATE INDEX inventory_count_relocations_org_idx ON public.inventory_count_relocations (organization_id, reconciled_at DESC);

CREATE FUNCTION public.tg_guard_inventory_count_relocation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $function$
BEGIN
  IF TG_OP = 'DELETE' AND NOT EXISTS (SELECT 1 FROM public.organizations WHERE id = OLD.organization_id) THEN
    RETURN OLD;
  END IF;
  RAISE EXCEPTION 'Count reconciliations are append-only' USING ERRCODE = '42501';
END;
$function$;
CREATE TRIGGER inventory_count_relocations_guard
  BEFORE UPDATE OR DELETE ON public.inventory_count_relocations
  FOR EACH ROW EXECUTE FUNCTION public.tg_guard_inventory_count_relocation();

-- When a balance last went down, whoever lowered it: a move, a correction or an invoice removal
-- (which deletes its receipt rows, so the ledger alone cannot tell). Every quantity change goes
-- through inventory_apply_balance_delta, which locks the item first, so clock_timestamp() here is
-- ordered with count submissions of the same item. Read for Unassigned (G1-D9, D9-3).
ALTER TABLE public.inventory_location_balances ADD COLUMN last_decreased_at timestamptz NULL;
CREATE FUNCTION public.tg_stamp_inventory_balance_decrease()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $function$
BEGIN
  NEW.last_decreased_at := clock_timestamp();
  RETURN NEW;
END;
$function$;
CREATE TRIGGER inventory_location_balances_stamp_decrease
  BEFORE UPDATE ON public.inventory_location_balances
  FOR EACH ROW
  WHEN (NEW.quantity < OLD.quantity)
  EXECUTE FUNCTION public.tg_stamp_inventory_balance_decrease();

-- ===========================================================================================
-- 6. RLS and privileges for the new tables: no client access; RPCs only.
-- ===========================================================================================

ALTER TABLE public.inventory_location_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_location_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_item_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_count_relocations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.inventory_location_items, public.inventory_location_events, public.inventory_item_requests,
  public.inventory_count_relocations
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.inventory_location_items, public.inventory_location_events, public.inventory_item_requests,
  public.inventory_count_relocations
  TO service_role;

-- ===========================================================================================
-- 7. Internal helpers (never client-callable).
-- ===========================================================================================

-- The caller's role in the organization, or 42501.
CREATE FUNCTION public.inventory_assert_member(_organization_id uuid)
RETURNS public.org_role
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role;
BEGIN
  IF auth.uid() IS NULL OR _organization_id IS NULL THEN
    RAISE EXCEPTION 'Forbidden: organization membership required' USING ERRCODE = '42501';
  END IF;
  SELECT membership.role INTO _role FROM public.organization_memberships membership
  WHERE membership.organization_id = _organization_id AND membership.user_id = auth.uid() AND membership.active
  ORDER BY membership.role LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Forbidden: organization membership required' USING ERRCODE = '42501';
  END IF;
  RETURN _role;
END;
$function$;

CREATE FUNCTION public.inventory_assert_admin(_organization_id uuid)
RETURNS public.org_role
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  IF auth.uid() IS NULL OR _organization_id IS NULL OR NOT public.is_org_admin(_organization_id, auth.uid()) THEN
    RAISE EXCEPTION 'Forbidden: owner or admin access required' USING ERRCODE = '42501';
  END IF;
  RETURN public.inventory_assert_member(_organization_id);
END;
$function$;

-- Serializes tree changes in one organization. Taken first by every RPC that changes the tree,
-- before any row lock, and again (re-entrantly) by the tree trigger.
CREATE FUNCTION public.inventory_lock_location_tree(_organization_id uuid)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT pg_advisory_xact_lock(hashtextextended('medspend.inventory_location_tree:' || _organization_id::text, 0));
$function$;

-- "First Team ATR › Cabinet A › Shelf 1".
CREATE FUNCTION public.inventory_location_path(_organization_id uuid, _inventory_location_id uuid)
RETURNS text
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  WITH RECURSIVE up AS (
    SELECT location.id, location.parent_id, location.name, 0 AS level
    FROM public.inventory_locations location
    WHERE location.id = _inventory_location_id AND location.organization_id = _organization_id
    UNION ALL
    SELECT parent.id, parent.parent_id, parent.name, up.level + 1
    FROM public.inventory_locations parent JOIN up ON parent.id = up.parent_id
    WHERE up.level < 16
  )
  SELECT string_agg(name, ' › ' ORDER BY level DESC) FROM up;
$function$;

CREATE FUNCTION public.inventory_unassigned_quantity(_organization_id uuid, _inventory_item_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT coalesce((
    SELECT balance.quantity FROM public.inventory_location_balances balance
    JOIN public.inventory_locations location ON location.id = balance.inventory_location_id
    WHERE balance.organization_id = _organization_id AND balance.inventory_item_id = _inventory_item_id
      AND location.kind = 'unassigned'), 0);
$function$;

CREATE FUNCTION public.inventory_location_event(
  _organization_id uuid, _inventory_location_id uuid, _event_type text, _inventory_item_id uuid,
  _details jsonb, _actor_role public.org_role)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  INSERT INTO public.inventory_location_events
    (organization_id, inventory_location_id, event_type, inventory_item_id, item_name, details, actor, actor_role)
  VALUES (_organization_id, _inventory_location_id, _event_type, _inventory_item_id,
    (SELECT name FROM public.inventory_items WHERE id = _inventory_item_id),
    coalesce(_details, '{}'::jsonb), auth.uid(), _actor_role);
$function$;

-- Assigns an item to a storage location (G1-D1): materializes a zero balance row when the pair
-- has none (quantity 0, version 1; no ledger row, no total change) and activates the registry
-- row. Returns true when the pair was not assigned before. The caller holds the item lock.
CREATE FUNCTION public.inventory_assign_location_item(
  _organization_id uuid, _inventory_location_id uuid, _inventory_item_id uuid, _source text,
  _actor_role public.org_role)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _previous_sync text := current_setting('medspend.inventory_sync', true);
  _previous_registry text := current_setting('medspend.location_registry', true);
  _existing public.inventory_location_items%ROWTYPE;
  _exists boolean;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.inventory_locations
                 WHERE id = _inventory_location_id AND organization_id = _organization_id AND kind = 'storage') THEN
    RETURN false;
  END IF;

  PERFORM set_config('medspend.inventory_sync', 'on', true);
  INSERT INTO public.inventory_location_balances (organization_id, inventory_item_id, inventory_location_id, quantity)
  VALUES (_organization_id, _inventory_item_id, _inventory_location_id, 0)
  ON CONFLICT (inventory_item_id, inventory_location_id) DO NOTHING;
  PERFORM set_config('medspend.inventory_sync', coalesce(_previous_sync, 'off'), true);

  SELECT * INTO _existing FROM public.inventory_location_items
  WHERE inventory_location_id = _inventory_location_id AND inventory_item_id = _inventory_item_id
  FOR UPDATE;
  _exists := FOUND;
  IF _exists AND _existing.active THEN
    RETURN false;
  END IF;

  -- (PERFORM resets FOUND, hence _exists.)
  PERFORM set_config('medspend.location_registry', 'on', true);
  IF _exists THEN
    UPDATE public.inventory_location_items
    SET active = true, source = _source, assigned_at = now(), assigned_by = auth.uid()
    WHERE id = _existing.id;
  ELSE
    INSERT INTO public.inventory_location_items
      (organization_id, inventory_location_id, inventory_item_id, active, source, assigned_by)
    VALUES (_organization_id, _inventory_location_id, _inventory_item_id, true, _source, auth.uid());
  END IF;
  PERFORM set_config('medspend.location_registry', coalesce(_previous_registry, 'off'), true);

  PERFORM public.inventory_location_event(_organization_id, _inventory_location_id, 'product_assigned',
    _inventory_item_id, jsonb_build_object('reason', _source), _actor_role);
  RETURN true;
END;
$function$;

-- ===========================================================================================
-- 8. Moving stock: one shared body for the Admin move, Staff put-away and archive resolution.
-- ===========================================================================================

-- The 7D move_inventory_stock body without its role check. Lock order: item FOR UPDATE ->
-- locations FOR SHARE (id order) -> balances (location-id order) -> registry. created_at is
-- clock_timestamp() read under the item lock, so a transfer's time is ordered with count
-- submissions on the same item (G1-D9, C7).
CREATE FUNCTION public.inventory_transfer_internal(
  _organization_id uuid, _inventory_item_id uuid, _from_inventory_location_id uuid,
  _to_inventory_location_id uuid, _quantity numeric, _idempotency_key text, _source text,
  _actor_role public.org_role)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _key text := btrim(coalesce(_idempotency_key, ''));
  _item public.inventory_items%ROWTYPE;
  _existing public.inventory_transfers%ROWTYPE;
  _from public.inventory_locations%ROWTYPE;
  _to public.inventory_locations%ROWTYPE;
  _transfer public.inventory_transfers%ROWTYPE;
  _from_result jsonb;
  _to_result jsonb;
BEGIN
  IF _source IS NULL OR _source NOT IN ('manual', 'replenishment', 'put_away', 'archive_resolution') THEN
    RAISE EXCEPTION 'Unknown move source' USING ERRCODE = '22023';
  END IF;
  IF _key = '' OR char_length(_key) > 200 THEN
    RAISE EXCEPTION 'A move request key is required' USING ERRCODE = '22023';
  END IF;
  IF _quantity IS NULL OR _quantity <= 0 THEN
    RAISE EXCEPTION 'Move a quantity greater than zero' USING ERRCODE = '22023';
  END IF;
  IF _from_inventory_location_id IS NULL OR _to_inventory_location_id IS NULL THEN
    RAISE EXCEPTION 'Choose where the stock comes from and where it goes' USING ERRCODE = '22023';
  END IF;
  IF _from_inventory_location_id = _to_inventory_location_id THEN
    RAISE EXCEPTION 'Choose two different locations' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO _item FROM public.inventory_items
  WHERE id = _inventory_item_id AND organization_id = _organization_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory item not found' USING ERRCODE = 'P0002'; END IF;

  SELECT * INTO _existing FROM public.inventory_transfers
  WHERE organization_id = _organization_id AND idempotency_key = _key;
  IF FOUND THEN
    IF _existing.inventory_item_id = _inventory_item_id
       AND _existing.from_inventory_location_id = _from_inventory_location_id
       AND _existing.to_inventory_location_id = _to_inventory_location_id
       AND _existing.quantity = _quantity THEN
      RETURN jsonb_build_object('transferId', _existing.id, 'replayed', true,
        'itemQuantity', _item.quantity,
        'fromQuantity', (SELECT quantity FROM public.inventory_location_balances
          WHERE inventory_item_id = _inventory_item_id AND inventory_location_id = _from_inventory_location_id),
        'toQuantity', (SELECT quantity FROM public.inventory_location_balances
          WHERE inventory_item_id = _inventory_item_id AND inventory_location_id = _to_inventory_location_id));
    END IF;
    RAISE EXCEPTION 'This move request key was already used for a different move' USING ERRCODE = '23505';
  END IF;

  PERFORM 1 FROM public.inventory_locations
  WHERE id IN (_from_inventory_location_id, _to_inventory_location_id) AND organization_id = _organization_id
  ORDER BY id FOR SHARE;
  SELECT * INTO _from FROM public.inventory_locations
  WHERE id = _from_inventory_location_id AND organization_id = _organization_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Source location not found' USING ERRCODE = 'P0002'; END IF;
  SELECT * INTO _to FROM public.inventory_locations
  WHERE id = _to_inventory_location_id AND organization_id = _organization_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Destination location not found' USING ERRCODE = 'P0002'; END IF;
  IF NOT _to.active THEN
    RAISE EXCEPTION '% is archived and cannot receive stock', _to.name USING ERRCODE = '55000';
  END IF;

  PERFORM set_config('medspend.inventory_sync', 'on', true);
  INSERT INTO public.inventory_location_balances (organization_id, inventory_item_id, inventory_location_id, quantity)
  VALUES (_organization_id, _inventory_item_id, _to.id, 0)
  ON CONFLICT (inventory_item_id, inventory_location_id) DO NOTHING;
  PERFORM set_config('medspend.inventory_sync', 'off', true);
  PERFORM 1 FROM public.inventory_location_balances
  WHERE inventory_item_id = _inventory_item_id AND inventory_location_id IN (_from.id, _to.id)
  ORDER BY inventory_location_id FOR UPDATE;

  _from_result := public.inventory_apply_balance_delta(_organization_id, _inventory_item_id, _from.id, -_quantity);
  _to_result := public.inventory_apply_balance_delta(_organization_id, _inventory_item_id, _to.id, _quantity);

  INSERT INTO public.inventory_transfers
    (organization_id, inventory_item_id, from_inventory_location_id, to_inventory_location_id,
     quantity, idempotency_key, created_by, source, created_at)
  VALUES (_organization_id, _inventory_item_id, _from.id, _to.id, _quantity, _key, auth.uid(), _source,
          clock_timestamp())
  RETURNING * INTO _transfer;

  -- Stock arriving at a storage location assigns the item there.
  PERFORM public.inventory_assign_location_item(_organization_id, _to.id, _inventory_item_id, 'stock_arrived', _actor_role);

  RETURN jsonb_build_object('transferId', _transfer.id, 'replayed', false,
    'itemQuantity', (_to_result->>'itemQuantity')::numeric,
    'fromQuantity', (_from_result->>'locationQuantity')::numeric,
    'toQuantity', (_to_result->>'locationQuantity')::numeric);
END;
$function$;

-- Admin move (was owner-only). Same signature, replay contract and result shape.
CREATE OR REPLACE FUNCTION public.move_inventory_stock(
  _organization_id uuid, _inventory_item_id uuid, _from_inventory_location_id uuid,
  _to_inventory_location_id uuid, _quantity numeric, _idempotency_key text, _source text DEFAULT 'manual'::text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_admin(_organization_id);
BEGIN
  IF _source IS NULL OR _source NOT IN ('manual', 'replenishment') THEN
    RAISE EXCEPTION 'Unknown move source' USING ERRCODE = '22023';
  END IF;
  RETURN public.inventory_transfer_internal(_organization_id, _inventory_item_id, _from_inventory_location_id,
    _to_inventory_location_id, _quantity, _idempotency_key, _source, _role);
END;
$function$;

-- Staff and admins put invoiced stock away from Unassigned into a storage location.
CREATE FUNCTION public.put_away_inventory_stock(
  _organization_id uuid, _inventory_item_id uuid, _to_inventory_location_id uuid, _quantity numeric,
  _request_key text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _unassigned uuid;
  _to public.inventory_locations%ROWTYPE;
  _result jsonb;
  _item public.inventory_items%ROWTYPE;
BEGIN
  IF _quantity IS NULL OR _quantity <= 0 OR _quantity > 1000000000 OR scale(trim_scale(_quantity)) > 6 THEN
    RAISE EXCEPTION 'Enter a quantity greater than zero with up to six decimal places' USING ERRCODE = '22023';
  END IF;
  SELECT id INTO _unassigned FROM public.inventory_locations
  WHERE organization_id = _organization_id AND kind = 'unassigned';
  SELECT * INTO _to FROM public.inventory_locations
  WHERE id = _to_inventory_location_id AND organization_id = _organization_id;
  IF NOT FOUND OR _unassigned IS NULL THEN
    RAISE EXCEPTION 'Location not found' USING ERRCODE = 'P0002';
  END IF;
  IF _to.kind <> 'storage' THEN
    RAISE EXCEPTION 'Choose a cabinet, shelf or other storage location' USING ERRCODE = '22023';
  END IF;

  _result := public.inventory_transfer_internal(_organization_id, _inventory_item_id, _unassigned, _to.id,
    _quantity, _request_key, 'put_away', _role);
  SELECT * INTO _item FROM public.inventory_items WHERE id = _inventory_item_id;
  IF NOT (_result->>'replayed')::boolean THEN
    PERFORM public.inventory_location_event(_organization_id, _to.id, 'stock_put_away', _inventory_item_id,
      jsonb_build_object('quantity', trim_scale(_quantity)::text, 'unit', _item.unit,
        'transferId', _result->>'transferId'), _role);
  END IF;
  RETURN jsonb_build_object('transferId', _result->'transferId', 'replayed', _result->'replayed',
    'unassignedQuantity', trim_scale((_result->>'fromQuantity')::numeric)::text,
    'locationQuantity', trim_scale((_result->>'toQuantity')::numeric)::text,
    'unit', _item.unit, 'locationPath', public.inventory_location_path(_organization_id, _to.id));
END;
$function$;

-- ===========================================================================================
-- 9. Location management (Staff and admins).
-- ===========================================================================================

-- Old signature, kept for the deployed app: a top-level location of type "other".
CREATE OR REPLACE FUNCTION public.create_inventory_location(_organization_id uuid, _name text, _description text DEFAULT NULL::text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _id uuid;
BEGIN
  IF nullif(btrim(_name), '') IS NULL OR char_length(btrim(_name)) > 120 THEN
    RAISE EXCEPTION 'Enter a location name of up to 120 characters' USING ERRCODE = '22023';
  END IF;
  PERFORM public.ensure_inventory_unassigned_location(_organization_id);
  PERFORM public.inventory_lock_location_tree(_organization_id);
  BEGIN
    INSERT INTO public.inventory_locations (organization_id, name, description, kind, created_by)
    VALUES (_organization_id, btrim(_name), nullif(btrim(_description), ''), 'storage', auth.uid())
    RETURNING id INTO _id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'An inventory location with that name already exists' USING ERRCODE = '23505';
  END;
  PERFORM public.inventory_location_event(_organization_id, _id, 'created', NULL,
    jsonb_build_object('name', btrim(_name), 'parentId', NULL, 'locationType', 'other'), _role);
  RETURN _id;
END;
$function$;

-- Nested, typed, idempotent create. No defaults, so it never shadows the 3-argument form.
CREATE FUNCTION public.create_inventory_location(
  _organization_id uuid, _name text, _description text, _parent_id uuid, _location_type text, _request_key text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _key text := btrim(coalesce(_request_key, ''));
  _type text := coalesce(nullif(btrim(_location_type), ''), 'other');
  _hash text;
  _event public.inventory_location_events%ROWTYPE;
  _id uuid;
BEGIN
  IF _key = '' OR char_length(_key) > 200 THEN
    RAISE EXCEPTION 'A request key is required' USING ERRCODE = '22023';
  END IF;
  IF nullif(btrim(_name), '') IS NULL OR char_length(btrim(_name)) > 120 THEN
    RAISE EXCEPTION 'Enter a location name of up to 120 characters' USING ERRCODE = '22023';
  END IF;
  IF _description IS NOT NULL AND char_length(btrim(_description)) > 500 THEN
    RAISE EXCEPTION 'Keep the description to 500 characters' USING ERRCODE = '22023';
  END IF;
  IF _type NOT IN ('room', 'cabinet', 'shelf', 'bin', 'cart', 'bag', 'fridge', 'kit', 'facility', 'other') THEN
    RAISE EXCEPTION 'Choose a location type' USING ERRCODE = '22023';
  END IF;
  _hash := encode(extensions.digest(concat_ws('|', _organization_id::text, btrim(_name),
    coalesce(nullif(btrim(_description), ''), ''), coalesce(_parent_id::text, ''), _type), 'sha256'), 'hex');

  PERFORM public.inventory_lock_location_tree(_organization_id);

  SELECT * INTO _event FROM public.inventory_location_events
  WHERE organization_id = _organization_id AND event_type = 'created' AND request_key = _key;
  IF FOUND THEN
    IF _event.request_hash <> _hash THEN
      RAISE EXCEPTION 'This request key was already used for a different location' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object('locationId', _event.inventory_location_id, 'replayed', true,
      'path', public.inventory_location_path(_organization_id, _event.inventory_location_id));
  END IF;

  IF (SELECT count(*) FROM public.inventory_location_events
      WHERE actor = auth.uid() AND event_type = 'created' AND occurred_at > now() - interval '1 hour') >= 50 THEN
    RAISE EXCEPTION 'You have added 50 locations in the last hour. Try again later.' USING ERRCODE = '55000';
  END IF;
  IF _parent_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.inventory_locations
                                            WHERE id = _parent_id AND organization_id = _organization_id) THEN
    RAISE EXCEPTION 'The parent location was not found' USING ERRCODE = 'P0002';
  END IF;

  PERFORM public.ensure_inventory_unassigned_location(_organization_id);
  BEGIN
    INSERT INTO public.inventory_locations
      (organization_id, name, description, kind, parent_id, location_type, created_by)
    VALUES (_organization_id, btrim(_name), nullif(btrim(_description), ''), 'storage', _parent_id, _type, auth.uid())
    RETURNING id INTO _id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'A location called % already exists here', btrim(_name) USING ERRCODE = '23505';
  END;

  INSERT INTO public.inventory_location_events
    (organization_id, inventory_location_id, event_type, details, actor, actor_role, request_key, request_hash)
  VALUES (_organization_id, _id, 'created',
    jsonb_build_object('name', btrim(_name), 'parentId', _parent_id, 'locationType', _type,
      'path', public.inventory_location_path(_organization_id, _id)),
    auth.uid(), _role, _key, _hash);

  RETURN jsonb_build_object('locationId', _id, 'replayed', false,
    'path', public.inventory_location_path(_organization_id, _id));
END;
$function$;

-- Old signature, now for any member. Renames write a history event.
CREATE OR REPLACE FUNCTION public.update_inventory_location(
  _organization_id uuid, _inventory_location_id uuid, _name text, _description text DEFAULT NULL::text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _location public.inventory_locations%ROWTYPE;
BEGIN
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id;
  PERFORM public.update_inventory_location_details(_organization_id, _inventory_location_id, _name, _description,
    coalesce(_location.location_type, 'other'));
END;
$function$;

CREATE FUNCTION public.update_inventory_location_details(
  _organization_id uuid, _inventory_location_id uuid, _name text, _description text, _location_type text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _location public.inventory_locations%ROWTYPE;
  _type text := coalesce(nullif(btrim(_location_type), ''), 'other');
  _description_clean text := nullif(btrim(_description), '');
BEGIN
  IF nullif(btrim(_name), '') IS NULL OR char_length(btrim(_name)) > 120 THEN
    RAISE EXCEPTION 'Enter a location name of up to 120 characters' USING ERRCODE = '22023';
  END IF;
  IF _description_clean IS NOT NULL AND char_length(_description_clean) > 500 THEN
    RAISE EXCEPTION 'Keep the description to 500 characters' USING ERRCODE = '22023';
  END IF;
  IF _type NOT IN ('room', 'cabinet', 'shelf', 'bin', 'cart', 'bag', 'fridge', 'kit', 'facility', 'other') THEN
    RAISE EXCEPTION 'Choose a location type' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory location not found' USING ERRCODE = 'P0002'; END IF;
  IF _location.kind <> 'storage' THEN
    RAISE EXCEPTION 'The Unassigned inventory location is protected and cannot be changed' USING ERRCODE = '42501';
  END IF;
  IF _location.name = btrim(_name) AND _location.description IS NOT DISTINCT FROM _description_clean
     AND _location.location_type = _type THEN
    RETURN jsonb_build_object('locationId', _location.id, 'changed', false);
  END IF;
  BEGIN
    UPDATE public.inventory_locations
    SET name = btrim(_name), description = _description_clean, location_type = _type
    WHERE id = _location.id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'A location called % already exists here', btrim(_name) USING ERRCODE = '23505';
  END;
  IF _location.name <> btrim(_name) THEN
    PERFORM public.inventory_location_event(_organization_id, _location.id, 'renamed', NULL,
      jsonb_build_object('oldName', _location.name, 'newName', btrim(_name)), _role);
  END IF;
  IF _location.location_type <> _type THEN
    PERFORM public.inventory_location_event(_organization_id, _location.id, 'type_changed', NULL,
      jsonb_build_object('oldType', _location.location_type, 'newType', _type), _role);
  END IF;
  RETURN jsonb_build_object('locationId', _location.id, 'changed', true);
END;
$function$;

-- Move a location (and everything inside it) under another location, or to the top level.
CREATE FUNCTION public.set_inventory_location_parent(_organization_id uuid, _inventory_location_id uuid, _parent_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _location public.inventory_locations%ROWTYPE;
  _old_path text;
BEGIN
  PERFORM public.inventory_lock_location_tree(_organization_id);
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory location not found' USING ERRCODE = 'P0002'; END IF;
  IF _location.kind <> 'storage' THEN
    RAISE EXCEPTION 'The Unassigned inventory location is protected and cannot be changed' USING ERRCODE = '42501';
  END IF;
  IF _location.parent_id IS NOT DISTINCT FROM _parent_id THEN
    RETURN jsonb_build_object('locationId', _location.id, 'changed', false,
      'path', public.inventory_location_path(_organization_id, _location.id));
  END IF;
  IF _parent_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.inventory_locations
                                            WHERE id = _parent_id AND organization_id = _organization_id) THEN
    RAISE EXCEPTION 'The parent location was not found' USING ERRCODE = 'P0002';
  END IF;
  _old_path := public.inventory_location_path(_organization_id, _location.id);
  BEGIN
    UPDATE public.inventory_locations SET parent_id = _parent_id WHERE id = _location.id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'A location called % already exists there', _location.name USING ERRCODE = '23505';
  END;
  PERFORM public.inventory_location_event(_organization_id, _location.id, 'moved', NULL,
    jsonb_build_object('oldParentId', _location.parent_id, 'newParentId', _parent_id,
      'oldPath', _old_path, 'newPath', public.inventory_location_path(_organization_id, _location.id)), _role);
  RETURN jsonb_build_object('locationId', _location.id, 'changed', true,
    'path', public.inventory_location_path(_organization_id, _location.id));
END;
$function$;

-- Old signature, now for any member: archive an empty location, or restore one.
CREATE OR REPLACE FUNCTION public.set_inventory_location_active(_organization_id uuid, _inventory_location_id uuid, _active boolean)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _location public.inventory_locations%ROWTYPE;
BEGIN
  IF _active IS NULL THEN RAISE EXCEPTION 'Choose archive or restore' USING ERRCODE = '22023'; END IF;
  PERFORM public.inventory_lock_location_tree(_organization_id);
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory location not found' USING ERRCODE = 'P0002'; END IF;
  IF _location.kind = 'unassigned' THEN
    RAISE EXCEPTION 'The Unassigned inventory location is protected and cannot be archived' USING ERRCODE = '42501';
  END IF;
  IF _location.active = _active THEN
    RETURN;
  END IF;
  -- Lock the location's balances so no move can land between the emptiness check and archive.
  PERFORM 1 FROM public.inventory_location_balances
  WHERE inventory_location_id = _location.id ORDER BY inventory_item_id FOR UPDATE;
  UPDATE public.inventory_locations SET active = _active WHERE id = _location.id;
  PERFORM public.inventory_location_event(_organization_id, _location.id,
    CASE WHEN _active THEN 'restored' ELSE 'archived' END, NULL, '{}'::jsonb, _role);
END;
$function$;

-- Archive a location that still holds stock: everything moves to one destination, then the
-- location is archived, all in one transaction (I7). Staff choose another storage location;
-- admins may also choose Unassigned.
CREATE FUNCTION public.archive_inventory_location(
  _organization_id uuid, _inventory_location_id uuid, _destination_id uuid, _request_key text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _key text := btrim(coalesce(_request_key, ''));
  _location public.inventory_locations%ROWTYPE;
  _destination public.inventory_locations%ROWTYPE;
  _stocked uuid[];
  _restocked uuid[];
  _balance record;
  _result jsonb;
  _moved jsonb := '[]'::jsonb;
BEGIN
  IF _key = '' OR char_length(_key) > 160 THEN
    RAISE EXCEPTION 'A request key is required' USING ERRCODE = '22023';
  END IF;
  PERFORM public.inventory_lock_location_tree(_organization_id);

  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory location not found' USING ERRCODE = 'P0002'; END IF;
  IF _location.kind <> 'storage' THEN
    RAISE EXCEPTION 'The Unassigned inventory location is protected and cannot be archived' USING ERRCODE = '42501';
  END IF;
  IF NOT _location.active THEN
    -- Already archived: a retry of this request (or a second tap) gets the outcome, not an error.
    SELECT coalesce(jsonb_agg(jsonb_build_object('itemId', transfer.inventory_item_id,
             'quantity', trim_scale(transfer.quantity)::text) ORDER BY transfer.inventory_item_id), '[]'::jsonb)
    INTO _moved
    FROM public.inventory_transfers transfer
    WHERE transfer.organization_id = _organization_id AND transfer.from_inventory_location_id = _location.id
      AND transfer.source = 'archive_resolution' AND transfer.idempotency_key LIKE _key || ':%';
    RETURN jsonb_build_object('locationId', _location.id, 'archived', true, 'replayed', true, 'moved', _moved);
  END IF;

  -- Items first (the ledger lock order), then the location.
  SELECT coalesce(array_agg(inventory_item_id ORDER BY inventory_item_id), '{}') INTO _stocked
  FROM public.inventory_location_balances
  WHERE inventory_location_id = _location.id AND quantity > 0;
  PERFORM 1 FROM public.inventory_items WHERE id = ANY (_stocked) ORDER BY id FOR UPDATE;
  SELECT * INTO _location FROM public.inventory_locations WHERE id = _location.id FOR UPDATE;
  SELECT coalesce(array_agg(inventory_item_id ORDER BY inventory_item_id), '{}') INTO _restocked
  FROM public.inventory_location_balances
  WHERE inventory_location_id = _location.id AND quantity > 0;
  IF NOT (_restocked <@ _stocked) THEN
    RAISE EXCEPTION 'Stock just arrived at %. Try again.', _location.name USING ERRCODE = '55000';
  END IF;

  IF EXISTS (SELECT 1 FROM public.inventory_locations WHERE parent_id = _location.id AND active) THEN
    RAISE EXCEPTION 'Remove or move the locations inside % first', _location.name USING ERRCODE = '55000';
  END IF;
  IF EXISTS (SELECT 1 FROM public.inventory_count_line_evaluations pending
             WHERE pending.inventory_location_id = _location.id AND pending.outcome = 'held'
               AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided
                               WHERE decided.evaluation_id = pending.id)) THEN
    RAISE EXCEPTION 'Review the counts awaiting approval at % before archiving it', _location.name USING ERRCODE = '55000';
  END IF;

  IF cardinality(_restocked) > 0 THEN
    IF _destination_id IS NULL THEN
      RAISE EXCEPTION '% still holds stock. Choose where it goes.', _location.name USING ERRCODE = '22023';
    END IF;
    SELECT * INTO _destination FROM public.inventory_locations
    WHERE id = _destination_id AND organization_id = _organization_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Destination location not found' USING ERRCODE = 'P0002'; END IF;
    IF _destination.id = _location.id THEN
      RAISE EXCEPTION 'Choose a different location for the stock' USING ERRCODE = '22023';
    END IF;
    IF _destination.kind = 'unassigned' AND NOT public.is_org_admin(_organization_id, auth.uid()) THEN
      RAISE EXCEPTION 'Choose a cabinet, shelf or other storage location for the stock' USING ERRCODE = '42501';
    END IF;
    IF NOT _destination.active THEN
      RAISE EXCEPTION '% is archived and cannot receive stock', _destination.name USING ERRCODE = '55000';
    END IF;
    IF _destination.kind = 'storage' AND EXISTS (
      WITH RECURSIVE up AS (
        SELECT id, parent_id, 0 AS level FROM public.inventory_locations WHERE id = _destination.id
        UNION ALL
        SELECT parent.id, parent.parent_id, up.level + 1 FROM public.inventory_locations parent
        JOIN up ON parent.id = up.parent_id WHERE up.level < 16)
      SELECT 1 FROM up WHERE up.id = _location.id) THEN
      RAISE EXCEPTION 'Choose a location outside %', _location.name USING ERRCODE = '22023';
    END IF;

    FOR _balance IN
      SELECT inventory_item_id, quantity FROM public.inventory_location_balances
      WHERE inventory_location_id = _location.id AND quantity > 0 ORDER BY inventory_item_id
    LOOP
      _result := public.inventory_transfer_internal(_organization_id, _balance.inventory_item_id, _location.id,
        _destination.id, _balance.quantity, _key || ':' || _balance.inventory_item_id::text, 'archive_resolution', _role);
      PERFORM public.inventory_location_event(_organization_id, _location.id, 'archive_resolution',
        _balance.inventory_item_id, jsonb_build_object('direction', 'out', 'quantity', trim_scale(_balance.quantity)::text,
          'otherLocationId', _destination.id, 'transferId', _result->>'transferId'), _role);
      PERFORM public.inventory_location_event(_organization_id, _destination.id, 'archive_resolution',
        _balance.inventory_item_id, jsonb_build_object('direction', 'in', 'quantity', trim_scale(_balance.quantity)::text,
          'otherLocationId', _location.id, 'transferId', _result->>'transferId'), _role);
      _moved := _moved || jsonb_build_object('itemId', _balance.inventory_item_id,
        'quantity', trim_scale(_balance.quantity)::text);
    END LOOP;
  END IF;

  UPDATE public.inventory_locations SET active = false WHERE id = _location.id;
  PERFORM public.inventory_location_event(_organization_id, _location.id, 'archived', NULL,
    jsonb_build_object('destinationId', _destination_id, 'movedItems', jsonb_array_length(_moved)), _role);
  RETURN jsonb_build_object('locationId', _location.id, 'archived', true, 'replayed', false, 'moved', _moved);
END;
$function$;

-- ===========================================================================================
-- 10. Product assignment.
-- ===========================================================================================

CREATE FUNCTION public.assign_inventory_location_items(
  _organization_id uuid, _inventory_location_id uuid, _inventory_item_ids uuid[])
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _ids uuid[];
  _location public.inventory_locations%ROWTYPE;
  _item uuid;
  _assigned uuid[] := '{}';
  _already uuid[] := '{}';
BEGIN
  SELECT coalesce(array_agg(DISTINCT id ORDER BY id), '{}') INTO _ids FROM unnest(_inventory_item_ids) id WHERE id IS NOT NULL;
  IF cardinality(_ids) = 0 OR cardinality(_ids) > 100 THEN
    RAISE EXCEPTION 'Choose between 1 and 100 products' USING ERRCODE = '22023';
  END IF;
  -- Items first (id order), then the location: the ledger lock order.
  PERFORM 1 FROM public.inventory_items
  WHERE id = ANY (_ids) AND organization_id = _organization_id ORDER BY id FOR SHARE;
  IF (SELECT count(*) FROM public.inventory_items
      WHERE id = ANY (_ids) AND organization_id = _organization_id AND active) <> cardinality(_ids) THEN
    RAISE EXCEPTION 'One or more of these products is not in your inventory' USING ERRCODE = 'P0002';
  END IF;
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id
  FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory location not found' USING ERRCODE = 'P0002'; END IF;
  IF _location.kind <> 'storage' THEN
    RAISE EXCEPTION 'Products are assigned to storage locations only' USING ERRCODE = '22023';
  END IF;
  IF NOT _location.active THEN
    RAISE EXCEPTION '% is archived. Bring it back first.', _location.name USING ERRCODE = '55000';
  END IF;
  FOREACH _item IN ARRAY _ids LOOP
    IF public.inventory_assign_location_item(_organization_id, _location.id, _item, 'manual', _role) THEN
      _assigned := _assigned || _item;
    ELSE
      _already := _already || _item;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('locationId', _location.id, 'assigned', to_jsonb(_assigned),
    'alreadyAssigned', to_jsonb(_already));
END;
$function$;

-- Remove a product from a location. Refused while stock is there (G1-D7: also while a count of
-- it is waiting for review). An enabled Min/Target rule blocks Staff; an admin may disable it
-- in the same step.
CREATE FUNCTION public.unassign_inventory_location_item(
  _organization_id uuid, _inventory_location_id uuid, _inventory_item_id uuid, _disable_rule boolean)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _item public.inventory_items%ROWTYPE;
  _location public.inventory_locations%ROWTYPE;
  _assignment public.inventory_location_items%ROWTYPE;
  _rule public.inventory_replenishment_rules%ROWTYPE;
  _quantity numeric;
  _previous_registry text := current_setting('medspend.location_registry', true);
BEGIN
  SELECT * INTO _item FROM public.inventory_items
  WHERE id = _inventory_item_id AND organization_id = _organization_id FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory item not found' USING ERRCODE = 'P0002'; END IF;
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory location not found' USING ERRCODE = 'P0002'; END IF;
  SELECT quantity INTO _quantity FROM public.inventory_location_balances
  WHERE inventory_item_id = _item.id AND inventory_location_id = _location.id FOR SHARE;
  -- The rule before the assignment: the order the rule functions take them in.
  SELECT * INTO _rule FROM public.inventory_replenishment_rules
  WHERE inventory_location_id = _location.id AND inventory_item_id = _item.id FOR UPDATE;
  SELECT * INTO _assignment FROM public.inventory_location_items
  WHERE inventory_location_id = _location.id AND inventory_item_id = _item.id FOR UPDATE;
  IF NOT FOUND OR NOT _assignment.active THEN
    RETURN jsonb_build_object('changed', false);
  END IF;
  IF coalesce(_quantity, 0) > 0 THEN
    RAISE EXCEPTION '% still has % % of %. Move or count it out first.', _location.name,
      trim_scale(_quantity), _item.unit, _item.name USING ERRCODE = '55000';
  END IF;
  IF EXISTS (SELECT 1 FROM public.inventory_count_line_evaluations pending
             WHERE pending.inventory_location_id = _location.id AND pending.inventory_item_id = _item.id
               AND pending.outcome = 'held'
               AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided
                               WHERE decided.evaluation_id = pending.id)) THEN
    RAISE EXCEPTION 'A count of % here is waiting for an admin to check. Review it first.', _item.name
      USING ERRCODE = '55000';
  END IF;
  IF coalesce(_rule.enabled, false) THEN
    IF NOT public.is_org_admin(_organization_id, auth.uid()) THEN
      RAISE EXCEPTION '% has a Keep at least / Fill up to setting here. Ask an admin to remove it.', _item.name
        USING ERRCODE = '42501';
    END IF;
    IF NOT coalesce(_disable_rule, false) THEN
      RAISE EXCEPTION '% has an enabled replenishment rule here. Turn it off to remove the product.', _item.name
        USING ERRCODE = '55000';
    END IF;
    UPDATE public.inventory_replenishment_rules SET enabled = false, updated_by = auth.uid() WHERE id = _rule.id;
    PERFORM public.inventory_location_event(_organization_id, _location.id, 'rule_disabled', _item.id,
      jsonb_build_object('ruleId', _rule.id, 'reason', 'product_removed'), _role);
  END IF;
  PERFORM set_config('medspend.location_registry', 'on', true);
  UPDATE public.inventory_location_items SET active = false WHERE id = _assignment.id;
  PERFORM set_config('medspend.location_registry', coalesce(_previous_registry, 'off'), true);
  PERFORM public.inventory_location_event(_organization_id, _location.id, 'product_unassigned', _item.id,
    '{}'::jsonb, _role);
  RETURN jsonb_build_object('changed', true);
END;
$function$;

-- ===========================================================================================
-- 11. QR labels: any member issues (at most 10 working labels per location); admins revoke
--     and replace. Status values of the resolver are unchanged; new facts are extra keys.
-- ===========================================================================================

CREATE OR REPLACE FUNCTION public.issue_inventory_location_label(_organization_id uuid, _inventory_location_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _location public.inventory_locations%ROWTYPE;
  _token text;
  _label public.inventory_location_labels%ROWTYPE;
BEGIN
  -- FOR UPDATE: concurrent issues for one location are serialized, so the cap holds exactly.
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory location not found' USING ERRCODE = 'P0002'; END IF;
  IF _location.kind <> 'storage' THEN
    RAISE EXCEPTION 'Unassigned is not a physical location and has no QR label' USING ERRCODE = '22023';
  END IF;
  IF NOT _location.active THEN
    RAISE EXCEPTION 'Restore % before issuing a QR label for it', _location.name USING ERRCODE = '55000';
  END IF;
  IF (SELECT count(*) FROM public.inventory_location_labels
      WHERE inventory_location_id = _location.id AND revoked_at IS NULL) >= 10 THEN
    RAISE EXCEPTION '% has 10 working labels. Ask an admin to replace them.', _location.name USING ERRCODE = '55000';
  END IF;

  -- 32 random bytes, base64url without padding: 43 characters, nothing else encoded.
  _token := translate(rtrim(encode(extensions.gen_random_bytes(32), 'base64'), '='), E'+/\n', '-_');
  INSERT INTO public.inventory_location_labels (organization_id, inventory_location_id, token_hash, created_by)
  VALUES (_organization_id, _location.id, encode(extensions.digest(_token, 'sha256'), 'hex'), auth.uid())
  RETURNING * INTO _label;
  PERFORM public.inventory_location_event(_organization_id, _location.id, 'label_issued', NULL,
    jsonb_build_object('labelId', _label.id), _role);

  RETURN jsonb_build_object('labelId', _label.id, 'token', _token, 'issuedAt', _label.created_at,
    'locationId', _location.id, 'locationName', _location.name,
    'locationPath', public.inventory_location_path(_organization_id, _location.id));
END;
$function$;

CREATE OR REPLACE FUNCTION public.revoke_inventory_location_labels(_organization_id uuid, _inventory_location_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_admin(_organization_id);
  _revoked integer;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.inventory_locations
                 WHERE id = _inventory_location_id AND organization_id = _organization_id) THEN
    RAISE EXCEPTION 'Inventory location not found' USING ERRCODE = 'P0002';
  END IF;
  UPDATE public.inventory_location_labels
  SET revoked_at = now(), revoked_by = auth.uid()
  WHERE organization_id = _organization_id AND inventory_location_id = _inventory_location_id
    AND revoked_at IS NULL;
  GET DIAGNOSTICS _revoked = ROW_COUNT;
  IF _revoked > 0 THEN
    PERFORM public.inventory_location_event(_organization_id, _inventory_location_id, 'labels_revoked', NULL,
      jsonb_build_object('count', _revoked), _role);
  END IF;
  RETURN _revoked;
END;
$function$;

CREATE OR REPLACE FUNCTION public.replace_inventory_location_labels(_organization_id uuid, _inventory_location_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_admin(_organization_id);
  _location public.inventory_locations%ROWTYPE;
  _revoked integer;
  _issued jsonb;
BEGIN
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory location not found' USING ERRCODE = 'P0002'; END IF;
  IF _location.kind <> 'storage' THEN
    RAISE EXCEPTION 'Unassigned is not a physical location and has no QR label' USING ERRCODE = '22023';
  END IF;
  IF NOT _location.active THEN
    RAISE EXCEPTION 'Restore % before issuing a QR label for it', _location.name USING ERRCODE = '55000';
  END IF;

  UPDATE public.inventory_location_labels
  SET revoked_at = now(), revoked_by = auth.uid()
  WHERE organization_id = _organization_id AND inventory_location_id = _location.id
    AND revoked_at IS NULL;
  GET DIAGNOSTICS _revoked = ROW_COUNT;

  _issued := public.issue_inventory_location_label(_organization_id, _location.id);
  PERFORM public.inventory_location_event(_organization_id, _location.id, 'labels_replaced', NULL,
    jsonb_build_object('revokedCount', _revoked, 'labelId', _issued->>'labelId'), _role);
  RETURN _issued || jsonb_build_object('revokedCount', _revoked);
END;
$function$;

CREATE OR REPLACE FUNCTION public.resolve_inventory_count_label(_token text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _label public.inventory_location_labels%ROWTYPE;
  _location public.inventory_locations%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Sign in to open this inventory location' USING ERRCODE = '42501';
  END IF;
  IF _token IS NULL OR _token !~ '^[A-Za-z0-9_-]{43}$' THEN
    RETURN jsonb_build_object('status', 'unavailable');
  END IF;
  SELECT * INTO _label FROM public.inventory_location_labels
  WHERE token_hash = encode(extensions.digest(_token, 'sha256'), 'hex');
  IF NOT FOUND OR NOT public.is_org_member(_label.organization_id, auth.uid()) THEN
    RETURN jsonb_build_object('status', 'unavailable');
  END IF;
  IF _label.revoked_at IS NOT NULL THEN
    RETURN jsonb_build_object('status', 'replaced');
  END IF;
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _label.inventory_location_id AND organization_id = _label.organization_id;
  IF NOT FOUND OR _location.kind <> 'storage' THEN
    RETURN jsonb_build_object('status', 'location_unavailable');
  END IF;
  IF NOT _location.active THEN
    -- Members only reach here: say which location, so it can be brought back.
    RETURN jsonb_build_object('status', 'location_unavailable', 'archived', true,
      'organizationId', _location.organization_id, 'locationId', _location.id, 'locationName', _location.name,
      'parentActive', coalesce((SELECT parent.active FROM public.inventory_locations parent
                                WHERE parent.id = _location.parent_id), true));
  END IF;
  RETURN jsonb_build_object('status', 'available', 'organizationId', _location.organization_id,
    'locationId', _location.id, 'locationName', _location.name,
    'locationPath', public.inventory_location_path(_location.organization_id, _location.id));
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_inventory_location_count_status(_organization_id uuid)
RETURNS TABLE(inventory_location_id uuid, active_label_count integer, last_label_issued_at timestamp with time zone, last_counted_at timestamp with time zone)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM public.inventory_assert_admin(_organization_id);
  RETURN QUERY
  SELECT location.id,
    (SELECT count(*)::integer FROM public.inventory_location_labels label
     WHERE label.inventory_location_id = location.id AND label.revoked_at IS NULL),
    (SELECT max(label.created_at) FROM public.inventory_location_labels label
     WHERE label.inventory_location_id = location.id AND label.revoked_at IS NULL),
    (SELECT max(session.submitted_at) FROM public.inventory_count_sessions session
     WHERE session.inventory_location_id = location.id)
  FROM public.inventory_locations location
  WHERE location.organization_id = _organization_id AND location.kind = 'storage'
  ORDER BY location.id;
END;
$function$;

-- ===========================================================================================
-- 12. Min/Target rules: any member sets them; a rule assigns its product to the location.
-- ===========================================================================================

CREATE OR REPLACE FUNCTION public.set_inventory_replenishment_rule(
  _organization_id uuid, _inventory_item_id uuid, _inventory_location_id uuid, _minimum_quantity numeric,
  _target_quantity numeric, _expected_updated_at timestamp with time zone DEFAULT NULL::timestamp with time zone)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _item public.inventory_items%ROWTYPE;
  _location public.inventory_locations%ROWTYPE;
  _rule public.inventory_replenishment_rules%ROWTYPE;
  _created boolean;
BEGIN
  IF _inventory_item_id IS NULL OR _inventory_location_id IS NULL THEN
    RAISE EXCEPTION 'Choose an inventory item and a location' USING ERRCODE = '22023';
  END IF;
  IF _minimum_quantity IS NULL OR _target_quantity IS NULL THEN
    RAISE EXCEPTION 'Enter a Minimum and a Target' USING ERRCODE = '22023';
  END IF;
  IF _minimum_quantity < 0 THEN
    RAISE EXCEPTION 'Minimum must be zero or more' USING ERRCODE = '22023';
  END IF;
  IF _target_quantity <= 0 THEN
    RAISE EXCEPTION 'Target must be greater than zero' USING ERRCODE = '22023';
  END IF;
  IF _minimum_quantity > 1000000000 OR _target_quantity > 1000000000
     OR scale(trim_scale(_minimum_quantity)) > 6 OR scale(trim_scale(_target_quantity)) > 6 THEN
    RAISE EXCEPTION 'Quantities must be at most 1,000,000,000 with up to six decimal places' USING ERRCODE = '22023';
  END IF;
  IF _target_quantity < _minimum_quantity THEN
    RAISE EXCEPTION 'Target must be at least the Minimum' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO _item FROM public.inventory_items
  WHERE id = _inventory_item_id AND organization_id = _organization_id FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory item not found' USING ERRCODE = 'P0002'; END IF;
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory location not found' USING ERRCODE = 'P0002'; END IF;
  IF _location.kind <> 'storage' THEN
    RAISE EXCEPTION 'Unassigned cannot have a replenishment rule' USING ERRCODE = '22023';
  END IF;
  IF NOT _item.active THEN
    RAISE EXCEPTION '% is archived; it cannot have a replenishment rule', _item.name USING ERRCODE = '55000';
  END IF;
  IF NOT _location.active THEN
    RAISE EXCEPTION '% is archived; it cannot have a replenishment rule', _location.name USING ERRCODE = '55000';
  END IF;

  IF _expected_updated_at IS NULL THEN
    INSERT INTO public.inventory_replenishment_rules
      (organization_id, inventory_item_id, inventory_location_id, minimum_quantity, target_quantity,
       enabled, created_by, updated_by)
    VALUES (_organization_id, _item.id, _location.id, _minimum_quantity, _target_quantity, true, auth.uid(), auth.uid())
    ON CONFLICT (inventory_item_id, inventory_location_id) DO NOTHING
    RETURNING * INTO _rule;
    IF NOT FOUND THEN
      RAISE EXCEPTION '% already has a replenishment rule at %. Reload to edit it.', _item.name, _location.name
        USING ERRCODE = '23505';
    END IF;
    _created := true;
  ELSE
    SELECT * INTO _rule FROM public.inventory_replenishment_rules
    WHERE organization_id = _organization_id AND inventory_item_id = _item.id AND inventory_location_id = _location.id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Replenishment rule not found' USING ERRCODE = 'P0002'; END IF;
    IF _rule.updated_at IS DISTINCT FROM _expected_updated_at THEN
      RAISE EXCEPTION 'This replenishment rule changed since you opened it. Reload and try again.' USING ERRCODE = '55000';
    END IF;
    UPDATE public.inventory_replenishment_rules
    SET minimum_quantity = _minimum_quantity, target_quantity = _target_quantity, updated_by = auth.uid()
    WHERE id = _rule.id
    RETURNING * INTO _rule;
    _created := false;
  END IF;

  -- A rule implies an assignment (ADR §4).
  PERFORM public.inventory_assign_location_item(_organization_id, _location.id, _item.id, 'rule', _role);
  PERFORM public.inventory_location_event(_organization_id, _location.id, 'rule_set', _item.id,
    jsonb_build_object('ruleId', _rule.id, 'minimum', trim_scale(_rule.minimum_quantity)::text,
      'target', trim_scale(_rule.target_quantity)::text, 'created', _created), _role);
  RETURN public.inventory_replenishment_rule_json(_rule) || jsonb_build_object('created', _created);
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_inventory_replenishment_rule_enabled(
  _organization_id uuid, _rule_id uuid, _enabled boolean, _expected_updated_at timestamp with time zone)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _rule public.inventory_replenishment_rules%ROWTYPE;
  _item public.inventory_items%ROWTYPE;
  _location public.inventory_locations%ROWTYPE;
BEGIN
  IF _rule_id IS NULL OR _enabled IS NULL OR _expected_updated_at IS NULL THEN
    RAISE EXCEPTION 'A rule, its new state and the version you saw are required' USING ERRCODE = '22023';
  END IF;

  -- The item first, as everywhere else. 7D locked the rule first, which could deadlock with a save.
  PERFORM 1 FROM public.inventory_items
  WHERE organization_id = _organization_id AND id = (
    SELECT inventory_item_id FROM public.inventory_replenishment_rules
    WHERE id = _rule_id AND organization_id = _organization_id) FOR SHARE;
  SELECT * INTO _rule FROM public.inventory_replenishment_rules
  WHERE id = _rule_id AND organization_id = _organization_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Replenishment rule not found' USING ERRCODE = 'P0002'; END IF;
  IF _rule.updated_at IS DISTINCT FROM _expected_updated_at THEN
    RAISE EXCEPTION 'This replenishment rule changed since you opened it. Reload and try again.' USING ERRCODE = '55000';
  END IF;
  IF _rule.enabled = _enabled THEN
    RETURN public.inventory_replenishment_rule_json(_rule) || jsonb_build_object('changed', false);
  END IF;

  IF _enabled THEN
    SELECT * INTO _item FROM public.inventory_items
    WHERE id = _rule.inventory_item_id AND organization_id = _organization_id FOR SHARE;
    SELECT * INTO _location FROM public.inventory_locations
    WHERE id = _rule.inventory_location_id AND organization_id = _organization_id FOR SHARE;
    IF NOT _item.active THEN
      RAISE EXCEPTION '% is archived; its replenishment rule cannot be turned on', _item.name USING ERRCODE = '55000';
    END IF;
    IF NOT _location.active OR _location.kind <> 'storage' THEN
      RAISE EXCEPTION '% is archived; its replenishment rule cannot be turned on', _location.name USING ERRCODE = '55000';
    END IF;
  END IF;

  UPDATE public.inventory_replenishment_rules
  SET enabled = _enabled, updated_by = auth.uid()
  WHERE id = _rule.id
  RETURNING * INTO _rule;
  IF _enabled THEN
    PERFORM public.inventory_assign_location_item(_organization_id, _rule.inventory_location_id,
      _rule.inventory_item_id, 'rule', _role);
  END IF;
  PERFORM public.inventory_location_event(_organization_id, _rule.inventory_location_id,
    CASE WHEN _enabled THEN 'rule_enabled' ELSE 'rule_disabled' END, _rule.inventory_item_id,
    jsonb_build_object('ruleId', _rule.id), _role);
  RETURN public.inventory_replenishment_rule_json(_rule) || jsonb_build_object('changed', true);
END;
$function$;

-- ===========================================================================================
-- 13. What a count expects at a location: assigned active items, plus anything with stock.
--     Same signature and columns; every caller (count page, submit, preview, 7B reads) follows.
-- ===========================================================================================

CREATE OR REPLACE FUNCTION public.inventory_countable_balances(_organization_id uuid, _inventory_location_id uuid)
RETURNS TABLE(inventory_item_id uuid, quantity numeric, version bigint, item_name text, item_sku text, item_manufacturer text, item_unit text, item_active boolean)
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT balance.inventory_item_id, balance.quantity, balance.version,
         item.name, item.sku, item.manufacturer, item.unit, item.active
  FROM public.inventory_location_balances balance
  JOIN public.inventory_items item
    ON item.id = balance.inventory_item_id AND item.organization_id = balance.organization_id
  LEFT JOIN public.inventory_location_items assigned
    ON assigned.inventory_location_id = balance.inventory_location_id
   AND assigned.inventory_item_id = balance.inventory_item_id AND assigned.active
  WHERE balance.organization_id = _organization_id
    AND balance.inventory_location_id = _inventory_location_id
    AND ((assigned.id IS NOT NULL AND item.active) OR balance.quantity > 0);
$function$;

-- get_inventory_overview inlines the countability rule; swap that one predicate.
DO $overview$
DECLARE
  _definition text := pg_get_functiondef('public.get_inventory_overview(uuid, integer)'::regprocedure);
  _old text := 'AND (balances.item_active OR balances.quantity > 0)';
  _new text := 'AND ((balances.item_active AND EXISTS (SELECT 1 FROM public.inventory_location_items assigned
        WHERE assigned.inventory_location_id = balances.inventory_location_id
          AND assigned.inventory_item_id = balances.inventory_item_id AND assigned.active))
        OR balances.quantity > 0)';
BEGIN
  IF (length(_definition) - length(replace(_definition, _old, ''))) / length(_old) <> 1 THEN
    RAISE EXCEPTION 'Phase 7G.1: get_inventory_overview countable predicate not found exactly once';
  END IF;
  EXECUTE replace(_definition, _old, _new);
END
$overview$;

-- ===========================================================================================
-- 14. Count review: rule U and count-review-v2 (G1-D9, G1-D10).
-- ===========================================================================================

-- C1. The one implementation of the count rules, with rule U: a gain is held while the same
-- item has stock in Unassigned; and rule M: a gain is held while there is evidence that the same
-- stock is recorded elsewhere. Every other line of count-review-v1 is unchanged.
CREATE OR REPLACE FUNCTION public.inventory_count_review_evaluate(
  _organization_id uuid, _inventory_item_id uuid, _inventory_location_id uuid, _system_quantity numeric,
  _counted_quantity numeric, _submitted_at timestamp with time zone)
RETURNS TABLE(held boolean, rule_codes text[], prior_loss numeric, prior_gain numeric, window_start timestamp with time zone, loss_reset_at timestamp with time zone, gain_reset_at timestamp with time zone, prior_line_ids uuid[])
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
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
  -- count-review-v2, rule U (G1-D9): the gain may be stock still recorded in Unassigned.
  IF _gain > 0 AND public.inventory_unassigned_quantity(_organization_id, _inventory_item_id) > 0 THEN
    _codes := _codes || 'U'::text;
  END IF;
  -- Rule M (R-2): the gain may be stock recorded at another place. Only with evidence there: an
  -- unsettled loss, or stock that arrived in the last 30 days and was not counted since. Stock
  -- elsewhere is no reason by itself. Doubt about this place itself, as it was before this count,
  -- holds the gain too: a higher count does not settle it without an administrator.
  IF _gain > 0 AND (
      EXISTS (SELECT 1 FROM public.inventory_open_loss_places(
        _organization_id, _inventory_item_id, _inventory_location_id, 'infinity'))
      OR EXISTS (SELECT 1 FROM public.inventory_open_loss_places(
        _organization_id, _inventory_item_id, NULL, _submitted_at) own WHERE own.place_id = _inventory_location_id)
      OR EXISTS (SELECT 1 FROM public.inventory_uncounted_receivers(
        _organization_id, _inventory_item_id, _inventory_location_id, window_start, 'infinity'))) THEN
    _codes := _codes || 'M'::text;
  END IF;

  held := cardinality(_codes) > 0;
  rule_codes := _codes;
  RETURN NEXT;
END;
$function$;

-- G1-D10. Submit and preview stamp count-review-v2. Each is re-created from its own deployed
-- definition with exactly one literal substituted, so nothing else in either body can change.
DO $version$
DECLARE
  _function regprocedure;
  _definition text;
BEGIN
  FOREACH _function IN ARRAY ARRAY[
    'public.inventory_count_submit(uuid, uuid, jsonb, text, jsonb, boolean)'::regprocedure,
    'public.preview_inventory_count(uuid, uuid, jsonb)'::regprocedure]
  LOOP
    _definition := pg_get_functiondef(_function);
    IF (length(_definition) - length(replace(_definition, '''count-review-v1''', ''))) / length('''count-review-v1''') <> 1
       OR position('count-review-v2' IN _definition) > 0 THEN
      RAISE EXCEPTION 'Phase 7G.1: % does not contain the count-review-v1 literal exactly once', _function;
    END IF;
    EXECUTE replace(_definition, '''count-review-v1''', '''count-review-v2''');
  END LOOP;
END
$version$;

-- C10. A gain must also still be current when it is saved. The count page (7G.4) now gives each
-- item a marker, unassignedLeftAt: when stock last left Unassigned. The count sends it back as
-- observedUnassignedLeftAt, and a gain whose marker is out of date is refused: that stock may be
-- what the counter saw on the shelf. Losses and unchanged lines are not affected.
CREATE FUNCTION public.inventory_unassigned_left_at(_organization_id uuid, _inventory_item_id uuid)
RETURNS text
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT to_char(max(balance.last_decreased_at) AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
  FROM public.inventory_location_balances balance
  JOIN public.inventory_locations location ON location.id = balance.inventory_location_id
  WHERE balance.organization_id = _organization_id AND balance.inventory_item_id = _inventory_item_id
    AND location.kind = 'unassigned';
$function$;

-- Do any of these count lines raise stock that may have come from Unassigned since the page was
-- opened? The caller has validated the lines and, when saving, holds the item locks.
-- An application older than this phase sends no marker. Its count was opened after the shelf's
-- own last change (the version matched), so stock that left Unassigned before that, or in the
-- same transaction (a put-away to this shelf), is fine. Anything later is refused for a day.
CREATE FUNCTION public.inventory_count_gains_moved(
  _organization_id uuid, _inventory_location_id uuid, _lines jsonb, _refuse boolean)
RETURNS boolean
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _moved record;
BEGIN
  SELECT item.name, line.value ? 'observedUnassignedLeftAt' AS marked INTO _moved
  FROM jsonb_array_elements(_lines) AS line
  JOIN public.inventory_location_balances shelf
    ON shelf.inventory_item_id = (line.value->>'inventoryItemId')::uuid AND shelf.inventory_location_id = _inventory_location_id
  JOIN public.inventory_items item ON item.id = shelf.inventory_item_id
  JOIN public.inventory_location_balances unassigned ON unassigned.inventory_item_id = shelf.inventory_item_id
  JOIN public.inventory_locations place ON place.id = unassigned.inventory_location_id AND place.kind = 'unassigned'
  WHERE shelf.organization_id = _organization_id AND unassigned.organization_id = _organization_id
    AND (line.value->>'countedQuantity')::numeric > shelf.quantity
    AND CASE WHEN line.value ? 'observedUnassignedLeftAt'
      THEN line.value->>'observedUnassignedLeftAt'
        IS DISTINCT FROM public.inventory_unassigned_left_at(_organization_id, shelf.inventory_item_id)
      ELSE unassigned.last_decreased_at > shelf.updated_at AND unassigned.updated_at <> shelf.updated_at
        AND unassigned.last_decreased_at > clock_timestamp() - interval '24 hours' END
  ORDER BY line.value ? 'observedUnassignedLeftAt' DESC, lower(item.name), item.id
  LIMIT 1;
  IF NOT FOUND THEN RETURN false; END IF;
  IF _refuse AND _moved.marked THEN
    RAISE EXCEPTION 'Inventory changed while you were counting. Some % left Unassigned after you opened this location, and may be what you counted here. Reload this location and count it again. Nothing was saved.',
      _moved.name USING ERRCODE = '55000';
  ELSIF _refuse THEN
    RAISE EXCEPTION 'Some % left Unassigned recently, and this version of SportSpend cannot tell whether that was before you counted. Refresh the page to update SportSpend, then count again. Nothing was saved.',
      _moved.name USING ERRCODE = '55000';
  END IF;
  RETURN true;
END;
$function$;

-- The 7G.4 page, save, preview and decision, each re-created from its own deployed definition with
-- exactly these insertions. Saving checks right after the version check, under the item locks.
DO $observed$
DECLARE
  _change record;
  _definition text;
BEGIN
  FOR _change IN SELECT * FROM (VALUES
    ('public.get_inventory_count_location(uuid, uuid)'::regprocedure,
     '          ''version'', countable.version,',
     '          ''version'', countable.version,
          ''unassignedLeftAt'', public.inventory_unassigned_left_at(_organization_id, countable.inventory_item_id),
          ''needsEntry'', public.inventory_count_entry_needed(
            _organization_id, countable.inventory_item_id, _location.id, ''infinity''),'),
    ('public.inventory_count_submit(uuid, uuid, jsonb, text, jsonb, boolean)'::regprocedure,
     '  SELECT count(*) INTO _changed',
     '  PERFORM public.inventory_count_gains_moved(_organization_id, _location.id, _lines, true);

  SELECT count(*) INTO _changed'),
    ('public.inventory_count_submit(uuid, uuid, jsonb, text, jsonb, boolean)'::regprocedure,
     'location_label_snapshot, applied_adjustment_id)',
     'location_label_snapshot, applied_adjustment_id, quantity_confirmed)'),
    ('public.inventory_count_submit(uuid, uuid, jsonb, text, jsonb, boolean)'::regprocedure,
     '_location.name, _adjustment_id);',
     '_location.name, _adjustment_id,
       public.inventory_count_confirmation(_organization_id, _item_ids[_i], _location.id,
         _quantities[_i] - _previous, _lines, _submitted_at));'),
    -- An item''s losses before its gains, so that a gain is judged after the losses decided with it.
    ('public.decide_inventory_count_lines(uuid, uuid[], text, text, boolean, text, jsonb)'::regprocedure,
     'ORDER BY evaluation.inventory_item_id, evaluation.count_line_id
',
     'ORDER BY evaluation.inventory_item_id, sign(evaluation.delta), evaluation.count_line_id
'),
    ('public.preview_inventory_count(uuid, uuid, jsonb)'::regprocedure,
     '  RETURN jsonb_build_object(''ruleVersion''',
     '  _stale := _stale OR public.inventory_count_gains_moved(_organization_id, _location.id, _lines, false);

  RETURN jsonb_build_object(''ruleVersion''')
  ) AS change(target, anchor, replacement)
  LOOP
    _definition := pg_get_functiondef(_change.target);
    IF length(_definition) - length(replace(_definition, _change.anchor, '')) <> length(_change.anchor) THEN
      RAISE EXCEPTION 'Phase 7G.1: % does not contain the expected text exactly once', _change.target;
    END IF;
    EXECUTE replace(_definition, _change.anchor, _change.replacement);
  END LOOP;
END
$observed$;

-- What happened to one item, for the two checks below: its counts, the changes of its balances and
-- its moves, each once. Every one of them is made while the item is locked, so the times are in
-- order. (A correction is stamped when its transaction began: at most moments early. One that waited
-- for another request on the same item can sort before it; see the specification, section 19.7.)
--   step 1, a count: quantity is the difference found; standing is 'applied', 'waiting' (for an
--     administrator) or 'refused' (rejected, or replaced by a later count).
--   step 2, a balance changed by quantity. from_count: an applied count.
--   step 3, quantity moved from place_id to to_place_id.
CREATE FUNCTION public.inventory_item_history(
  _organization_id uuid, _inventory_item_id uuid, _since timestamptz, _before timestamptz)
RETURNS TABLE(at timestamptz, step integer, place_id uuid, to_place_id uuid, quantity numeric,
  count_line_id uuid, counted_quantity numeric, quantity_confirmed boolean, standing text, from_count boolean)
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT happened.* FROM (
    SELECT coalesce(evaluation.submitted_at, line.created_at) AS at, 1, line.inventory_location_id, NULL::uuid, line.delta,
      line.id, line.counted_quantity, evaluation.quantity_confirmed,
      CASE WHEN evaluation.outcome IS DISTINCT FROM 'held' OR decided.decision = 'approved' THEN 'applied'
           WHEN decided.decision IS NULL THEN 'waiting' ELSE 'refused' END, NULL::boolean
    FROM public.inventory_count_lines line
    LEFT JOIN public.inventory_count_line_evaluations evaluation ON evaluation.count_line_id = line.id
    LEFT JOIN public.inventory_count_line_decisions decided ON decided.evaluation_id = evaluation.id
    WHERE line.organization_id = _organization_id AND line.inventory_item_id = _inventory_item_id
    UNION ALL
    SELECT coalesce(decided.decided_at, evaluation.submitted_at, change.created_at), 2, change.inventory_location_id, NULL,
      change.adjustment_amount, NULL, NULL, NULL, NULL, change.inventory_count_line_id IS NOT NULL
    FROM public.inventory_adjustments change
    LEFT JOIN public.inventory_count_line_evaluations evaluation ON evaluation.count_line_id = change.inventory_count_line_id
    LEFT JOIN public.inventory_count_line_decisions decided ON decided.evaluation_id = evaluation.id
    WHERE change.organization_id = _organization_id AND change.inventory_item_id = _inventory_item_id
      AND change.inventory_location_id IS NOT NULL
    UNION ALL
    -- A removed invoice receipt: it arrived, and later it was taken out again.
    SELECT receipt.at, 2, removed.inventory_location_id, NULL, receipt.quantity, NULL, NULL, NULL, NULL, false
    FROM public.inventory_location_events removed
    CROSS JOIN LATERAL (VALUES
      ((removed.details->>'receivedAt')::timestamptz, (removed.details->>'quantity')::numeric),
      (removed.occurred_at, -(removed.details->>'quantity')::numeric)) AS receipt(at, quantity)
    WHERE removed.organization_id = _organization_id AND removed.inventory_item_id = _inventory_item_id
      AND removed.event_type = 'receipt_removed'
    UNION ALL
    SELECT moved.created_at, 3, moved.from_inventory_location_id, moved.to_inventory_location_id, moved.quantity,
      NULL, NULL, NULL, NULL, NULL
    FROM public.inventory_transfers moved
    WHERE moved.organization_id = _organization_id AND moved.inventory_item_id = _inventory_item_id
  ) happened
  WHERE happened.at >= _since AND happened.at < _before;
$function$;

-- R-1. Places whose records of this item are in doubt because a count there found less and that
-- loss is not settled. A loss is settled by its approval, or by a later count there that was
-- applied and whose number the counter stated. Rejecting it, replacing it, saving the expected
-- number again, or a later count that was itself refused settles nothing. It also ends for good
-- once the place had no more on record than was counted: by a correction, or because the stock was
-- moved out. Stock moved out of a place in doubt takes the doubt along, until it is counted where
-- it went or nothing is left there. That includes Unassigned, which cannot be counted: moving the
-- stock there does not hide it. No row: nothing in doubt.
--   state 'waiting': an administrator can still decide count_line_id;
--   state 'recount': only another count can settle it; state 'moved': stock came from such a place;
--   state 'review': a later count there found more and is waiting to be decided.
-- One pass over the item's history since the first such loss, in the order it happened.
CREATE FUNCTION public.inventory_open_loss_places(
  _organization_id uuid, _inventory_item_id uuid, _except_location_id uuid, _before timestamptz)
RETURNS TABLE(place_id uuid, count_line_id uuid, missing numeric, state text)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  _since timestamptz;
  _event record;
  _here text;
  _there text;
  _on_record jsonb;
  _doubt jsonb := '{}';
BEGIN
  SELECT min(evaluation.submitted_at) INTO _since
  FROM public.inventory_count_line_evaluations evaluation
  LEFT JOIN public.inventory_count_line_decisions decided ON decided.evaluation_id = evaluation.id
  WHERE evaluation.organization_id = _organization_id AND evaluation.inventory_item_id = _inventory_item_id
    AND evaluation.outcome = 'held' AND evaluation.delta < 0 AND decided.decision IS DISTINCT FROM 'approved';
  IF _since IS NULL OR _since >= _before THEN RETURN; END IF;

  -- On record at each place just before that: today's balance less every change since.
  SELECT coalesce(jsonb_object_agg(balance.inventory_location_id, balance.quantity - coalesce(later.quantity, 0)), '{}')
  INTO _on_record
  FROM public.inventory_location_balances balance
  LEFT JOIN (
    SELECT change.location_id, sum(change.quantity) AS quantity
    FROM public.inventory_item_history(_organization_id, _inventory_item_id, _since, 'infinity') event
    CROSS JOIN LATERAL (VALUES
      (event.place_id, CASE event.step WHEN 2 THEN event.quantity WHEN 3 THEN -event.quantity END),
      (event.to_place_id, event.quantity)) AS change(location_id, quantity)
    WHERE event.step > 1 GROUP BY change.location_id) later ON later.location_id = balance.inventory_location_id
  WHERE balance.organization_id = _organization_id AND balance.inventory_item_id = _inventory_item_id;

  FOR _event IN SELECT event.* FROM public.inventory_item_history(_organization_id, _inventory_item_id, _since, _before) event
                ORDER BY event.at, event.step, event.count_line_id LOOP
    _here := _event.place_id::text;
    IF _event.step = 1 AND _event.quantity < 0 AND _event.standing <> 'applied' THEN
      _doubt := _doubt || jsonb_build_object(_here, jsonb_build_object('counted', _event.counted_quantity,
        'line', _event.count_line_id, 'missing', -_event.quantity,
        'state', CASE _event.standing WHEN 'waiting' THEN 'waiting' ELSE 'recount' END));
    ELSIF _event.step = 1 AND _event.standing = 'applied' THEN
      IF _event.quantity <> 0 OR _event.quantity_confirmed IS TRUE THEN _doubt := _doubt - _here; END IF;
    ELSIF _event.step = 1 AND _event.standing = 'waiting' AND _doubt ? _here THEN
      _doubt := jsonb_set(_doubt, ARRAY[_here, 'state'], '"review"');
    ELSIF _event.step = 2 THEN
      _on_record := _on_record || jsonb_build_object(_here, coalesce((_on_record->>_here)::numeric, 0) + _event.quantity);
    ELSIF _event.step = 3 THEN
      _there := _event.to_place_id::text;
      IF _doubt ? _here AND NOT _doubt ? _there THEN
        _doubt := _doubt || jsonb_build_object(_there, jsonb_build_object('counted', 0, 'state', 'moved'));
      END IF;
      _on_record := _on_record || jsonb_build_object(
        _here, coalesce((_on_record->>_here)::numeric, 0) - _event.quantity,
        _there, coalesce((_on_record->>_there)::numeric, 0) + _event.quantity);
    END IF;
    IF _doubt ? _here AND coalesce((_on_record->>_here)::numeric, 0) <= (_doubt->_here->>'counted')::numeric THEN
      _doubt := _doubt - _here;
    END IF;
  END LOOP;

  RETURN QUERY
  SELECT place.id, (doubt.value->>'line')::uuid, (doubt.value->>'missing')::numeric, doubt.value->>'state'
  FROM jsonb_each(_doubt) doubt
  JOIN public.inventory_locations place
    ON place.id = doubt.key::uuid AND place.id IS DISTINCT FROM _except_location_id;
END;
$function$;

-- Storage places that may now hold on paper what a count at _counted_location_id found there:
-- they received the item since then from Unassigned, from the counted location, by a correction,
-- or from another such place, still hold some and have not been counted since. Counts from
-- _before on are ignored. Stock moved on from a place after that place was counted was really
-- there: not followed, unless that count found less and the loss was never approved. A count that
-- was asked to confirm the number and did not (quantity_confirmed false), and a gain that was
-- refused, count for nothing here. One pass over the item's history, in the order it happened.
CREATE FUNCTION public.inventory_uncounted_receivers(
  _organization_id uuid, _inventory_item_id uuid, _counted_location_id uuid, _since timestamptz, _before timestamptz)
RETURNS TABLE(place_id uuid)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  _unassigned uuid;
  _event record;
  _here text;
  _arrived jsonb := '{}';
BEGIN
  SELECT location.id INTO _unassigned FROM public.inventory_locations location
  WHERE location.organization_id = _organization_id AND location.kind = 'unassigned';
  -- A correction is stamped when its transaction began, which can be just before the count it
  -- waited for: hence the margin (longer than any request may run).
  FOR _event IN SELECT event.* FROM public.inventory_item_history(
                  _organization_id, _inventory_item_id, _since - interval '10 seconds', _before) event
                ORDER BY event.at, event.step, event.count_line_id LOOP
    _here := _event.place_id::text;
    IF _event.step = 1 THEN
      IF _event.quantity_confirmed IS FALSE THEN
        CONTINUE;
      ELSIF _event.quantity < 0 AND _event.standing <> 'applied' THEN
        -- Counted, so R-1 speaks for this place; but what leaves it may still not have been there.
        IF _arrived ? _here THEN _arrived := _arrived || jsonb_build_object(_here, 'counted short'); END IF;
      ELSIF _event.standing <> 'refused' THEN
        _arrived := _arrived - _here;
      END IF;
    ELSIF _event.step = 2 THEN
      -- An approved count is not stock arriving.
      IF _event.quantity > 0 AND NOT _event.from_count THEN _arrived := _arrived || jsonb_build_object(_here, 'uncounted'); END IF;
    ELSIF _arrived ? _here OR (_event.at >= _since AND _event.place_id IN (_unassigned, _counted_location_id)) THEN
      _arrived := _arrived || jsonb_build_object(_event.to_place_id::text, 'uncounted');
    END IF;
  END LOOP;

  RETURN QUERY
  SELECT place.id
  FROM jsonb_each_text(_arrived) arrival
  JOIN public.inventory_locations place
    ON place.id = arrival.key::uuid AND place.kind = 'storage' AND place.id <> _counted_location_id
  JOIN public.inventory_location_balances balance
    ON balance.inventory_location_id = place.id AND balance.inventory_item_id = _inventory_item_id AND balance.quantity > 0
  WHERE arrival.value = 'uncounted';
END;
$function$;

-- The paths of these places in one phrase. NULL for none.
CREATE FUNCTION public.inventory_place_names(_organization_id uuid, _place_ids uuid[])
RETURNS text
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT string_agg(public.inventory_location_path(_organization_id, place.id), ' and ' ORDER BY place.name, place.id)
  FROM public.inventory_locations place
  WHERE place.organization_id = _organization_id AND place.id = ANY (_place_ids);
$function$;

-- R-3. Counted losses of this item that could explain a gain at _except_location_id: a loss still
-- waiting, or one applied in the last 30 days, less what gains already matched to it took and less
-- what was later added at the same place by a correction or delivery. An applied loss is also less
-- every gain a count applied since, at any place, that is not matched to a loss: it may have been
-- that stock, so using the loss again could raise the total above what it was before the loss.
CREATE FUNCTION public.inventory_linkable_losses(
  _organization_id uuid, _inventory_item_id uuid, _except_location_id uuid)
RETURNS TABLE(count_line_id uuid, place_id uuid, available numeric, applied boolean, counted_at timestamptz)
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT loss.count_line_id, loss.inventory_location_id, loss.available, loss.applied, loss.submitted_at
  FROM (
    SELECT evaluation.count_line_id, evaluation.inventory_location_id, evaluation.submitted_at,
      evaluation.outcome = 'auto_applied' OR decided.decision IS NOT NULL AS applied,
      -evaluation.delta
        - coalesce((SELECT sum(matched.quantity) FROM public.inventory_count_relocations matched
                    WHERE matched.loss_count_line_id = evaluation.count_line_id), 0)
        - coalesce((SELECT sum(found.adjustment_amount) FROM public.inventory_adjustments found
                    WHERE found.inventory_item_id = evaluation.inventory_item_id
                      AND found.inventory_location_id = evaluation.inventory_location_id
                      AND found.adjustment_amount > 0 AND found.inventory_count_line_id IS NULL
                      AND found.created_at > evaluation.submitted_at), 0)
        - CASE WHEN evaluation.outcome = 'held' AND decided.decision IS NULL THEN 0 ELSE
            coalesce((SELECT sum(gain.delta - coalesce((SELECT sum(matched.quantity) FROM public.inventory_count_relocations matched
                                                        WHERE matched.gain_count_line_id = gain.count_line_id), 0))
                      FROM public.inventory_count_line_evaluations gain
                      LEFT JOIN public.inventory_count_line_decisions approval ON approval.evaluation_id = gain.id
                      WHERE gain.organization_id = _organization_id AND gain.inventory_item_id = _inventory_item_id
                        AND gain.delta > 0 AND (gain.outcome = 'auto_applied' OR approval.decision = 'approved')
                        AND coalesce(approval.decided_at, gain.submitted_at) > evaluation.submitted_at), 0) END AS available
    FROM public.inventory_count_line_evaluations evaluation
    LEFT JOIN public.inventory_count_line_decisions decided ON decided.evaluation_id = evaluation.id
    WHERE evaluation.organization_id = _organization_id AND evaluation.inventory_item_id = _inventory_item_id
      AND evaluation.inventory_location_id <> _except_location_id AND evaluation.delta < 0
      AND ((evaluation.outcome = 'held' AND decided.decision IS NULL)
        OR coalesce(decided.decided_at, evaluation.submitted_at) > clock_timestamp() - interval '30 days')
      AND (decided.decision IS NULL OR decided.decision = 'approved')
  ) loss
  WHERE loss.available > 0;
$function$;

-- R-3. Where else an administrator should look before calling a gain new stock: active places that
-- have the item on record, or that recently lost some of it in a count and are not matched yet.
CREATE FUNCTION public.inventory_recorded_elsewhere(
  _organization_id uuid, _inventory_item_id uuid, _except_location_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_agg(jsonb_build_object('locationId', place.id, 'path', place.path,
    'quantity', trim_scale(place.quantity)::text, 'recentlyMissing', trim_scale(place.missing)::text)
    || coalesce(place.short_count, '{}')
    ORDER BY place.path, place.id), '[]'::jsonb)
  FROM (
    SELECT location.id, public.inventory_location_path(_organization_id, location.id) AS path,
      coalesce(balance.quantity, 0) AS quantity, coalesce(lost.missing, 0) AS missing,
      -- The lowest count there in the last 30 days that found less than is on record now and was
      -- never approved. A later count may have settled it; whoever decides is told all the same.
      (SELECT jsonb_build_object('shortCount', jsonb_build_object(
          'counted', trim_scale(short.counted_quantity)::text, 'countedAt', short.submitted_at))
       FROM public.inventory_count_line_evaluations short
       JOIN public.inventory_count_line_decisions decided ON decided.evaluation_id = short.id
       WHERE short.organization_id = _organization_id AND short.inventory_item_id = _inventory_item_id
         AND short.inventory_location_id = location.id AND short.delta < 0 AND decided.decision <> 'approved'
         AND short.submitted_at > clock_timestamp() - interval '30 days'
         AND short.counted_quantity < coalesce(balance.quantity, 0)
       ORDER BY short.counted_quantity, short.submitted_at DESC, short.id DESC LIMIT 1) AS short_count
    FROM public.inventory_locations location
    LEFT JOIN public.inventory_location_balances balance
      ON balance.inventory_location_id = location.id AND balance.inventory_item_id = _inventory_item_id
    LEFT JOIN (SELECT linkable.place_id, sum(linkable.available) AS missing
               FROM public.inventory_linkable_losses(_organization_id, _inventory_item_id, _except_location_id) linkable
               WHERE linkable.applied GROUP BY linkable.place_id) lost ON lost.place_id = location.id
    WHERE location.organization_id = _organization_id AND location.kind = 'storage' AND location.active
      AND location.id <> _except_location_id
      AND (coalesce(balance.quantity, 0) > 0 OR lost.missing > 0)
  ) place;
$function$;

-- R-4. Must the counter state this number, rather than accept the expected one? Only when an
-- answer is open that this count can give:
--   * a loss here, or stock that came from a place with one, is not settled;
--   * a gain found here is waiting or was sent back, and nobody has stated a number since; or
--   * a gain found elsewhere in the last 30 days may be stock that arrived here and was not
--     counted since.
-- Every other line keeps the ordinary count: change what differs, save.
CREATE FUNCTION public.inventory_count_entry_needed(
  _organization_id uuid, _inventory_item_id uuid, _inventory_location_id uuid, _before timestamptz)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.inventory_open_loss_places(_organization_id, _inventory_item_id, NULL, _before) doubt
                 WHERE doubt.place_id = _inventory_location_id)
    OR EXISTS (
      SELECT 1 FROM public.inventory_count_line_evaluations gain
      LEFT JOIN public.inventory_count_line_decisions decided ON decided.evaluation_id = gain.id
      WHERE gain.organization_id = _organization_id AND gain.inventory_item_id = _inventory_item_id
        AND gain.outcome = 'held' AND gain.delta > 0 AND decided.decision IS DISTINCT FROM 'approved'
        AND gain.submitted_at < _before
        AND gain.submitted_at > least(_before, clock_timestamp()) - interval '30 days'
        AND NOT EXISTS (
          SELECT 1 FROM public.inventory_count_line_evaluations later
          LEFT JOIN public.inventory_count_line_decisions approval ON approval.evaluation_id = later.id
          WHERE later.organization_id = _organization_id AND later.inventory_item_id = _inventory_item_id
            AND later.inventory_location_id = gain.inventory_location_id
            AND later.submitted_at > gain.submitted_at AND later.submitted_at < _before
            AND CASE WHEN gain.inventory_location_id = _inventory_location_id
              THEN later.delta <> 0 OR later.quantity_confirmed IS TRUE
              ELSE later.delta > 0 AND approval.decision = 'approved' END)
        AND (gain.inventory_location_id = _inventory_location_id
          OR EXISTS (SELECT 1 FROM public.inventory_uncounted_receivers(_organization_id, _inventory_item_id,
                       gain.inventory_location_id, gain.submitted_at - interval '30 days', _before) receiver
                     WHERE receiver.place_id = _inventory_location_id)));
$function$;

-- R-4. What a saved line says about its number (inventory_count_line_evaluations.quantity_confirmed).
CREATE FUNCTION public.inventory_count_confirmation(
  _organization_id uuid, _inventory_item_id uuid, _inventory_location_id uuid, _delta numeric,
  _lines jsonb, _submitted_at timestamptz)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT CASE
    WHEN _delta <> 0 OR EXISTS (
        SELECT 1 FROM jsonb_array_elements(_lines) AS line
        WHERE lower(line.value->>'inventoryItemId') = _inventory_item_id::text
          AND line.value->'quantityConfirmed' = 'true'::jsonb) THEN true
    WHEN public.inventory_count_entry_needed(
        _organization_id, _inventory_item_id, _inventory_location_id, _submitted_at) THEN false
  END;
$function$;

-- C5. Is a held gain still approvable? NULL while it is; otherwise the places to recount. A gain
-- is stale once, after the count was submitted,
--   * anything changed the item's stock at the counted location: the balance version is no
--     longer the one the count left (observed + 1), even when the changes add up to zero; or
--   * any of the item left Unassigned, by any path and to any place.
-- Either way the counted shelf may already include stock now recorded elsewhere, so adding the
-- counted difference could count it twice. Moves between other locations do not matter.
-- A gain that replaces such a stale one is not approvable either until the other places named
-- then have been counted: counting only this shelf again finds the same stock again.
-- _own_changes: version steps the calling approval has already made (0 when only looking).
CREATE FUNCTION public.inventory_count_gain_recount(_count_line_id uuid, _own_changes integer)
RETURNS text
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _held public.inventory_count_line_evaluations%ROWTYPE;
  _left_unassigned_at timestamptz;
  _since timestamptz;
  _others text;
BEGIN
  SELECT * INTO _held FROM public.inventory_count_line_evaluations evaluation
  WHERE evaluation.count_line_id = _count_line_id AND evaluation.outcome = 'held' AND evaluation.delta > 0;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT balance.last_decreased_at INTO _left_unassigned_at
  FROM public.inventory_location_balances balance
  JOIN public.inventory_locations location ON location.id = balance.inventory_location_id
  WHERE balance.organization_id = _held.organization_id AND balance.inventory_item_id = _held.inventory_item_id
    AND location.kind = 'unassigned';
  -- The first of the unresolved gains here: this one, or an earlier one it replaced (30 days). Only
  -- an approved gain resolves the ones before it, or a later count here that states at least what the
  -- gain found and agrees with the record: that stock is on record here now. Any other count here
  -- without a gain resolves nothing: it does not say where the stock is.
  SELECT coalesce(min(earlier.submitted_at), _held.submitted_at) INTO _since
  FROM public.inventory_count_line_evaluations earlier
  JOIN public.inventory_count_line_decisions decided ON decided.evaluation_id = earlier.id AND decided.decision <> 'approved'
  WHERE earlier.organization_id = _held.organization_id AND earlier.inventory_item_id = _held.inventory_item_id
    AND earlier.inventory_location_id = _held.inventory_location_id AND earlier.delta > 0
    AND earlier.submitted_at < _held.submitted_at AND earlier.submitted_at > _held.submitted_at - interval '30 days'
    AND NOT EXISTS (
      SELECT 1 FROM public.inventory_count_line_evaluations approved
      JOIN public.inventory_count_line_decisions approval ON approval.evaluation_id = approved.id AND approval.decision = 'approved'
      WHERE approved.organization_id = _held.organization_id AND approved.inventory_item_id = _held.inventory_item_id
        AND approved.inventory_location_id = _held.inventory_location_id AND approved.delta > 0
        AND approved.submitted_at > earlier.submitted_at)
    AND NOT EXISTS (
      SELECT 1 FROM public.inventory_count_line_evaluations agreed
      WHERE agreed.organization_id = _held.organization_id AND agreed.inventory_item_id = _held.inventory_item_id
        AND agreed.inventory_location_id = _held.inventory_location_id AND agreed.delta <= 0
        AND (agreed.delta <> 0 OR agreed.quantity_confirmed IS TRUE)
        AND agreed.counted_quantity >= earlier.counted_quantity
        AND agreed.submitted_at > earlier.submitted_at AND agreed.submitted_at < _held.submitted_at);
  _others := public.inventory_place_names(_held.organization_id, ARRAY(
    SELECT receiver.place_id FROM public.inventory_uncounted_receivers(
      _held.organization_id, _held.inventory_item_id, _held.inventory_location_id, _since, 'infinity') receiver));
  IF EXISTS (
      SELECT 1 FROM public.inventory_count_lines line
      JOIN public.inventory_location_balances balance
        ON balance.inventory_item_id = line.inventory_item_id AND balance.inventory_location_id = line.inventory_location_id
      WHERE line.id = _count_line_id AND balance.version = line.observed_version + 1 + _own_changes)
    AND coalesce(_left_unassigned_at < _held.submitted_at, true) THEN
    RETURN CASE WHEN _left_unassigned_at >= _since THEN _others END;
  END IF;
  RETURN concat_ws(' and ', public.inventory_location_path(_held.organization_id, _held.inventory_location_id), _others);
END;
$function$;

-- C3. Ledger guard, for whichever function writes the row. An approved gain must still be
-- current (C5), acknowledged or not. Then no count may increase stock at a location while the
-- item has stock in Unassigned, unless an administrator is approving it as additional stock
-- (C6). An approved gain must also say where it came from when the system has the item on record
-- elsewhere: matched to a loss (R-5), which never raises the total, or new stock (C6). Unless it is
-- matched, no loss of the item may be unsettled at another place (R-1), acknowledged or not.
-- A gain applied at submission has no evaluation row yet: it was version-checked there, and rule M
-- found no such evidence under the same item lock.
CREATE FUNCTION public.tg_guard_inventory_count_gain()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _recount text;
  _here text;
  _unassigned numeric;
  _item public.inventory_items%ROWTYPE;
  _places uuid[];
  _moved boolean;
  _in_review boolean;
  _in_doubt_here boolean;
  _parked text;
  _elsewhere jsonb;
  _additional boolean := coalesce(current_setting('medspend.count_additional_stock', true), '') = 'on';
  _matched boolean := coalesce(current_setting('medspend.count_relocation', true), '') = 'on';
BEGIN
  SELECT * INTO _item FROM public.inventory_items WHERE id = NEW.inventory_item_id;
  _parked := format('Stock of %s from a place that was counted short went into Unassigned, and Unassigned has not been empty since, so this may be the same stock. Put everything away, count it there, then count here again.', _item.name);
  _recount := public.inventory_count_gain_recount(NEW.inventory_count_line_id, 1);
  IF _recount IS NOT NULL THEN
    _here := public.inventory_location_path(NEW.organization_id, NEW.inventory_location_id);
    IF _recount = _here OR starts_with(_recount, _here || ' and ') THEN
      RAISE EXCEPTION 'Stock of % moved or changed after this count, so approving it could count the same stock twice. Recount %; the new count replaces this one.',
        _item.name, _recount USING ERRCODE = '55000';
    END IF;
    RAISE EXCEPTION 'Stock of % moved after an earlier count here, so approving this count could count the same stock twice. Recount % first.',
      _item.name, _recount USING ERRCODE = '55000';
  END IF;
  IF NOT _matched AND EXISTS (SELECT 1 FROM public.inventory_count_line_evaluations held
                              WHERE held.count_line_id = NEW.inventory_count_line_id AND held.outcome = 'held') THEN
    -- No exception, whatever reason is given: a gain waits until every other place is settled.
    SELECT coalesce(array_agg(doubt.place_id) FILTER (WHERE doubt.place_id <> NEW.inventory_location_id), '{}'),
      bool_and(doubt.state = 'moved') FILTER (WHERE doubt.place_id <> NEW.inventory_location_id),
      bool_and(doubt.state = 'review') FILTER (WHERE doubt.place_id <> NEW.inventory_location_id),
      coalesce(bool_or(doubt.place_id = NEW.inventory_location_id), false)
    INTO _places, _moved, _in_review, _in_doubt_here
    FROM public.inventory_open_loss_places(NEW.organization_id, NEW.inventory_item_id, NULL, 'infinity') doubt;
    IF cardinality(_places) > 0 THEN
      IF EXISTS (SELECT 1 FROM public.inventory_locations place WHERE place.id = ANY (_places) AND place.kind = 'unassigned') THEN
        RAISE EXCEPTION '%', _parked USING ERRCODE = '55000';
      END IF;
      IF _in_review AND _in_doubt_here THEN
        RAISE EXCEPTION 'Stock of % is in doubt at %: less was counted there, or where it came from, and that is not settled. Check these places and count each again. If they really hold more than is on record, the owner corrects one place first and it is counted once more.',
          _item.name, public.inventory_place_names(NEW.organization_id, _places || NEW.inventory_location_id) USING ERRCODE = '55000';
      END IF;
      IF _in_review THEN
        RAISE EXCEPTION '% was counted short at %, and a newer count there is waiting. Decide that count first.',
          _item.name, public.inventory_place_names(NEW.organization_id, _places) USING ERRCODE = '55000';
      END IF;
      IF _moved THEN
        RAISE EXCEPTION 'Stock of % now at % came from a place that was counted short, so this may be the same stock. Count % at % first.',
          _item.name, public.inventory_place_names(NEW.organization_id, _places), _item.name,
          public.inventory_place_names(NEW.organization_id, _places) USING ERRCODE = '55000';
      END IF;
      RAISE EXCEPTION '% was counted short at %, and that is not settled, so this may be the same stock. Settle both together, or count % again first.',
        _item.name, public.inventory_place_names(NEW.organization_id, _places),
        public.inventory_place_names(NEW.organization_id, _places) USING ERRCODE = '55000';
    END IF;
    _elsewhere := public.inventory_recorded_elsewhere(NEW.organization_id, NEW.inventory_item_id, NEW.inventory_location_id);
    IF NOT _additional AND jsonb_array_length(_elsewhere) > 0 THEN
      RAISE EXCEPTION '% is also recorded at %. Say whether this is the same stock or new stock before approving. Refresh the page if you cannot see that choice.',
        _item.name, (SELECT string_agg(place.value->>'path', ' and ') FROM jsonb_array_elements(_elsewhere) place) USING ERRCODE = '55000';
    END IF;
  END IF;
  _unassigned := public.inventory_unassigned_quantity(NEW.organization_id, NEW.inventory_item_id);
  IF _unassigned > 0 AND NOT _additional THEN
    IF EXISTS (SELECT 1 FROM public.inventory_open_loss_places(NEW.organization_id, NEW.inventory_item_id, NULL, 'infinity') doubt
               JOIN public.inventory_locations place ON place.id = doubt.place_id AND place.kind = 'unassigned') THEN
      RAISE EXCEPTION '%', _parked USING ERRCODE = '55000';
    END IF;
    RAISE EXCEPTION '% % of % are still in Unassigned. Put them away (or correct Unassigned) and recount, or approve this count as additional stock.',
      trim_scale(_unassigned), _item.unit, _item.name USING ERRCODE = '55000';
  END IF;
  RETURN NEW;
END;
$function$;

-- After the row is written: the balance is changed first, so only then do the ledger and the
-- balance agree, which the check of the item's history relies on.
CREATE TRIGGER inventory_adjustments_unassigned_gain_guard
  AFTER INSERT ON public.inventory_adjustments
  FOR EACH ROW
  WHEN (NEW.source_type = 'physical_count' AND NEW.adjustment_amount > 0)
  EXECUTE FUNCTION public.tg_guard_inventory_count_gain();

-- C4. Gain approvals record the Unassigned quantity they were decided against, where else the item
-- was recorded, and whether they were acknowledged as additional stock. Computed here, never taken from the caller.
CREATE FUNCTION public.tg_check_inventory_count_gain_decision()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  NEW.unassigned_quantity := public.inventory_unassigned_quantity(NEW.organization_id, NEW.inventory_item_id);
  NEW.recorded_elsewhere := public.inventory_recorded_elsewhere(
    NEW.organization_id, NEW.inventory_item_id, NEW.inventory_location_id);
  NEW.additional_stock_acknowledged :=
    coalesce(current_setting('medspend.count_additional_stock', true), '') = 'on'
    AND (NEW.unassigned_quantity > 0 OR jsonb_array_length(NEW.recorded_elsewhere) > 0);
  RETURN NEW;
END;
$function$;

CREATE TRIGGER inventory_count_line_decisions_unassigned_gain
  BEFORE INSERT ON public.inventory_count_line_decisions
  FOR EACH ROW
  WHEN (NEW.decision = 'approved' AND NEW.applied_delta > 0)
  EXECUTE FUNCTION public.tg_check_inventory_count_gain_decision();

-- C6. Approve held gains as genuinely additional stock: not what Unassigned or another place holds.
-- It answers that one question; it never makes a stale count current (C5) or settles a loss (R-1),
-- both of which still refuse it. Every
-- 7G.4 approval rule applies unchanged (decide_inventory_count_lines does the work): a different
-- administrator, or the flagged single-administrator exception; expected versions;
-- all-or-nothing; replay.
CREATE FUNCTION public.approve_inventory_count_lines_as_additional(
  _organization_id uuid, _count_line_ids uuid[], _reason text, _exceptional boolean, _request_key text,
  _expected_versions jsonb DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _previous text := current_setting('medspend.count_additional_stock', true);
  _result jsonb;
BEGIN
  PERFORM public.inventory_assert_admin(_organization_id);
  IF char_length(btrim(coalesce(_reason, ''))) < 10 OR char_length(btrim(_reason)) > 500 THEN
    RAISE EXCEPTION 'Explain in 10 to 500 characters why this is additional stock' USING ERRCODE = '22023';
  END IF;
  IF btrim(coalesce(_request_key, '')) = '' OR char_length(btrim(_request_key)) > 189 THEN
    RAISE EXCEPTION 'A review request key is required' USING ERRCODE = '22023';
  END IF;
  PERFORM set_config('medspend.count_additional_stock', 'on', true);
  _result := public.decide_inventory_count_lines(_organization_id, _count_line_ids, 'approve', _reason,
    coalesce(_exceptional, false), 'additional:' || btrim(_request_key), _expected_versions);
  PERFORM set_config('medspend.count_additional_stock', coalesce(_previous, ''), true);
  RETURN _result;
END;
$function$;

-- R-5. The gain is stock counted short at another place: approve both sides in one decision. The
-- losses are waiting (approved here, before the gains) or were applied in the last 30 days and are
-- not matched yet; a rejected or replaced loss never qualifies. The gains may not exceed them, so
-- the organization's total never rises above what it was before the losses. One item at a time. The
-- decision itself is decide_inventory_count_lines, with every 7G.4 approval rule; Unassigned (U)
-- and stale counts (C5) still refuse it.
CREATE FUNCTION public.reconcile_inventory_count_lines(
  _organization_id uuid, _gain_line_ids uuid[], _loss_line_ids uuid[], _reason text, _exceptional boolean,
  _request_key text, _expected_versions jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _key text := 'relocated:' || btrim(coalesce(_request_key, ''));
  _gains uuid[] := ARRAY(SELECT DISTINCT unnest(_gain_line_ids) ORDER BY 1);
  _losses uuid[] := ARRAY(SELECT DISTINCT unnest(_loss_line_ids) ORDER BY 1);
  _items uuid[];
  _waiting uuid[];
  _name text;
  _gain record;
  _loss record;
  _left numeric;
  _take numeric;
  _found numeric;
  _missing numeric;
  _previous text := current_setting('medspend.count_relocation', true);
  _result jsonb;
BEGIN
  PERFORM public.inventory_assert_admin(_organization_id);
  IF _key = 'relocated:' OR char_length(_key) > 200 THEN
    RAISE EXCEPTION 'A review request key is required' USING ERRCODE = '22023';
  END IF;
  IF cardinality(_gains) = 0 OR cardinality(_losses) = 0 OR cardinality(_gains) + cardinality(_losses) > 200
     OR array_position(_gains || _losses, NULL) IS NOT NULL OR _gains && _losses THEN
    RAISE EXCEPTION 'Choose the extra stock and the missing stock it matches' USING ERRCODE = '22023';
  END IF;
  -- Foreign and unknown ids read the same.
  SELECT array_agg(DISTINCT evaluation.inventory_item_id) INTO _items
  FROM public.inventory_count_line_evaluations evaluation
  WHERE evaluation.organization_id = _organization_id
    AND ((evaluation.count_line_id = ANY (_gains) AND evaluation.delta > 0 AND evaluation.outcome = 'held')
      OR (evaluation.count_line_id = ANY (_losses) AND evaluation.delta < 0))
  HAVING count(*) = cardinality(_gains) + cardinality(_losses);
  IF _items IS NULL THEN
    RAISE EXCEPTION 'One or more of these counts cannot be matched' USING ERRCODE = 'P0002';
  END IF;
  IF cardinality(_items) <> 1 THEN
    RAISE EXCEPTION 'Match one item at a time' USING ERRCODE = '22023';
  END IF;
  SELECT item.name INTO _name FROM public.inventory_items item WHERE item.id = _items[1] FOR UPDATE;

  -- The same request again: the original outcome, or refused when it is a different one.
  IF EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided
             WHERE decided.organization_id = _organization_id AND decided.request_key = _key) THEN
    IF ARRAY(SELECT DISTINCT matched.loss_count_line_id FROM public.inventory_count_relocations matched
             WHERE matched.organization_id = _organization_id AND matched.request_key = _key ORDER BY 1) <> _losses THEN
      RAISE EXCEPTION 'This review request key was already used for a different decision' USING ERRCODE = '23505';
    END IF;
    RETURN public.decide_inventory_count_lines(_organization_id,
      _gains || ARRAY(SELECT decided.count_line_id FROM public.inventory_count_line_decisions decided
                      WHERE decided.organization_id = _organization_id AND decided.request_key = _key
                        AND decided.count_line_id = ANY (_losses)),
      'approve', _reason, coalesce(_exceptional, false), _key, _expected_versions);
  END IF;

  -- Every loss must still be usable for every gain, and at another place.
  IF EXISTS (
      SELECT 1 FROM public.inventory_count_line_evaluations gain CROSS JOIN unnest(_losses) AS chosen(line_id)
      WHERE gain.count_line_id = ANY (_gains)
        AND NOT EXISTS (SELECT 1 FROM public.inventory_linkable_losses(_organization_id, _items[1], gain.inventory_location_id) usable
                        WHERE usable.count_line_id = chosen.line_id)) THEN
    RAISE EXCEPTION 'Missing stock of % can no longer be matched here: it was rejected, replaced or already matched, or is at the same place. Reload the review list.',
      _name USING ERRCODE = '55000';
  END IF;
  _waiting := ARRAY(SELECT evaluation.count_line_id FROM public.inventory_count_line_evaluations evaluation
                    WHERE evaluation.count_line_id = ANY (_losses) AND evaluation.outcome = 'held'
                      AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided
                                      WHERE decided.evaluation_id = evaluation.id));
  IF jsonb_typeof(_expected_versions) IS DISTINCT FROM 'object'
     OR EXISTS (SELECT 1 FROM unnest(_gains || _waiting) AS line(id) WHERE NOT _expected_versions ? line.id::text) THEN
    RAISE EXCEPTION 'Reload the review list and match these counts again' USING ERRCODE = '22023';
  END IF;
  -- A waiting loss whose place changed since may already be explained by that change.
  SELECT public.inventory_location_path(_organization_id, line.inventory_location_id) AS path INTO _loss
  FROM public.inventory_count_lines line
  JOIN public.inventory_location_balances balance
    ON balance.inventory_item_id = line.inventory_item_id AND balance.inventory_location_id = line.inventory_location_id
  WHERE line.id = ANY (_waiting) AND balance.version <> line.observed_version + 1
  ORDER BY line.id LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION 'Recount needed: stock of % at % changed after it was counted. Recount it there first.', _name, _loss.path
      USING ERRCODE = '55000';
  END IF;
  SELECT sum(gain.delta) INTO _found FROM public.inventory_count_line_evaluations gain WHERE gain.count_line_id = ANY (_gains);
  SELECT sum(usable.available) INTO _missing
  FROM public.inventory_linkable_losses(_organization_id, _items[1],
    (SELECT gain.inventory_location_id FROM public.inventory_count_line_evaluations gain WHERE gain.count_line_id = _gains[1])) usable
  WHERE usable.count_line_id = ANY (_losses);
  IF _found > _missing THEN
    RAISE EXCEPTION '% extra of % is more than the % missing. Choose more missing stock, or approve the missing stock on its own and then this count as new stock, saying which part is new.',
      trim_scale(_found), _name, trim_scale(_missing) USING ERRCODE = '55000';
  END IF;

  -- Which loss explains which gain: in the order counted, each used up before the next.
  -- Written before the decision, while the losses still count as waiting; undone if that is refused.
  FOR _gain IN SELECT gain.count_line_id, gain.delta, gain.inventory_location_id
               FROM public.inventory_count_line_evaluations gain
               WHERE gain.count_line_id = ANY (_gains) ORDER BY gain.submitted_at, gain.count_line_id LOOP
    _left := _gain.delta;
    FOR _loss IN SELECT usable.* FROM public.inventory_linkable_losses(_organization_id, _items[1], _gain.inventory_location_id) usable
                 WHERE usable.count_line_id = ANY (_losses) ORDER BY usable.counted_at, usable.count_line_id LOOP
      EXIT WHEN _left = 0;
      _take := least(_left, _loss.available);
      INSERT INTO public.inventory_count_relocations
        (organization_id, inventory_item_id, gain_count_line_id, loss_count_line_id, quantity, reconciled_by, request_key)
      VALUES (_organization_id, _items[1], _gain.count_line_id, _loss.count_line_id, _take, auth.uid(), _key);
      _left := _left - _take;
    END LOOP;
    IF _left > 0 THEN
      RAISE EXCEPTION 'The extra % could not be matched. Reload the review list.', _name USING ERRCODE = '55000';
    END IF;
  END LOOP;
  IF ARRAY(SELECT DISTINCT matched.loss_count_line_id FROM public.inventory_count_relocations matched
           WHERE matched.organization_id = _organization_id AND matched.request_key = _key ORDER BY 1) <> _losses THEN
    RAISE EXCEPTION 'Choose only the missing stock that is needed to explain the extra %', _name USING ERRCODE = '22023';
  END IF;

  PERFORM set_config('medspend.count_relocation', 'on', true);
  _result := public.decide_inventory_count_lines(_organization_id, _gains || _waiting, 'approve', _reason,
    coalesce(_exceptional, false), _key, _expected_versions);
  PERFORM set_config('medspend.count_relocation', coalesce(_previous, ''), true);
  RETURN _result;
END;
$function$;

-- What the review screen needs to know about waiting gains: how much is still in Unassigned, where
-- to recount when the gain can no longer be approved (null while it can), where a loss of the item
-- is unsettled, which losses it can be matched to, and where else the item is recorded. Advisory;
-- the ledger guard decides.
CREATE FUNCTION public.list_inventory_count_gain_checks(_organization_id uuid, _count_line_ids uuid[])
RETURNS SETOF jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM public.inventory_assert_admin(_organization_id);
  IF coalesce(cardinality(_count_line_ids), 0) > 200 THEN
    RAISE EXCEPTION 'Check at most 200 counts at a time' USING ERRCODE = '22023';
  END IF;
  RETURN QUERY
  SELECT jsonb_build_object('countLineId', evaluation.count_line_id,
    'unassignedQuantity', trim_scale(public.inventory_unassigned_quantity(_organization_id, evaluation.inventory_item_id))::text,
    'recountPlaces', recount.places,
    'recountHere', coalesce(recount.places = here.path OR starts_with(recount.places, here.path || ' and '), false),
    'openLosses', (SELECT coalesce(jsonb_agg(jsonb_build_object('locationId', doubt.place_id,
        'path', public.inventory_location_path(_organization_id, doubt.place_id), 'state', doubt.state,
        'countLineId', doubt.count_line_id, 'missing', trim_scale(doubt.missing)::text,
        'unassigned', doubt.place_id = (SELECT place.id FROM public.inventory_locations place
          WHERE place.organization_id = _organization_id AND place.kind = 'unassigned'))
        ORDER BY public.inventory_location_path(_organization_id, doubt.place_id), doubt.place_id), '[]'::jsonb)
      FROM public.inventory_open_loss_places(
        _organization_id, evaluation.inventory_item_id, evaluation.inventory_location_id, 'infinity') doubt),
    -- This place is in doubt itself: what was counted here (null when the stock came from such a
    -- place). Approving the gain settles it, so the administrator is told. When the others only wait
    -- for a newer count too, deciding goes round in circles: all of them have to be counted again.
    'doubtHere', (SELECT jsonb_build_object('counted', trim_scale(line.counted_quantity)::text, 'countedAt', line.created_at)
      FROM public.inventory_open_loss_places(_organization_id, evaluation.inventory_item_id, NULL, 'infinity') doubt
      LEFT JOIN public.inventory_count_lines line ON line.id = doubt.count_line_id
      WHERE doubt.place_id = evaluation.inventory_location_id),
    'matchableLosses', (SELECT coalesce(jsonb_agg(jsonb_build_object('countLineId', usable.count_line_id,
        'locationId', usable.place_id, 'path', public.inventory_location_path(_organization_id, usable.place_id),
        'missing', trim_scale(usable.available)::text, 'applied', usable.applied, 'countedAt', usable.counted_at)
        ORDER BY usable.applied, usable.counted_at, usable.count_line_id), '[]'::jsonb)
      FROM public.inventory_linkable_losses(
        _organization_id, evaluation.inventory_item_id, evaluation.inventory_location_id) usable),
    'recordedElsewhere', public.inventory_recorded_elsewhere(
      _organization_id, evaluation.inventory_item_id, evaluation.inventory_location_id))
  FROM public.inventory_count_line_evaluations evaluation
  CROSS JOIN LATERAL (SELECT public.inventory_count_gain_recount(evaluation.count_line_id, 0) AS places) recount
  CROSS JOIN LATERAL (SELECT public.inventory_location_path(_organization_id, evaluation.inventory_location_id) AS path) here
  WHERE evaluation.organization_id = _organization_id AND evaluation.count_line_id = ANY (_count_line_ids)
    AND evaluation.outcome = 'held' AND evaluation.delta > 0
    AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided WHERE decided.evaluation_id = evaluation.id)
  ORDER BY evaluation.count_line_id;
END;
$function$;

-- Admin history of additional-stock approvals.
CREATE FUNCTION public.list_inventory_additional_stock_approvals(
  _organization_id uuid, _limit integer DEFAULT 50, _before timestamp with time zone DEFAULT NULL)
RETURNS SETOF jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM public.inventory_assert_admin(_organization_id);
  IF _limit IS NULL OR _limit < 1 OR _limit > 50 THEN
    RAISE EXCEPTION 'Page size must be between 1 and 50' USING ERRCODE = '22023';
  END IF;
  RETURN QUERY
  SELECT jsonb_build_object('countLineId', decision.count_line_id, 'decidedAt', decision.decided_at,
    'decidedBy', decision.decided_by, 'reason', decision.reason,
    'appliedDelta', trim_scale(decision.applied_delta)::text,
    'unassignedQuantity', trim_scale(decision.unassigned_quantity)::text,
    'recordedElsewhere', decision.recorded_elsewhere,
    'exceptionalSelfApproval', decision.exceptional_self_approval,
    'inventoryItemId', decision.inventory_item_id, 'itemName', item.name, 'unit', item.unit,
    'inventoryLocationId', decision.inventory_location_id,
    'locationPath', public.inventory_location_path(_organization_id, decision.inventory_location_id))
  FROM public.inventory_count_line_decisions decision
  JOIN public.inventory_items item ON item.id = decision.inventory_item_id
  WHERE decision.organization_id = _organization_id AND decision.additional_stock_acknowledged
    AND (_before IS NULL OR decision.decided_at < _before)
  ORDER BY decision.decided_at DESC, decision.id DESC
  LIMIT _limit;
END;
$function$;

-- Admin history of extra stock matched to missing stock (R-5).
CREATE FUNCTION public.list_inventory_count_relocations(
  _organization_id uuid, _limit integer DEFAULT 50, _before timestamp with time zone DEFAULT NULL)
RETURNS SETOF jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM public.inventory_assert_admin(_organization_id);
  IF _limit IS NULL OR _limit < 1 OR _limit > 50 THEN
    RAISE EXCEPTION 'Page size must be between 1 and 50' USING ERRCODE = '22023';
  END IF;
  RETURN QUERY
  SELECT jsonb_build_object('relocationId', matched.id, 'reconciledAt', matched.reconciled_at,
    'reconciledBy', matched.reconciled_by, 'quantity', trim_scale(matched.quantity)::text,
    'inventoryItemId', matched.inventory_item_id, 'itemName', item.name, 'unit', item.unit,
    'gainCountLineId', matched.gain_count_line_id, 'lossCountLineId', matched.loss_count_line_id,
    'fromPath', public.inventory_location_path(_organization_id, loss.inventory_location_id),
    'toPath', public.inventory_location_path(_organization_id, gain.inventory_location_id),
    'reason', decided.reason)
  FROM public.inventory_count_relocations matched
  JOIN public.inventory_items item ON item.id = matched.inventory_item_id
  JOIN public.inventory_count_lines gain ON gain.id = matched.gain_count_line_id
  JOIN public.inventory_count_lines loss ON loss.id = matched.loss_count_line_id
  JOIN public.inventory_count_line_decisions decided ON decided.count_line_id = matched.gain_count_line_id
  WHERE matched.organization_id = _organization_id AND (_before IS NULL OR matched.reconciled_at < _before)
  ORDER BY matched.reconciled_at DESC, matched.id DESC
  LIMIT _limit;
END;
$function$;

-- ===========================================================================================
-- 15. Member reads. No price, cost, vendor, budget or invoice field anywhere below.
-- ===========================================================================================

CREATE FUNCTION public.list_inventory_location_tree(_organization_id uuid, _include_archived boolean DEFAULT false)
RETURNS TABLE(id uuid, parent_id uuid, name text, path text, location_type text, kind text, active boolean,
  archived_at timestamp with time zone, depth integer, child_count integer, assigned_count integer,
  stocked_count integer, under_review_count integer, last_counted_at timestamp with time zone,
  active_label_count integer)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM public.inventory_assert_member(_organization_id);
  RETURN QUERY
  WITH RECURSIVE tree AS (
    SELECT location.id, location.parent_id, location.name::text AS path, 1 AS depth
    FROM public.inventory_locations location
    WHERE location.organization_id = _organization_id AND location.parent_id IS NULL
    UNION ALL
    SELECT child.id, child.parent_id, tree.path || ' › ' || child.name, tree.depth + 1
    FROM public.inventory_locations child JOIN tree ON child.parent_id = tree.id
    WHERE tree.depth < 16
  )
  SELECT location.id, location.parent_id, location.name, tree.path, location.location_type, location.kind,
    location.active, location.archived_at, tree.depth,
    (SELECT count(*)::integer FROM public.inventory_locations child
     WHERE child.parent_id = location.id AND (child.active OR _include_archived)),
    (SELECT count(*)::integer FROM public.inventory_location_items assigned
     JOIN public.inventory_items item ON item.id = assigned.inventory_item_id
     WHERE assigned.inventory_location_id = location.id AND assigned.active AND item.active),
    (SELECT count(*)::integer FROM public.inventory_location_balances balance
     WHERE balance.inventory_location_id = location.id AND balance.quantity > 0),
    (SELECT count(*)::integer FROM public.inventory_count_line_evaluations pending
     WHERE pending.inventory_location_id = location.id AND pending.outcome = 'held'
       AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided
                       WHERE decided.evaluation_id = pending.id)),
    (SELECT max(session.submitted_at) FROM public.inventory_count_sessions session
     WHERE session.inventory_location_id = location.id),
    (SELECT count(*)::integer FROM public.inventory_location_labels label
     WHERE label.inventory_location_id = location.id AND label.revoked_at IS NULL)
  FROM tree JOIN public.inventory_locations location ON location.id = tree.id
  WHERE location.active OR _include_archived OR location.kind = 'unassigned'
  ORDER BY tree.path, location.id;
END;
$function$;

-- Cabinet Home: one location, what is inside it, and what each role may do there.
CREATE FUNCTION public.get_inventory_location_home(_organization_id uuid, _inventory_location_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _admin boolean := public.is_org_admin(_organization_id, auth.uid());
  _location public.inventory_locations%ROWTYPE;
  _breadcrumb jsonb;
BEGIN
  SELECT * INTO _location FROM public.inventory_locations
  WHERE id = _inventory_location_id AND organization_id = _organization_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory location not found' USING ERRCODE = 'P0002'; END IF;

  WITH RECURSIVE up AS (
    SELECT location.id, location.parent_id, location.name, 0 AS level
    FROM public.inventory_locations location WHERE location.id = _location.id
    UNION ALL
    SELECT parent.id, parent.parent_id, parent.name, up.level + 1
    FROM public.inventory_locations parent JOIN up ON parent.id = up.parent_id WHERE up.level < 16)
  SELECT jsonb_agg(jsonb_build_object('id', up.id, 'name', up.name) ORDER BY up.level DESC) INTO _breadcrumb FROM up;

  RETURN jsonb_build_object(
    'role', _role,
    'location', jsonb_build_object('id', _location.id, 'name', _location.name, 'description', _location.description,
      'path', public.inventory_location_path(_organization_id, _location.id), 'breadcrumb', _breadcrumb,
      'parentId', _location.parent_id, 'locationType', _location.location_type, 'kind', _location.kind,
      'active', _location.active, 'archivedAt', _location.archived_at,
      'parentActive', coalesce((SELECT parent.active FROM public.inventory_locations parent
                                WHERE parent.id = _location.parent_id), true),
      'activeLabelCount', (SELECT count(*) FROM public.inventory_location_labels label
                           WHERE label.inventory_location_id = _location.id AND label.revoked_at IS NULL),
      'lastCountedAt', (SELECT max(session.submitted_at) FROM public.inventory_count_sessions session
                        WHERE session.inventory_location_id = _location.id)),
    'children', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', child.id, 'name', child.name, 'locationType', child.location_type,
          'active', child.active,
          'itemCount', (SELECT count(*) FROM public.inventory_location_items assigned
                        WHERE assigned.inventory_location_id = child.id AND assigned.active))
        ORDER BY lower(child.name), child.id)
      FROM public.inventory_locations child
      WHERE child.parent_id = _location.id AND child.active), '[]'::jsonb),
    'items', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
          'inventoryItemId', item.id, 'name', item.name, 'sku', item.sku, 'manufacturer', item.manufacturer,
          'unit', item.unit, 'itemActive', item.active,
          'quantity', trim_scale(balance.quantity)::text, 'version', balance.version,
          'assigned', coalesce(assigned.active, false),
          'underReview', EXISTS (
            SELECT 1 FROM public.inventory_count_line_evaluations pending
            WHERE pending.inventory_location_id = _location.id AND pending.inventory_item_id = item.id
              AND pending.outcome = 'held'
              AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided
                              WHERE decided.evaluation_id = pending.id)),
          'recountRequested', coalesce((
            SELECT decided.decision = 'rejected'
            FROM public.inventory_count_line_evaluations latest
            LEFT JOIN public.inventory_count_line_decisions decided ON decided.evaluation_id = latest.id
            WHERE latest.inventory_location_id = _location.id AND latest.inventory_item_id = item.id
            ORDER BY latest.submitted_at DESC, latest.id DESC LIMIT 1), false),
          'neverCounted', NOT EXISTS (
            SELECT 1 FROM public.inventory_count_lines line
            WHERE line.inventory_location_id = _location.id AND line.inventory_item_id = item.id),
          'unassignedQuantity', trim_scale(public.inventory_unassigned_quantity(_organization_id, item.id))::text,
          'rule', (SELECT jsonb_build_object('ruleId', rule.id, 'minimum', trim_scale(rule.minimum_quantity)::text,
                     'target', trim_scale(rule.target_quantity)::text, 'enabled', rule.enabled, 'updatedAt', rule.updated_at)
                   FROM public.inventory_replenishment_rules rule
                   WHERE rule.inventory_location_id = _location.id AND rule.inventory_item_id = item.id))
        ORDER BY lower(item.name), item.id)
      FROM public.inventory_location_balances balance
      JOIN public.inventory_items item ON item.id = balance.inventory_item_id AND item.organization_id = _organization_id
      LEFT JOIN public.inventory_location_items assigned
        ON assigned.inventory_location_id = balance.inventory_location_id
       AND assigned.inventory_item_id = balance.inventory_item_id
      WHERE balance.inventory_location_id = _location.id
        AND (coalesce(assigned.active, false) OR balance.quantity > 0)), '[]'::jsonb),
    'itemRequests', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', request.id, 'requestedName', request.requested_name,
          'status', request.status, 'createdAt', request.created_at, 'resolvedAt', request.resolved_at,
          'requestedByMe', request.requested_by = auth.uid(), 'resolutionNote', request.resolution_note,
          'resolvedItemName', (SELECT item.name FROM public.inventory_items item
                               WHERE item.id = request.resolved_inventory_item_id))
        ORDER BY request.created_at DESC)
      FROM public.inventory_item_requests request
      WHERE request.inventory_location_id = _location.id
        AND (request.status = 'open' OR request.resolved_at > now() - interval '7 days')), '[]'::jsonb),
    'capabilities', jsonb_build_object(
      'count', _location.kind = 'storage' AND _location.active,
      'addItems', _location.kind = 'storage' AND _location.active,
      'putAway', _location.kind = 'storage' AND _location.active,
      'manageLocation', _location.kind = 'storage',
      'manageLabels', _admin AND _location.kind = 'storage',
      'archiveToUnassigned', _admin,
      'use', false,
      'move', false));
END;
$function$;

-- One Staff-safe item search: Add items (location_id), Put away (unassigned_only) and
-- "Where is it?". Items with stock not yet put away come first.
CREATE FUNCTION public.search_inventory_stock(
  _organization_id uuid, _query text DEFAULT NULL, _inventory_location_id uuid DEFAULT NULL,
  _unassigned_only boolean DEFAULT false, _limit integer DEFAULT 25, _offset integer DEFAULT 0)
RETURNS SETOF jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _pattern text;
BEGIN
  PERFORM public.inventory_assert_member(_organization_id);
  IF _limit IS NULL OR _limit < 1 OR _limit > 50 OR _offset IS NULL OR _offset < 0 OR _offset > 10000 THEN
    RAISE EXCEPTION 'Page size must be between 1 and 50' USING ERRCODE = '22023';
  END IF;
  IF _query IS NOT NULL AND char_length(_query) > 100 THEN
    RAISE EXCEPTION 'Search for at most 100 characters' USING ERRCODE = '22023';
  END IF;
  _pattern := '%' || replace(replace(replace(lower(btrim(coalesce(_query, ''))), '\', '\\'), '%', '\%'), '_', '\_') || '%';
  RETURN QUERY
  WITH matched AS (
    SELECT item.id, item.name, item.sku, item.manufacturer, item.unit, item.product_id,
      public.inventory_unassigned_quantity(_organization_id, item.id) AS unassigned
    FROM public.inventory_items item
    WHERE item.organization_id = _organization_id AND item.active
      AND (btrim(coalesce(_query, '')) = ''
           OR lower(item.name) LIKE _pattern OR lower(coalesce(item.sku, '')) LIKE _pattern
           OR lower(coalesce(item.manufacturer, '')) LIKE _pattern)
  )
  SELECT jsonb_build_object('inventoryItemId', matched.id, 'name', matched.name, 'sku', matched.sku,
    'manufacturer', matched.manufacturer, 'unit', matched.unit,
    'unassignedQuantity', trim_scale(matched.unassigned)::text,
    'assignedHere', CASE WHEN _inventory_location_id IS NULL THEN NULL ELSE EXISTS (
      SELECT 1 FROM public.inventory_location_items assigned
      WHERE assigned.inventory_location_id = _inventory_location_id AND assigned.inventory_item_id = matched.id
        AND assigned.active) END,
    'lastReceiptUnit', (
      SELECT nullif(btrim(line.unit_of_measure), '') FROM public.invoice_items line
      JOIN public.invoices invoice ON invoice.id = line.invoice_id
      WHERE matched.product_id IS NOT NULL AND line.organization_id = _organization_id
        AND line.product_id = matched.product_id AND invoice.posted_at IS NOT NULL
      ORDER BY invoice.posted_at DESC, line.line_number DESC NULLS LAST LIMIT 1),
    'locations', coalesce((
      SELECT jsonb_agg(jsonb_build_object('locationId', balance.inventory_location_id,
          'path', public.inventory_location_path(_organization_id, balance.inventory_location_id),
          'quantity', trim_scale(balance.quantity)::text) ORDER BY balance.inventory_location_id)
      FROM public.inventory_location_balances balance
      JOIN public.inventory_locations location ON location.id = balance.inventory_location_id
      WHERE balance.inventory_item_id = matched.id AND balance.quantity > 0 AND location.kind = 'storage'), '[]'::jsonb))
  FROM matched
  WHERE NOT coalesce(_unassigned_only, false) OR matched.unassigned > 0
  ORDER BY (matched.unassigned > 0) DESC, lower(matched.name), matched.id
  LIMIT _limit OFFSET _offset;
END;
$function$;

CREATE FUNCTION public.list_inventory_location_events(
  _organization_id uuid, _inventory_location_id uuid, _limit integer DEFAULT 20,
  _before timestamp with time zone DEFAULT NULL)
RETURNS SETOF jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM public.inventory_assert_member(_organization_id);
  IF _limit IS NULL OR _limit < 1 OR _limit > 50 THEN
    RAISE EXCEPTION 'Page size must be between 1 and 50' USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.inventory_locations
                 WHERE id = _inventory_location_id AND organization_id = _organization_id) THEN
    RAISE EXCEPTION 'Inventory location not found' USING ERRCODE = 'P0002';
  END IF;
  RETURN QUERY
  SELECT jsonb_build_object('id', event.id, 'eventType', event.event_type, 'occurredAt', event.occurred_at,
    'actor', event.actor, 'actorRole', event.actor_role, 'inventoryItemId', event.inventory_item_id,
    'itemName', event.item_name, 'details', event.details)
  FROM public.inventory_location_events event
  WHERE event.organization_id = _organization_id AND event.inventory_location_id = _inventory_location_id
    AND (_before IS NULL OR event.occurred_at < _before)
  ORDER BY event.occurred_at DESC, event.id DESC
  LIMIT _limit;
END;
$function$;

-- ===========================================================================================
-- 16. "Can't find it?" item requests (G1-D11).
-- ===========================================================================================

CREATE FUNCTION public.request_inventory_item(
  _organization_id uuid, _inventory_location_id uuid, _requested_name text, _details text, _request_key text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_member(_organization_id);
  _key text := btrim(coalesce(_request_key, ''));
  _name text := btrim(coalesce(_requested_name, ''));
  _details_clean text := nullif(btrim(coalesce(_details, '')), '');
  _hash text;
  _location public.inventory_locations%ROWTYPE;
  _request public.inventory_item_requests%ROWTYPE;
BEGIN
  IF _key = '' OR char_length(_key) > 200 THEN
    RAISE EXCEPTION 'A request key is required' USING ERRCODE = '22023';
  END IF;
  IF char_length(_name) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'Say what the item is, in up to 200 characters' USING ERRCODE = '22023';
  END IF;
  IF _details_clean IS NOT NULL AND char_length(_details_clean) > 500 THEN
    RAISE EXCEPTION 'Keep the details to 500 characters' USING ERRCODE = '22023';
  END IF;
  IF _inventory_location_id IS NOT NULL THEN
    SELECT * INTO _location FROM public.inventory_locations
    WHERE id = _inventory_location_id AND organization_id = _organization_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Inventory location not found' USING ERRCODE = 'P0002'; END IF;
    IF _location.kind <> 'storage' OR NOT _location.active THEN
      RAISE EXCEPTION 'Choose an active cabinet, shelf or other storage location' USING ERRCODE = '22023';
    END IF;
  END IF;
  _hash := encode(extensions.digest(concat_ws('|', _organization_id::text, coalesce(_inventory_location_id::text, ''),
    _name, coalesce(_details_clean, '')), 'sha256'), 'hex');

  -- Serialize requests per organization and name, so duplicates resolve cleanly.
  PERFORM pg_advisory_xact_lock(hashtextextended('medspend.inventory_item_request:' || _organization_id::text
    || ':' || lower(regexp_replace(_name, '\s+', ' ', 'g')), 0));

  SELECT * INTO _request FROM public.inventory_item_requests
  WHERE organization_id = _organization_id AND request_key = _key;
  IF FOUND THEN
    IF _request.request_hash <> _hash THEN
      RAISE EXCEPTION 'This request key was already used for a different request' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object('requestId', _request.id, 'status', _request.status, 'duplicate', false, 'replayed', true);
  END IF;

  SELECT * INTO _request FROM public.inventory_item_requests
  WHERE organization_id = _organization_id AND status = 'open'
    AND inventory_location_id IS NOT DISTINCT FROM _inventory_location_id
    AND normalized_name = lower(regexp_replace(_name, '\s+', ' ', 'g'));
  IF FOUND THEN
    RETURN jsonb_build_object('requestId', _request.id, 'status', _request.status, 'duplicate', true,
      'replayed', false, 'requestedAt', _request.created_at, 'requestedByMe', _request.requested_by = auth.uid());
  END IF;

  IF (SELECT count(*) FROM public.inventory_item_requests
      WHERE requested_by = auth.uid() AND created_at > now() - interval '1 hour') >= 20 THEN
    RAISE EXCEPTION 'You have sent 20 item requests in the last hour. Try again later.' USING ERRCODE = '55000';
  END IF;

  INSERT INTO public.inventory_item_requests
    (organization_id, inventory_location_id, requested_name, details, requested_by, request_key, request_hash)
  VALUES (_organization_id, _inventory_location_id, _name, _details_clean, auth.uid(), _key, _hash)
  RETURNING * INTO _request;
  IF _inventory_location_id IS NOT NULL THEN
    PERFORM public.inventory_location_event(_organization_id, _inventory_location_id, 'item_requested', NULL,
      jsonb_build_object('requestId', _request.id, 'requestedName', _name), _role);
  END IF;
  RETURN jsonb_build_object('requestId', _request.id, 'status', _request.status, 'duplicate', false, 'replayed', false);
END;
$function$;

CREATE FUNCTION public.list_inventory_item_requests(
  _organization_id uuid, _status text DEFAULT 'open', _limit integer DEFAULT 50,
  _before timestamp with time zone DEFAULT NULL)
RETURNS SETOF jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM public.inventory_assert_admin(_organization_id);
  IF _status IS NULL OR _status NOT IN ('open', 'added', 'declined', 'all') THEN
    RAISE EXCEPTION 'Choose open, added, declined or all' USING ERRCODE = '22023';
  END IF;
  IF _limit IS NULL OR _limit < 1 OR _limit > 50 THEN
    RAISE EXCEPTION 'Page size must be between 1 and 50' USING ERRCODE = '22023';
  END IF;
  RETURN QUERY
  SELECT jsonb_build_object('id', request.id, 'requestedName', request.requested_name, 'details', request.details,
    'status', request.status, 'inventoryLocationId', request.inventory_location_id,
    'locationPath', CASE WHEN request.inventory_location_id IS NULL THEN NULL
                         ELSE public.inventory_location_path(_organization_id, request.inventory_location_id) END,
    'requestedBy', request.requested_by, 'createdAt', request.created_at,
    'resolvedBy', request.resolved_by, 'resolvedAt', request.resolved_at, 'resolutionNote', request.resolution_note,
    'resolvedInventoryItemId', request.resolved_inventory_item_id,
    'resolvedItemName', (SELECT item.name FROM public.inventory_items item WHERE item.id = request.resolved_inventory_item_id))
  FROM public.inventory_item_requests request
  WHERE request.organization_id = _organization_id AND (_status = 'all' OR request.status = _status)
    AND (_before IS NULL OR request.created_at < _before)
  ORDER BY request.created_at DESC, request.id DESC
  LIMIT _limit;
END;
$function$;

-- Resolve a request: link an existing item (created first through the existing authorized
-- flows; nothing is created here), optionally adding it to the request's location; or decline.
CREATE FUNCTION public.resolve_inventory_item_request(
  _organization_id uuid, _request_id uuid, _outcome text, _inventory_item_id uuid, _add_to_location boolean,
  _note text, _request_key text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  _role public.org_role := public.inventory_assert_admin(_organization_id);
  _key text := btrim(coalesce(_request_key, ''));
  _note_clean text := nullif(btrim(coalesce(_note, '')), '');
  _request public.inventory_item_requests%ROWTYPE;
  _item public.inventory_items%ROWTYPE;
  _location public.inventory_locations%ROWTYPE;
  _assigned boolean := false;
BEGIN
  IF _key = '' OR char_length(_key) > 200 THEN
    RAISE EXCEPTION 'A request key is required' USING ERRCODE = '22023';
  END IF;
  IF _outcome IS NULL OR _outcome NOT IN ('added', 'declined') THEN
    RAISE EXCEPTION 'Choose added or declined' USING ERRCODE = '22023';
  END IF;
  IF _note_clean IS NOT NULL AND char_length(_note_clean) > 500 THEN
    RAISE EXCEPTION 'Keep the note to 500 characters' USING ERRCODE = '22023';
  END IF;

  IF _outcome = 'added' THEN
    SELECT * INTO _item FROM public.inventory_items
    WHERE id = _inventory_item_id AND organization_id = _organization_id FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose an item in your inventory' USING ERRCODE = 'P0002'; END IF;
    IF NOT _item.active THEN
      RAISE EXCEPTION '% is archived. Choose an active item.', _item.name USING ERRCODE = '55000';
    END IF;
  ELSIF _note_clean IS NULL THEN
    RAISE EXCEPTION 'Say why, so the person who asked knows' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO _request FROM public.inventory_item_requests
  WHERE id = _request_id AND organization_id = _organization_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item request not found' USING ERRCODE = 'P0002'; END IF;
  IF _request.status <> 'open' THEN
    IF _request.resolution_key = _key THEN
      RETURN jsonb_build_object('requestId', _request.id, 'status', _request.status, 'replayed', true);
    END IF;
    RAISE EXCEPTION 'This request was already resolved' USING ERRCODE = '55000';
  END IF;

  IF _outcome = 'added' AND coalesce(_add_to_location, false) AND _request.inventory_location_id IS NOT NULL THEN
    SELECT * INTO _location FROM public.inventory_locations
    WHERE id = _request.inventory_location_id FOR SHARE;
    IF _location.active AND _location.kind = 'storage' THEN
      _assigned := public.inventory_assign_location_item(_organization_id, _location.id, _item.id, 'manual', _role);
    END IF;
  END IF;

  UPDATE public.inventory_item_requests
  SET status = _outcome, resolved_inventory_item_id = CASE WHEN _outcome = 'added' THEN _item.id END,
      resolution_note = _note_clean, resolved_by = auth.uid(), resolved_at = now(), resolution_key = _key
  WHERE id = _request.id;
  IF _request.inventory_location_id IS NOT NULL THEN
    PERFORM public.inventory_location_event(_organization_id, _request.inventory_location_id, 'item_request_resolved',
      CASE WHEN _outcome = 'added' THEN _item.id END,
      jsonb_build_object('requestId', _request.id, 'outcome', _outcome, 'assigned', _assigned), _role);
  END IF;
  RETURN jsonb_build_object('requestId', _request.id, 'status', _outcome, 'assigned', _assigned, 'replayed', false);
END;
$function$;

-- ===========================================================================================
-- 17. Backfill. Writes no ledger row and changes no quantity or existing version.
-- ===========================================================================================

DO $backfill$
DECLARE
  _materialized integer;
BEGIN
  PERFORM set_config('medspend.location_registry', 'on', true);
  -- Every storage pair the 7A.2 rule counted becomes an assignment: the countable set is unchanged.
  INSERT INTO public.inventory_location_items
    (organization_id, inventory_location_id, inventory_item_id, active, source, assigned_at, assigned_by)
  SELECT balance.organization_id, balance.inventory_location_id, balance.inventory_item_id, true, 'backfill',
    balance.created_at, NULL
  FROM public.inventory_location_balances balance
  JOIN public.inventory_locations location ON location.id = balance.inventory_location_id
  JOIN public.inventory_items item ON item.id = balance.inventory_item_id
  WHERE location.kind = 'storage' AND (item.active OR balance.quantity > 0);

  -- A rule implies an assignment (ADR §4). Pairs without a balance row get a zero row.
  PERFORM set_config('medspend.inventory_sync', 'on', true);
  INSERT INTO public.inventory_location_balances (organization_id, inventory_item_id, inventory_location_id, quantity)
  SELECT rule.organization_id, rule.inventory_item_id, rule.inventory_location_id, 0
  FROM public.inventory_replenishment_rules rule
  JOIN public.inventory_locations location ON location.id = rule.inventory_location_id
  JOIN public.inventory_items item ON item.id = rule.inventory_item_id
  WHERE location.kind = 'storage' AND item.active
  ON CONFLICT (inventory_item_id, inventory_location_id) DO NOTHING;
  GET DIAGNOSTICS _materialized = ROW_COUNT;
  -- Gains already waiting for review meet the same rule. When their Unassigned stock last went
  -- down was not recorded, so its last change of any kind counts, a day later than recorded: that
  -- also covers a move made while the count page was open. At worst this is one more recount.
  UPDATE public.inventory_location_balances balance
  SET last_decreased_at = LEAST(balance.updated_at + interval '24 hours', clock_timestamp())
  FROM public.inventory_locations location
  WHERE location.id = balance.inventory_location_id AND location.kind = 'unassigned'
    AND EXISTS (SELECT 1 FROM public.inventory_count_line_evaluations waiting
                WHERE waiting.inventory_item_id = balance.inventory_item_id AND waiting.outcome = 'held' AND waiting.delta > 0
                  AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions decided WHERE decided.evaluation_id = waiting.id));
  PERFORM set_config('medspend.inventory_sync', 'off', true);
  PERFORM set_config('phase7g1.materialized', _materialized::text, true);

  INSERT INTO public.inventory_location_items
    (organization_id, inventory_location_id, inventory_item_id, active, source, assigned_at, assigned_by)
  SELECT rule.organization_id, rule.inventory_location_id, rule.inventory_item_id, true, 'rule', rule.created_at, NULL
  FROM public.inventory_replenishment_rules rule
  JOIN public.inventory_locations location ON location.id = rule.inventory_location_id
  JOIN public.inventory_items item ON item.id = rule.inventory_item_id
  WHERE location.kind = 'storage' AND item.active
  ON CONFLICT (inventory_location_id, inventory_item_id) DO NOTHING;
  PERFORM set_config('medspend.location_registry', 'off', true);
END
$backfill$;

-- ===========================================================================================
-- 18. Privileges. Supabase grants EXECUTE on new functions to client roles by default.
-- ===========================================================================================

DO $grants$
DECLARE
  _function regprocedure;
BEGIN
  -- Internal: never client-callable.
  FOREACH _function IN ARRAY ARRAY[
    'public.tg_guard_inventory_location_tree()', 'public.tg_guard_inventory_location_item()',
    'public.tg_guard_inventory_location_event()', 'public.tg_guard_inventory_item_request()',
    'public.tg_guard_inventory_count_gain()', 'public.tg_check_inventory_count_gain_decision()',
    'public.tg_stamp_inventory_balance_decrease()', 'public.tg_record_removed_inventory_receipt()', 'public.inventory_count_gain_recount(uuid, integer)',
    'public.inventory_assert_member(uuid)', 'public.inventory_assert_admin(uuid)',
    'public.inventory_lock_location_tree(uuid)', 'public.inventory_location_path(uuid, uuid)',
    'public.inventory_unassigned_quantity(uuid, uuid)', 'public.inventory_unassigned_left_at(uuid, uuid)',
    'public.inventory_count_gains_moved(uuid, uuid, jsonb, boolean)',
    'public.inventory_uncounted_receivers(uuid, uuid, uuid, timestamptz, timestamptz)',
    'public.inventory_item_history(uuid, uuid, timestamptz, timestamptz)',
    'public.inventory_open_loss_places(uuid, uuid, uuid, timestamptz)',
    'public.inventory_place_names(uuid, uuid[])', 'public.inventory_linkable_losses(uuid, uuid, uuid)',
    'public.inventory_recorded_elsewhere(uuid, uuid, uuid)',
    'public.inventory_count_entry_needed(uuid, uuid, uuid, timestamptz)',
    'public.inventory_count_confirmation(uuid, uuid, uuid, numeric, jsonb, timestamptz)',
    'public.tg_guard_inventory_count_relocation()',
    'public.inventory_location_event(uuid, uuid, text, uuid, jsonb, public.org_role)',
    'public.inventory_assign_location_item(uuid, uuid, uuid, text, public.org_role)',
    'public.inventory_transfer_internal(uuid, uuid, uuid, uuid, numeric, text, text, public.org_role)']::regprocedure[]
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', _function);
  END LOOP;
  -- Client RPCs: signed-in members (each checks its own role).
  FOREACH _function IN ARRAY ARRAY[
    'public.create_inventory_location(uuid, text, text, uuid, text, text)',
    'public.update_inventory_location_details(uuid, uuid, text, text, text)',
    'public.set_inventory_location_parent(uuid, uuid, uuid)',
    'public.archive_inventory_location(uuid, uuid, uuid, text)',
    'public.assign_inventory_location_items(uuid, uuid, uuid[])',
    'public.unassign_inventory_location_item(uuid, uuid, uuid, boolean)',
    'public.put_away_inventory_stock(uuid, uuid, uuid, numeric, text)',
    'public.list_inventory_location_tree(uuid, boolean)',
    'public.get_inventory_location_home(uuid, uuid)',
    'public.search_inventory_stock(uuid, text, uuid, boolean, integer, integer)',
    'public.list_inventory_location_events(uuid, uuid, integer, timestamptz)',
    'public.request_inventory_item(uuid, uuid, text, text, text)',
    'public.list_inventory_item_requests(uuid, text, integer, timestamptz)',
    'public.resolve_inventory_item_request(uuid, uuid, text, uuid, boolean, text, text)',
    'public.approve_inventory_count_lines_as_additional(uuid, uuid[], text, boolean, text, jsonb)',
    'public.reconcile_inventory_count_lines(uuid, uuid[], uuid[], text, boolean, text, jsonb)',
    'public.list_inventory_count_relocations(uuid, integer, timestamptz)',
    'public.list_inventory_count_gain_checks(uuid, uuid[])',
    'public.list_inventory_additional_stock_approvals(uuid, integer, timestamptz)']::regprocedure[]
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', _function);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', _function);
  END LOOP;
END
$grants$;

COMMENT ON TABLE public.inventory_location_items IS
  'Phase 7G.1: which products belong at which storage location. Assigning creates a zero balance row, never stock.';
COMMENT ON TABLE public.inventory_location_events IS
  'Phase 7G.1: append-only setup history of a location (create, rename, move, archive, assign, labels, rules, put-away).';
COMMENT ON TABLE public.inventory_item_requests IS
  'Phase 7G.1 (G1-D11): Staff "Can''t find it?" requests. Not a procurement record; creates no item, stock or purchasing row.';
COMMENT ON COLUMN public.inventory_location_balances.last_decreased_at IS
  'Phase 7G.1 (G1-D9): when this balance last went down, by any path. For Unassigned: a gain counted from a page opened before it needs a recount.';
COMMENT ON COLUMN public.inventory_count_line_decisions.unassigned_quantity IS
  'Phase 7G.1 (G1-D9): the item''s Unassigned balance when a gain was approved.';
COMMENT ON COLUMN public.inventory_count_line_decisions.additional_stock_acknowledged IS
  'Phase 7G.1 (G1-D9): approved as genuinely additional stock while the item had stock in Unassigned or was recorded elsewhere.';
COMMENT ON COLUMN public.inventory_count_line_decisions.recorded_elsewhere IS
  'Phase 7G.1 (R-3): where else the item was recorded, or recently counted short, when a gain was approved.';
COMMENT ON COLUMN public.inventory_count_line_evaluations.quantity_confirmed IS
  'Phase 7G.1 (R-4): true = the counter stated the number; false = asked to and did not; null = ordinary unchanged line. An attestation, not proof.';
COMMENT ON TABLE public.inventory_count_relocations IS
  'Phase 7G.1 (R-5): append-only. A counted gain matched by an administrator to the counted loss of the same stock at another place.';
COMMENT ON FUNCTION public.inventory_count_review_evaluate(uuid, uuid, uuid, numeric, numeric, timestamptz) IS
  'count-review-v2 (Phase 7G.1): count-review-v1 plus rules U and M. The one implementation of the count rules.';

-- ===========================================================================================
-- 19. Postcheck: abort the whole migration if anything is off.
-- ===========================================================================================

DO $postcheck$
DECLARE
  _function regprocedure;
  _definition text;
  _post_countable text;
BEGIN
  -- Pairs that existed only as a rule are the only additions (source 'rule'), each with a new
  -- zero balance row. Everything else is compared exactly.
  IF (SELECT count(*) FROM public.inventory_location_items WHERE source = 'rule') <> current_setting('phase7g1.materialized')::bigint
     OR EXISTS (SELECT 1 FROM public.inventory_location_items added
                LEFT JOIN public.inventory_location_balances balance
                  ON balance.inventory_item_id = added.inventory_item_id
                 AND balance.inventory_location_id = added.inventory_location_id
                WHERE added.source = 'rule' AND (balance.quantity IS DISTINCT FROM 0 OR balance.version IS DISTINCT FROM 1)) THEN
    RAISE EXCEPTION 'Phase 7G.1 postcheck: unexpected balance rows for rules';
  END IF;
  -- Backfill reproduces the countable set exactly.
  SELECT coalesce(md5(string_agg(location.id::text || ':' || countable.inventory_item_id::text, ','
                 ORDER BY location.id, countable.inventory_item_id)), '')
  INTO _post_countable
  FROM public.inventory_locations location
  CROSS JOIN LATERAL public.inventory_countable_balances(location.organization_id, location.id) countable
  WHERE location.kind = 'storage'
    AND NOT EXISTS (SELECT 1 FROM public.inventory_location_items added
                    WHERE added.source = 'rule' AND added.inventory_location_id = location.id
                      AND added.inventory_item_id = countable.inventory_item_id);
  IF _post_countable IS DISTINCT FROM current_setting('phase7g1.pre_countable') THEN
    RAISE EXCEPTION 'Phase 7G.1 postcheck: the countable set changed';
  END IF;

  -- No ledger row, quantity or existing version changed.
  IF current_setting('phase7g1.pre_ledger') IS DISTINCT FROM concat_ws('|',
      (SELECT count(*) FROM public.inventory_adjustments), (SELECT count(*) FROM public.inventory_transfers),
      (SELECT md5(coalesce(string_agg(id::text || ':' || quantity::text, ',' ORDER BY id), '')) FROM public.inventory_items),
      (SELECT md5(coalesce(string_agg(inventory_item_id::text || inventory_location_id::text || ':' || quantity::text || ':' || version::text, ','
                  ORDER BY inventory_item_id, inventory_location_id), '')) FROM public.inventory_location_balances balance
        WHERE NOT EXISTS (SELECT 1 FROM public.inventory_location_items added
                          WHERE added.source = 'rule' AND added.inventory_item_id = balance.inventory_item_id
                            AND added.inventory_location_id = balance.inventory_location_id))) THEN
    RAISE EXCEPTION 'Phase 7G.1 postcheck: ledger, quantities or versions changed';
  END IF;

  -- Count-review v2: exactly the literal changed.
  FOREACH _function IN ARRAY ARRAY[
    'public.inventory_count_submit(uuid, uuid, jsonb, text, jsonb, boolean)'::regprocedure,
    'public.preview_inventory_count(uuid, uuid, jsonb)'::regprocedure]
  LOOP
    _definition := pg_get_functiondef(_function);
    IF position('count-review-v1' IN _definition) > 0
       OR (length(_definition) - length(replace(_definition, '''count-review-v2''', ''))) / length('''count-review-v2''') <> 1 THEN
      RAISE EXCEPTION 'Phase 7G.1 postcheck: % rule version literal', _function;
    END IF;
  END LOOP;

  -- Every new or replaced function is SECURITY DEFINER (triggers on guarded tables aside) and
  -- none is callable by anon.
  IF EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('create_inventory_location', 'update_inventory_location_details', 'set_inventory_location_parent',
        'archive_inventory_location', 'assign_inventory_location_items', 'unassign_inventory_location_item',
        'put_away_inventory_stock', 'list_inventory_location_tree', 'get_inventory_location_home',
        'search_inventory_stock', 'list_inventory_location_events', 'request_inventory_item',
        'list_inventory_item_requests', 'resolve_inventory_item_request',
        'approve_inventory_count_lines_as_additional', 'list_inventory_additional_stock_approvals',
        'list_inventory_count_gain_checks', 'inventory_count_gain_recount',
        'inventory_count_gains_moved', 'inventory_uncounted_receivers', 'inventory_unassigned_left_at',
        'inventory_item_history', 'inventory_open_loss_places', 'inventory_place_names', 'inventory_linkable_losses',
        'inventory_recorded_elsewhere', 'inventory_count_entry_needed', 'inventory_count_confirmation',
        'reconcile_inventory_count_lines', 'list_inventory_count_relocations', 'decide_inventory_count_lines',
        'get_inventory_count_location', 'inventory_count_submit', 'preview_inventory_count',
        'inventory_transfer_internal', 'inventory_assign_location_item', 'inventory_location_event',
        'move_inventory_stock', 'issue_inventory_location_label', 'revoke_inventory_location_labels',
        'replace_inventory_location_labels', 'set_inventory_replenishment_rule',
        'set_inventory_replenishment_rule_enabled', 'inventory_count_review_evaluate')
      AND (NOT p.prosecdef OR has_function_privilege('anon', p.oid, 'EXECUTE'))) THEN
    RAISE EXCEPTION 'Phase 7G.1 postcheck: unexpected security or anon access on a function';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('inventory_transfer_internal', 'inventory_assign_location_item', 'inventory_location_event',
        'inventory_assert_member', 'inventory_assert_admin', 'inventory_lock_location_tree',
        'inventory_location_path', 'inventory_unassigned_quantity', 'inventory_countable_balances',
        'inventory_count_gain_recount', 'inventory_count_gains_moved', 'inventory_uncounted_receivers',
        'inventory_item_history', 'inventory_open_loss_places', 'inventory_place_names', 'inventory_linkable_losses',
        'inventory_recorded_elsewhere', 'inventory_count_entry_needed', 'inventory_count_confirmation',
        'inventory_unassigned_left_at')
      AND has_function_privilege('authenticated', p.oid, 'EXECUTE')) THEN
    RAISE EXCEPTION 'Phase 7G.1 postcheck: an internal function is client-callable';
  END IF;
  IF EXISTS (
    SELECT 1 FROM unnest(ARRAY['public.inventory_location_items', 'public.inventory_location_events',
                               'public.inventory_item_requests', 'public.inventory_count_relocations']::regclass[]) relation,
                  unnest(ARRAY['anon', 'authenticated']) grantee,
                  unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) privilege
    WHERE has_table_privilege(grantee, relation, privilege)) THEN
    RAISE EXCEPTION 'Phase 7G.1 postcheck: a client role has a privilege on a new table';
  END IF;
  -- The service role reads them only, as for the 7G.4 review tables (TRUNCATE would bypass the
  -- append-only triggers).
  IF EXISTS (
    SELECT 1 FROM unnest(ARRAY['public.inventory_location_items', 'public.inventory_location_events',
                               'public.inventory_item_requests', 'public.inventory_count_relocations']::regclass[]) relation,
                  unnest(ARRAY['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) privilege
    WHERE has_table_privilege('service_role', relation, privilege)
       OR NOT has_table_privilege('service_role', relation, 'SELECT')) THEN
    RAISE EXCEPTION 'Phase 7G.1 postcheck: unexpected service role privileges on a new table';
  END IF;
  -- Clients still cannot write the ledger or the review tables directly.
  IF has_table_privilege('authenticated', 'public.inventory_adjustments', 'INSERT')
     OR has_table_privilege('authenticated', 'public.inventory_count_line_decisions', 'INSERT')
     OR has_table_privilege('authenticated', 'public.inventory_count_line_evaluations', 'INSERT') THEN
    RAISE EXCEPTION 'Phase 7G.1 postcheck: a client role can write the ledger';
  END IF;
END
$postcheck$;

COMMIT;
