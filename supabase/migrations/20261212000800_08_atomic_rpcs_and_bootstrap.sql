-- =============================================================================
-- TIANAH EMPIRE — Migration 08: Atomic RPCs & Bootstrap ([R4]–[R23B])
-- Authoritative Spec: PHASE_2_STEP_4A_DATABASE_MIGRATION_REVIEW_V7_1.md (Sections 4.3 & 4.4)
-- Depends On: Migrations 01–06
-- Status: Authored SQL — NOT EXECUTED
-- =============================================================================

-- [R4] bootstrap_initial_admin() (service_role ONLY, one-time forever; Owner-approved Option A email verification)
CREATE UNIQUE INDEX IF NOT EXISTS uq_admin_audit_logs_single_bootstrap
  ON public.admin_audit_logs (action) WHERE action = 'admin.bootstrapped';

CREATE OR REPLACE FUNCTION public.bootstrap_initial_admin()
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, auth
AS $$
DECLARE
  v_owner_email constant text := 'seyontovisode2@gmail.com';
  v_jwt_role text := NULLIF(
    COALESCE(
      NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), ''),
      NULLIF(pg_catalog.current_setting('request.jwt.claims', true), '')::jsonb ->> 'role'
    ),
    ''
  );
  v_target_id uuid;
  v_email text;
  v_current_role text;
  v_match_count integer := 0;
  v_row record;
BEGIN
  IF NOT (
    v_jwt_role = 'service_role'
    OR (v_jwt_role IS NULL AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'bootstrap_initial_admin() requires service_role.' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('tianah_empire_bootstrap_initial_admin'));

  IF EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin')
     OR EXISTS (SELECT 1 FROM public.admin_audit_logs WHERE action = 'admin.bootstrapped') THEN
    RAISE EXCEPTION 'Initial administrator bootstrap already completed.' USING ERRCODE = '42501';
  END IF;

  FOR v_row IN
    SELECT u.id, pg_catalog.lower(pg_catalog.btrim(u.email)) AS norm_email, p.role AS profile_role
    FROM auth.users u
    JOIN public.profiles p ON p.id = u.id
    WHERE pg_catalog.lower(pg_catalog.btrim(u.email)) = v_owner_email
      AND u.email_confirmed_at IS NOT NULL
      AND u.deleted_at IS NULL
      AND COALESCE(u.is_anonymous, false) = false
      AND (u.banned_until IS NULL OR u.banned_until <= pg_catalog.now())
    ORDER BY u.id ASC
    FOR UPDATE OF p
  LOOP
    v_match_count := v_match_count + 1;
    v_target_id := v_row.id;
    v_email := v_row.norm_email;
    v_current_role := v_row.profile_role;
  END LOOP;

  IF v_match_count = 0 OR v_target_id IS NULL THEN
    RAISE EXCEPTION 'Verified initial admin account not found.' USING ERRCODE = 'P0002';
  END IF;
  IF v_match_count > 1 THEN
    RAISE EXCEPTION 'Ambiguous verified initial admin account match.' USING ERRCODE = 'P0001';
  END IF;
  IF v_current_role IS DISTINCT FROM 'customer' THEN
    RAISE EXCEPTION 'Initial admin target profile is not eligible for bootstrap.' USING ERRCODE = '42501';
  END IF;

  UPDATE public.profiles
  SET role = 'admin',
      email = v_email,
      updated_at = pg_catalog.now()
  WHERE id = v_target_id
    AND role = 'customer';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Initial admin target profile update rejected.' USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (
    v_target_id,
    'admin.bootstrapped',
    'profiles',
    v_target_id,
    pg_catalog.jsonb_build_object(
      'from_role', v_current_role,
      'to_role', 'admin',
      'verification_method', 'confirmed_owner_auth_email'
    )
  );

  RETURN v_target_id;
END;
$$;
REVOKE ALL ON FUNCTION public.bootstrap_initial_admin() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bootstrap_initial_admin() TO service_role;

