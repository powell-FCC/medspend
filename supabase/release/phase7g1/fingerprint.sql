-- Phase 7G.1 release fingerprint: one read-only SELECT, safe to paste into the Supabase SQL
-- Editor or run with psql. precheck.sql and postcheck.sql end with this exact statement
-- (tests/phase7g1-release-files.test.ts keeps the copies identical). Every row is
-- (section, key, value) so outputs can be diffed line by line. It runs before the migration
-- too: objects that do not exist yet read as 'absent' or are simply not listed, and every
-- query of a 7G.1 table or column goes through query_to_xml so it parses before they exist.

SELECT section, key, value FROM (
  -- Every inventory, count, receiving, removal and role function, keyed by its full signature
  -- (create_inventory_location gains an overload): body hash, SECURITY DEFINER, who may execute.
  SELECT 1 AS ord, 'function' AS section, p.oid::regprocedure::text AS key,
    md5(pg_get_functiondef(p.oid)) || ' secdef=' || p.prosecdef
      || ' authenticated=' || has_function_privilege('authenticated', p.oid, 'EXECUTE')
      || ' anon=' || has_function_privilege('anon', p.oid, 'EXECUTE')
      || ' service_role=' || has_function_privilege('service_role', p.oid, 'EXECUTE')
      || ' public=' || EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) acl
                               WHERE acl.grantee = 0 AND acl.privilege_type = 'EXECUTE') AS value
  FROM pg_proc p
  WHERE p.pronamespace = 'public'::regnamespace AND p.prokind = 'f'
    AND (p.proname ~ '(inventory|count|transfer|receiv|replenish|stock|location|adjust)'
         OR p.proname IN ('remove_posted_financial_document', 'delete_invoice_permanently',
                          'post_reviewed_invoice', 'list_organization_member_identities',
                          'has_org_role', 'is_org_admin', 'is_org_member', 'tg_set_updated_at'))

  UNION ALL
  SELECT 2, 'overloads', fn.name, count(p.oid)::text
  FROM (VALUES ('create_inventory_location'), ('update_inventory_location'),
               ('update_inventory_location_details'), ('set_inventory_location_parent'),
               ('set_inventory_location_active'), ('archive_inventory_location'),
               ('assign_inventory_location_items'), ('unassign_inventory_location_item'),
               ('put_away_inventory_stock'), ('move_inventory_stock'),
               ('issue_inventory_location_label'), ('revoke_inventory_location_labels'),
               ('replace_inventory_location_labels'), ('resolve_inventory_count_label'),
               ('list_inventory_location_count_status'), ('set_inventory_replenishment_rule'),
               ('set_inventory_replenishment_rule_enabled'), ('list_inventory_location_tree'),
               ('get_inventory_location_home'), ('search_inventory_stock'),
               ('list_inventory_location_events'), ('request_inventory_item'),
               ('list_inventory_item_requests'), ('resolve_inventory_item_request'),
               ('approve_inventory_count_lines_as_additional'),
               ('list_inventory_additional_stock_approvals'), ('inventory_count_submit'),
               ('list_inventory_count_gain_checks'), ('inventory_count_gain_recount'),
               ('inventory_count_gains_moved'), ('inventory_uncounted_receivers'),
               ('inventory_item_history'), ('inventory_blocking_losses'), ('inventory_open_loss_places'), ('inventory_linkable_losses'),
               ('inventory_recorded_elsewhere'), ('inventory_place_names'),
               ('inventory_count_entry_needed'), ('inventory_count_confirmation'),
               ('reconcile_inventory_count_lines'), ('list_inventory_count_relocations'),
               ('inventory_unassigned_left_at'), ('get_inventory_count_location'),
               ('preview_inventory_count'), ('inventory_count_review_evaluate'),
               ('inventory_countable_balances'), ('submit_inventory_count'),
               ('decide_inventory_count_lines'), ('get_inventory_overview')) AS fn(name)
  LEFT JOIN pg_proc p ON p.proname = fn.name AND p.pronamespace = 'public'::regnamespace
  GROUP BY fn.name

  UNION ALL
  SELECT 3, 'setting', 'server_version_num', CASE WHEN current_setting('server_version_num')::integer >= 150000 THEN '>=150000' ELSE current_setting('server_version_num') END

  -- Inventory and the tables counts depend on: columns and RLS, policies, client grants.
  UNION ALL
  SELECT 4, 'table', c.relname,
    (SELECT md5(string_agg(a.attname || ':' || format_type(a.atttypid, a.atttypmod) || ':' || a.attnotnull, ',' ORDER BY a.attnum))
     FROM pg_attribute a WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped)
      || ' rls=' || c.relrowsecurity
  FROM pg_class c
  WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r'
    AND (c.relname LIKE 'inventory\_%' OR c.relname IN ('organizations', 'organization_memberships', 'profiles',
      'supply_request_receipts', 'financial_document_removals', 'invoices', 'invoice_items'))
  UNION ALL
  SELECT 4, 'policies', c.relname,
    coalesce((SELECT string_agg(policyname || ':' || cmd || ':' || array_to_string(roles, '+') || ':' || md5(coalesce(qual, '') || '|' || coalesce(with_check, '')), ',' ORDER BY policyname)
              FROM pg_policies WHERE schemaname = 'public' AND tablename = c.relname), 'none')
  FROM pg_class c
  WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r'
    AND (c.relname LIKE 'inventory\_%' OR c.relname IN ('organizations', 'organization_memberships', 'profiles',
      'supply_request_receipts', 'financial_document_removals', 'invoices', 'invoice_items'))
  UNION ALL
  SELECT 4, 'grants', c.relname,
    coalesce((SELECT string_agg(grantee || '=' || privileges, ';' ORDER BY grantee) FROM (
                SELECT grantee, string_agg(privilege_type, ',' ORDER BY privilege_type) AS privileges
                FROM information_schema.role_table_grants
                WHERE table_schema = 'public' AND table_name = c.relname
                  AND grantee IN ('anon', 'authenticated', 'service_role', 'PUBLIC')
                GROUP BY grantee) g), 'none')
  FROM pg_class c
  WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r'
    AND (c.relname LIKE 'inventory\_%' OR c.relname IN ('organizations', 'organization_memberships', 'profiles',
      'supply_request_receipts', 'financial_document_removals', 'invoices', 'invoice_items'))

  -- Indexes, constraints and triggers on those tables.
  UNION ALL
  SELECT 5, 'index', c.relname, md5(pg_get_indexdef(ix.indexrelid)) || ' valid=' || ix.indisvalid
  FROM pg_index ix JOIN pg_class c ON c.oid = ix.indexrelid JOIN pg_class t ON t.oid = ix.indrelid
  WHERE t.relnamespace = 'public'::regnamespace
    AND (t.relname LIKE 'inventory\_%' OR t.relname IN ('organizations', 'organization_memberships', 'profiles',
      'supply_request_receipts', 'financial_document_removals', 'invoices', 'invoice_items'))
  UNION ALL
  SELECT 5, 'constraint', t.relname || '.' || con.conname,
    con.contype::text || ' ' || md5(pg_get_constraintdef(con.oid)) || ' validated=' || con.convalidated
  FROM pg_constraint con JOIN pg_class t ON t.oid = con.conrelid
  WHERE t.relnamespace = 'public'::regnamespace
    AND (t.relname LIKE 'inventory\_%' OR t.relname IN ('organizations', 'organization_memberships', 'profiles',
      'supply_request_receipts', 'financial_document_removals', 'invoices', 'invoice_items'))
    AND con.contype <> 'n' -- NOT NULL: listed only from PostgreSQL 18 on; the table rows cover it
  UNION ALL
  SELECT 6, 'trigger', c.relname || '.' || tg.tgname, md5(pg_get_triggerdef(tg.oid)) || ' enabled=' || tg.tgenabled::text
  FROM pg_trigger tg JOIN pg_class c ON c.oid = tg.tgrelid
  WHERE c.relnamespace = 'public'::regnamespace AND NOT tg.tgisinternal
    AND (c.relname LIKE 'inventory\_%' OR c.relname IN ('organizations', 'organization_memberships', 'profiles',
      'supply_request_receipts', 'financial_document_removals', 'invoices', 'invoice_items'))

  -- Counts across public.
  UNION ALL
  SELECT 7, 'count', 'public functions', count(*)::text FROM pg_proc WHERE pronamespace = 'public'::regnamespace
  UNION ALL
  SELECT 7, 'count', 'public tables', count(*)::text FROM pg_tables WHERE schemaname = 'public'
  UNION ALL
  SELECT 7, 'count', 'public indexes', count(*)::text FROM pg_indexes WHERE schemaname = 'public'
  UNION ALL
  SELECT 7, 'count', 'public policies', count(*)::text FROM pg_policies WHERE schemaname = 'public'
  UNION ALL
  SELECT 7, 'count', 'public triggers', count(*)::text FROM pg_trigger tg JOIN pg_class c ON c.oid = tg.tgrelid
  WHERE c.relnamespace = 'public'::regnamespace AND NOT tg.tgisinternal

  -- Security: every client-callable public function that can change stock, directly or
  -- through any chain of public functions it calls: it writes a balance, an item, a ledger row
  -- or a transfer, or calls a function that does. Each must check the caller's role itself;
  -- tests/phase7g1-release-files.test.ts lists the reviewed set and the role each requires.
  -- (Trigger-mediated writes need a direct table write first; the table grants above pin that
  -- no client role has one.)
  UNION ALL
  SELECT 8, 'stock entry point', p.oid::regprocedure::text,
    'secdef=' || p.prosecdef || ' authenticated=' || has_function_privilege('authenticated', p.oid, 'EXECUTE')
      || ' anon=' || has_function_privilege('anon', p.oid, 'EXECUTE')
  FROM pg_proc p
  WHERE p.pronamespace = 'public'::regnamespace AND p.prokind = 'f'
    AND (has_function_privilege('authenticated', p.oid, 'EXECUTE') OR has_function_privilege('anon', p.oid, 'EXECUTE'))
    AND p.proname IN (
      WITH RECURSIVE writer(name) AS (
        SELECT w.proname FROM pg_proc w
        WHERE w.pronamespace = 'public'::regnamespace AND w.prokind = 'f'
          AND w.prosrc ~* '(update|insert\s+into|delete\s+from)\s+(public\.)?(inventory_location_balances|inventory_items|inventory_adjustments|inventory_transfers)\M'
        UNION
        SELECT c.proname FROM pg_proc c JOIN writer ON c.prosrc ~* ('\m' || writer.name || '\s*\(')
        WHERE c.pronamespace = 'public'::regnamespace AND c.prokind = 'f'
      )
      SELECT name FROM writer)

  -- Data: whole rows of every inventory, count, label, rule, receipt, removal and membership
  -- table, without the columns 7G.1 adds. The migration changes no existing row, so these are
  -- identical before and after, except inventory_location_balances when a Min/Target rule had no
  -- balance row (it gets a zero one). Real use between the two checks changes the matching lines.
  UNION ALL
  SELECT 9, 'rows', t.name || ' hash',
    CASE WHEN to_regclass('public.' || t.name) IS NULL THEN 'absent' ELSE
    coalesce((xpath('/row/h/text()', query_to_xml(format(
      'SELECT md5(string_agg(j, %L ORDER BY j)) AS h FROM (SELECT (to_jsonb(r) - %L::text[])::text AS j FROM public.%I r) s',
      ',', '{parent_id,location_type,created_by,archived_at,archived_by,unassigned_quantity,additional_stock_acknowledged,recorded_elsewhere,quantity_confirmed,last_decreased_at}', t.name), false, true, '')))[1]::text, 'empty') END
  FROM (VALUES
    ('inventory_items'), ('inventory_location_balances'), ('inventory_adjustments'), ('inventory_transfers'),
    ('inventory_locations'), ('inventory_location_labels'), ('inventory_count_sessions'), ('inventory_count_lines'),
    ('inventory_count_policies'), ('inventory_replenishment_rules'), ('supply_request_receipts'),
    ('financial_document_removals'), ('organizations'), ('organization_memberships'),
    ('inventory_count_line_evaluations'), ('inventory_count_line_decisions'),
    ('inventory_location_items'), ('inventory_location_events'), ('inventory_item_requests'),
    ('inventory_count_relocations')
  ) AS t(name)

  -- Integrity: each must read 0 (precheck and postcheck assert it). Review rows are checked
  -- once they exist; before the migration those read 'absent'.
  UNION ALL
  SELECT 10, 'integrity', 'negative location balances',
    (SELECT count(*) FROM public.inventory_location_balances WHERE quantity < 0)::text
  UNION ALL
  SELECT 10, 'integrity', 'negative item totals',
    (SELECT count(*) FROM public.inventory_items WHERE quantity < 0)::text
  UNION ALL
  SELECT 10, 'integrity', 'item totals differing from their balances',
    (SELECT count(*) FROM public.inventory_items i
     WHERE i.quantity <> coalesce((SELECT sum(b.quantity) FROM public.inventory_location_balances b
                                   WHERE b.inventory_item_id = i.id), 0)
       AND EXISTS (SELECT 1 FROM public.inventory_location_balances b WHERE b.inventory_item_id = i.id))::text
  UNION ALL
  SELECT 10, 'integrity', check_name,
    CASE WHEN to_regclass('public.inventory_count_line_decisions') IS NULL THEN 'absent' ELSE
      (xpath('/row/n/text()', query_to_xml(check_sql, false, true, '')))[1]::text END
  FROM (VALUES
    ('count lines since 7G.4 without an evaluation',
     'SELECT count(*) AS n FROM public.inventory_count_lines l JOIN public.inventory_count_sessions s ON s.id = l.count_session_id
       WHERE s.submitted_at >= (SELECT coalesce(min(e.submitted_at), ''infinity'') FROM public.inventory_count_line_evaluations e)
         AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_evaluations e WHERE e.count_line_id = l.id)'),
    ('held lines with a ledger row but no approval',
     'SELECT count(*) AS n FROM public.inventory_count_line_evaluations e
       WHERE e.outcome = ''held''
         AND EXISTS (SELECT 1 FROM public.inventory_adjustments a WHERE a.inventory_count_line_id = e.count_line_id)
         AND NOT EXISTS (SELECT 1 FROM public.inventory_count_line_decisions d
                         WHERE d.count_line_id = e.count_line_id AND d.decision = ''approved'')'),
    ('approvals without their ledger row',
     'SELECT count(*) AS n FROM public.inventory_count_line_decisions d
       WHERE d.decision = ''approved'' AND NOT EXISTS (SELECT 1 FROM public.inventory_adjustments a
         WHERE a.id = d.applied_adjustment_id AND a.inventory_count_line_id = d.count_line_id AND a.adjustment_amount = d.applied_delta)'),
    ('auto-applied lines without their ledger row',
     'SELECT count(*) AS n FROM public.inventory_count_line_evaluations e
       WHERE e.outcome = ''auto_applied'' AND NOT EXISTS (SELECT 1 FROM public.inventory_adjustments a
         WHERE a.id = e.applied_adjustment_id AND a.inventory_count_line_id = e.count_line_id)'),
    ('decisions on lines that were not held',
     'SELECT count(*) AS n FROM public.inventory_count_line_decisions d
       WHERE NOT EXISTS (SELECT 1 FROM public.inventory_count_line_evaluations e WHERE e.id = d.evaluation_id AND e.outcome = ''held'')'),
    ('self-approvals not flagged exceptional',
     'SELECT count(*) AS n FROM public.inventory_count_line_decisions d JOIN public.inventory_count_sessions s ON s.id = (
         SELECT e.count_session_id FROM public.inventory_count_line_evaluations e WHERE e.id = d.evaluation_id)
       WHERE d.decision = ''approved'' AND d.decided_by = s.counted_by AND NOT d.exceptional_self_approval')
  ) AS checks(check_name, check_sql)

  -- Location integrity, once 7G.1 exists.
  UNION ALL
  SELECT 10, 'integrity', check_name,
    CASE WHEN to_regclass('public.inventory_location_items') IS NULL THEN 'absent' ELSE
      (xpath('/row/n/text()', query_to_xml(check_sql, false, true, '')))[1]::text END
  FROM (VALUES
    ('stock at a storage location without an active assignment',
     'SELECT count(*) AS n FROM public.inventory_location_balances b JOIN public.inventory_locations l ON l.id = b.inventory_location_id
       WHERE l.kind = ''storage'' AND b.quantity > 0
         AND NOT EXISTS (SELECT 1 FROM public.inventory_location_items a WHERE a.inventory_location_id = b.inventory_location_id
                         AND a.inventory_item_id = b.inventory_item_id AND a.active)'),
    ('active assignments without a balance row',
     'SELECT count(*) AS n FROM public.inventory_location_items a WHERE a.active
         AND NOT EXISTS (SELECT 1 FROM public.inventory_location_balances b WHERE b.inventory_location_id = a.inventory_location_id
                         AND b.inventory_item_id = a.inventory_item_id)'),
    ('archived locations with stock',
     'SELECT count(*) AS n FROM public.inventory_location_balances b JOIN public.inventory_locations l ON l.id = b.inventory_location_id
       WHERE NOT l.active AND b.quantity > 0'),
    ('active locations inside an archived one',
     'SELECT count(*) AS n FROM public.inventory_locations c JOIN public.inventory_locations p ON p.id = c.parent_id
       WHERE c.active AND NOT p.active'),
    ('locations unreachable from a top level within 6 levels',
     'WITH RECURSIVE tree AS (SELECT id, 1 AS depth FROM public.inventory_locations WHERE parent_id IS NULL
        UNION ALL SELECT c.id, tree.depth + 1 FROM public.inventory_locations c JOIN tree ON c.parent_id = tree.id WHERE tree.depth < 6)
      SELECT (SELECT count(*) FROM public.inventory_locations) - (SELECT count(*) FROM tree) AS n'),
    ('gains approved over Unassigned stock without an acknowledgment',
     'SELECT count(*) AS n FROM public.inventory_count_line_decisions
       WHERE decision = ''approved'' AND applied_delta > 0 AND unassigned_quantity > 0 AND NOT additional_stock_acknowledged'),
    ('gains approved over stock recorded elsewhere without a match or an acknowledgment',
     'SELECT count(*) AS n FROM public.inventory_count_line_decisions d
       WHERE d.decision = ''approved'' AND d.applied_delta > 0 AND jsonb_array_length(d.recorded_elsewhere) > 0 AND NOT d.additional_stock_acknowledged
         AND NOT EXISTS (SELECT 1 FROM public.inventory_count_relocations r WHERE r.gain_count_line_id = d.count_line_id)'),
    ('counted losses matched for more than was missing',
     'SELECT count(*) AS n FROM (SELECT r.loss_count_line_id FROM public.inventory_count_relocations r
         JOIN public.inventory_count_line_evaluations e ON e.count_line_id = r.loss_count_line_id
         GROUP BY r.loss_count_line_id, e.delta HAVING sum(r.quantity) > -e.delta) over_matched'),
    ('matched gains not matched in full, or matched to a loss that was not applied',
     'SELECT count(*) AS n FROM (SELECT r.gain_count_line_id FROM public.inventory_count_relocations r
         JOIN public.inventory_count_line_evaluations e ON e.count_line_id = r.gain_count_line_id
         GROUP BY r.gain_count_line_id, e.delta
         HAVING sum(r.quantity) <> e.delta OR bool_or(NOT EXISTS (SELECT 1 FROM public.inventory_adjustments a
           WHERE a.inventory_count_line_id = r.loss_count_line_id))) unmatched')
  ) AS location_checks(check_name, check_sql)

  -- Review and setup state (informational). The migration writes no evaluation, decision, event
  -- or request; assignments are the backfill.
  UNION ALL
  SELECT 11, 'review', state_name,
    CASE WHEN to_regclass('public.inventory_count_line_decisions') IS NULL THEN 'absent' ELSE
      (xpath('/row/n/text()', query_to_xml(state_sql, false, true, '')))[1]::text END
  FROM (VALUES
    ('evaluations', 'SELECT count(*) AS n FROM public.inventory_count_line_evaluations'),
    ('held', 'SELECT count(*) AS n FROM public.inventory_count_line_evaluations WHERE outcome = ''held'''),
    ('decisions by kind', 'SELECT coalesce(string_agg(decision || ''='' || n, '' '' ORDER BY decision), ''none'') AS n
       FROM (SELECT decision || CASE WHEN exceptional_self_approval THEN ''(exceptional)'' ELSE '''' END AS decision, count(*) AS n
             FROM public.inventory_count_line_decisions GROUP BY 1) k'),
    ('evaluations by rule version', 'SELECT coalesce(string_agg(rule_version || ''='' || n, '' '' ORDER BY rule_version), ''none'') AS n
       FROM (SELECT rule_version, count(*) AS n FROM public.inventory_count_line_evaluations GROUP BY 1) v')
  ) AS states(state_name, state_sql)
  UNION ALL
  SELECT 12, 'setup', state_name,
    CASE WHEN to_regclass('public.inventory_location_items') IS NULL THEN 'absent' ELSE
      (xpath('/row/n/text()', query_to_xml(state_sql, false, true, '')))[1]::text END
  FROM (VALUES
    ('assignments by source', 'SELECT coalesce(string_agg(source || ''='' || n, '' '' ORDER BY source), ''none'') AS n
       FROM (SELECT source, count(*) AS n FROM public.inventory_location_items GROUP BY 1) a'),
    ('setup events', 'SELECT count(*) AS n FROM public.inventory_location_events'),
    ('item requests', 'SELECT count(*) AS n FROM public.inventory_item_requests'),
    ('gains matched to losses', 'SELECT count(*) AS n FROM public.inventory_count_relocations')
  ) AS setup_states(state_name, state_sql)
) fingerprint
ORDER BY ord, section, key;