-- [R5] grant_admin_role(uuid, text)
CREATE OR REPLACE FUNCTION public.grant_admin_role(p_target_profile_id uuid, p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_actor_id uuid := auth.uid();
  v_target public.profiles%ROWTYPE;
BEGIN
  IF v_actor_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only verified administrators may grant admin roles.' USING ERRCODE = '42501';
  END IF;
  IF pg_catalog.btrim(COALESCE(p_reason, '')) = '' THEN
    RAISE EXCEPTION 'Audit reason is required.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_target FROM public.profiles WHERE id = p_target_profile_id FOR UPDATE;
  IF v_target.id IS NULL THEN RAISE EXCEPTION 'Target profile not found.' USING ERRCODE = 'P0002'; END IF;

  IF v_target.role <> 'admin' THEN
    UPDATE public.profiles SET role = 'admin', updated_at = pg_catalog.now() WHERE id = p_target_profile_id;
    INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
    VALUES (v_actor_id, 'admin.role_granted', 'profiles', p_target_profile_id,
      pg_catalog.jsonb_build_object('from_role', v_target.role, 'to_role', 'admin', 'reason', p_reason));
  END IF;
  RETURN p_target_profile_id;
END;
$$;
REVOKE ALL ON FUNCTION public.grant_admin_role(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.grant_admin_role(uuid, text) TO authenticated, service_role;

-- [R6-INTERNAL] _sweep_expired_reservations_locked(uuid[], uuid[], timestamptz)
CREATE OR REPLACE FUNCTION public._sweep_expired_reservations_locked(
  p_expired_order_ids uuid[],
  p_all_lock_pids uuid[],
  p_now timestamptz
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_exp_order public.orders%ROWTYPE;
BEGIN
  IF p_expired_order_ids IS NULL OR pg_catalog.array_length(p_expired_order_ids, 1) IS NULL THEN
    RETURN;
  END IF;

  FOR v_exp_order IN
    SELECT * FROM public.orders WHERE id = ANY(p_expired_order_ids) ORDER BY id ASC FOR UPDATE
  LOOP
    IF v_exp_order.status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending') THEN
      UPDATE public.orders SET status = 'expired', expired_at = p_now, updated_at = p_now WHERE id = v_exp_order.id;
      UPDATE public.agreements SET status = 'expired', updated_at = p_now
      WHERE order_id = v_exp_order.id AND status IN ('pending_customer_confirmation', 'confirmed', 'declined');
      INSERT INTO public.communication_logs (order_id, channel, event_type, summary)
      VALUES (v_exp_order.id, 'website_portal', 'reservation_expired', '24-hour reservation expired automatically.');
    END IF;

    UPDATE public.inventory_reservations
    SET status = 'expired', expired_at = p_now, resolved_at = p_now, expiry_notified_at = p_now
    WHERE id IN (
      SELECT r.id FROM public.inventory_reservations r
      WHERE r.order_id = v_exp_order.id AND r.status = 'held'
      ORDER BY r.product_id ASC, r.id ASC FOR UPDATE
    );
  END LOOP;

  UPDATE public.products p
  SET status = 'active', updated_at = p_now
  WHERE p.id = ANY(p_all_lock_pids) AND p.is_one_of_one = true AND p.status = 'reserved' AND p.stock_quantity > 0
    AND NOT EXISTS (
      SELECT 1 FROM public.inventory_reservations r
      WHERE r.product_id = p.id AND r.status = 'held' AND r.expires_at > p_now
    );
END;
$$;
REVOKE ALL ON FUNCTION public._sweep_expired_reservations_locked(uuid[], uuid[], timestamptz) FROM PUBLIC, anon, authenticated;

-- [R6A-CORE] _create_whatsapp_enquiry_core(...)
-- V7: Rejects any product whose effective sales workflow is 'reservation_hold' AND blocks active holds.
CREATE OR REPLACE FUNCTION public._create_whatsapp_enquiry_core(
  p_enquiry_number text,
  p_customer_id uuid,
  p_customer_name text,
  p_customer_whatsapp text,
  p_customer_email text,
  p_notification_preference text,
  p_customer_notes text,
  p_items jsonb
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_enquiry_id uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
  v_requested_pids uuid[];
  v_expired_order_ids uuid[];
  v_all_lock_pids uuid[];
  v_pid uuid;
  v_item record;
  v_product public.products%ROWTYPE;
  v_eff_workflow text;
  v_held_qty integer;
  v_available_qty integer;
  v_indicative_total integer := 0;
  v_first_title text := '';
BEGIN
  IF p_items IS NULL OR pg_catalog.jsonb_typeof(p_items) <> 'array' OR pg_catalog.jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'At least one enquiry item is required.' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'enquiry_rpc', true);

  SELECT ARRAY(SELECT DISTINCT (elem ->> 'product_id')::uuid FROM pg_catalog.jsonb_array_elements(p_items) AS elem)
  INTO v_requested_pids;

  SELECT ARRAY(
    SELECT DISTINCT r.order_id FROM public.inventory_reservations r
    WHERE r.product_id = ANY(v_requested_pids) AND r.status = 'held' AND r.expires_at <= v_now
  ) INTO v_expired_order_ids;

  SELECT ARRAY(
    SELECT DISTINCT pid FROM (
      SELECT unnest(v_requested_pids) AS pid
      UNION
      SELECT r.product_id AS pid FROM public.inventory_reservations r
      WHERE v_expired_order_ids IS NOT NULL AND r.order_id = ANY(v_expired_order_ids) AND r.status = 'held'
    ) u ORDER BY pid ASC
  ) INTO v_all_lock_pids;

  FOREACH v_pid IN ARRAY v_all_lock_pids LOOP
    PERFORM 1 FROM public.products WHERE id = v_pid FOR UPDATE;
  END LOOP;

  PERFORM public._sweep_expired_reservations_locked(v_expired_order_ids, v_all_lock_pids, v_now);

  INSERT INTO public.enquiries (
    id, enquiry_number, customer_id, customer_name, customer_whatsapp, customer_email,
    notification_preference, indicative_total_minor, status, customer_notes, created_at, updated_at
  ) VALUES (
    v_enquiry_id, p_enquiry_number, p_customer_id, p_customer_name, p_customer_whatsapp, p_customer_email,
    p_notification_preference, 1, 'initiated', p_customer_notes, v_now, v_now
  );

  FOR v_item IN
    SELECT (elem ->> 'product_id')::uuid AS product_id, SUM((elem ->> 'quantity')::integer)::integer AS quantity
    FROM pg_catalog.jsonb_array_elements(p_items) AS elem
    GROUP BY (elem ->> 'product_id')::uuid ORDER BY (elem ->> 'product_id')::uuid ASC
  LOOP
    SELECT * INTO v_product FROM public.products WHERE id = v_item.product_id;
    IF v_product.id IS NULL OR v_product.status IN ('draft', 'sold', 'archived') OR v_product.stock_quantity <= 0 THEN
      RAISE EXCEPTION 'Product % is not available for enquiry.', v_item.product_id USING ERRCODE = 'P0001';
    END IF;

    v_eff_workflow := public.resolve_product_sales_workflow(v_product.sales_workflow_override, v_product.category_id);
    IF v_eff_workflow <> 'whatsapp_enquiry' THEN
      RAISE EXCEPTION 'Product % requires 24-hour reservation checkout (%), not WhatsApp enquiry.',
        v_product.title, v_eff_workflow USING ERRCODE = 'P0001';
    END IF;

    SELECT COALESCE(pg_catalog.sum(r.quantity), 0)::integer INTO v_held_qty
    FROM public.inventory_reservations r
    WHERE r.product_id = v_product.id AND r.status = 'held' AND r.expires_at > v_now;

    v_available_qty := v_product.stock_quantity - v_held_qty;
    IF v_product.status = 'reserved' OR v_available_qty < v_item.quantity OR v_item.quantity <= 0 THEN
      RAISE EXCEPTION 'Product % is currently reserved under an active hold or lacks unreserved stock (% available).',
        v_product.title, GREATEST(v_available_qty, 0) USING ERRCODE = 'P0001';
    END IF;

    IF v_first_title = '' THEN v_first_title := v_product.title; END IF;

    INSERT INTO public.enquiry_items (
      enquiry_id, product_id, product_slug_snapshot, product_title_snapshot,
      listed_price_minor_snapshot, is_price_indicative_snapshot, is_one_of_one_snapshot,
      sales_workflow_snapshot, requested_quantity, item_outcome
    ) VALUES (
      v_enquiry_id, v_product.id, v_product.slug, v_product.title,
      v_product.listed_price_minor, v_product.is_price_indicative, v_product.is_one_of_one,
      v_eff_workflow, v_item.quantity, 'pending'
    );

    v_indicative_total := v_indicative_total + (v_product.listed_price_minor * v_item.quantity);
  END LOOP;

  UPDATE public.enquiries SET indicative_total_minor = v_indicative_total WHERE id = v_enquiry_id;

  INSERT INTO public.communication_logs (enquiry_id, channel, event_type, summary, actor_profile_id)
  VALUES (v_enquiry_id, 'website_portal', 'enquiry_initiated',
    'Customer initiated WhatsApp enquiry ' || p_enquiry_number || ' (' || v_first_title || '). Item remains active.', p_customer_id);

  INSERT INTO public.admin_notifications (alert_type, entity_type, entity_id, reference_number, title, summary)
  VALUES ('new_enquiry', 'enquiries', v_enquiry_id, p_enquiry_number,
    'New WhatsApp Enquiry: ' || p_enquiry_number,
    p_customer_name || ' enquired about ' || v_first_title || '. Awaiting WhatsApp discussion & admin outcome.');

  RETURN v_enquiry_id;
END;
$$;
REVOKE ALL ON FUNCTION public._create_whatsapp_enquiry_core(text, uuid, text, text, text, text, text, jsonb) FROM PUBLIC, anon, authenticated;

-- [R6A] create_my_whatsapp_enquiry(...) & [R6B] create_guest_whatsapp_enquiry(...)
CREATE OR REPLACE FUNCTION public.create_my_whatsapp_enquiry(
  p_enquiry_number text, p_customer_name text, p_customer_whatsapp text, p_customer_email text,
  p_notification_preference text, p_customer_notes text, p_items jsonb
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required for create_my_whatsapp_enquiry.' USING ERRCODE = '42501';
  END IF;
  RETURN public._create_whatsapp_enquiry_core(
    p_enquiry_number, v_uid, p_customer_name, p_customer_whatsapp,
    p_customer_email, p_notification_preference, p_customer_notes, p_items
  );
END;
$$;
REVOKE ALL ON FUNCTION public.create_my_whatsapp_enquiry(text, text, text, text, text, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_my_whatsapp_enquiry(text, text, text, text, text, text, jsonb) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.create_guest_whatsapp_enquiry(
  p_enquiry_number text, p_customer_name text, p_customer_whatsapp text, p_customer_email text,
  p_notification_preference text, p_customer_notes text, p_items jsonb
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'create_guest_whatsapp_enquiry requires service_role.' USING ERRCODE = '42501';
  END IF;
  RETURN public._create_whatsapp_enquiry_core(
    p_enquiry_number, NULL, p_customer_name, p_customer_whatsapp,
    p_customer_email, p_notification_preference, p_customer_notes, p_items
  );
END;
$$;
REVOKE ALL ON FUNCTION public.create_guest_whatsapp_enquiry(text, text, text, text, text, text, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_guest_whatsapp_enquiry(text, text, text, text, text, text, jsonb) TO service_role;

-- [R7] mark_enquiry_whatsapp_redirected(uuid)
CREATE OR REPLACE FUNCTION public.mark_enquiry_whatsapp_redirected(p_enquiry_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_now timestamptz := pg_catalog.now();
  v_uid uuid := auth.uid();
  v_is_service boolean := (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  );
  v_enq public.enquiries%ROWTYPE;
BEGIN
  SELECT * INTO v_enq FROM public.enquiries WHERE id = p_enquiry_id FOR UPDATE;
  IF v_enq.id IS NULL THEN RAISE EXCEPTION 'Enquiry not found.' USING ERRCODE = 'P0002'; END IF;

  IF NOT v_is_service THEN
    IF v_uid IS NULL OR (v_enq.customer_id IS DISTINCT FROM v_uid AND NOT public.is_admin()) THEN
      RAISE EXCEPTION 'Unauthorized to mark enquiry redirected.' USING ERRCODE = '42501';
    END IF;
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'enquiry_rpc', true);

  UPDATE public.enquiries
  SET status = CASE WHEN status = 'initiated' THEN 'whatsapp_redirected' ELSE status END,
      whatsapp_redirected_at = COALESCE(whatsapp_redirected_at, v_now),
      updated_at = v_now
  WHERE id = p_enquiry_id;

  INSERT INTO public.communication_logs (enquiry_id, channel, event_type, summary, actor_profile_id)
  VALUES (p_enquiry_id, 'whatsapp', 'whatsapp_link_opened',
    'Customer redirected to WhatsApp with enquiry reference. Does not confirm sale or reservation.', v_uid);
END;
$$;
REVOKE ALL ON FUNCTION public.mark_enquiry_whatsapp_redirected(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_enquiry_whatsapp_redirected(uuid) TO authenticated, service_role;

-- [R8A] record_enquiry_item_outcomes(...)
-- V7: Enforces current effective workflow = 'whatsapp_enquiry' before confirming any sale (blocks mid-flight shifts to reservation_hold).
CREATE OR REPLACE FUNCTION public.record_enquiry_item_outcomes(
  p_enquiry_id uuid,
  p_item_outcomes jsonb,
  p_enquiry_notes text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_enq public.enquiries%ROWTYPE;
  v_enq_pids uuid[];
  v_expired_order_ids uuid[];
  v_all_lock_pids uuid[];
  v_pid uuid;
  v_req record;
  v_ei public.enquiry_items%ROWTYPE;
  v_prod public.products%ROWTYPE;
  v_eff_workflow text;
  v_held_qty integer;
  v_available_qty integer;
  v_pending_cnt integer;
  v_sold_cnt integer;
  v_rev_cnt integer;
  v_cancel_cnt integer;
  v_unsucc_cnt integer;
  v_sold_total integer;
  v_new_enq_status text;
  v_new_outcome_status text;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may record enquiry item outcomes.' USING ERRCODE = '42501';
  END IF;

  IF p_item_outcomes IS NULL OR pg_catalog.jsonb_typeof(p_item_outcomes) <> 'array'
     OR pg_catalog.jsonb_array_length(p_item_outcomes) = 0 THEN
    RAISE EXCEPTION 'At least one item outcome entry is required.' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'enquiry_rpc', true);

  SELECT ARRAY(SELECT DISTINCT ei.product_id FROM public.enquiry_items ei WHERE ei.enquiry_id = p_enquiry_id)
  INTO v_enq_pids;

  SELECT ARRAY(
    SELECT DISTINCT r.order_id FROM public.inventory_reservations r
    WHERE v_enq_pids IS NOT NULL AND r.product_id = ANY(v_enq_pids) AND r.status = 'held' AND r.expires_at <= v_now
  ) INTO v_expired_order_ids;

  SELECT ARRAY(
    SELECT DISTINCT pid FROM (
      SELECT unnest(COALESCE(v_enq_pids, ARRAY[]::uuid[])) AS pid
      UNION
      SELECT r.product_id AS pid FROM public.inventory_reservations r
      WHERE v_expired_order_ids IS NOT NULL AND r.order_id = ANY(v_expired_order_ids) AND r.status = 'held'
    ) u ORDER BY pid ASC
  ) INTO v_all_lock_pids;

  IF v_all_lock_pids IS NOT NULL THEN
    FOREACH v_pid IN ARRAY v_all_lock_pids LOOP
      PERFORM 1 FROM public.products WHERE id = v_pid FOR UPDATE;
    END LOOP;
  END IF;

  SELECT * INTO v_enq FROM public.enquiries WHERE id = p_enquiry_id FOR UPDATE;
  IF v_enq.id IS NULL THEN RAISE EXCEPTION 'Enquiry not found.' USING ERRCODE = 'P0002'; END IF;
  IF v_enq.status IN ('sale_confirmed', 'converted_to_order', 'sale_reversed', 'cancelled', 'unsuccessful', 'closed') THEN
    RAISE EXCEPTION 'Enquiry % is already finalized (%).', v_enq.enquiry_number, v_enq.status USING ERRCODE = 'P0001';
  END IF;

  PERFORM public._sweep_expired_reservations_locked(v_expired_order_ids, v_all_lock_pids, v_now);

  FOR v_req IN
    SELECT
      (e ->> 'enquiry_item_id')::uuid AS enquiry_item_id,
      (e ->> 'item_outcome') AS item_outcome,
      NULLIF(e ->> 'agreed_line_total_minor', '')::integer AS agreed_line_total_minor,
      NULLIF(e ->> 'outcome_notes', '') AS outcome_notes,
      ei.product_id
    FROM pg_catalog.jsonb_array_elements(p_item_outcomes) AS e
    JOIN public.enquiry_items ei ON ei.id = (e ->> 'enquiry_item_id')::uuid AND ei.enquiry_id = p_enquiry_id
    ORDER BY ei.product_id ASC
  LOOP
    SELECT * INTO v_ei FROM public.enquiry_items WHERE id = v_req.enquiry_item_id FOR UPDATE;
    IF v_ei.item_outcome <> 'pending' THEN
      RAISE EXCEPTION 'Enquiry item % is already finalized (%).', v_ei.id, v_ei.item_outcome USING ERRCODE = 'P0001';
    END IF;
    IF v_req.item_outcome NOT IN ('confirmed_sold', 'cancelled', 'unsuccessful') THEN
      RAISE EXCEPTION 'Invalid item_outcome %.', v_req.item_outcome USING ERRCODE = '22023';
    END IF;

    IF v_req.item_outcome = 'confirmed_sold' THEN
      IF v_enq.converted_order_id IS NOT NULL THEN
        RAISE EXCEPTION 'Cannot add new confirmed_sold items after order conversion (%).', v_enq.converted_order_id USING ERRCODE = 'P0001';
      END IF;
      IF v_req.agreed_line_total_minor IS NULL OR v_req.agreed_line_total_minor < 0 THEN
        RAISE EXCEPTION 'confirmed_sold item % requires non-negative agreed_line_total_minor.', v_ei.id USING ERRCODE = '22023';
      END IF;

      SELECT * INTO v_prod FROM public.products WHERE id = v_ei.product_id;
      v_eff_workflow := public.resolve_product_sales_workflow(v_prod.sales_workflow_override, v_prod.category_id);
      IF v_eff_workflow <> 'whatsapp_enquiry' THEN
        RAISE EXCEPTION 'Product % workflow is now %; close/cancel this enquiry item and place a 24-hour reservation order instead of confirming via enquiry.',
          v_prod.title, v_eff_workflow USING ERRCODE = 'P0001';
      END IF;

      SELECT COALESCE(pg_catalog.sum(r.quantity), 0)::integer INTO v_held_qty
      FROM public.inventory_reservations r
      WHERE r.product_id = v_prod.id AND r.status = 'held' AND r.expires_at > v_now;

      v_available_qty := v_prod.stock_quantity - v_held_qty;
      IF v_prod.status <> 'active' OR v_available_qty < v_ei.requested_quantity THEN
        RAISE EXCEPTION 'Product % has an active reservation hold or insufficient available stock (% available).',
          v_prod.title, GREATEST(v_available_qty, 0) USING ERRCODE = 'P0001';
      END IF;
      IF v_prod.is_one_of_one AND (v_prod.confirmed_sale_enquiry_id IS NOT NULL OR v_prod.confirmed_sale_order_id IS NOT NULL) THEN
        RAISE EXCEPTION 'One-of-one item % already has a confirmed buyer.', v_prod.title USING ERRCODE = '23505';
      END IF;

      UPDATE public.enquiry_items
      SET item_outcome = 'confirmed_sold',
          agreed_unit_price_minor = (v_req.agreed_line_total_minor / v_ei.requested_quantity),
          agreed_line_total_minor = v_req.agreed_line_total_minor,
          outcome_notes = v_req.outcome_notes,
          outcome_recorded_by_admin_id = v_admin_id,
          outcome_recorded_at = v_now
      WHERE id = v_ei.id;

      UPDATE public.products
      SET stock_quantity = stock_quantity - v_ei.requested_quantity,
          status = CASE WHEN stock_quantity - v_ei.requested_quantity = 0 THEN 'sold' ELSE status END,
          confirmed_sale_enquiry_id = CASE WHEN is_one_of_one THEN p_enquiry_id ELSE confirmed_sale_enquiry_id END,
          updated_at = v_now
      WHERE id = v_prod.id;
    ELSE
      UPDATE public.enquiry_items
      SET item_outcome = v_req.item_outcome,
          outcome_notes = v_req.outcome_notes,
          outcome_recorded_by_admin_id = v_admin_id,
          outcome_recorded_at = v_now
      WHERE id = v_ei.id;
    END IF;
  END LOOP;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.jsonb_array_elements(p_item_outcomes) AS e
    WHERE NOT EXISTS (
      SELECT 1 FROM public.enquiry_items ei WHERE ei.id = (e ->> 'enquiry_item_id')::uuid AND ei.enquiry_id = p_enquiry_id
    )
  ) THEN
    RAISE EXCEPTION 'One or more enquiry_item_id values do not belong to enquiry %.', p_enquiry_id USING ERRCODE = '23503';
  END IF;

  SELECT
    COUNT(*) FILTER (WHERE item_outcome = 'pending'),
    COUNT(*) FILTER (WHERE item_outcome = 'confirmed_sold'),
    COUNT(*) FILTER (WHERE item_outcome = 'reversed'),
    COUNT(*) FILTER (WHERE item_outcome = 'cancelled'),
    COUNT(*) FILTER (WHERE item_outcome = 'unsuccessful'),
    COALESCE(SUM(agreed_line_total_minor) FILTER (WHERE item_outcome = 'confirmed_sold'), 0)::integer
  INTO v_pending_cnt, v_sold_cnt, v_rev_cnt, v_cancel_cnt, v_unsucc_cnt, v_sold_total
  FROM public.enquiry_items WHERE enquiry_id = p_enquiry_id;

  IF v_pending_cnt > 0 THEN
    v_new_enq_status := 'partially_resolved';
    v_new_outcome_status := CASE WHEN v_sold_cnt > 0 THEN 'partial_sale' ELSE NULL END;
  ELSIF v_enq.converted_order_id IS NOT NULL AND v_sold_cnt > 0 THEN
    v_new_enq_status := 'converted_to_order';
    v_new_outcome_status := CASE
      WHEN (v_cancel_cnt + v_unsucc_cnt + v_rev_cnt) > 0 THEN 'partial_sale'
      ELSE 'converted_to_order'
    END;
  ELSIF v_sold_cnt > 0 THEN
    v_new_enq_status := 'sale_confirmed';
    v_new_outcome_status := CASE WHEN (v_cancel_cnt + v_unsucc_cnt + v_rev_cnt) > 0 THEN 'partial_sale' ELSE 'sale_confirmed' END;
  ELSIF v_rev_cnt > 0 THEN
    v_new_enq_status := 'sale_reversed';
    v_new_outcome_status := 'sale_reversed';
  ELSIF v_cancel_cnt > 0 AND v_unsucc_cnt = 0 THEN
    v_new_enq_status := 'cancelled';
    v_new_outcome_status := 'customer_cancelled';
  ELSE
    v_new_enq_status := 'unsuccessful';
    v_new_outcome_status := 'other';
  END IF;

  UPDATE public.enquiries
  SET status = v_new_enq_status,
      outcome_status = v_new_outcome_status,
      agreed_final_price_minor = CASE WHEN v_sold_cnt > 0 THEN v_sold_total ELSE NULL END,
      outcome_notes = COALESCE(p_enquiry_notes, outcome_notes),
      handled_by_admin_id = COALESCE(handled_by_admin_id, v_admin_id),
      outcome_recorded_by_admin_id = v_admin_id,
      outcome_recorded_at = v_now,
      updated_at = v_now
  WHERE id = p_enquiry_id;

  IF v_pending_cnt = 0 THEN
    UPDATE public.admin_notifications
    SET status = 'resolved', resolved_at = v_now, acknowledged_by_admin_id = COALESCE(acknowledged_by_admin_id, v_admin_id)
    WHERE entity_type = 'enquiries' AND entity_id = p_enquiry_id AND status <> 'resolved';
  END IF;

  INSERT INTO public.communication_logs (enquiry_id, channel, event_type, summary, actor_profile_id)
  VALUES (p_enquiry_id, 'website_portal', 'enquiry_items_updated',
    'Admin updated enquiry item outcomes (status=' || v_new_enq_status || ', sold_items=' || v_sold_cnt || ', pending=' || v_pending_cnt || ').',
    v_admin_id);

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'enquiry.item_outcomes_recorded', 'enquiries', p_enquiry_id,
    pg_catalog.jsonb_build_object('status', v_new_enq_status, 'outcome_status', v_new_outcome_status, 'agreed_final_price_minor', CASE WHEN v_sold_cnt > 0 THEN v_sold_total ELSE NULL END, 'items', p_item_outcomes));

  RETURN p_enquiry_id;
END;
$$;
REVOKE ALL ON FUNCTION public.record_enquiry_item_outcomes(uuid, jsonb, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_enquiry_item_outcomes(uuid, jsonb, text) TO authenticated, service_role;

-- [R8B] record_enquiry_outcome(...)
-- V7.1: Enforces explicit outcome_status whitelist before lock/mutation (rejects NULL, unknown & derived-only statuses)
--       and enforces current effective workflow = 'whatsapp_enquiry' before confirming any pending items as 'sale_confirmed'.
CREATE OR REPLACE FUNCTION public.record_enquiry_outcome(
  p_enquiry_id uuid,
  p_outcome_status text,
  p_agreed_final_price_minor integer DEFAULT NULL,
  p_outcome_notes text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_enq public.enquiries%ROWTYPE;
  v_enq_pids uuid[];
  v_expired_order_ids uuid[];
  v_all_lock_pids uuid[];
  v_pid uuid;
  v_ei record;
  v_prod public.products%ROWTYPE;
  v_eff_workflow text;
  v_held_qty integer;
  v_available_qty integer;
  v_pending_indicative_sum integer := 0;
  v_pending_count integer := 0;
  v_idx integer := 0;
  v_allocated integer := 0;
  v_line_agreed integer;
  v_total_sold integer;
  v_rev_cnt integer;
  v_other_cnt integer;
  v_target_enq_status text;
  v_target_outcome_status text;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may record enquiry outcomes.' USING ERRCODE = '42501';
  END IF;

  IF p_outcome_status IS NULL
     OR p_outcome_status NOT IN (
       'sale_confirmed', 'customer_cancelled', 'no_response',
       'price_not_agreed', 'item_unavailable', 'other'
     ) THEN
    RAISE EXCEPTION 'Invalid enquiry outcome_status (%). Allowed inputs: sale_confirmed, customer_cancelled, no_response, price_not_agreed, item_unavailable, other.',
      COALESCE(p_outcome_status, '<NULL>') USING ERRCODE = '22023';
  END IF;

  IF p_outcome_status = 'sale_confirmed' AND (p_agreed_final_price_minor IS NULL OR p_agreed_final_price_minor < 0) THEN
    RAISE EXCEPTION 'Confirmed sale requires non-negative agreed_final_price_minor.' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'enquiry_rpc', true);

  SELECT ARRAY(SELECT DISTINCT ei.product_id FROM public.enquiry_items ei WHERE ei.enquiry_id = p_enquiry_id)
  INTO v_enq_pids;

  SELECT ARRAY(
    SELECT DISTINCT r.order_id FROM public.inventory_reservations r
    WHERE v_enq_pids IS NOT NULL AND r.product_id = ANY(v_enq_pids) AND r.status = 'held' AND r.expires_at <= v_now
  ) INTO v_expired_order_ids;

  SELECT ARRAY(
    SELECT DISTINCT pid FROM (
      SELECT unnest(COALESCE(v_enq_pids, ARRAY[]::uuid[])) AS pid
      UNION
      SELECT r.product_id AS pid FROM public.inventory_reservations r
      WHERE v_expired_order_ids IS NOT NULL AND r.order_id = ANY(v_expired_order_ids) AND r.status = 'held'
    ) u ORDER BY pid ASC
  ) INTO v_all_lock_pids;

  IF v_all_lock_pids IS NOT NULL THEN
    FOREACH v_pid IN ARRAY v_all_lock_pids LOOP
      PERFORM 1 FROM public.products WHERE id = v_pid FOR UPDATE;
    END LOOP;
  END IF;

  SELECT * INTO v_enq FROM public.enquiries WHERE id = p_enquiry_id FOR UPDATE;
  IF v_enq.id IS NULL THEN RAISE EXCEPTION 'Enquiry not found.' USING ERRCODE = 'P0002'; END IF;
  IF v_enq.status IN ('sale_confirmed', 'converted_to_order', 'sale_reversed', 'cancelled', 'unsuccessful', 'closed') THEN
    RAISE EXCEPTION 'Enquiry % is already finalized (%).', v_enq.enquiry_number, v_enq.status USING ERRCODE = 'P0001';
  END IF;

  PERFORM public._sweep_expired_reservations_locked(v_expired_order_ids, v_all_lock_pids, v_now);

  IF p_outcome_status = 'sale_confirmed' THEN
    IF v_enq.converted_order_id IS NOT NULL THEN
      RAISE EXCEPTION 'Cannot mark additional items confirmed_sold after order conversion.' USING ERRCODE = 'P0001';
    END IF;
    IF p_agreed_final_price_minor IS NULL OR p_agreed_final_price_minor < 0 THEN
      RAISE EXCEPTION 'Confirmed sale requires agreed_final_price_minor.' USING ERRCODE = '22023';
    END IF;

    SELECT COUNT(*)::integer, COALESCE(SUM(listed_price_minor_snapshot * requested_quantity), 0)::integer
    INTO v_pending_count, v_pending_indicative_sum
    FROM public.enquiry_items WHERE enquiry_id = p_enquiry_id AND item_outcome = 'pending';

    IF v_pending_count = 0 THEN
      RAISE EXCEPTION 'No pending items left to confirm on enquiry %.', v_enq.enquiry_number USING ERRCODE = 'P0001';
    END IF;

    FOR v_ei IN
      SELECT * FROM public.enquiry_items
      WHERE enquiry_id = p_enquiry_id AND item_outcome = 'pending'
      ORDER BY product_id ASC FOR UPDATE
    LOOP
      v_idx := v_idx + 1;
      SELECT * INTO v_prod FROM public.products WHERE id = v_ei.product_id;
      v_eff_workflow := public.resolve_product_sales_workflow(v_prod.sales_workflow_override, v_prod.category_id);
      IF v_eff_workflow <> 'whatsapp_enquiry' THEN
        RAISE EXCEPTION 'Product % workflow is now %; close/cancel this enquiry item and place a 24-hour reservation order instead of confirming via enquiry.',
          v_prod.title, v_eff_workflow USING ERRCODE = 'P0001';
      END IF;

      SELECT COALESCE(pg_catalog.sum(r.quantity), 0)::integer INTO v_held_qty
      FROM public.inventory_reservations r WHERE r.product_id = v_prod.id AND r.status = 'held' AND r.expires_at > v_now;

      v_available_qty := v_prod.stock_quantity - v_held_qty;
      IF v_prod.status <> 'active' OR v_available_qty < v_ei.requested_quantity THEN
        RAISE EXCEPTION 'Product % is held or lacks available stock (% available).',
          v_prod.title, GREATEST(v_available_qty, 0) USING ERRCODE = 'P0001';
      END IF;
      IF v_prod.is_one_of_one AND (v_prod.confirmed_sale_enquiry_id IS NOT NULL OR v_prod.confirmed_sale_order_id IS NOT NULL) THEN
        RAISE EXCEPTION 'One-of-one item % already has a confirmed buyer.', v_prod.title USING ERRCODE = '23505';
      END IF;

      IF v_idx = v_pending_count THEN
        v_line_agreed := p_agreed_final_price_minor - v_allocated;
      ELSE
        v_line_agreed := pg_catalog.floor((p_agreed_final_price_minor::numeric * (v_ei.listed_price_minor_snapshot * v_ei.requested_quantity)) / GREATEST(v_pending_indicative_sum, 1))::integer;
        v_allocated := v_allocated + v_line_agreed;
      END IF;

      UPDATE public.enquiry_items
      SET item_outcome = 'confirmed_sold',
          agreed_unit_price_minor = (v_line_agreed / v_ei.requested_quantity),
          agreed_line_total_minor = v_line_agreed,
          outcome_notes = p_outcome_notes,
          outcome_recorded_by_admin_id = v_admin_id,
          outcome_recorded_at = v_now
      WHERE id = v_ei.id;

      UPDATE public.products
      SET stock_quantity = stock_quantity - v_ei.requested_quantity,
          status = CASE WHEN stock_quantity - v_ei.requested_quantity = 0 THEN 'sold' ELSE status END,
          confirmed_sale_enquiry_id = CASE WHEN is_one_of_one THEN p_enquiry_id ELSE confirmed_sale_enquiry_id END,
          updated_at = v_now
      WHERE id = v_prod.id;
    END LOOP;
  ELSE
    UPDATE public.enquiry_items
    SET item_outcome = CASE WHEN p_outcome_status = 'customer_cancelled' THEN 'cancelled' ELSE 'unsuccessful' END,
        outcome_notes = p_outcome_notes,
        outcome_recorded_by_admin_id = v_admin_id,
        outcome_recorded_at = v_now
    WHERE enquiry_id = p_enquiry_id AND item_outcome = 'pending';
  END IF;

  SELECT
    COALESCE(SUM(agreed_line_total_minor) FILTER (WHERE item_outcome = 'confirmed_sold'), 0)::integer,
    COUNT(*) FILTER (WHERE item_outcome = 'reversed')::integer,
    COUNT(*) FILTER (WHERE item_outcome IN ('cancelled', 'unsuccessful', 'reversed'))::integer
  INTO v_total_sold, v_rev_cnt, v_other_cnt
  FROM public.enquiry_items WHERE enquiry_id = p_enquiry_id;

  IF v_enq.converted_order_id IS NOT NULL AND EXISTS (SELECT 1 FROM public.enquiry_items WHERE enquiry_id = p_enquiry_id AND item_outcome = 'confirmed_sold') THEN
    v_target_enq_status := 'converted_to_order';
    v_target_outcome_status := CASE WHEN v_other_cnt > 0 THEN 'partial_sale' ELSE 'converted_to_order' END;
  ELSIF EXISTS (SELECT 1 FROM public.enquiry_items WHERE enquiry_id = p_enquiry_id AND item_outcome = 'confirmed_sold') THEN
    v_target_enq_status := 'sale_confirmed';
    v_target_outcome_status := CASE WHEN v_other_cnt > 0 THEN 'partial_sale' ELSE 'sale_confirmed' END;
  ELSIF v_rev_cnt > 0 AND v_enq.converted_order_id IS NOT NULL THEN
    v_target_enq_status := 'sale_reversed';
    v_target_outcome_status := 'sale_reversed';
    v_total_sold := NULL;
  ELSE
    v_target_enq_status := CASE WHEN p_outcome_status = 'customer_cancelled' THEN 'cancelled' ELSE 'unsuccessful' END;
    v_target_outcome_status := p_outcome_status;
    v_total_sold := NULL;
  END IF;

  UPDATE public.enquiries
  SET status = v_target_enq_status,
      outcome_status = v_target_outcome_status,
      agreed_final_price_minor = v_total_sold,
      outcome_notes = COALESCE(p_outcome_notes, outcome_notes),
      handled_by_admin_id = COALESCE(handled_by_admin_id, v_admin_id),
      outcome_recorded_by_admin_id = v_admin_id,
      outcome_recorded_at = v_now,
      updated_at = v_now
  WHERE id = p_enquiry_id;

  UPDATE public.admin_notifications
  SET status = 'resolved', resolved_at = v_now, acknowledged_by_admin_id = COALESCE(acknowledged_by_admin_id, v_admin_id)
  WHERE entity_type = 'enquiries' AND entity_id = p_enquiry_id AND status <> 'resolved';

  INSERT INTO public.communication_logs (enquiry_id, channel, event_type, summary, actor_profile_id)
  VALUES (p_enquiry_id, 'website_portal', 'enquiry_outcome_' || v_target_outcome_status,
    'Admin recorded enquiry outcome: ' || v_target_outcome_status || '.', v_admin_id);

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'enquiry.outcome_recorded', 'enquiries', p_enquiry_id,
    pg_catalog.jsonb_build_object('outcome_status', v_target_outcome_status, 'agreed_final_price_minor', v_total_sold, 'notes', p_outcome_notes));

  RETURN p_enquiry_id;
END;
$$;
REVOKE ALL ON FUNCTION public.record_enquiry_outcome(uuid, text, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_enquiry_outcome(uuid, text, integer, text) TO authenticated, service_role;

-- [R9-INTERNAL] _reverse_order_impact_for_item_locked(...)
-- Caller MUST already hold Level 1 (products FOR UPDATE) lock and have set tianah.rpc_context.
-- V7.1: Strictly separated from financial refund recording (reverse_payment() moves paid orders to 'cancelled').
CREATE OR REPLACE FUNCTION public._reverse_order_impact_for_item_locked(
  p_admin_id uuid,
  p_order_id uuid,
  p_product_id uuid,
  p_reason text,
  p_now timestamptz,
  p_allow_post_delivery_reopen boolean DEFAULT false
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_oi public.order_items%ROWTYPE;
  v_agr public.agreements%ROWTYPE;
  v_rejected_pay_ids uuid[];
  v_active_cnt integer;
  v_active_listed integer;
  v_active_agreed integer;
  v_new_order_status text;
  v_new_agr_status text := NULL;
BEGIN
  IF p_order_id IS NULL THEN
    RETURN '{}'::jsonb;
  END IF;

  -- Level 3 Lock: Order
  SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
  IF v_order.id IS NULL THEN
    RETURN '{}'::jsonb;
  END IF;

  IF EXISTS (SELECT 1 FROM public.payments WHERE order_id = v_order.id AND status = 'verified') THEN
    RAISE EXCEPTION 'Order % has a verified payment; call reverse_payment() before reversing item sale.',
      v_order.order_number USING ERRCODE = 'P0001';
  END IF;

  IF v_order.status IN ('payment_verified', 'in_fulfilment', 'dispatched', 'ready_for_pickup', 'completed') THEN
    RAISE EXCEPTION 'Order % is in status (%) and cannot have items reversed without payment reversal/return handling.',
      v_order.order_number, v_order.status USING ERRCODE = 'P0001';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.deliveries
    WHERE order_id = v_order.id AND status IN ('preparing', 'ready_for_pickup', 'dispatched')
  ) THEN
    RAISE EXCEPTION 'Order % already has active pre-receipt fulfilment/dispatch and cannot be reversed here.',
      v_order.order_number USING ERRCODE = 'P0001';
  END IF;

  IF NOT p_allow_post_delivery_reopen AND EXISTS (
    SELECT 1 FROM public.deliveries WHERE order_id = v_order.id AND status IN ('delivered', 'collected')
  ) THEN
    RAISE EXCEPTION 'Delivered/collected order % requires manual post-return availability inspection override.',
      v_order.order_number USING ERRCODE = 'P0001';
  END IF;

  -- Level 4 Lock: Agreement
  SELECT * INTO v_agr FROM public.agreements WHERE order_id = v_order.id FOR UPDATE;

  -- Lock item & pending payment claims (Level 6)
  SELECT * INTO v_oi FROM public.order_items WHERE order_id = v_order.id AND product_id = p_product_id FOR UPDATE;
  IF v_oi.id IS NOT NULL AND v_oi.item_status = 'active' THEN
    UPDATE public.order_items
    SET item_status = 'reversed',
        sale_reversed_by_admin_id = p_admin_id,
        sale_reversed_at = p_now,
        sale_reversal_reason = p_reason
    WHERE id = v_oi.id;
  END IF;

  SELECT ARRAY(
    SELECT p.id FROM public.payments p
    WHERE p.order_id = v_order.id AND p.status IN ('claimed', 'proof_submitted')
    ORDER BY p.id ASC FOR UPDATE
  ) INTO v_rejected_pay_ids;

  IF v_rejected_pay_ids IS NOT NULL AND pg_catalog.array_length(v_rejected_pay_ids, 1) IS NOT NULL THEN
    UPDATE public.payments
    SET status = 'rejected',
        rejected_by_admin_id = p_admin_id,
        rejected_at = p_now,
        rejection_reason = 'Automatically rejected due to sale reversal: ' || p_reason,
        updated_at = p_now
    WHERE id = ANY(v_rejected_pay_ids);

    UPDATE public.admin_notifications
    SET status = 'resolved', resolved_at = p_now, acknowledged_by_admin_id = COALESCE(acknowledged_by_admin_id, p_admin_id)
    WHERE entity_type = 'payments' AND entity_id = ANY(v_rejected_pay_ids) AND status <> 'resolved';
  END IF;

  SELECT
    pg_catalog.count(*)::integer,
    COALESCE(pg_catalog.sum(listed_line_total_minor), 0)::integer,
    COALESCE(pg_catalog.sum(COALESCE(agreed_line_total_minor_snapshot, listed_line_total_minor)), 0)::integer
  INTO v_active_cnt, v_active_listed, v_active_agreed
  FROM public.order_items
  WHERE order_id = v_order.id AND item_status = 'active';

  IF v_agr.id IS NOT NULL THEN
    UPDATE public.agreement_versions
    SET customer_decision = 'superseded', customer_decided_at = p_now
    WHERE agreement_id = v_agr.id AND customer_decision = 'pending';

    v_new_agr_status := CASE
      WHEN v_agr.status IN ('expired', 'cancelled') THEN v_agr.status
      WHEN v_active_cnt > 0 THEN 'superseded'
      ELSE 'cancelled'
    END;
    UPDATE public.agreements
    SET status = v_new_agr_status,
        updated_at = p_now
    WHERE id = v_agr.id;
  END IF;

  IF v_active_cnt > 0 THEN
    v_new_order_status := CASE WHEN v_order.status IN ('expired', 'cancelled') THEN v_order.status ELSE 'negotiating' END;
    UPDATE public.orders
    SET listed_subtotal_minor = v_active_listed,
        agreed_total_minor = CASE WHEN v_order.agreed_total_minor IS NOT NULL THEN v_active_agreed ELSE NULL END,
        status = v_new_order_status,
        updated_at = p_now
    WHERE id = v_order.id;

    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_order.id, 'website_portal', 'order_item_sale_reversed',
      'Order item reversed (reason: ' || p_reason || '). Remaining active items: ' || v_active_cnt
      || '; order status: ' || v_new_order_status || ', agreement status: ' || COALESCE(v_new_agr_status, 'none') || '.',
      p_admin_id);
  ELSE
    v_new_order_status := CASE WHEN v_order.status = 'expired' THEN 'expired' ELSE 'cancelled' END;
    UPDATE public.orders
    SET listed_subtotal_minor = 0,
        agreed_total_minor = CASE WHEN v_order.agreed_total_minor IS NOT NULL THEN 0 ELSE NULL END,
        status = v_new_order_status,
        updated_at = p_now
    WHERE id = v_order.id;

    UPDATE public.admin_notifications
    SET status = 'resolved', resolved_at = p_now, acknowledged_by_admin_id = COALESCE(acknowledged_by_admin_id, p_admin_id)
    WHERE entity_type IN ('orders', 'agreements') AND entity_id IN (v_order.id, COALESCE(v_agr.id, v_order.id)) AND status <> 'resolved';

    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_order.id, 'website_portal', 'order_cancelled_by_sale_reversal',
      'All items reversed; order cancelled and agreement/pending payment claims voided (reason: ' || p_reason || ').',
      p_admin_id);
  END IF;

  RETURN pg_catalog.jsonb_build_object(
    'order_id', v_order.id,
    'active_remaining', v_active_cnt,
    'new_order_status', v_new_order_status,
    'new_agreement_status', v_new_agr_status,
    'rejected_claim_count', COALESCE(pg_catalog.array_length(v_rejected_pay_ids, 1), 0)
  );
END;
$$;
REVOKE ALL ON FUNCTION public._reverse_order_impact_for_item_locked(uuid, uuid, uuid, text, timestamptz, boolean) FROM PUBLIC, anon, authenticated;

-- [R9] admin_update_product_availability(...)
-- V7: Blocks manual 'reserved' without an active hold; reconciles BOTH enquiry_items AND converted/direct orders atomically on override.
CREATE OR REPLACE FUNCTION public.admin_update_product_availability(
  p_product_id uuid,
  p_new_status text,
  p_new_stock_quantity integer,
  p_reason text,
  p_override_confirmed_sale boolean DEFAULT false
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_product public.products%ROWTYPE;
  v_held_qty integer;
  v_old_enq_id uuid;
  v_old_ord_id uuid;
  v_pending_cnt integer;
  v_sold_cnt integer;
  v_rev_cnt integer;
  v_sold_total integer;
  v_enq public.enquiries%ROWTYPE;
  v_ord_reconcile jsonb := '{}'::jsonb;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may update product availability.' USING ERRCODE = '42501';
  END IF;
  IF pg_catalog.btrim(COALESCE(p_reason, '')) = '' THEN
    RAISE EXCEPTION 'Audit reason is required.' USING ERRCODE = '22023';
  END IF;
  IF p_new_status NOT IN ('draft', 'active', 'reserved', 'sold', 'archived') THEN
    RAISE EXCEPTION 'Invalid product status %.', p_new_status USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'inventory_rpc', true);

  SELECT * INTO v_product FROM public.products WHERE id = p_product_id FOR UPDATE;
  IF v_product.id IS NULL THEN RAISE EXCEPTION 'Product not found.' USING ERRCODE = 'P0002'; END IF;

  IF p_new_status = 'sold' AND p_new_stock_quantity <> 0 THEN
    RAISE EXCEPTION 'A sold product must have stock_quantity = 0.' USING ERRCODE = '23514';
  END IF;
  IF p_new_status IN ('active', 'reserved') AND p_new_stock_quantity <= 0 THEN
    RAISE EXCEPTION 'An active or reserved product must have stock_quantity > 0.' USING ERRCODE = '23514';
  END IF;
  IF v_product.is_one_of_one AND p_new_stock_quantity > 1 THEN
    RAISE EXCEPTION 'One-of-one item cannot have stock_quantity > 1.' USING ERRCODE = '23514';
  END IF;

  SELECT COALESCE(pg_catalog.sum(r.quantity), 0)::integer INTO v_held_qty
  FROM public.inventory_reservations r
  WHERE r.product_id = p_product_id AND r.status = 'held' AND r.expires_at > v_now;

  IF p_new_status = 'reserved' AND v_held_qty <= 0 THEN
    RAISE EXCEPTION 'Cannot manually set product status=reserved without an active unexpired inventory_reservations hold.' USING ERRCODE = 'P0001';
  END IF;
  IF p_new_stock_quantity < v_held_qty THEN
    RAISE EXCEPTION 'Cannot lower stock (%) below active held reservations (%).', p_new_stock_quantity, v_held_qty USING ERRCODE = 'P0001';
  END IF;
  IF p_new_status IN ('active', 'sold', 'draft', 'archived') AND v_held_qty > 0 AND v_product.is_one_of_one THEN
    RAISE EXCEPTION 'Cannot change one-of-one status to % while an unexpired reservation hold exists.', p_new_status USING ERRCODE = 'P0001';
  END IF;

  IF (v_product.confirmed_sale_enquiry_id IS NOT NULL OR v_product.confirmed_sale_order_id IS NOT NULL)
     AND (p_new_status <> 'sold' OR p_new_stock_quantity > 0)
     AND NOT p_override_confirmed_sale THEN
    RAISE EXCEPTION 'Product is tied to a confirmed sale; pass p_override_confirmed_sale := true with an audit reason to reopen stock.' USING ERRCODE = 'P0001';
  END IF;

  v_old_enq_id := v_product.confirmed_sale_enquiry_id;
  v_old_ord_id := v_product.confirmed_sale_order_id;

  IF v_old_ord_id IS NOT NULL AND p_new_status <> 'sold' THEN
    v_ord_reconcile := public._reverse_order_impact_for_item_locked(v_admin_id, v_old_ord_id, p_product_id, p_reason, v_now, true);
  END IF;

  IF v_old_enq_id IS NOT NULL AND p_new_status <> 'sold' THEN
    PERFORM pg_catalog.set_config('tianah.rpc_context', 'enquiry_rpc', true);
    SELECT * INTO v_enq FROM public.enquiries WHERE id = v_old_enq_id FOR UPDATE;
    IF v_enq.converted_order_id IS NOT NULL THEN
      v_ord_reconcile := public._reverse_order_impact_for_item_locked(v_admin_id, v_enq.converted_order_id, p_product_id, p_reason, v_now, true);
    END IF;

    UPDATE public.enquiry_items
    SET item_outcome = 'reversed',
        sale_reversed_by_admin_id = v_admin_id,
        sale_reversed_at = v_now,
        sale_reversal_reason = p_reason
    WHERE enquiry_id = v_old_enq_id AND product_id = p_product_id AND item_outcome = 'confirmed_sold';

    SELECT
      COUNT(*) FILTER (WHERE item_outcome = 'pending'),
      COUNT(*) FILTER (WHERE item_outcome = 'confirmed_sold'),
      COUNT(*) FILTER (WHERE item_outcome = 'reversed'),
      COALESCE(SUM(agreed_line_total_minor) FILTER (WHERE item_outcome = 'confirmed_sold'), 0)::integer
    INTO v_pending_cnt, v_sold_cnt, v_rev_cnt, v_sold_total
    FROM public.enquiry_items WHERE enquiry_id = v_old_enq_id;

    UPDATE public.enquiries
    SET status = CASE
          WHEN v_pending_cnt > 0 THEN 'partially_resolved'
          WHEN v_sold_cnt > 0 AND converted_order_id IS NOT NULL THEN 'converted_to_order'
          WHEN v_sold_cnt > 0 THEN 'sale_confirmed'
          ELSE 'sale_reversed'
        END,
        outcome_status = CASE
          WHEN v_sold_cnt > 0 THEN 'partial_sale'
          WHEN v_rev_cnt > 0 THEN 'sale_reversed'
          ELSE outcome_status
        END,
        agreed_final_price_minor = CASE WHEN v_sold_cnt > 0 THEN v_sold_total ELSE NULL END,
        updated_at = v_now
    WHERE id = v_old_enq_id;

    INSERT INTO public.communication_logs (enquiry_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_old_enq_id, 'website_portal', 'enquiry_item_sale_reversed',
      'Admin reopened product availability (' || p_reason || '); enquiry sale item marked reversed.', v_admin_id);
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'inventory_rpc', true);
  UPDATE public.products
  SET stock_quantity = p_new_stock_quantity,
      status = p_new_status,
      confirmed_sale_enquiry_id = CASE WHEN p_new_status <> 'sold' THEN NULL ELSE confirmed_sale_enquiry_id END,
      confirmed_sale_order_id = CASE WHEN p_new_status <> 'sold' THEN NULL ELSE confirmed_sale_order_id END,
      updated_at = v_now
  WHERE id = p_product_id;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'product.availability_updated', 'products', p_product_id,
    pg_catalog.jsonb_build_object(
      'old_status', v_product.status, 'new_status', p_new_status,
      'old_stock', v_product.stock_quantity, 'new_stock', p_new_stock_quantity,
      'override_confirmed_sale', p_override_confirmed_sale,
      'reversed_enquiry_id', CASE WHEN p_new_status <> 'sold' THEN v_old_enq_id ELSE NULL END,
      'cleared_confirmed_order_id', CASE WHEN p_new_status <> 'sold' THEN v_old_ord_id ELSE NULL END,
      'order_reconciliation', v_ord_reconcile,
      'reason', p_reason
    ));

  RETURN p_product_id;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_update_product_availability(uuid, text, integer, text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_update_product_availability(uuid, text, integer, text, boolean) TO authenticated, service_role;

-- [R9C] admin_reverse_enquiry_item_sale(...) (Admin ONLY; audited reversal including converted-order reconciliation)
CREATE OR REPLACE FUNCTION public.admin_reverse_enquiry_item_sale(
  p_enquiry_item_id uuid,
  p_reason text,
  p_restock boolean DEFAULT true
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_ei_lookup public.enquiry_items%ROWTYPE;
  v_prod public.products%ROWTYPE;
  v_enq public.enquiries%ROWTYPE;
  v_ei public.enquiry_items%ROWTYPE;
  v_ord_reconcile jsonb := '{}'::jsonb;
  v_new_stock integer;
  v_new_prod_status text;
  v_pending_cnt integer;
  v_sold_cnt integer;
  v_sold_total integer;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may reverse an enquiry sale.' USING ERRCODE = '42501';
  END IF;
  IF pg_catalog.btrim(COALESCE(p_reason, '')) = '' THEN
    RAISE EXCEPTION 'Audit reversal reason is required.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_ei_lookup FROM public.enquiry_items WHERE id = p_enquiry_item_id;
  IF v_ei_lookup.id IS NULL THEN RAISE EXCEPTION 'Enquiry item not found.' USING ERRCODE = 'P0002'; END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'enquiry_rpc', true);

  -- Strict lock order: Level 1 (products) -> Level 3 (enquiries + converted order)
  SELECT * INTO v_prod FROM public.products WHERE id = v_ei_lookup.product_id FOR UPDATE;
  SELECT * INTO v_enq FROM public.enquiries WHERE id = v_ei_lookup.enquiry_id FOR UPDATE;
  SELECT * INTO v_ei FROM public.enquiry_items WHERE id = p_enquiry_item_id FOR UPDATE;

  IF v_ei.item_outcome <> 'confirmed_sold' THEN
    RAISE EXCEPTION 'Only confirmed_sold enquiry items can be reversed (current=%).', v_ei.item_outcome USING ERRCODE = 'P0001';
  END IF;

  IF v_enq.converted_order_id IS NOT NULL THEN
    v_ord_reconcile := public._reverse_order_impact_for_item_locked(v_admin_id, v_enq.converted_order_id, v_prod.id, p_reason, v_now);
  END IF;

  UPDATE public.enquiry_items
  SET item_outcome = 'reversed',
      sale_reversed_by_admin_id = v_admin_id,
      sale_reversed_at = v_now,
      sale_reversal_reason = p_reason
  WHERE id = v_ei.id;

  v_new_stock := v_prod.stock_quantity + v_ei.requested_quantity;
  IF v_prod.is_one_of_one AND v_new_stock > 1 THEN v_new_stock := 1; END IF;
  v_new_prod_status := CASE WHEN p_restock AND v_new_stock > 0 THEN 'active' ELSE 'draft' END;

  UPDATE public.products
  SET stock_quantity = v_new_stock,
      status = v_new_prod_status,
      confirmed_sale_enquiry_id = CASE WHEN confirmed_sale_enquiry_id = v_enq.id THEN NULL ELSE confirmed_sale_enquiry_id END,
      confirmed_sale_order_id = CASE WHEN confirmed_sale_order_id = v_enq.converted_order_id THEN NULL ELSE confirmed_sale_order_id END,
      updated_at = v_now
  WHERE id = v_prod.id;

  SELECT
    COUNT(*) FILTER (WHERE item_outcome = 'pending'),
    COUNT(*) FILTER (WHERE item_outcome = 'confirmed_sold'),
    COALESCE(SUM(agreed_line_total_minor) FILTER (WHERE item_outcome = 'confirmed_sold'), 0)::integer
  INTO v_pending_cnt, v_sold_cnt, v_sold_total
  FROM public.enquiry_items WHERE enquiry_id = v_enq.id;

  UPDATE public.enquiries
  SET status = CASE
        WHEN v_pending_cnt > 0 THEN 'partially_resolved'
        WHEN v_sold_cnt > 0 AND v_enq.converted_order_id IS NOT NULL THEN 'converted_to_order'
        WHEN v_sold_cnt > 0 THEN 'sale_confirmed'
        ELSE 'sale_reversed'
      END,
      outcome_status = CASE
        WHEN v_sold_cnt > 0 THEN 'partial_sale'
        ELSE 'sale_reversed'
      END,
      agreed_final_price_minor = CASE WHEN v_sold_cnt > 0 THEN v_sold_total ELSE NULL END,
      updated_at = v_now
  WHERE id = v_enq.id;

  INSERT INTO public.communication_logs (enquiry_id, channel, event_type, summary, actor_profile_id)
  VALUES (v_enq.id, 'website_portal', 'enquiry_item_sale_reversed',
    'Admin reversed confirmed sale for ' || v_prod.title || ' (reason: ' || p_reason || '). History preserved.', v_admin_id);

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'enquiry.item_sale_reversed', 'enquiry_items', v_ei.id,
    pg_catalog.jsonb_build_object(
      'enquiry_id', v_enq.id, 'product_id', v_prod.id,
      'restocked', p_restock, 'new_product_status', v_new_prod_status,
      'order_reconciliation', v_ord_reconcile, 'reason', p_reason
    ));

  RETURN v_prod.id;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_reverse_enquiry_item_sale(uuid, text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_reverse_enquiry_item_sale(uuid, text, boolean) TO authenticated, service_role;

-- [R9B] convert_confirmed_enquiry_to_order(...)
CREATE OR REPLACE FUNCTION public.convert_confirmed_enquiry_to_order(
  p_enquiry_id uuid,
  p_order_number text,
  p_requested_fulfilment_preference text DEFAULT 'delivery',
  p_delivery_address jsonb DEFAULT NULL,
  p_portal_token_hash text DEFAULT NULL,
  p_returns_policy_acknowledged_at timestamptz DEFAULT pg_catalog.now()
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_order_id uuid := gen_random_uuid();
  v_enq public.enquiries%ROWTYPE;
  v_ei record;
  v_prod public.products%ROWTYPE;
  v_primary_image text;
  v_listed_subtotal integer := 0;
  v_agreed_subtotal integer := 0;
  v_sold_count integer := 0;
  v_pending_remaining integer := 0;
  v_other_remaining integer := 0;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may convert a confirmed enquiry to an order.' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'enquiry_rpc', true);

  SELECT * INTO v_enq FROM public.enquiries WHERE id = p_enquiry_id FOR UPDATE;
  IF v_enq.id IS NULL THEN RAISE EXCEPTION 'Enquiry not found.' USING ERRCODE = 'P0002'; END IF;

  IF v_enq.status NOT IN ('sale_confirmed', 'partially_resolved', 'awaiting_payment') THEN
    RAISE EXCEPTION 'Enquiry % in status (%) cannot be converted to an order.', v_enq.enquiry_number, v_enq.status USING ERRCODE = 'P0001';
  END IF;
  IF v_enq.converted_order_id IS NOT NULL OR v_enq.status = 'converted_to_order'
     OR EXISTS (SELECT 1 FROM public.orders o WHERE o.enquiry_id = p_enquiry_id) THEN
    RAISE EXCEPTION 'Enquiry % has already been converted to an order.', v_enq.enquiry_number USING ERRCODE = '23505';
  END IF;
  IF v_enq.customer_id IS NULL AND pg_catalog.length(COALESCE(p_portal_token_hash, '')) <> 64 THEN
    RAISE EXCEPTION 'Guest enquiry conversion requires a 64-character SHA-256 portal token hash.' USING ERRCODE = '22023';
  END IF;

  SELECT COUNT(*)::integer,
         COALESCE(SUM(ei.listed_price_minor_snapshot * ei.requested_quantity), 0)::integer,
         COALESCE(SUM(ei.agreed_line_total_minor), 0)::integer
  INTO v_sold_count, v_listed_subtotal, v_agreed_subtotal
  FROM public.enquiry_items ei
  WHERE ei.enquiry_id = p_enquiry_id AND ei.item_outcome = 'confirmed_sold';

  IF v_sold_count = 0 THEN
    RAISE EXCEPTION 'Enquiry % has no confirmed_sold items to convert.', v_enq.enquiry_number USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.orders (
    id, order_number, origin_workflow, enquiry_id, customer_id,
    customer_name, customer_email, customer_whatsapp, notification_preference,
    requested_fulfilment_preference, delivery_address,
    listed_subtotal_minor, agreed_total_minor, inventory_allocated,
    reservation_expires_at, status, returns_policy_acknowledged_at, customer_notes,
    created_at, updated_at
  ) VALUES (
    v_order_id, p_order_number, 'whatsapp_enquiry', p_enquiry_id, v_enq.customer_id,
    v_enq.customer_name, v_enq.customer_email, v_enq.customer_whatsapp, v_enq.notification_preference,
    p_requested_fulfilment_preference, p_delivery_address,
    v_listed_subtotal, v_agreed_subtotal, true,
    NULL, 'negotiating', p_returns_policy_acknowledged_at, v_enq.customer_notes,
    v_now, v_now
  );

  FOR v_ei IN
    SELECT * FROM public.enquiry_items
    WHERE enquiry_id = p_enquiry_id AND item_outcome = 'confirmed_sold'
    ORDER BY product_id ASC FOR UPDATE
  LOOP
    SELECT * INTO v_prod FROM public.products WHERE id = v_ei.product_id;
    SELECT pi.storage_path INTO v_primary_image
    FROM public.product_images pi WHERE pi.product_id = v_prod.id AND pi.is_primary = true LIMIT 1;

    INSERT INTO public.order_items (
      order_id, product_id, product_slug_snapshot, product_title_snapshot, description_snapshot,
      condition_grade_snapshot, size_label_snapshot, garment_measurements_in_snapshot,
      primary_image_path_snapshot, listed_unit_price_minor_snapshot,
      agreed_unit_price_minor_snapshot, agreed_line_total_minor_snapshot,
      quantity, listed_line_total_minor
    ) VALUES (
      v_order_id, v_prod.id, v_ei.product_slug_snapshot, v_ei.product_title_snapshot, v_prod.description,
      v_prod.condition_grade, v_prod.size_label, v_prod.garment_measurements_in,
      v_primary_image, v_ei.listed_price_minor_snapshot,
      v_ei.agreed_unit_price_minor, v_ei.agreed_line_total_minor,
      v_ei.requested_quantity, v_ei.listed_price_minor_snapshot * v_ei.requested_quantity
    );

    UPDATE public.enquiry_items SET converted_to_order_at = v_now WHERE id = v_ei.id;
  END LOOP;

  IF p_portal_token_hash IS NOT NULL AND pg_catalog.length(p_portal_token_hash) = 64 THEN
    INSERT INTO public.order_access_tokens (order_id, token_hash, scope, expires_at)
    VALUES (v_order_id, p_portal_token_hash, 'order_portal', v_now + interval '30 days');
  END IF;

  SELECT
    COUNT(*) FILTER (WHERE item_outcome = 'pending')::integer,
    COUNT(*) FILTER (WHERE item_outcome IN ('cancelled', 'unsuccessful', 'reversed'))::integer
  INTO v_pending_remaining, v_other_remaining
  FROM public.enquiry_items WHERE enquiry_id = p_enquiry_id;

  UPDATE public.enquiries
  SET status = CASE WHEN v_pending_remaining > 0 THEN 'partially_resolved' ELSE 'converted_to_order' END,
      outcome_status = CASE
        WHEN v_pending_remaining > 0 OR v_other_remaining > 0 THEN 'partial_sale'
        ELSE 'converted_to_order'
      END,
      converted_order_id = v_order_id,
      converted_at = v_now,
      updated_at = v_now
  WHERE id = p_enquiry_id;

  INSERT INTO public.communication_logs (enquiry_id, channel, event_type, summary, actor_profile_id)
  VALUES (p_enquiry_id, 'website_portal', 'enquiry_converted_to_order',
    'Enquiry converted to order ' || p_order_number || ' (' || v_sold_count || ' confirmed_sold item(s); pending_siblings=' || v_pending_remaining || ').', v_admin_id);

  INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
  VALUES (v_order_id, 'website_portal', 'order_created_from_enquiry',
    'Order created from confirmed WhatsApp enquiry ' || v_enq.enquiry_number || ' with inventory_allocated = true.', v_admin_id);

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'enquiry.converted_to_order', 'orders', v_order_id,
    pg_catalog.jsonb_build_object('enquiry_id', p_enquiry_id, 'enquiry_number', v_enq.enquiry_number, 'sold_item_count', v_sold_count, 'pending_siblings', v_pending_remaining, 'agreed_total_minor', v_agreed_subtotal));

  RETURN v_order_id;
END;
$$;
REVOKE ALL ON FUNCTION public.convert_confirmed_enquiry_to_order(uuid, text, text, jsonb, text, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.convert_confirmed_enquiry_to_order(uuid, text, text, jsonb, text, timestamptz) TO authenticated, service_role;

-- [R10-CORE] _create_order_with_reservation_core(...)
-- Uses public.resolve_product_sales_workflow(override, category_id) so NULL category_id honors explicit product overrides.
CREATE OR REPLACE FUNCTION public._create_order_with_reservation_core(
  p_customer_id uuid, p_customer_name text, p_customer_whatsapp text, p_customer_email text,
  p_notification_preference text, p_requested_fulfilment_preference text, p_delivery_address jsonb,
  p_customer_notes text, p_returns_policy_acknowledged_at timestamptz, p_order_number text,
  p_portal_token_hash text, p_items jsonb
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_order_id uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
  v_expires_at timestamptz := v_now + interval '24 hours';
  v_requested_pids uuid[];
  v_expired_order_ids uuid[];
  v_all_lock_pids uuid[];
  v_pid uuid;
  v_item record;
  v_product public.products%ROWTYPE;
  v_workflow text;
  v_primary_image text;
  v_held_qty integer;
  v_remaining integer;
  v_listed_subtotal integer := 0;
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', 'reservation_rpc', true);

  IF p_items IS NULL OR pg_catalog.jsonb_typeof(p_items) <> 'array' OR pg_catalog.jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'At least one item is required.' USING ERRCODE = '22023';
  END IF;

  SELECT ARRAY(SELECT DISTINCT (elem ->> 'product_id')::uuid FROM pg_catalog.jsonb_array_elements(p_items) AS elem)
  INTO v_requested_pids;

  SELECT ARRAY(
    SELECT DISTINCT r.order_id FROM public.inventory_reservations r
    WHERE r.product_id = ANY(v_requested_pids) AND r.status = 'held' AND r.expires_at <= v_now
  ) INTO v_expired_order_ids;

  SELECT ARRAY(
    SELECT DISTINCT pid FROM (
      SELECT unnest(v_requested_pids) AS pid
      UNION
      SELECT r.product_id AS pid FROM public.inventory_reservations r
      WHERE v_expired_order_ids IS NOT NULL AND r.order_id = ANY(v_expired_order_ids) AND r.status = 'held'
    ) u ORDER BY pid ASC
  ) INTO v_all_lock_pids;

  FOREACH v_pid IN ARRAY v_all_lock_pids LOOP
    PERFORM 1 FROM public.products WHERE id = v_pid FOR UPDATE;
  END LOOP;

  PERFORM public._sweep_expired_reservations_locked(v_expired_order_ids, v_all_lock_pids, v_now);

  INSERT INTO public.orders (
    id, order_number, origin_workflow, enquiry_id, customer_id, customer_name, customer_email, customer_whatsapp,
    notification_preference, requested_fulfilment_preference, delivery_address,
    listed_subtotal_minor, inventory_allocated, reservation_expires_at, status,
    returns_policy_acknowledged_at, customer_notes, created_at, updated_at
  ) VALUES (
    v_order_id, p_order_number, 'reservation_hold', NULL, p_customer_id, p_customer_name, p_customer_email, p_customer_whatsapp,
    p_notification_preference, p_requested_fulfilment_preference, p_delivery_address,
    1, false, v_expires_at, 'pending_whatsapp',
    p_returns_policy_acknowledged_at, p_customer_notes, v_now, v_now
  );

  FOR v_item IN
    SELECT (elem ->> 'product_id')::uuid AS product_id, SUM((elem ->> 'quantity')::integer)::integer AS quantity
    FROM pg_catalog.jsonb_array_elements(p_items) AS elem GROUP BY (elem ->> 'product_id')::uuid ORDER BY (elem ->> 'product_id')::uuid ASC
  LOOP
    SELECT * INTO v_product FROM public.products WHERE id = v_item.product_id;
    IF v_product.id IS NULL OR v_product.status <> 'active' OR v_product.stock_quantity <= 0 THEN
      RAISE EXCEPTION 'Product % is unavailable.', v_item.product_id USING ERRCODE = 'P0001';
    END IF;

    v_workflow := public.resolve_product_sales_workflow(v_product.sales_workflow_override, v_product.category_id);
    IF v_workflow <> 'reservation_hold' THEN
      RAISE EXCEPTION 'Product % uses enquiry-first workflow, not reservation holds.', v_product.title USING ERRCODE = 'P0001';
    END IF;

    SELECT COALESCE(pg_catalog.sum(r.quantity), 0)::integer INTO v_held_qty
    FROM public.inventory_reservations r WHERE r.product_id = v_product.id AND r.status = 'held' AND r.expires_at > v_now;
    v_remaining := v_product.stock_quantity - v_held_qty;
    IF v_item.quantity <= 0 OR v_item.quantity > v_remaining THEN
      RAISE EXCEPTION 'Insufficient remaining stock for product %.', v_product.id USING ERRCODE = 'P0001';
    END IF;

    SELECT pi.storage_path INTO v_primary_image FROM public.product_images pi WHERE pi.product_id = v_product.id AND pi.is_primary = true LIMIT 1;

    INSERT INTO public.order_items (
      order_id, product_id, product_slug_snapshot, product_title_snapshot, description_snapshot,
      condition_grade_snapshot, size_label_snapshot, garment_measurements_in_snapshot,
      primary_image_path_snapshot, listed_unit_price_minor_snapshot, quantity, listed_line_total_minor
    ) VALUES (
      v_order_id, v_product.id, v_product.slug, v_product.title, v_product.description,
      v_product.condition_grade, v_product.size_label, v_product.garment_measurements_in,
      v_primary_image, v_product.listed_price_minor, v_item.quantity, v_product.listed_price_minor * v_item.quantity
    );

    INSERT INTO public.inventory_reservations (
      order_id, product_id, is_one_of_one, quantity, status, expires_at, created_at
    ) VALUES (
      v_order_id, v_product.id, v_product.is_one_of_one, v_item.quantity, 'held', v_expires_at, v_now
    );

    IF v_product.is_one_of_one THEN
      UPDATE public.products SET status = 'reserved', updated_at = v_now WHERE id = v_product.id;
    END IF;
    v_listed_subtotal := v_listed_subtotal + (v_product.listed_price_minor * v_item.quantity);
  END LOOP;

  UPDATE public.orders SET listed_subtotal_minor = v_listed_subtotal WHERE id = v_order_id;

  IF p_portal_token_hash IS NOT NULL THEN
    INSERT INTO public.order_access_tokens (order_id, token_hash, scope, expires_at)
    VALUES (v_order_id, p_portal_token_hash, 'order_portal', v_now + interval '30 days');
  END IF;

  INSERT INTO public.admin_notifications (alert_type, entity_type, entity_id, reference_number, title, summary)
  VALUES ('new_reservation_order', 'orders', v_order_id, p_order_number,
    'New 24h Hold Order: ' || p_order_number, p_customer_name || ' placed a 24h thrift hold order.');

  RETURN v_order_id;
END;
$$;
REVOKE ALL ON FUNCTION public._create_order_with_reservation_core(
  uuid, text, text, text, text, text, jsonb, text, timestamptz, text, text, jsonb
) FROM PUBLIC, anon, authenticated;

-- [R10A] create_my_order_with_reservation(...) & [R10B] create_guest_order_with_reservation(...)
CREATE OR REPLACE FUNCTION public.create_my_order_with_reservation(
  p_customer_name text, p_customer_whatsapp text, p_customer_email text,
  p_notification_preference text, p_requested_fulfilment_preference text, p_delivery_address jsonb,
  p_customer_notes text, p_returns_policy_acknowledged_at timestamptz, p_order_number text, p_items jsonb
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required for create_my_order_with_reservation.' USING ERRCODE = '42501';
  END IF;
  RETURN public._create_order_with_reservation_core(
    v_uid, p_customer_name, p_customer_whatsapp, p_customer_email,
    p_notification_preference, p_requested_fulfilment_preference, p_delivery_address,
    p_customer_notes, p_returns_policy_acknowledged_at, p_order_number, NULL, p_items
  );
END;
$$;
REVOKE ALL ON FUNCTION public.create_my_order_with_reservation(text, text, text, text, text, jsonb, text, timestamptz, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_my_order_with_reservation(text, text, text, text, text, jsonb, text, timestamptz, text, jsonb) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.create_guest_order_with_reservation(
  p_customer_name text, p_customer_whatsapp text, p_customer_email text,
  p_notification_preference text, p_requested_fulfilment_preference text, p_delivery_address jsonb,
  p_customer_notes text, p_returns_policy_acknowledged_at timestamptz, p_order_number text,
  p_portal_token_hash text, p_items jsonb
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'create_guest_order_with_reservation requires service_role.' USING ERRCODE = '42501';
  END IF;
  IF pg_catalog.length(COALESCE(p_portal_token_hash, '')) <> 64 THEN
    RAISE EXCEPTION 'Valid 64-character SHA-256 portal token hash is required for guest orders.' USING ERRCODE = '22023';
  END IF;
  RETURN public._create_order_with_reservation_core(
    NULL, p_customer_name, p_customer_whatsapp, p_customer_email,
    p_notification_preference, p_requested_fulfilment_preference, p_delivery_address,
    p_customer_notes, p_returns_policy_acknowledged_at, p_order_number, p_portal_token_hash, p_items
  );
END;
$$;
REVOKE ALL ON FUNCTION public.create_guest_order_with_reservation(text, text, text, text, text, jsonb, text, timestamptz, text, text, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_guest_order_with_reservation(text, text, text, text, text, jsonb, text, timestamptz, text, text, jsonb) TO service_role;

-- [R11] create_custom_request(...) (authenticated ONLY — registration mandatory)
CREATE OR REPLACE FUNCTION public.create_custom_request(
  p_request_number text, p_saved_measurement_id uuid, p_notification_preference text,
  p_whatsapp_number text, p_email text, p_service_type text, p_deliverable_type text,
  p_garment_type text, p_style_notes text, p_fabric_notes text,
  p_measurements_in jsonb, p_desired_date date, p_attachments jsonb DEFAULT '[]'::jsonb
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_customer_id uuid := auth.uid();
  v_req_id uuid := gen_random_uuid();
  v_profile public.profiles%ROWTYPE;
  v_att record;
BEGIN
  IF v_customer_id IS NULL THEN RAISE EXCEPTION 'Authentication required.' USING ERRCODE = '42501'; END IF;
  SELECT * INTO v_profile FROM public.profiles WHERE id = v_customer_id FOR UPDATE;
  IF v_profile.id IS NULL THEN RAISE EXCEPTION 'Profile not found.' USING ERRCODE = 'P0002'; END IF;

  IF p_whatsapp_number IS NOT NULL OR p_email IS NOT NULL THEN
    UPDATE public.profiles
    SET whatsapp_number = COALESCE(NULLIF(pg_catalog.btrim(p_whatsapp_number), ''), whatsapp_number),
        email = COALESCE(NULLIF(pg_catalog.btrim(p_email), ''), email),
        notification_preference = COALESCE(notification_preference, p_notification_preference)
    WHERE id = v_customer_id;
  END IF;

  INSERT INTO public.custom_requests (
    id, request_number, customer_id, saved_measurement_id, notification_preference,
    service_type, deliverable_type, garment_type, style_notes, fabric_notes,
    measurement_unit, measurements_in, desired_date, status
  ) VALUES (
    v_req_id, p_request_number, v_customer_id, p_saved_measurement_id, p_notification_preference,
    p_service_type, p_deliverable_type, p_garment_type, p_style_notes, p_fabric_notes,
    'in', p_measurements_in, p_desired_date, 'submitted'
  );

  IF p_attachments IS NOT NULL AND pg_catalog.jsonb_array_length(p_attachments) > 0 THEN
    FOR v_att IN
      SELECT (e ->> 'storage_path') AS storage_path, (e ->> 'file_type') AS file_type, (e ->> 'file_size_bytes')::integer AS file_size_bytes
      FROM pg_catalog.jsonb_array_elements(p_attachments) AS e
    LOOP
      INSERT INTO public.custom_request_attachments (custom_request_id, storage_path, file_type, file_size_bytes, uploaded_by)
      VALUES (v_req_id, v_att.storage_path, v_att.file_type, v_att.file_size_bytes, v_customer_id);
    END LOOP;
  END IF;

  INSERT INTO public.communication_logs (custom_request_id, channel, event_type, summary, actor_profile_id)
  VALUES (v_req_id, 'website_portal', 'custom_request_submitted', 'Custom request submitted.', v_customer_id);
  INSERT INTO public.admin_notifications (alert_type, entity_type, entity_id, reference_number, title, summary)
  VALUES ('new_custom_request', 'custom_requests', v_req_id, p_request_number,
    'New Custom Request: ' || p_request_number, v_profile.full_name || ' submitted a ' || p_service_type || ' request.');

  RETURN v_req_id;
END;
$$;
REVOKE ALL ON FUNCTION public.create_custom_request(
  text, uuid, text, text, text, text, text, text, text, text, jsonb, date, jsonb
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_custom_request(
  text, uuid, text, text, text, text, text, text, text, text, jsonb, date, jsonb
) TO authenticated, service_role;

-- [R12] record_agreement_version(...) (Admin ONLY; Level 3 -> Level 4 lock order)
-- V7: Enforces strict payment schedule rules (0 items for full_upfront; >=1 valid item summing to total for staged plans).
CREATE OR REPLACE FUNCTION public.record_agreement_version(
  p_order_id uuid, p_custom_request_id uuid, p_quote_kind text,
  p_base_price_minor integer, p_additional_charges_minor integer, p_amendment_fee_minor integer, p_delivery_fee_minor integer,
  p_payment_arrangement text, p_payment_deadline date, p_fulfilment_method text, p_expected_fulfilment_date date,
  p_agreed_terms_summary text, p_revision_reason text DEFAULT NULL,
  p_charge_breakdown jsonb DEFAULT '[]'::jsonb, p_schedule_items jsonb DEFAULT '[]'::jsonb
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_agreement_id uuid;
  v_next_ver integer;
  v_version_id uuid := gen_random_uuid();
  v_total integer := p_base_price_minor + p_additional_charges_minor + p_amendment_fee_minor + p_delivery_fee_minor;
  v_sched_arr jsonb := COALESCE(p_schedule_items, '[]'::jsonb);
  v_sched_count integer := 0;
  v_sched_sum integer := 0;
  v_elem jsonb;
  v_inst_num integer;
  v_amt_minor integer;
  v_label text;
  v_due_date date;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may record agreement versions.' USING ERRCODE = '42501';
  END IF;
  IF (p_order_id IS NULL) = (p_custom_request_id IS NULL) THEN
    RAISE EXCEPTION 'Supply exactly one of order_id or custom_request_id.' USING ERRCODE = '22023';
  END IF;
  IF pg_catalog.jsonb_typeof(v_sched_arr) <> 'array' THEN
    RAISE EXCEPTION 'p_schedule_items must be a JSON array.' USING ERRCODE = '22023';
  END IF;

  v_sched_count := pg_catalog.jsonb_array_length(v_sched_arr);
  IF p_payment_arrangement = 'full_upfront' AND v_sched_count <> 0 THEN
    RAISE EXCEPTION 'full_upfront payment arrangement must have an empty payment schedule (got % items).', v_sched_count
      USING ERRCODE = '23514';
  END IF;
  IF p_payment_arrangement IN ('deposit_and_balance', 'instalments') AND v_sched_count < 1 THEN
    RAISE EXCEPTION '% payment arrangement requires at least 1 valid payment schedule item.', p_payment_arrangement
      USING ERRCODE = '23514';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'agreement_rpc', true);

  IF p_order_id IS NOT NULL THEN
    SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
    IF v_order.id IS NULL OR v_order.status IN ('expired', 'cancelled', 'completed')
       OR (v_order.origin_workflow = 'reservation_hold' AND v_order.reservation_expires_at <= v_now) THEN
      RAISE EXCEPTION 'Order is expired, cancelled, or closed.' USING ERRCODE = 'P0001';
    END IF;
    IF p_payment_arrangement <> 'full_upfront' THEN
      RAISE EXCEPTION 'Orders require full_upfront payment arrangement.' USING ERRCODE = '23514';
    END IF;
    SELECT id INTO v_agreement_id FROM public.agreements WHERE order_id = p_order_id FOR UPDATE;
  ELSE
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = p_custom_request_id FOR UPDATE;
    IF v_custom.id IS NULL OR v_custom.status IN ('declined', 'cancelled', 'completed') THEN
      RAISE EXCEPTION 'Custom request is closed.' USING ERRCODE = 'P0001';
    END IF;
    SELECT id INTO v_agreement_id FROM public.agreements WHERE custom_request_id = p_custom_request_id FOR UPDATE;
  END IF;

  IF v_agreement_id IS NULL THEN
    v_agreement_id := gen_random_uuid();
    INSERT INTO public.agreements (id, order_id, custom_request_id, status)
    VALUES (v_agreement_id, p_order_id, p_custom_request_id, 'pending_customer_confirmation');
    v_next_ver := 1;
  ELSE
    SELECT COALESCE(MAX(version_number), 0) + 1 INTO v_next_ver FROM public.agreement_versions WHERE agreement_id = v_agreement_id;
    UPDATE public.agreement_versions SET customer_decision = 'superseded', customer_decided_at = v_now
    WHERE agreement_id = v_agreement_id AND customer_decision = 'pending';
    UPDATE public.agreements SET status = 'pending_customer_confirmation', updated_at = v_now WHERE id = v_agreement_id;
  END IF;

  INSERT INTO public.agreement_versions (
    id, agreement_id, version_number, quote_kind, base_price_minor, additional_charges_minor,
    amendment_fee_minor, delivery_fee_minor, total_agreed_minor, payment_arrangement,
    payment_deadline, fulfilment_method, expected_fulfilment_date, agreed_terms_summary,
    revision_reason, charge_breakdown, created_by_admin_id
  ) VALUES (
    v_version_id, v_agreement_id, v_next_ver, p_quote_kind, p_base_price_minor, p_additional_charges_minor,
    p_amendment_fee_minor, p_delivery_fee_minor, v_total, p_payment_arrangement,
    p_payment_deadline, p_fulfilment_method, p_expected_fulfilment_date, p_agreed_terms_summary,
    p_revision_reason, p_charge_breakdown, v_admin_id
  );

  IF v_sched_count > 0 THEN
    FOR v_elem IN SELECT * FROM pg_catalog.jsonb_array_elements(v_sched_arr) LOOP
      IF COALESCE(v_elem ->> 'installment_number', '') !~ '^[0-9]+$'
         OR COALESCE(v_elem ->> 'amount_minor', '') !~ '^[0-9]+$' THEN
        RAISE EXCEPTION 'Schedule items require positive integer installment_number and amount_minor.' USING ERRCODE = '22023';
      END IF;
      v_inst_num := (v_elem ->> 'installment_number')::integer;
      v_amt_minor := (v_elem ->> 'amount_minor')::integer;
      v_label := NULLIF(pg_catalog.btrim(COALESCE(v_elem ->> 'label', '')), '');
      v_due_date := NULLIF(pg_catalog.btrim(COALESCE(v_elem ->> 'due_date', '')), '')::date;

      IF v_inst_num <= 0 OR v_amt_minor <= 0 OR v_label IS NULL OR v_due_date IS NULL THEN
        RAISE EXCEPTION 'Each schedule item requires installment_number >= 1, amount_minor > 0, label, and due_date.' USING ERRCODE = '23514';
      END IF;

      INSERT INTO public.payment_schedule_items (agreement_version_id, installment_number, label, amount_minor, due_date)
      VALUES (v_version_id, v_inst_num, v_label, v_amt_minor, v_due_date);

      v_sched_sum := v_sched_sum + v_amt_minor;
    END LOOP;

    IF v_sched_sum <> v_total THEN
      RAISE EXCEPTION 'Payment schedule sum (%) must equal total_agreed_minor (%).', v_sched_sum, v_total USING ERRCODE = '23514';
    END IF;
  END IF;

  UPDATE public.agreements SET current_version_id = v_version_id, updated_at = v_now WHERE id = v_agreement_id;

  IF p_order_id IS NOT NULL THEN
    UPDATE public.orders SET status = 'agreement_pending', updated_at = v_now
    WHERE id = p_order_id AND status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending');
    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (p_order_id, 'website_portal', 'agreement_version_recorded', 'Agreement version recorded for customer confirmation.', v_admin_id);
  ELSE
    UPDATE public.custom_requests SET status = 'agreement_pending', updated_at = v_now
    WHERE id = p_custom_request_id AND status NOT IN ('declined', 'cancelled', 'completed');
    INSERT INTO public.communication_logs (custom_request_id, channel, event_type, summary, actor_profile_id)
    VALUES (p_custom_request_id, 'website_portal', 'agreement_version_recorded', 'Agreement version recorded for customer confirmation.', v_admin_id);
  END IF;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'agreement.version_recorded', 'agreement_versions', v_version_id,
    pg_catalog.jsonb_build_object('agreement_id', v_agreement_id, 'version_number', v_next_ver, 'total_agreed_minor', v_total, 'schedule_count', v_sched_count));
  RETURN v_version_id;
END;
$$;
REVOKE ALL ON FUNCTION public.record_agreement_version(
  uuid, uuid, text, integer, integer, integer, integer, text, date, text, date, text, text, jsonb, jsonb
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_agreement_version(
  uuid, uuid, text, integer, integer, integer, integer, text, date, text, date, text, text, jsonb, jsonb
) TO authenticated, service_role;

-- [R13] _apply_agreement_decision(...) — Level 3 -> Level 4 -> Level 5
CREATE OR REPLACE FUNCTION public._apply_agreement_decision(
  p_agreement_version_id uuid, p_decision text, p_customer_id uuid,
  p_confirmed_via text, p_portal_token_hash text, p_decision_note text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_now timestamptz := pg_catalog.now();
  v_agreement_id uuid;
  v_order_id uuid;
  v_custom_request_id uuid;
  v_version public.agreement_versions%ROWTYPE;
  v_agreement public.agreements%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_token_id uuid := NULL;
  v_outstanding integer;
  v_pay_status text;
  v_next_status text;
  v_ref text;
BEGIN
  IF p_decision NOT IN ('confirmed', 'declined') THEN
    RAISE EXCEPTION 'Decision must be confirmed or declined.' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'agreement_rpc', true);

  SELECT av.agreement_id, a.order_id, a.custom_request_id
  INTO v_agreement_id, v_order_id, v_custom_request_id
  FROM public.agreement_versions av
  JOIN public.agreements a ON a.id = av.agreement_id
  WHERE av.id = p_agreement_version_id;
  IF v_agreement_id IS NULL THEN RAISE EXCEPTION 'Agreement version not found.' USING ERRCODE = 'P0002'; END IF;

  IF v_order_id IS NOT NULL THEN
    SELECT * INTO v_order FROM public.orders WHERE id = v_order_id FOR UPDATE;
    IF v_order.id IS NULL OR v_order.status IN ('expired', 'cancelled', 'completed')
       OR (v_order.origin_workflow = 'reservation_hold' AND v_order.reservation_expires_at <= v_now) THEN
      RAISE EXCEPTION 'Cannot confirm an expired, cancelled, or completed order.' USING ERRCODE = 'P0001';
    END IF;
    v_ref := v_order.order_number;
  ELSE
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = v_custom_request_id FOR UPDATE;
    IF v_custom.id IS NULL OR v_custom.status IN ('declined', 'cancelled', 'completed') THEN
      RAISE EXCEPTION 'Custom request is closed.' USING ERRCODE = 'P0001';
    END IF;
    v_ref := v_custom.request_number;
  END IF;

  SELECT * INTO v_agreement FROM public.agreements WHERE id = v_agreement_id FOR UPDATE;
  SELECT * INTO v_version FROM public.agreement_versions WHERE id = p_agreement_version_id FOR UPDATE;
  IF v_agreement.current_version_id IS DISTINCT FROM v_version.id OR v_version.customer_decision <> 'pending' THEN
    RAISE EXCEPTION 'Only the current pending agreement version may be decided.' USING ERRCODE = 'P0001';
  END IF;

  IF p_confirmed_via = 'authenticated_portal' THEN
    IF v_order_id IS NOT NULL THEN
      IF p_customer_id IS NULL OR v_order.customer_id IS DISTINCT FROM p_customer_id THEN
        RAISE EXCEPTION 'Authenticated customer does not own this order.' USING ERRCODE = '42501';
      END IF;
    ELSE
      IF p_customer_id IS NULL OR v_custom.customer_id IS DISTINCT FROM p_customer_id THEN
        RAISE EXCEPTION 'Authenticated customer does not own this custom request.' USING ERRCODE = '42501';
      END IF;
    END IF;
  ELSIF p_confirmed_via = 'secure_guest_link' THEN
    IF v_order_id IS NULL OR v_order.customer_id IS NOT NULL THEN
      RAISE EXCEPTION 'Guest confirmation is permitted only for guest orders.' USING ERRCODE = '42501';
    END IF;
    SELECT t.id INTO v_token_id
    FROM public.order_access_tokens t
    WHERE t.order_id = v_order_id AND t.token_hash = p_portal_token_hash
      AND t.revoked_at IS NULL AND t.expires_at > v_now
      AND t.scope IN ('order_portal', 'agreement_review')
    FOR UPDATE;
    IF v_token_id IS NULL THEN
      RAISE EXCEPTION 'Invalid, revoked, or expired guest access token.' USING ERRCODE = '42501';
    END IF;
    UPDATE public.order_access_tokens SET last_used_at = v_now WHERE id = v_token_id;
  ELSE
    RAISE EXCEPTION 'Invalid confirmation channel.' USING ERRCODE = '22023';
  END IF;

  UPDATE public.agreement_versions
  SET customer_decision = p_decision, confirmed_by_customer_id = p_customer_id,
      confirmed_via = p_confirmed_via, confirmed_token_id = v_token_id,
      customer_decided_at = v_now, customer_decision_note = p_decision_note
  WHERE id = v_version.id;

  UPDATE public.agreements SET status = p_decision, updated_at = v_now WHERE id = v_agreement.id;

  IF v_order_id IS NOT NULL THEN
    IF p_decision = 'confirmed' THEN
      UPDATE public.orders SET agreed_total_minor = v_version.total_agreed_minor, status = 'agreement_confirmed', updated_at = v_now
      WHERE id = v_order_id;
    ELSE
      UPDATE public.orders SET status = 'negotiating', updated_at = v_now WHERE id = v_order_id;
    END IF;
    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_order_id, 'website_portal', 'agreement_' || p_decision,
      'Customer ' || p_decision || ' agreement v' || v_version.version_number || '.', p_customer_id);
  ELSE
    IF p_decision = 'confirmed' THEN
      v_outstanding := GREATEST(v_version.total_agreed_minor - v_custom.amount_verified_minor, 0);
      v_pay_status := CASE
        WHEN v_custom.amount_verified_minor >= v_version.total_agreed_minor THEN 'fully_verified'
        WHEN v_custom.amount_verified_minor > 0 THEN 'partially_verified' ELSE 'unpaid' END;
      v_next_status := CASE
        WHEN v_custom.status IN ('in_production', 'fitting_ready', 'ready_for_delivery') AND v_outstanding > 0 THEN 'payment_pending'
        WHEN v_custom.status IN ('in_production', 'fitting_ready', 'ready_for_delivery') AND v_outstanding = 0 THEN v_custom.status
        ELSE 'agreement_confirmed' END;
      UPDATE public.custom_requests
      SET agreed_total_minor = v_version.total_agreed_minor, outstanding_balance_minor = v_outstanding,
          payment_verification_status = v_pay_status, status = v_next_status, updated_at = v_now
      WHERE id = v_custom_request_id;
    ELSE
      UPDATE public.custom_requests SET status = 'negotiating', updated_at = v_now WHERE id = v_custom_request_id;
    END IF;
    INSERT INTO public.communication_logs (custom_request_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_custom_request_id, 'website_portal', 'agreement_' || p_decision,
      'Customer ' || p_decision || ' agreement v' || v_version.version_number || '.', p_customer_id);
  END IF;

  INSERT INTO public.admin_notifications (alert_type, entity_type, entity_id, reference_number, title, summary)
  VALUES (CASE WHEN p_decision = 'confirmed' THEN 'agreement_confirmed' ELSE 'agreement_declined' END,
    'agreements', v_agreement.id, v_ref, 'Agreement ' || p_decision || ': ' || v_ref,
    'Customer ' || p_decision || ' agreement v' || v_version.version_number || '.');

  RETURN v_version.id;
END;
$$;
REVOKE ALL ON FUNCTION public._apply_agreement_decision(uuid, text, uuid, text, text, text) FROM PUBLIC, anon, authenticated, service_role;

-- [R14] confirm_my_agreement_version(...) & [R15] confirm_guest_agreement_version(...)
CREATE OR REPLACE FUNCTION public.confirm_my_agreement_version(
  p_agreement_version_id uuid, p_decision text, p_decision_note text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authenticated customer session required.' USING ERRCODE = '42501'; END IF;
  RETURN public._apply_agreement_decision(p_agreement_version_id, p_decision, v_uid, 'authenticated_portal', NULL, p_decision_note);
END;
$$;
REVOKE ALL ON FUNCTION public.confirm_my_agreement_version(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_my_agreement_version(uuid, text, text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.confirm_guest_agreement_version(
  p_agreement_version_id uuid, p_decision text, p_portal_token_hash text, p_decision_note text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'confirm_guest_agreement_version requires service_role.' USING ERRCODE = '42501';
  END IF;
  RETURN public._apply_agreement_decision(p_agreement_version_id, p_decision, NULL, 'secure_guest_link', p_portal_token_hash, p_decision_note);
END;
$$;
REVOKE ALL ON FUNCTION public.confirm_guest_agreement_version(uuid, text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_guest_agreement_version(uuid, text, text, text) TO service_role;

-- [R16-CORE], [R16A], [R16B], [R16C] Payment Claims & Evidence
CREATE OR REPLACE FUNCTION public._submit_payment_claim_core(
  p_order_id uuid, p_custom_request_id uuid, p_agreement_version_id uuid, p_payment_schedule_item_id uuid,
  p_payment_type text, p_method text, p_amount_minor integer, p_claim_reference text, p_proof_storage_path text,
  p_submitted_by_profile_id uuid, p_recorded_by_admin_id uuid, p_portal_token_hash text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_now timestamptz := pg_catalog.now();
  v_payment_id uuid := gen_random_uuid();
  v_status text := CASE WHEN p_proof_storage_path IS NOT NULL THEN 'proof_submitted' ELSE 'claimed' END;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_token_id uuid;
  v_ref text;
BEGIN
  IF (p_order_id IS NULL) = (p_custom_request_id IS NULL) THEN
    RAISE EXCEPTION 'Supply exactly one of order_id or custom_request_id.' USING ERRCODE = '22023';
  END IF;

  IF p_order_id IS NOT NULL THEN
    SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
    IF v_order.id IS NULL THEN RAISE EXCEPTION 'Order not found.' USING ERRCODE = 'P0002'; END IF;
    IF p_recorded_by_admin_id IS NULL THEN
      IF p_submitted_by_profile_id IS NOT NULL THEN
        IF v_order.customer_id IS DISTINCT FROM p_submitted_by_profile_id THEN
          RAISE EXCEPTION 'Authenticated customer does not own this order.' USING ERRCODE = '42501';
        END IF;
      ELSE
        IF v_order.customer_id IS NOT NULL THEN
          RAISE EXCEPTION 'Registered customer order requires authenticated session.' USING ERRCODE = '42501';
        END IF;
        SELECT t.id INTO v_token_id FROM public.order_access_tokens t
        WHERE t.order_id = p_order_id AND t.token_hash = p_portal_token_hash
          AND t.revoked_at IS NULL AND t.expires_at > v_now AND t.scope = 'order_portal'
        FOR UPDATE;
        IF v_token_id IS NULL THEN RAISE EXCEPTION 'Valid guest portal token required for payment claim.' USING ERRCODE = '42501'; END IF;
        UPDATE public.order_access_tokens SET last_used_at = v_now WHERE id = v_token_id;
      END IF;
    END IF;
    v_ref := v_order.order_number;
  ELSE
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = p_custom_request_id FOR UPDATE;
    IF v_custom.id IS NULL THEN RAISE EXCEPTION 'Custom request not found.' USING ERRCODE = 'P0002'; END IF;
    IF p_recorded_by_admin_id IS NULL AND (p_submitted_by_profile_id IS NULL OR v_custom.customer_id IS DISTINCT FROM p_submitted_by_profile_id) THEN
      RAISE EXCEPTION 'Custom request ownership mismatch.' USING ERRCODE = '42501';
    END IF;
    v_ref := v_custom.request_number;
  END IF;

  INSERT INTO public.payments (
    id, order_id, custom_request_id, agreement_version_id, payment_schedule_item_id,
    payment_type, method, amount_minor, status, customer_claim_reference, proof_storage_path,
    submitted_by_profile_id, recorded_by_admin_id
  ) VALUES (
    v_payment_id, p_order_id, p_custom_request_id, p_agreement_version_id, p_payment_schedule_item_id,
    p_payment_type, p_method, p_amount_minor, v_status, p_claim_reference, p_proof_storage_path,
    p_submitted_by_profile_id, p_recorded_by_admin_id
  );

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'payment_rpc', true);
  IF p_order_id IS NOT NULL THEN
    UPDATE public.orders SET status = 'payment_pending', updated_at = v_now WHERE id = p_order_id AND status = 'agreement_confirmed';
    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (p_order_id, 'website_portal', 'payment_' || v_status, 'Payment claim/proof submitted for admin verification.',
      COALESCE(p_recorded_by_admin_id, p_submitted_by_profile_id));
  ELSE
    UPDATE public.custom_requests SET status = 'payment_pending', updated_at = v_now WHERE id = p_custom_request_id AND status = 'agreement_confirmed';
    INSERT INTO public.communication_logs (custom_request_id, channel, event_type, summary, actor_profile_id)
    VALUES (p_custom_request_id, 'website_portal', 'payment_' || v_status, 'Payment claim/proof submitted for admin verification.',
      COALESCE(p_recorded_by_admin_id, p_submitted_by_profile_id));
  END IF;

  INSERT INTO public.admin_notifications (alert_type, entity_type, entity_id, reference_number, title, summary)
  VALUES ('payment_claim_submitted', 'payments', v_payment_id, v_ref,
    'Payment Claim Awaiting Verification: ' || v_ref, 'Manual bank verification required for ' || v_ref || '.');

  RETURN v_payment_id;
END;
$$;
REVOKE ALL ON FUNCTION public._submit_payment_claim_core(uuid, uuid, uuid, uuid, text, text, integer, text, text, uuid, uuid, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.submit_my_payment_claim(
  p_order_id uuid, p_custom_request_id uuid, p_agreement_version_id uuid, p_payment_schedule_item_id uuid,
  p_payment_type text, p_method text, p_amount_minor integer, p_claim_reference text, p_proof_storage_path text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authenticated session required.' USING ERRCODE = '42501'; END IF;
  RETURN public._submit_payment_claim_core(
    p_order_id, p_custom_request_id, p_agreement_version_id, p_payment_schedule_item_id,
    p_payment_type, p_method, p_amount_minor, p_claim_reference, p_proof_storage_path, v_uid, NULL, NULL
  );
END;
$$;
REVOKE ALL ON FUNCTION public.submit_my_payment_claim(uuid, uuid, uuid, uuid, text, text, integer, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_my_payment_claim(uuid, uuid, uuid, uuid, text, text, integer, text, text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.submit_guest_payment_claim(
  p_order_id uuid, p_agreement_version_id uuid, p_payment_type text, p_method text,
  p_amount_minor integer, p_claim_reference text, p_proof_storage_path text, p_portal_token_hash text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'submit_guest_payment_claim requires service_role.' USING ERRCODE = '42501';
  END IF;
  RETURN public._submit_payment_claim_core(
    p_order_id, NULL, p_agreement_version_id, NULL,
    p_payment_type, p_method, p_amount_minor, p_claim_reference, p_proof_storage_path, NULL, NULL, p_portal_token_hash
  );
END;
$$;
REVOKE ALL ON FUNCTION public.submit_guest_payment_claim(uuid, uuid, text, text, integer, text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_guest_payment_claim(uuid, uuid, text, text, integer, text, text, text) TO service_role;

CREATE OR REPLACE FUNCTION public.admin_record_payment_evidence(
  p_order_id uuid, p_custom_request_id uuid, p_agreement_version_id uuid, p_payment_schedule_item_id uuid,
  p_payment_type text, p_method text, p_amount_minor integer, p_claim_reference text, p_proof_storage_path text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may record payment evidence.' USING ERRCODE = '42501';
  END IF;
  RETURN public._submit_payment_claim_core(
    p_order_id, p_custom_request_id, p_agreement_version_id, p_payment_schedule_item_id,
    p_payment_type, p_method, p_amount_minor, p_claim_reference, p_proof_storage_path, NULL, v_admin_id, NULL
  );
END;
$$;
REVOKE ALL ON FUNCTION public.admin_record_payment_evidence(uuid, uuid, uuid, uuid, text, text, integer, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_record_payment_evidence(uuid, uuid, uuid, uuid, text, text, integer, text, text) TO authenticated, service_role;

-- [R17] verify_payment(...) — Level 1 (products ASC) -> Level 3 (order/custom) -> Level 4 (agreements/version) -> Level 5 (reservations ASC) -> Level 6 (payments)
CREATE OR REPLACE FUNCTION public.verify_payment(p_payment_id uuid, p_verification_note text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_pay public.payments%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_version public.agreement_versions%ROWTYPE;
  v_agreement public.agreements%ROWTYPE;
  v_sched public.payment_schedule_items%ROWTYPE;
  v_oi record;
  v_res public.inventory_reservations%ROWTYPE;
  v_pid uuid;
  v_prior_verified integer := 0;
  v_verified_sum integer;
  v_outstanding integer;
  v_pay_status text;
  v_next_due date;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may verify payments.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_pay FROM public.payments WHERE id = p_payment_id;
  IF v_pay.id IS NULL THEN RAISE EXCEPTION 'Payment not found.' USING ERRCODE = 'P0002'; END IF;
  IF v_pay.status = 'verified' THEN RETURN v_pay.id; END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'payment_rpc', true);

  IF v_pay.order_id IS NOT NULL THEN
    -- Level 1: products ASC
    FOR v_pid IN
      SELECT DISTINCT pid FROM (
        SELECT oi.product_id AS pid FROM public.order_items oi WHERE oi.order_id = v_pay.order_id
        UNION
        SELECT r.product_id AS pid FROM public.inventory_reservations r WHERE r.order_id = v_pay.order_id
      ) u ORDER BY pid ASC
    LOOP
      PERFORM 1 FROM public.products WHERE id = v_pid FOR UPDATE;
    END LOOP;

    -- Level 3 -> Level 4 -> Level 5 -> Level 6
    SELECT * INTO v_order FROM public.orders WHERE id = v_pay.order_id FOR UPDATE;
    SELECT * INTO v_agreement FROM public.agreements WHERE order_id = v_order.id FOR UPDATE;
    SELECT * INTO v_version FROM public.agreement_versions WHERE id = v_pay.agreement_version_id FOR UPDATE;

    IF v_order.origin_workflow = 'reservation_hold' THEN
      PERFORM 1 FROM public.inventory_reservations r
      WHERE r.order_id = v_order.id ORDER BY r.product_id ASC, r.id ASC FOR UPDATE;
    END IF;

    SELECT * INTO v_pay FROM public.payments WHERE id = p_payment_id FOR UPDATE;
    IF v_pay.status = 'verified' THEN RETURN v_pay.id; END IF;
    IF v_pay.status NOT IN ('claimed', 'proof_submitted') THEN
      RAISE EXCEPTION 'Payment in status % cannot be verified.', v_pay.status USING ERRCODE = 'P0001';
    END IF;

    IF v_version.id IS NULL OR v_agreement.id IS NULL OR v_agreement.status <> 'confirmed'
       OR v_agreement.current_version_id IS DISTINCT FROM v_pay.agreement_version_id
       OR v_version.agreement_id IS DISTINCT FROM v_agreement.id
       OR v_version.customer_decision <> 'confirmed' THEN
      RAISE EXCEPTION 'Payment verification requires current customer-confirmed agreement version.' USING ERRCODE = '23514';
    END IF;
    IF v_pay.payment_schedule_item_id IS NOT NULL OR v_pay.payment_type <> 'full' THEN
      RAISE EXCEPTION 'Order payments must be unscheduled full payments.' USING ERRCODE = '23514';
    END IF;
    IF v_order.status IN ('expired', 'cancelled', 'completed')
       OR (v_order.origin_workflow = 'reservation_hold' AND v_order.reservation_expires_at <= v_now) THEN
      RAISE EXCEPTION 'Cannot verify payment after reservation expiry, completion, or cancellation.' USING ERRCODE = 'P0001';
    END IF;
    IF v_order.agreed_total_minor IS NULL OR v_pay.amount_minor <> v_version.total_agreed_minor
       OR v_pay.amount_minor <> v_order.agreed_total_minor THEN
      RAISE EXCEPTION 'Order verification requires 100%% of confirmed agreed_total_minor.' USING ERRCODE = '23514';
    END IF;

    UPDATE public.payments
    SET status = 'verified', verified_by_admin_id = v_admin_id, verified_at = v_now,
        verification_note = p_verification_note, updated_at = v_now
    WHERE id = v_pay.id;

    IF NOT v_order.inventory_allocated THEN
      FOR v_oi IN
        SELECT * FROM public.order_items WHERE order_id = v_order.id AND item_status = 'active' ORDER BY product_id ASC
      LOOP
        IF v_order.origin_workflow = 'reservation_hold' THEN
          SELECT * INTO v_res FROM public.inventory_reservations
          WHERE order_id = v_order.id AND product_id = v_oi.product_id;
          IF v_res.id IS NULL OR v_res.status <> 'held' OR v_res.expires_at <= v_now OR v_res.quantity <> v_oi.quantity THEN
            RAISE EXCEPTION 'Missing, expired, or mismatched reservation for product %.', v_oi.product_id USING ERRCODE = 'P0001';
          END IF;
          UPDATE public.inventory_reservations SET status = 'converted', resolved_at = v_now WHERE id = v_res.id;
        END IF;

        UPDATE public.products
        SET stock_quantity = stock_quantity - v_oi.quantity,
            status = CASE WHEN stock_quantity - v_oi.quantity = 0 THEN 'sold' ELSE status END,
            confirmed_sale_order_id = CASE WHEN is_one_of_one THEN v_order.id ELSE confirmed_sale_order_id END,
            updated_at = v_now
        WHERE id = v_oi.product_id AND stock_quantity >= v_oi.quantity
          AND (NOT is_one_of_one OR confirmed_sale_order_id IS NULL OR confirmed_sale_order_id = v_order.id)
          AND confirmed_sale_enquiry_id IS NULL;
        IF NOT FOUND THEN
          RAISE EXCEPTION 'Product % lacks sufficient unallocated stock.', v_oi.product_id USING ERRCODE = 'P0001';
        END IF;
      END LOOP;
    END IF;

    UPDATE public.orders SET inventory_allocated = true, status = 'payment_verified', updated_at = v_now WHERE id = v_order.id;
    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_order.id, 'website_portal', 'payment_verified', '100% payment manually verified.', v_admin_id);
  ELSE
    -- Level 3 -> Level 4 -> Level 6
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = v_pay.custom_request_id FOR UPDATE;
    SELECT * INTO v_agreement FROM public.agreements WHERE custom_request_id = v_custom.id FOR UPDATE;
    SELECT * INTO v_version FROM public.agreement_versions WHERE id = v_pay.agreement_version_id FOR UPDATE;
    SELECT * INTO v_pay FROM public.payments WHERE id = p_payment_id FOR UPDATE;

    IF v_pay.status = 'verified' THEN RETURN v_pay.id; END IF;
    IF v_pay.status NOT IN ('claimed', 'proof_submitted') THEN
      RAISE EXCEPTION 'Payment in status % cannot be verified.', v_pay.status USING ERRCODE = 'P0001';
    END IF;
    IF v_version.id IS NULL OR v_agreement.id IS NULL OR v_agreement.status <> 'confirmed'
       OR v_agreement.current_version_id IS DISTINCT FROM v_pay.agreement_version_id
       OR v_version.agreement_id IS DISTINCT FROM v_agreement.id
       OR v_version.customer_decision <> 'confirmed' THEN
      RAISE EXCEPTION 'Custom payment verification requires current customer-confirmed agreement version.' USING ERRCODE = '23514';
    END IF;

    IF v_version.payment_arrangement = 'full_upfront' AND v_pay.payment_schedule_item_id IS NOT NULL THEN
      RAISE EXCEPTION 'full_upfront agreement cannot verify a scheduled milestone payment.' USING ERRCODE = '23514';
    END IF;
    IF v_pay.payment_schedule_item_id IS NOT NULL THEN
      SELECT * INTO v_sched FROM public.payment_schedule_items
      WHERE id = v_pay.payment_schedule_item_id AND agreement_version_id = v_version.id;
      IF v_sched.id IS NULL OR v_pay.amount_minor <> v_sched.amount_minor THEN
        RAISE EXCEPTION 'Payment schedule item mismatch or amount deviation.' USING ERRCODE = '23514';
      END IF;
    END IF;

    SELECT COALESCE(pg_catalog.sum(amount_minor), 0)::integer INTO v_prior_verified
    FROM public.payments WHERE custom_request_id = v_custom.id AND status = 'verified';
    IF (v_prior_verified + v_pay.amount_minor) > v_version.total_agreed_minor THEN
      RAISE EXCEPTION 'Verified payment cumulative sum would exceed current agreed total.' USING ERRCODE = '23514';
    END IF;

    UPDATE public.payments
    SET status = 'verified', verified_by_admin_id = v_admin_id, verified_at = v_now,
        verification_note = p_verification_note, updated_at = v_now
    WHERE id = v_pay.id;

    v_verified_sum := v_prior_verified + v_pay.amount_minor;
    v_outstanding := GREATEST(COALESCE(v_custom.agreed_total_minor, v_version.total_agreed_minor) - v_verified_sum, 0);
    v_pay_status := CASE
      WHEN v_verified_sum >= COALESCE(v_custom.agreed_total_minor, v_version.total_agreed_minor) THEN 'fully_verified'
      WHEN v_verified_sum > 0 THEN 'partially_verified' ELSE 'unpaid' END;

    SELECT MIN(psi.due_date) INTO v_next_due
    FROM public.payment_schedule_items psi
    WHERE psi.agreement_version_id = v_agreement.current_version_id
      AND NOT EXISTS (SELECT 1 FROM public.payments p2 WHERE p2.payment_schedule_item_id = psi.id AND p2.status = 'verified');

    UPDATE public.custom_requests
    SET amount_verified_minor = v_verified_sum, outstanding_balance_minor = v_outstanding,
        payment_verification_status = v_pay_status, next_payment_deadline = v_next_due, updated_at = v_now
    WHERE id = v_custom.id;

    INSERT INTO public.communication_logs (custom_request_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_custom.id, 'website_portal', 'payment_verified', 'Custom payment verified (' || v_pay_status || ').', v_admin_id);
  END IF;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'payment.verified', 'payments', v_pay.id,
    pg_catalog.jsonb_build_object('amount_minor', v_pay.amount_minor, 'order_id', v_pay.order_id, 'custom_request_id', v_pay.custom_request_id));
  RETURN v_pay.id;
END;
$$;
REVOKE ALL ON FUNCTION public.verify_payment(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.verify_payment(uuid, text) TO authenticated, service_role;

-- [R18] reject_payment(...)
CREATE OR REPLACE FUNCTION public.reject_payment(p_payment_id uuid, p_rejection_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_pay public.payments%ROWTYPE;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may reject payments.' USING ERRCODE = '42501';
  END IF;
  IF pg_catalog.btrim(COALESCE(p_rejection_reason, '')) = '' THEN
    RAISE EXCEPTION 'Rejection reason is required.' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'payment_rpc', true);
  SELECT * INTO v_pay FROM public.payments WHERE id = p_payment_id FOR UPDATE;
  IF v_pay.id IS NULL THEN RAISE EXCEPTION 'Payment not found.' USING ERRCODE = 'P0002'; END IF;
  IF v_pay.status NOT IN ('claimed', 'proof_submitted') THEN
    RAISE EXCEPTION 'Only unverified claims/proofs may be rejected.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.payments
  SET status = 'rejected', rejected_by_admin_id = v_admin_id, rejected_at = v_now,
      rejection_reason = p_rejection_reason, updated_at = v_now
  WHERE id = p_payment_id;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'payment.rejected', 'payments', p_payment_id, pg_catalog.jsonb_build_object('reason', p_rejection_reason));
  RETURN p_payment_id;
END;
$$;
REVOKE ALL ON FUNCTION public.reject_payment(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reject_payment(uuid, text) TO authenticated, service_role;

-- [R19] reverse_payment(...) — Level 3 (order/custom) -> Level 4 (agreement) -> Level 6 (payments/pre-dispatch deliveries)
-- V7.1: Strictly records financial refund. On thrift orders, cancels the order & active agreement, rejects any
--       lingering unverified claims, and cancels un-dispatched deliveries so refunded orders never stay payable or
--       fulfilment-ready. Deliberately does NOT auto-restock products or auto-reverse order_items/enquiry_items.
CREATE OR REPLACE FUNCTION public.reverse_payment(
  p_payment_id uuid, p_refund_reason text, p_refund_reference text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_pay public.payments%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_agr public.agreements%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_rejected_pay_ids uuid[];
  v_cancelled_delivery_ids uuid[];
  v_verified_sum integer;
  v_outstanding integer;
  v_pay_status text;
  v_next_status text;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may reverse/refund verified payments.' USING ERRCODE = '42501';
  END IF;
  IF pg_catalog.btrim(COALESCE(p_refund_reason, '')) = '' THEN
    RAISE EXCEPTION 'Refund/reversal reason is required.' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'payment_rpc', true);
  SELECT * INTO v_pay FROM public.payments WHERE id = p_payment_id;
  IF v_pay.id IS NULL THEN RAISE EXCEPTION 'Payment not found.' USING ERRCODE = 'P0002'; END IF;

  IF v_pay.custom_request_id IS NOT NULL THEN
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = v_pay.custom_request_id FOR UPDATE;
  ELSE
    SELECT * INTO v_order FROM public.orders WHERE id = v_pay.order_id FOR UPDATE;
    SELECT * INTO v_agr FROM public.agreements WHERE order_id = v_order.id FOR UPDATE;
  END IF;

  SELECT * INTO v_pay FROM public.payments WHERE id = p_payment_id FOR UPDATE;
  IF v_pay.status <> 'verified' THEN
    RAISE EXCEPTION 'Only verified payments may be reversed/refunded.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.payments
  SET status = 'refunded', refunded_by_admin_id = v_admin_id, refunded_at = v_now,
      refund_reference = p_refund_reference, refund_reason = p_refund_reason, updated_at = v_now
  WHERE id = p_payment_id;

  IF v_pay.custom_request_id IS NOT NULL THEN
    SELECT COALESCE(pg_catalog.sum(amount_minor), 0)::integer INTO v_verified_sum
    FROM public.payments WHERE custom_request_id = v_custom.id AND status = 'verified';
    v_outstanding := GREATEST(COALESCE(v_custom.agreed_total_minor, 0) - v_verified_sum, 0);
    v_pay_status := CASE
      WHEN v_custom.agreed_total_minor IS NOT NULL AND v_verified_sum >= v_custom.agreed_total_minor THEN 'fully_verified'
      WHEN v_verified_sum > 0 THEN 'partially_verified' ELSE 'unpaid' END;
    v_next_status := CASE
      WHEN v_custom.status IN ('in_production', 'fitting_ready', 'ready_for_delivery') AND v_outstanding > 0 THEN 'payment_pending'
      ELSE v_custom.status END;

    UPDATE public.custom_requests
    SET amount_verified_minor = v_verified_sum, outstanding_balance_minor = v_outstanding,
        payment_verification_status = v_pay_status, status = v_next_status, updated_at = v_now
    WHERE id = v_custom.id;

    INSERT INTO public.communication_logs (custom_request_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_custom.id, 'website_portal', 'payment_refunded', 'Verified payment reversed/refunded; custom balance recomputed.', v_admin_id);
  ELSE
    SELECT ARRAY(
      SELECT p.id FROM public.payments p
      WHERE p.order_id = v_order.id AND p.id <> p_payment_id AND p.status IN ('claimed', 'proof_submitted')
      ORDER BY p.id ASC FOR UPDATE
    ) INTO v_rejected_pay_ids;

    IF v_rejected_pay_ids IS NOT NULL AND pg_catalog.array_length(v_rejected_pay_ids, 1) IS NOT NULL THEN
      UPDATE public.payments
      SET status = 'rejected',
          rejected_by_admin_id = v_admin_id,
          rejected_at = v_now,
          rejection_reason = 'Automatically rejected due to order payment refund: ' || p_refund_reason,
          updated_at = v_now
      WHERE id = ANY(v_rejected_pay_ids);

      UPDATE public.admin_notifications
      SET status = 'resolved', resolved_at = v_now, acknowledged_by_admin_id = COALESCE(acknowledged_by_admin_id, v_admin_id)
      WHERE entity_type = 'payments' AND entity_id = ANY(v_rejected_pay_ids) AND status <> 'resolved';
    END IF;

    IF v_agr.id IS NOT NULL THEN
      UPDATE public.agreement_versions
      SET customer_decision = 'superseded', customer_decided_at = v_now
      WHERE agreement_id = v_agr.id AND customer_decision = 'pending';

      UPDATE public.agreements
      SET status = CASE WHEN status IN ('expired', 'cancelled') THEN status ELSE 'cancelled' END,
          updated_at = v_now
      WHERE id = v_agr.id;
    END IF;

    UPDATE public.orders
    SET status = CASE WHEN status IN ('expired', 'cancelled') THEN status ELSE 'cancelled' END,
        updated_at = v_now
    WHERE id = v_order.id;

    SELECT ARRAY(
      SELECT d.id FROM public.deliveries d
      WHERE d.order_id = v_order.id AND d.status IN ('pending', 'preparing', 'ready_for_pickup')
      ORDER BY d.id ASC FOR UPDATE
    ) INTO v_cancelled_delivery_ids;

    IF v_cancelled_delivery_ids IS NOT NULL AND pg_catalog.array_length(v_cancelled_delivery_ids, 1) IS NOT NULL THEN
      UPDATE public.deliveries
      SET status = 'cancelled', updated_by_admin_id = v_admin_id, updated_at = v_now
      WHERE id = ANY(v_cancelled_delivery_ids);
    END IF;

    UPDATE public.admin_notifications
    SET status = 'resolved', resolved_at = v_now, acknowledged_by_admin_id = COALESCE(acknowledged_by_admin_id, v_admin_id)
    WHERE entity_type IN ('orders', 'agreements', 'payments')
      AND entity_id IN (v_order.id, COALESCE(v_agr.id, v_order.id), p_payment_id)
      AND status <> 'resolved';

    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_order.id, 'website_portal', 'payment_refunded',
      'Verified order payment recorded as refunded externally; order & agreement cancelled while product stock remains held under manual admin inspection control.',
      v_admin_id);
  END IF;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'payment.reversed', 'payments', p_payment_id,
    pg_catalog.jsonb_build_object(
      'amount_minor', v_pay.amount_minor,
      'order_id', v_pay.order_id,
      'custom_request_id', v_pay.custom_request_id,
      'order_cancelled', (v_pay.order_id IS NOT NULL),
      'inventory_restored', false,
      'cancelled_pre_dispatch_deliveries', COALESCE(pg_catalog.array_length(v_cancelled_delivery_ids, 1), 0),
      'rejected_pending_claims', COALESCE(pg_catalog.array_length(v_rejected_pay_ids, 1), 0),
      'refund_reference', p_refund_reference,
      'reason', p_refund_reason
    ));
  RETURN p_payment_id;
END;
$$;
REVOKE ALL ON FUNCTION public.reverse_payment(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reverse_payment(uuid, text, text) TO authenticated, service_role;

-- [R20] release_expired_reservations() (service_role ONLY)
CREATE OR REPLACE FUNCTION public.release_expired_reservations()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_now timestamptz := pg_catalog.now();
  v_expired_order_ids uuid[];
  v_lock_pids uuid[];
  v_pid uuid;
  v_order public.orders%ROWTYPE;
  v_expired_count integer := 0;
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'release_expired_reservations requires service_role.' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'reservation_rpc', true);

  SELECT ARRAY(
    SELECT DISTINCT r.order_id FROM public.inventory_reservations r WHERE r.status = 'held' AND r.expires_at <= v_now
  ) INTO v_expired_order_ids;
  IF v_expired_order_ids IS NULL OR pg_catalog.array_length(v_expired_order_ids, 1) IS NULL THEN
    RETURN 0;
  END IF;

  SELECT ARRAY(
    SELECT DISTINCT r.product_id FROM public.inventory_reservations r
    WHERE r.order_id = ANY(v_expired_order_ids) AND r.status = 'held' ORDER BY r.product_id ASC
  ) INTO v_lock_pids;

  FOREACH v_pid IN ARRAY v_lock_pids LOOP
    PERFORM 1 FROM public.products WHERE id = v_pid FOR UPDATE;
  END LOOP;

  FOR v_order IN SELECT * FROM public.orders WHERE id = ANY(v_expired_order_ids) ORDER BY id ASC FOR UPDATE LOOP
    IF v_order.status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending') THEN
      UPDATE public.orders SET status = 'expired', expired_at = v_now, updated_at = v_now WHERE id = v_order.id;
      UPDATE public.agreements SET status = 'expired', updated_at = v_now
      WHERE order_id = v_order.id AND status IN ('pending_customer_confirmation', 'confirmed', 'declined');

      UPDATE public.inventory_reservations
      SET status = 'expired', expired_at = v_now, resolved_at = v_now, expiry_notified_at = v_now
      WHERE id IN (
        SELECT r.id FROM public.inventory_reservations r
        WHERE r.order_id = v_order.id AND r.status = 'held'
        ORDER BY r.product_id ASC, r.id ASC FOR UPDATE
      );

      INSERT INTO public.communication_logs (order_id, channel, event_type, summary)
      VALUES (v_order.id, 'website_portal', 'reservation_expired', '24-hour reservation expired via scheduled sweep.');

      INSERT INTO public.notification_logs (order_id, profile_id, channel, event_type, attempt_status)
      SELECT v_order.id, v_order.customer_id, ch, 'reservation_expired', 'queued'
      FROM unnest(CASE v_order.notification_preference WHEN 'both' THEN ARRAY['whatsapp','email'] WHEN 'email_only' THEN ARRAY['email'] ELSE ARRAY['whatsapp'] END) AS ch;

      INSERT INTO public.admin_notifications (alert_type, entity_type, entity_id, reference_number, title, summary)
      VALUES ('reservation_expiring_or_expired', 'orders', v_order.id, v_order.order_number,
        'Reservation Expired: ' || v_order.order_number, 'Unpaid 24h hold expired automatically.');
      v_expired_count := v_expired_count + 1;
    END IF;
  END LOOP;

  UPDATE public.products p SET status = 'active', updated_at = v_now
  WHERE p.id = ANY(v_lock_pids) AND p.is_one_of_one = true AND p.status = 'reserved' AND p.stock_quantity > 0
    AND NOT EXISTS (SELECT 1 FROM public.inventory_reservations r WHERE r.product_id = p.id AND r.status = 'held' AND r.expires_at > v_now);

  RETURN v_expired_count;
END;
$$;
REVOKE ALL ON FUNCTION public.release_expired_reservations() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.release_expired_reservations() TO service_role;

-- [R21-CORE], [R21A], [R21B], [R22] Returns & Exchanges
CREATE OR REPLACE FUNCTION public._submit_thrift_return_request_core(
  p_request_number text, p_order_id uuid, p_order_item_id uuid,
  p_claim_category text, p_request_type text, p_requested_resolution text,
  p_customer_reason text, p_evidence_items jsonb, p_customer_id uuid, p_portal_token_hash text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_now timestamptz := pg_catalog.now();
  v_ret_id uuid := gen_random_uuid();
  v_order public.orders%ROWTYPE;
  v_item public.order_items%ROWTYPE;
  v_token_id uuid;
  v_receipt_at timestamptz;
  v_deadline timestamptz;
  v_within_24h boolean;
  v_evidence_cnt integer := COALESCE(pg_catalog.jsonb_array_length(p_evidence_items), 0);
  v_snapshot jsonb := '{}'::jsonb;
  v_orig_pid uuid := NULL;
  v_ev record;
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', 'return_rpc', true);

  SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
  IF v_order.id IS NULL THEN RAISE EXCEPTION 'Order not found.' USING ERRCODE = 'P0002'; END IF;

  IF p_customer_id IS NOT NULL THEN
    IF v_order.customer_id IS DISTINCT FROM p_customer_id THEN
      RAISE EXCEPTION 'Authenticated customer does not own this order.' USING ERRCODE = '42501';
    END IF;
  ELSE
    IF v_order.customer_id IS NOT NULL THEN
      RAISE EXCEPTION 'Registered customer order requires authenticated session.' USING ERRCODE = '42501';
    END IF;
    SELECT t.id INTO v_token_id FROM public.order_access_tokens t
    WHERE t.order_id = p_order_id AND t.token_hash = p_portal_token_hash
      AND t.revoked_at IS NULL AND t.expires_at > v_now AND t.scope = 'order_portal'
    FOR UPDATE;
    IF v_token_id IS NULL THEN RAISE EXCEPTION 'Valid guest portal token required for return request.' USING ERRCODE = '42501'; END IF;
    UPDATE public.order_access_tokens SET last_used_at = v_now WHERE id = v_token_id;
  END IF;

  SELECT COALESCE(d.delivered_at, d.collected_at) INTO v_receipt_at
  FROM public.deliveries d WHERE d.order_id = p_order_id AND d.status IN ('delivered', 'collected')
  ORDER BY COALESCE(d.delivered_at, d.collected_at) DESC LIMIT 1;
  IF v_receipt_at IS NULL THEN
    RAISE EXCEPTION 'Return requests require a stamped delivered_at or collected_at timestamp.' USING ERRCODE = 'P0001';
  END IF;

  v_deadline := v_receipt_at + interval '24 hours';
  v_within_24h := (v_now <= v_deadline);
  IF p_claim_category IN ('general_exchange', 'significantly_different_from_description') AND NOT v_within_24h THEN
    RAISE EXCEPTION '24-hour post-delivery/collection return window expired at %.', v_deadline USING ERRCODE = 'P0001';
  END IF;

  IF p_order_item_id IS NOT NULL THEN
    SELECT * INTO v_item FROM public.order_items WHERE id = p_order_item_id AND order_id = p_order_id;
    IF v_item.id IS NULL THEN RAISE EXCEPTION 'Order item does not belong to order.' USING ERRCODE = '23503'; END IF;
    IF v_item.item_status <> 'active' THEN
      RAISE EXCEPTION 'Cannot submit return request for a reversed order item.' USING ERRCODE = 'P0001';
    END IF;
    v_orig_pid := v_item.product_id;
    v_snapshot := pg_catalog.jsonb_build_object(
      'product_slug', v_item.product_slug_snapshot, 'product_title', v_item.product_title_snapshot,
      'description', v_item.description_snapshot, 'condition_grade', v_item.condition_grade_snapshot,
      'size_label', v_item.size_label_snapshot, 'garment_measurements_in', v_item.garment_measurements_in_snapshot,
      'primary_image_path', v_item.primary_image_path_snapshot, 'listed_unit_price_minor', v_item.listed_unit_price_minor_snapshot,
      'quantity', v_item.quantity
    );
  END IF;

  INSERT INTO public.thrift_return_requests (
    id, request_number, order_id, order_item_id, original_product_id, original_listing_snapshot,
    customer_id, customer_name, customer_whatsapp, claim_category, request_type,
    requested_resolution, customer_reason, delivered_or_collected_at, exchange_deadline_at,
    submitted_within_24h, is_late_submission, evidence_count, status, created_at
  ) VALUES (
    v_ret_id, p_request_number, p_order_id, p_order_item_id, v_orig_pid, v_snapshot,
    v_order.customer_id, v_order.customer_name, v_order.customer_whatsapp, p_claim_category, p_request_type,
    p_requested_resolution, p_customer_reason, v_receipt_at, v_deadline,
    v_within_24h, NOT v_within_24h, v_evidence_cnt, 'submitted', v_now
  );

  IF v_evidence_cnt > 0 THEN
    FOR v_ev IN
      SELECT (e ->> 'storage_path') AS storage_path, (e ->> 'mime_type') AS mime_type, (e ->> 'file_size_bytes')::integer AS file_size_bytes
      FROM pg_catalog.jsonb_array_elements(p_evidence_items) AS e
    LOOP
      INSERT INTO public.thrift_return_evidence (return_request_id, order_id, storage_path, mime_type, file_size_bytes, uploaded_by_profile_id)
      VALUES (v_ret_id, p_order_id, v_ev.storage_path, v_ev.mime_type, v_ev.file_size_bytes, p_customer_id);
    END LOOP;
  END IF;

  INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
  VALUES (p_order_id, 'website_portal', 'return_requested', 'Return/complaint ' || p_request_number || ' submitted.', p_customer_id);
  INSERT INTO public.admin_notifications (alert_type, entity_type, entity_id, reference_number, title, summary)
  VALUES ('return_requested', 'thrift_return_requests', v_ret_id, p_request_number,
    'Return / Complaint: ' || p_request_number, p_claim_category || ' submitted on order ' || v_order.order_number || '.');

  RETURN v_ret_id;
END;
$$;
REVOKE ALL ON FUNCTION public._submit_thrift_return_request_core(text, uuid, uuid, text, text, text, text, jsonb, uuid, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.submit_my_thrift_return_request(
  p_request_number text, p_order_id uuid, p_order_item_id uuid, p_claim_category text,
  p_request_type text, p_requested_resolution text, p_customer_reason text, p_evidence_items jsonb DEFAULT '[]'::jsonb
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authenticated customer session required.' USING ERRCODE = '42501'; END IF;
  RETURN public._submit_thrift_return_request_core(
    p_request_number, p_order_id, p_order_item_id, p_claim_category, p_request_type,
    p_requested_resolution, p_customer_reason, p_evidence_items, v_uid, NULL
  );
END;
$$;
REVOKE ALL ON FUNCTION public.submit_my_thrift_return_request(text, uuid, uuid, text, text, text, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_my_thrift_return_request(text, uuid, uuid, text, text, text, text, jsonb) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.submit_guest_thrift_return_request(
  p_request_number text, p_order_id uuid, p_order_item_id uuid, p_claim_category text,
  p_request_type text, p_requested_resolution text, p_customer_reason text, p_evidence_items jsonb, p_portal_token_hash text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'submit_guest_thrift_return_request requires service_role.' USING ERRCODE = '42501';
  END IF;
  RETURN public._submit_thrift_return_request_core(
    p_request_number, p_order_id, p_order_item_id, p_claim_category, p_request_type,
    p_requested_resolution, p_customer_reason, p_evidence_items, NULL, p_portal_token_hash
  );
END;
$$;
REVOKE ALL ON FUNCTION public.submit_guest_thrift_return_request(text, uuid, uuid, text, text, text, text, jsonb, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_guest_thrift_return_request(text, uuid, uuid, text, text, text, text, jsonb, text) TO service_role;

-- [R22] decide_thrift_return_request(...) — Level 1 (replacement product) -> Level 3 (order) -> Level 6 (return)
CREATE OR REPLACE FUNCTION public.decide_thrift_return_request(
  p_return_request_id uuid, p_status text, p_decision_reason text,
  p_approved_amount_minor integer DEFAULT NULL, p_replacement_product_id uuid DEFAULT NULL,
  p_returned_item_condition_notes text DEFAULT NULL, p_external_handling_note text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_ret_lookup public.thrift_return_requests%ROWTYPE;
  v_repl public.products%ROWTYPE;
  v_held_qty integer;
  v_order public.orders%ROWTYPE;
  v_ret public.thrift_return_requests%ROWTYPE;
  v_eff_notes text;
  v_eff_ext text;
  v_max_refundable integer;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may decide return requests.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_ret_lookup FROM public.thrift_return_requests WHERE id = p_return_request_id;
  IF v_ret_lookup.id IS NULL THEN RAISE EXCEPTION 'Return request not found.' USING ERRCODE = 'P0002'; END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'return_rpc', true);

  IF p_replacement_product_id IS NOT NULL THEN
    SELECT * INTO v_repl FROM public.products WHERE id = p_replacement_product_id FOR UPDATE;
    IF v_repl.id IS NULL OR v_repl.status <> 'active' OR v_repl.stock_quantity <= 0 THEN
      RAISE EXCEPTION 'Exchange replacement product % must be active with available stock.', p_replacement_product_id USING ERRCODE = 'P0001';
    END IF;
    SELECT COALESCE(pg_catalog.sum(r.quantity), 0)::integer INTO v_held_qty
    FROM public.inventory_reservations r WHERE r.product_id = v_repl.id AND r.status = 'held' AND r.expires_at > v_now;
    IF (v_repl.stock_quantity - v_held_qty) <= 0 THEN
      RAISE EXCEPTION 'Exchange replacement product % has an active reservation hold.', v_repl.title USING ERRCODE = 'P0001';
    END IF;
  END IF;

  SELECT * INTO v_order FROM public.orders WHERE id = v_ret_lookup.order_id FOR UPDATE;
  SELECT * INTO v_ret FROM public.thrift_return_requests WHERE id = p_return_request_id FOR UPDATE;

  v_eff_notes := COALESCE(p_returned_item_condition_notes, v_ret.returned_item_condition_notes);
  v_eff_ext := COALESCE(p_external_handling_note, v_ret.external_handling_note);

  IF p_status IN ('approved_exchange', 'approved_misdescribed_exchange') THEN
    IF (p_status = 'approved_exchange' AND v_ret.claim_category <> 'general_exchange')
       OR (p_status = 'approved_misdescribed_exchange' AND v_ret.claim_category <> 'significantly_different_from_description') THEN
      RAISE EXCEPTION 'Approval status % invalid for claim category %.', p_status, v_ret.claim_category USING ERRCODE = '23514';
    END IF;
    IF p_replacement_product_id IS NULL OR p_replacement_product_id IS NOT DISTINCT FROM v_ret.original_product_id THEN
      RAISE EXCEPTION 'Approved exchange requires a distinct replacement product.' USING ERRCODE = '23514';
    END IF;
    IF pg_catalog.btrim(COALESCE(v_eff_notes, '')) = '' THEN
      RAISE EXCEPTION 'Approved exchange requires returned_item_condition_notes.' USING ERRCODE = '23514';
    END IF;
  ELSIF p_status IN ('approved_refund_exception', 'approved_misdescribed_refund') THEN
    IF (p_status = 'approved_refund_exception' AND v_ret.claim_category <> 'change_of_mind')
       OR (p_status = 'approved_misdescribed_refund' AND v_ret.claim_category <> 'significantly_different_from_description') THEN
      RAISE EXCEPTION 'Refund status % invalid for claim category %.', p_status, v_ret.claim_category USING ERRCODE = '23514';
    END IF;
    v_max_refundable := COALESCE(v_order.agreed_total_minor, v_order.listed_subtotal_minor);
    IF p_approved_amount_minor IS NULL OR p_approved_amount_minor <= 0 OR p_approved_amount_minor > v_max_refundable THEN
      RAISE EXCEPTION 'Approved refund must be > 0 and <= order total (%).', v_max_refundable USING ERRCODE = '23514';
    END IF;
  ELSIF p_status = 'completed_externally' THEN
    IF pg_catalog.btrim(COALESCE(v_eff_ext, '')) = '' THEN
      RAISE EXCEPTION 'completed_externally requires external_handling_note.' USING ERRCODE = '23514';
    END IF;
  END IF;

  UPDATE public.thrift_return_requests
  SET status = p_status, decision_reason = p_decision_reason, approved_amount_minor = p_approved_amount_minor,
      exchange_replacement_product_id = COALESCE(p_replacement_product_id, exchange_replacement_product_id),
      returned_item_condition_notes = v_eff_notes,
      decided_by_admin_id = COALESCE(decided_by_admin_id, v_admin_id),
      decided_at = COALESCE(decided_at, v_now),
      completed_externally_at = CASE WHEN p_status = 'completed_externally' THEN COALESCE(completed_externally_at, v_now) ELSE completed_externally_at END,
      external_handling_note = v_eff_ext,
      updated_at = v_now
  WHERE id = p_return_request_id;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'return.decided', 'thrift_return_requests', p_return_request_id,
    pg_catalog.jsonb_build_object('old_status', v_ret.status, 'new_status', p_status, 'approved_amount_minor', p_approved_amount_minor, 'replacement_product_id', p_replacement_product_id));
  RETURN p_return_request_id;
END;
$$;
REVOKE ALL ON FUNCTION public.decide_thrift_return_request(uuid, text, text, integer, uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.decide_thrift_return_request(uuid, text, text, integer, uuid, text, text) TO authenticated, service_role;

-- [R23A] update_my_notification_preference(...) & [R23B] update_guest_notification_preference(...)
CREATE OR REPLACE FUNCTION public.update_my_notification_preference(
  p_order_id uuid, p_custom_request_id uuid, p_notification_preference text,
  p_email text DEFAULT NULL, p_whatsapp_number text DEFAULT NULL
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authenticated session required.' USING ERRCODE = '42501'; END IF;
  IF (p_order_id IS NULL) = (p_custom_request_id IS NULL) THEN
    RAISE EXCEPTION 'Supply exactly one of order_id or custom_request_id.' USING ERRCODE = '22023';
  END IF;

  PERFORM 1 FROM public.profiles WHERE id = v_uid FOR UPDATE;
  IF p_order_id IS NOT NULL THEN
    SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
    IF v_order.id IS NULL OR v_order.customer_id IS DISTINCT FROM v_uid THEN RAISE EXCEPTION 'Order not found or unauthorized.' USING ERRCODE = '42501'; END IF;
    UPDATE public.orders
    SET notification_preference = p_notification_preference, customer_email = COALESCE(p_email, customer_email),
        customer_whatsapp = COALESCE(p_whatsapp_number, customer_whatsapp), updated_at = v_now
    WHERE id = p_order_id;
  ELSE
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = p_custom_request_id FOR UPDATE;
    IF v_custom.id IS NULL OR v_custom.customer_id IS DISTINCT FROM v_uid THEN RAISE EXCEPTION 'Custom request not found or unauthorized.' USING ERRCODE = '42501'; END IF;
    UPDATE public.profiles
    SET email = COALESCE(p_email, email), whatsapp_number = COALESCE(p_whatsapp_number, whatsapp_number),
        notification_preference = COALESCE(notification_preference, p_notification_preference), updated_at = v_now
    WHERE id = v_uid;
    UPDATE public.custom_requests SET notification_preference = p_notification_preference, updated_at = v_now WHERE id = p_custom_request_id;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.update_my_notification_preference(uuid, uuid, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_my_notification_preference(uuid, uuid, text, text, text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.update_guest_notification_preference(
  p_order_id uuid, p_portal_token_hash text, p_notification_preference text,
  p_email text DEFAULT NULL, p_whatsapp_number text DEFAULT NULL
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_now timestamptz := pg_catalog.now();
  v_order public.orders%ROWTYPE;
  v_token_id uuid;
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'update_guest_notification_preference requires service_role.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
  IF v_order.id IS NULL OR v_order.customer_id IS NOT NULL THEN RAISE EXCEPTION 'Guest order not found.' USING ERRCODE = '42501'; END IF;

  SELECT t.id INTO v_token_id FROM public.order_access_tokens t
  WHERE t.order_id = p_order_id AND t.token_hash = p_portal_token_hash
    AND t.revoked_at IS NULL AND t.expires_at > v_now AND t.scope = 'order_portal'
  FOR UPDATE;
  IF v_token_id IS NULL THEN RAISE EXCEPTION 'Invalid, revoked, or expired guest access token.' USING ERRCODE = '42501'; END IF;

  UPDATE public.order_access_tokens SET last_used_at = v_now WHERE id = v_token_id;
  UPDATE public.orders
  SET notification_preference = p_notification_preference, customer_email = COALESCE(p_email, customer_email),
      customer_whatsapp = COALESCE(p_whatsapp_number, customer_whatsapp), updated_at = v_now
  WHERE id = p_order_id;
END;
$$;
REVOKE ALL ON FUNCTION public.update_guest_notification_preference(uuid, text, text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.update_guest_notification_preference(uuid, text, text, text, text) TO service_role;
