-- =============================================================================
-- TIANAH EMPIRE — Phase 2 Step 4B.2 Verification Test Suite (V7.1 Section 10.1)
-- =============================================================================
-- STATUS: NOT EXECUTED
-- LOCATION: supabase/tests/ (intentionally outside supabase/migrations/ so
--           `supabase db push` / `migration up` never applies test SQL)
-- PURPOSE: Run manually against an isolated local/staging PostgreSQL database
--          ONLY AFTER Migrations 01–08 have been applied. Wrapped in
--          BEGIN; ... ROLLBACK; blocks so all 25 tests leave zero persistent rows.
-- =============================================================================

BEGIN;

-- Test 1: Role escalation blocked under authenticated role (expects 42501 / insufficient_privilege)
DO $$
DECLARE
  v_uid uuid := gen_random_uuid();
BEGIN
  INSERT INTO auth.users (id, email, email_confirmed_at)
  VALUES (v_uid, 'cust_t1@example.com', pg_catalog.now());

  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_uid::text, true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);

  BEGIN
    UPDATE public.profiles SET role = 'admin' WHERE id = v_uid;
    RAISE EXCEPTION 'FAIL: Customer role escalation succeeded!';
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '42501' THEN
    NULL;
  END;
  RESET ROLE;
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', true);
END $$;

-- Test 2: Inch measurement JSON validation rejects unknown keys, strings, negatives, and empty objects
DO $$
BEGIN
  IF public.is_valid_measurements_in('{"bust": 36.5, "waist": 28}'::jsonb) IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'FAIL: Valid inches object rejected!';
  END IF;
  IF public.is_valid_measurements_in('{"bust": -36}'::jsonb)
     OR public.is_valid_measurements_in('{"bust": "36"}'::jsonb)
     OR public.is_valid_measurements_in('{"arbitrary_key": 36}'::jsonb)
     OR public.is_valid_measurements_in('{}'::jsonb) THEN
    RAISE EXCEPTION 'FAIL: Invalid measurement object accepted!';
  END IF;
END $$;

-- Test 3: Direct derived-column edits & contradictory product stock/status CHECKs blocked
DO $$
DECLARE
  v_cust uuid := gen_random_uuid();
  v_req uuid := gen_random_uuid();
  v_prod uuid := gen_random_uuid();
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_cust, 'c3@example.com', pg_catalog.now());
  UPDATE public.profiles SET whatsapp_number = '+2348012345678', notification_preference = 'whatsapp_only' WHERE id = v_cust;

  INSERT INTO public.custom_requests (
    id, request_number, customer_id, notification_preference, service_type,
    deliverable_type, garment_type, style_notes, measurements_in
  ) VALUES (
    v_req, 'TE-CUS-20261211-TST3', v_cust, 'whatsapp_only', 'custom_dressmaking',
    'physical_garment', 'Gown', 'Aso-ebi', '{"bust": 36, "waist": 28}'::jsonb
  );

  BEGIN
    UPDATE public.custom_requests SET payment_verification_status = 'fully_verified', status = 'in_production' WHERE id = v_req;
    RAISE EXCEPTION 'FAIL: Direct derived custom_requests update succeeded without RPC!';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  BEGIN
    INSERT INTO public.products (
      id, title, slug, description, product_type, condition_grade,
      size_label, listed_price_minor, is_one_of_one, stock_quantity, status
    ) VALUES (
      v_prod, 'Contradictory Sold', 'contradictory-sold-t3', 'Test', 'thrift', 'mint', 'S', 1000000, true, 1, 'sold'
    );
    RAISE EXCEPTION 'FAIL: Sold product with stock > 0 was accepted!';
  EXCEPTION WHEN check_violation THEN NULL;
  END;

  INSERT INTO public.products (
    id, title, slug, description, product_type, condition_grade,
    size_label, listed_price_minor, is_one_of_one, stock_quantity, status
  ) VALUES (
    v_prod, 'Protected Stock', 'protected-stock-t3', 'Test', 'thrift', 'mint', 'S', 1000000, true, 1, 'active'
  );

  BEGIN
    UPDATE public.products SET status = 'sold', stock_quantity = 0 WHERE id = v_prod;
    RAISE EXCEPTION 'FAIL: Direct product status update bypassed controlled RPC!';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END $$;

-- Test 4: Enquiry creation preserves active product; double one-off sale blocked; cancelled history preserved
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_prod uuid := gen_random_uuid();
  v_enq1 uuid;
  v_enq2 uuid;
  v_status text;
BEGIN
  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_admin, 'adm_t4@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES (v_cat, 'Luxury Thrift T4', 'luxury-thrift-t4', 'whatsapp_enquiry');
  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES (v_prod, v_cat, 'Silk Slip Dress', 'silk-slip-dress-t4', 'Vintage silk dress', 'thrift', 'mint', 'M', 4500000, true, 1, 'active');

  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
  v_enq1 := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T401', 'Ada', '+2348011111111', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );
  v_enq2 := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T402', 'Bisi', '+2348022222222', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM public.mark_enquiry_whatsapp_redirected(v_enq1);

  SELECT status INTO v_status FROM public.products WHERE id = v_prod;
  IF v_status <> 'active' THEN RAISE EXCEPTION 'FAIL: Enquiry changed product status to %!', v_status; END IF;

  PERFORM public.record_enquiry_outcome(v_enq1, 'sale_confirmed', 4200000, 'Agreed 42k on WhatsApp');
  SELECT status INTO v_status FROM public.products WHERE id = v_prod;
  IF v_status <> 'sold' THEN RAISE EXCEPTION 'FAIL: Product did not become sold!'; END IF;

  BEGIN
    PERFORM public.record_enquiry_outcome(v_enq2, 'sale_confirmed', 4500000, 'Duplicate buyer attempt');
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Second customer confirmed on sold one-off product!';
  EXCEPTION WHEN SQLSTATE 'P0001' OR unique_violation THEN NULL;
  END;

  PERFORM public.record_enquiry_outcome(v_enq2, 'item_unavailable', NULL, 'Item already sold to Ada');
END $$;

-- Test 5: Active reservation hold blocks both competing enquiries and enquiry sale confirmation; expired hold auto-sweeps
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_prod uuid := gen_random_uuid();
  v_enq_early uuid;
  v_order_hold uuid;
  v_enq_after_exp uuid;
BEGIN
  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_admin, 'adm_t5@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES (v_cat, 'Hold Thrift T5', 'hold-thrift-t5', 'whatsapp_enquiry');
  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES (v_prod, v_cat, 'Beaded Clutch', 'beaded-clutch-t5', 'Vintage bag', 'thrift', 'mint', 'One Size', 2500000, true, 1, 'active');

  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
  v_enq_early := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T501', 'Chika', '+2348033333333', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );

  -- Admin shifts product to reservation_hold and customer places 24h hold
  UPDATE public.products SET sales_workflow_override = 'reservation_hold' WHERE id = v_prod;
  v_order_hold := public.create_guest_order_with_reservation(
    'Dara', '+2348044444444', NULL, 'whatsapp_only', 'delivery', '{"city":"Lagos"}'::jsonb, NULL,
    pg_catalog.now(), 'TE-ORD-20261211-T501', pg_catalog.repeat('a', 64),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );

  -- Even if workflow shifts back to whatsapp_enquiry while held, active hold blocks competing enquiries & sale confirmations
  UPDATE public.products SET sales_workflow_override = 'whatsapp_enquiry' WHERE id = v_prod;
  BEGIN
    PERFORM public.create_guest_whatsapp_enquiry(
      'TE-ENQ-20261211-T502', 'Efe', '+2348055555555', NULL, 'whatsapp_only', NULL,
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
    );
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Competing WhatsApp enquiry bypassed active reservation hold!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  BEGIN
    PERFORM public.record_enquiry_outcome(v_enq_early, 'sale_confirmed', 2500000, 'Bypass hold attempt');
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Enquiry sale confirmation bypassed active reservation hold!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'reservation_rpc', true);

  -- Simulate expiry through the controlled lifecycle sweep.
  -- Never mutate immutable reservation deadlines.
  PERFORM 1 FROM public.products WHERE id = v_prod FOR UPDATE;

  PERFORM public._sweep_expired_reservations_locked(
    ARRAY[v_order_hold],
    ARRAY[v_prod],
    pg_catalog.now() + interval '25 hours'
  );

  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);

  v_enq_after_exp := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T503', 'Efe', '+2348055555555', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );
  IF v_enq_after_exp IS NULL THEN RAISE EXCEPTION 'FAIL: Post-expiry enquiry failed!'; END IF;
END $$;

-- Test 6: Customer identity spoofing & authenticated vs guest isolation
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cust1 uuid := gen_random_uuid();
  v_cust2 uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_prod uuid := gen_random_uuid();
  v_order1 uuid;
  v_ver1 uuid;
BEGIN
  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES
    (v_admin, 'adm_t6@example.com', pg_catalog.now()),
    (v_cust1, 'c6a@example.com', pg_catalog.now()),
    (v_cust2, 'c6b@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES (v_cat, 'Hold T6', 'hold-t6', 'reservation_hold');
  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES (v_prod, v_cat, 'Identity Test Dress', 'identity-test-t6', 'Test', 'thrift', 'mint', 'S', 1800000, true, 1, 'active');

  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_cust1::text, true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);
  v_order1 := public.create_my_order_with_reservation(
    'Cust One', '+2348010000001', 'c6a@example.com', 'both', 'pickup', NULL, NULL,
    pg_catalog.now(), 'TE-ORD-20261211-T601',
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );

  BEGIN
    PERFORM public.create_guest_whatsapp_enquiry(
      'TE-ENQ-20261211-T699', 'Spoof', '+2348010000099', NULL, 'whatsapp_only', NULL,
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
    );
    RAISE EXCEPTION 'FAIL: Authenticated user executed guest service_role RPC!';
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '42501' THEN NULL;
  END;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  v_ver1 := public.record_agreement_version(
    v_order1, NULL, 'original', 1800000, 0, 0, 0, 'full_upfront', CURRENT_DATE, 'pickup', CURRENT_DATE + 2, 'Pickup at studio'
  );

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_cust2::text, true);
  BEGIN
    PERFORM public.confirm_my_agreement_version(v_ver1, 'confirmed', NULL);
    RAISE EXCEPTION 'FAIL: Customer 2 confirmed Customer 1 agreement!';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  RESET ROLE;
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
  BEGIN
    PERFORM public.confirm_guest_agreement_version(v_ver1, 'confirmed', pg_catalog.repeat('b', 64), NULL);
    RAISE EXCEPTION 'FAIL: Guest RPC acted on registered customer order!';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END $$;

-- Test 7: Partial item resolution + non-blocking partial conversion + remaining sibling resolution + single payment verification
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_p1 uuid := gen_random_uuid();
  v_p2 uuid := gen_random_uuid();
  v_p3 uuid := gen_random_uuid();
  v_enq uuid;
  v_ei1 uuid;
  v_ei2 uuid;
  v_ei3 uuid;
  v_ord uuid;
  v_ver uuid;
  v_pay uuid;
  v_tok text := pg_catalog.repeat('c', 64);
  v_enq_status text;
  v_conv_ord uuid;
  v_oi_cnt integer;
  v_p1_stock integer;
BEGIN
  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_admin, 'adm_t7@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES (v_cat, 'Enq T7', 'enq-t7', 'whatsapp_enquiry');
  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES
    (v_p1, v_cat, 'Item A', 'item-a-t7', 'Silk top', 'thrift', 'mint', 'S', 1500000, true, 1, 'active'),
    (v_p2, v_cat, 'Item B', 'item-b-t7', 'Linen pant', 'thrift', 'mint', 'M', 2000000, true, 1, 'active'),
    (v_p3, v_cat, 'Item C', 'item-c-t7', 'Cotton skirt', 'thrift', 'mint', 'L', 1200000, true, 1, 'active');

  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
  v_enq := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T701', 'Funmi', '+2348066666666', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('product_id', v_p1, 'quantity', 1),
      pg_catalog.jsonb_build_object('product_id', v_p2, 'quantity', 1),
      pg_catalog.jsonb_build_object('product_id', v_p3, 'quantity', 1)
    )
  );
  SELECT id INTO v_ei1 FROM public.enquiry_items WHERE enquiry_id = v_enq AND product_id = v_p1;
  SELECT id INTO v_ei2 FROM public.enquiry_items WHERE enquiry_id = v_enq AND product_id = v_p2;
  SELECT id INTO v_ei3 FROM public.enquiry_items WHERE enquiry_id = v_enq AND product_id = v_p3;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);

  PERFORM public.record_enquiry_item_outcomes(
    v_enq,
    pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('enquiry_item_id', v_ei1, 'item_outcome', 'confirmed_sold', 'agreed_line_total_minor', 1500000),
      pg_catalog.jsonb_build_object('enquiry_item_id', v_ei2, 'item_outcome', 'cancelled', 'outcome_notes', 'Changed mind on B')
    ),
    'Partial sale recorded'
  );

  v_ord := public.convert_confirmed_enquiry_to_order(v_enq, 'TE-ORD-20261211-T701', 'delivery', '{"city":"Abuja"}'::jsonb, v_tok);
  SELECT status, converted_order_id INTO v_enq_status, v_conv_ord FROM public.enquiries WHERE id = v_enq;
  SELECT COUNT(*) INTO v_oi_cnt FROM public.order_items WHERE order_id = v_ord;
  IF v_enq_status <> 'partially_resolved' OR v_conv_ord IS DISTINCT FROM v_ord OR v_oi_cnt <> 1 THEN
    RAISE EXCEPTION 'FAIL: Expected partially_resolved + converted_order_id + 1 item, got status=%, ord=%, cnt=%!', v_enq_status, v_conv_ord, v_oi_cnt;
  END IF;

  BEGIN
    PERFORM public.convert_confirmed_enquiry_to_order(v_enq, 'TE-ORD-20261211-T702', 'delivery', NULL, v_tok);
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Duplicate enquiry-to-order conversion succeeded!';
  EXCEPTION WHEN SQLSTATE 'P0001' OR unique_violation THEN NULL;
  END;

  PERFORM public.record_enquiry_item_outcomes(
    v_enq,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('enquiry_item_id', v_ei3, 'item_outcome', 'unsuccessful')),
    'Item C declined later'
  );
  SELECT status INTO v_enq_status FROM public.enquiries WHERE id = v_enq;
  IF v_enq_status <> 'converted_to_order' THEN
    RAISE EXCEPTION 'FAIL: Parent did not advance to converted_to_order (status=%)!', v_enq_status;
  END IF;

  v_ver := public.record_agreement_version(
    v_ord, NULL, 'original', 1500000, 0, 0, 0, 'full_upfront', CURRENT_DATE, 'delivery', CURRENT_DATE + 3, 'Converted terms'
  );
  PERFORM public.confirm_guest_agreement_version(v_ver, 'confirmed', v_tok, NULL);
  v_pay := public.submit_guest_payment_claim(
    v_ord, v_ver, 'full', 'bank_transfer', 1500000, 'TRF-T7', 'orders/' || v_ord::text || '/payments/receipt.jpg', v_tok
  );
  PERFORM public.verify_payment(v_pay, 'Verified converted enquiry order');

  SELECT stock_quantity INTO v_p1_stock FROM public.products WHERE id = v_p1;
  IF v_p1_stock <> 0 THEN RAISE EXCEPTION 'FAIL: Unexpected stock (%) after verify_payment!', v_p1_stock; END IF;
END $$;

-- Test 8: Return inside 24h succeeds with deferred evidence; outside 24h strictly rejected (P0001)
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_prod uuid := gen_random_uuid();
  v_tok text := pg_catalog.repeat('d', 64);
  v_ord uuid;
  v_oi uuid;
  v_ver uuid;
  v_pay uuid;
  v_ret uuid;
  v_deliv_ts timestamptz := pg_catalog.now() - interval '12 hours';
  v_db_ts timestamptz;
BEGIN
  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_admin, 'adm_t8@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES (v_cat, 'Ret T8', 'ret-t8', 'reservation_hold');
  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES (v_prod, v_cat, 'Return Gown', 'return-gown-t8', 'Silk', 'thrift', 'mint', 'M', 3000000, true, 1, 'active');

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  v_ord := public.create_guest_order_with_reservation(
    'Gina', '+2348077777777', NULL, 'whatsapp_only', 'delivery', '{"city":"Lagos"}'::jsonb, NULL,
    pg_catalog.now(), 'TE-ORD-20261211-T801', v_tok,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );
  SELECT id INTO v_oi FROM public.order_items WHERE order_id = v_ord;
  v_ver := public.record_agreement_version(v_ord, NULL, 'original', 3000000, 0, 0, 0, 'full_upfront', CURRENT_DATE, 'delivery', CURRENT_DATE + 2, 'Terms');
  PERFORM public.confirm_guest_agreement_version(v_ver, 'confirmed', v_tok, NULL);
  v_pay := public.submit_guest_payment_claim(v_ord, v_ver, 'full', 'bank_transfer', 3000000, 'TRF-T8', NULL, v_tok);
  PERFORM public.verify_payment(v_pay, 'Paid');

  INSERT INTO public.deliveries (order_id, agreement_version_id, fulfilment_method, status, delivered_at, updated_by_admin_id)
  VALUES (v_ord, v_ver, 'delivery', 'delivered', v_deliv_ts, v_admin);

  -- 0 evidence items fails deferred constraint (unqualified constraint trigger names per PostgreSQL syntax)
  BEGIN
    PERFORM public.submit_guest_thrift_return_request(
      'TE-RET-20261211-T801', v_ord, v_oi, 'significantly_different_from_description', 'misdescribed_item',
      'refund', 'Fabric tore before arrival', '[]'::jsonb, v_tok
    );
    SET CONSTRAINTS trg_verify_return_evidence_commit_parent, trg_verify_return_evidence_commit_child IMMEDIATE;
    RAISE EXCEPTION 'FAIL: Misdescribed return without evidence passed deferred constraint!';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    SET CONSTRAINTS trg_verify_return_evidence_commit_parent, trg_verify_return_evidence_commit_child DEFERRED;
  END;

  v_ret := public.submit_guest_thrift_return_request(
    'TE-RET-20261211-T802', v_ord, v_oi, 'significantly_different_from_description', 'misdescribed_item',
    'refund', 'Wrong measurements vs listing',
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'storage_path', 'orders/' || v_ord::text || '/returns/ev1.jpg',
      'mime_type', 'image/jpeg', 'file_size_bytes', 102400
    )),
    v_tok
  );
  SELECT delivered_or_collected_at INTO v_db_ts FROM public.thrift_return_requests WHERE id = v_ret;
  IF v_db_ts <> v_deliv_ts THEN RAISE EXCEPTION 'FAIL: Return deadline timestamp mismatch!'; END IF;

  UPDATE public.deliveries SET delivered_at = pg_catalog.now() - interval '25 hours' WHERE order_id = v_ord;
  BEGIN
    PERFORM public.submit_guest_thrift_return_request(
      'TE-RET-20261211-T803', v_ord, v_oi, 'general_exchange', 'exchange',
      'exchange', 'Late exchange attempt',
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'storage_path', 'orders/' || v_ord::text || '/returns/ev2.jpg',
        'mime_type', 'image/jpeg', 'file_size_bytes', 102400
      )),
      v_tok
    );
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Late (>24h) general_exchange submission succeeded!';
  EXCEPTION WHEN SQLSTATE 'P0001' OR check_violation THEN NULL;
  END;
END $$;

-- Test 9: Revoked/expired guest token rejected; verify_payment rejects expired hold & stays idempotent
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_prod uuid := gen_random_uuid();
  v_tok text := pg_catalog.repeat('e', 64);
  v_ord uuid;
  v_ver uuid;
  v_pay uuid;
  v_prod_exp uuid;
  v_ord_exp uuid;
  v_ver_exp uuid;
  v_pay_exp uuid;
  v_tok_exp text := pg_catalog.repeat('f', 64);
BEGIN
  INSERT INTO auth.users (id, email, email_confirmed_at)
  VALUES (v_admin, 'adm_t9@example.com', pg_catalog.now());

  UPDATE public.profiles
  SET role = 'admin'
  WHERE id = v_admin;

  INSERT INTO public.categories (id, name, slug, default_sales_workflow)
  VALUES (v_cat, 'Tok T9', 'tok-t9', 'reservation_hold');

  INSERT INTO public.products (
    id, category_id, title, slug, description, product_type,
    condition_grade, size_label, listed_price_minor,
    is_one_of_one, stock_quantity, status
  )
  VALUES (
    v_prod, v_cat, 'Token Dress', 'token-dress-t9',
    'Dress', 'thrift', 'mint', 'S', 2000000, true, 1, 'active'
  );

  INSERT INTO public.products (
    id, category_id, title, slug, description, product_type,
    condition_grade, size_label, listed_price_minor,
    is_one_of_one, stock_quantity, status
  )
  VALUES (
    gen_random_uuid(), v_cat, 'Expired Token Dress',
    'expired-token-dress-t9', 'Dress', 'thrift',
    'mint', 'S', 2000000, true, 1, 'active'
  )
  RETURNING id INTO v_prod_exp;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  -- First order: revoked-token rejection and successful verification/idempotency.
  v_ord := public.create_guest_order_with_reservation(
    'Halima', '+2348088888888', NULL, 'whatsapp_only',
    'pickup', NULL, NULL, pg_catalog.now(),
    'TE-ORD-20261211-T901', v_tok,
    pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object(
        'product_id', v_prod,
        'quantity', 1
      )
    )
  );

  v_ver := public.record_agreement_version(
    v_ord, NULL, 'original', 2000000, 0, 0, 0,
    'full_upfront', CURRENT_DATE, 'pickup', CURRENT_DATE + 1, 'Terms'
  );

  UPDATE public.order_access_tokens
  SET revoked_at = pg_catalog.now()
  WHERE order_id = v_ord;

  BEGIN
    PERFORM public.confirm_guest_agreement_version(
      v_ver, 'confirmed', v_tok, NULL
    );
    RAISE EXCEPTION USING ERRCODE = 'P0998',
      MESSAGE = 'FAIL: Revoked guest token was accepted!';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    NULL;
  END;

  UPDATE public.order_access_tokens
  SET revoked_at = NULL
  WHERE order_id = v_ord;

  PERFORM public.confirm_guest_agreement_version(
    v_ver, 'confirmed', v_tok, NULL
  );

  v_pay := public.submit_guest_payment_claim(
    v_ord, v_ver, 'full', 'bank_transfer',
    2000000, 'TRF-T9', NULL, v_tok
  );

  PERFORM public.verify_payment(v_pay, 'First verify');
  PERFORM public.verify_payment(v_pay, 'Idempotent retry');

  -- Second order: independently test rejection after reservation expiry.
  v_ord_exp := public.create_guest_order_with_reservation(
    'Halima', '+2348088888888', NULL, 'whatsapp_only',
    'pickup', NULL, NULL, pg_catalog.now(),
    'TE-ORD-20261211-T902', v_tok_exp,
    pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object(
        'product_id', v_prod_exp,
        'quantity', 1
      )
    )
  );

  v_ver_exp := public.record_agreement_version(
    v_ord_exp, NULL, 'original', 2000000, 0, 0, 0,
    'full_upfront', CURRENT_DATE, 'pickup', CURRENT_DATE + 1, 'Terms'
  );

  PERFORM public.confirm_guest_agreement_version(
    v_ver_exp, 'confirmed', v_tok_exp, NULL
  );

  v_pay_exp := public.submit_guest_payment_claim(
    v_ord_exp, v_ver_exp, 'full', 'bank_transfer',
    2000000, 'TRF-T902', NULL, v_tok_exp
  );

  -- Expire the second reservation through the controlled lifecycle sweep.
  PERFORM pg_catalog.set_config(
    'tianah.rpc_context', 'reservation_rpc', true
  );

  PERFORM 1
  FROM public.products
  WHERE id = v_prod_exp
  FOR UPDATE;

  PERFORM public._sweep_expired_reservations_locked(
    ARRAY[v_ord_exp],
    ARRAY[v_prod_exp],
    pg_catalog.now() + interval '25 hours'
  );

  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);

  BEGIN
    PERFORM public.verify_payment(
      v_pay_exp, 'Post-expiry verify attempt'
    );
    RAISE EXCEPTION USING ERRCODE = 'P0998',
      MESSAGE = 'FAIL: Verified payment on expired reservation!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    NULL;
  END;
END $$;

-- Test 10: Admin availability override enforces authenticated role & blocks orphan 'reserved' status without an active hold
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cust uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_prod uuid := gen_random_uuid();
  v_enq uuid;
  v_audit_cnt integer;
BEGIN
  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES
    (v_admin, 'adm_t10@example.com', pg_catalog.now()),
    (v_cust, 'cust_t10@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES (v_cat, 'Avail T10', 'avail-t10', 'whatsapp_enquiry');
  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES (v_prod, v_cat, 'Override Piece', 'override-t10', 'Silk', 'thrift', 'mint', 'M', 2200000, true, 1, 'active');

  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
  v_enq := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T101', 'Ife', '+2348099999999', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );

  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_cust::text, true);
  BEGIN
    PERFORM public.admin_update_product_availability(v_prod, 'sold', 0, 'Unauthorized test', false);
    RAISE EXCEPTION 'FAIL: Non-admin altered availability!';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);

  BEGIN
    PERFORM public.admin_update_product_availability(v_prod, 'reserved', 1, 'Manual reserved without hold', false);
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Manual status=reserved succeeded with zero active holds!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  PERFORM public.record_enquiry_outcome(v_enq, 'sale_confirmed', 2100000, 'Sold on WhatsApp');
  BEGIN
    PERFORM public.admin_update_product_availability(v_prod, 'active', 1, 'Try reopen without flag', false);
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Reopened confirmed sale without explicit override!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  PERFORM public.admin_update_product_availability(v_prod, 'active', 1, 'Customer withdrew before dispatch', true);
  RESET ROLE;
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
  SELECT COUNT(*) INTO v_audit_cnt FROM public.admin_audit_logs WHERE entity_id = v_prod AND action = 'product.availability_updated';
  IF v_audit_cnt < 1 THEN RAISE EXCEPTION 'FAIL: Availability override missing audit log!'; END IF;
END $$;

-- Test 11: Multi-product enquiry sale & multi-product reservation order both share confirmed_sale_* IDs cleanly (no 23505)
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cat_enq uuid := gen_random_uuid();
  v_cat_hold uuid := gen_random_uuid();
  v_p1 uuid := gen_random_uuid();
  v_p2 uuid := gen_random_uuid();
  v_p3 uuid := gen_random_uuid();
  v_p4 uuid := gen_random_uuid();
  v_enq uuid;
  v_ord uuid;
  v_ver uuid;
  v_pay uuid;
  v_tok text := pg_catalog.repeat('f', 64);
  v_cnt integer;
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', true);

  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_admin, 'adm_t11@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES
    (v_cat_enq, 'Enq Multi T11', 'enq-multi-t11', 'whatsapp_enquiry'),
    (v_cat_hold, 'Hold Multi T11', 'hold-multi-t11', 'reservation_hold');

  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES
    (v_p1, v_cat_enq, 'Enq Dress 1', 'enq-d1-t11', 'Silk', 'thrift', 'mint', 'S', 1500000, true, 1, 'active'),
    (v_p2, v_cat_enq, 'Enq Dress 2', 'enq-d2-t11', 'Silk', 'thrift', 'mint', 'M', 1700000, true, 1, 'active'),
    (v_p3, v_cat_hold, 'Hold Dress 3', 'hold-d3-t11', 'Silk', 'thrift', 'mint', 'S', 1800000, true, 1, 'active'),
    (v_p4, v_cat_hold, 'Hold Dress 4', 'hold-d4-t11', 'Silk', 'thrift', 'mint', 'M', 2200000, true, 1, 'active');

  v_enq := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T111', 'Kemi', '+2348011112222', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('product_id', v_p1, 'quantity', 1),
      pg_catalog.jsonb_build_object('product_id', v_p2, 'quantity', 1)
    )
  );
  v_ord := public.create_guest_order_with_reservation(
    'Lola', '+2348033334444', NULL, 'whatsapp_only', 'pickup', NULL, NULL,
    pg_catalog.now(), 'TE-ORD-20261211-T111', v_tok,
    pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('product_id', v_p3, 'quantity', 1),
      pg_catalog.jsonb_build_object('product_id', v_p4, 'quantity', 1)
    )
  );

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  PERFORM public.record_enquiry_outcome(v_enq, 'sale_confirmed', 3000000, 'Bundle confirmed');
  SELECT COUNT(*) INTO v_cnt FROM public.products WHERE confirmed_sale_enquiry_id = v_enq AND status = 'sold';
  IF v_cnt <> 2 THEN RAISE EXCEPTION 'FAIL: Multi-product enquiry sold % items instead of 2!', v_cnt; END IF;

  v_ver := public.record_agreement_version(v_ord, NULL, 'original', 4000000, 0, 0, 0, 'full_upfront', CURRENT_DATE, 'pickup', CURRENT_DATE + 1, 'Terms');
  PERFORM public.confirm_guest_agreement_version(v_ver, 'confirmed', v_tok, NULL);
  v_pay := public.submit_guest_payment_claim(v_ord, v_ver, 'full', 'bank_transfer', 4000000, 'TRF-T11', NULL, v_tok);
  PERFORM public.verify_payment(v_pay, 'Multi-item order paid');
  SELECT COUNT(*) INTO v_cnt FROM public.products WHERE confirmed_sale_order_id = v_ord AND status = 'sold';
  IF v_cnt <> 2 THEN RAISE EXCEPTION 'FAIL: Multi-product order sold % items instead of 2!', v_cnt; END IF;
END $$;

-- Test 12: Resale after audited reversal preserves full historical enquiry & item audit trail
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_prod uuid := gen_random_uuid();
  v_enq1 uuid;
  v_enq2 uuid;
  v_ei1 uuid;
  v_old_outcome text;
  v_old_enq_status text;
  v_prod_status text;
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_admin, 'adm_t12@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES (v_cat, 'Resale T12', 'resale-t12', 'whatsapp_enquiry');
  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES (v_prod, v_cat, 'Resale Kimono', 'resale-kimono-t12', 'Silk', 'thrift', 'mint', 'M', 3500000, true, 1, 'active');

  v_enq1 := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T121', 'Ngozi', '+2348055556666', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );
  SELECT id INTO v_ei1 FROM public.enquiry_items WHERE enquiry_id = v_enq1;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM public.record_enquiry_outcome(v_enq1, 'sale_confirmed', 3300000, 'Confirmed with Ngozi');

  PERFORM public.admin_reverse_enquiry_item_sale(v_ei1, 'Buyer defaulted before payment/dispatch', true);

  SELECT item_outcome INTO v_old_outcome FROM public.enquiry_items WHERE id = v_ei1;
  SELECT status INTO v_old_enq_status FROM public.enquiries WHERE id = v_enq1;
  IF v_old_outcome <> 'reversed' OR v_old_enq_status <> 'sale_reversed' THEN
    RAISE EXCEPTION 'FAIL: Reversal history invalid (item=%, enq=%)!', v_old_outcome, v_old_enq_status;
  END IF;

  v_enq2 := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T122', 'Ope', '+2348077778888', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );
  PERFORM public.record_enquiry_outcome(v_enq2, 'sale_confirmed', 3500000, 'Resold to Ope');

  SELECT status INTO v_prod_status FROM public.products WHERE id = v_prod;
  IF v_prod_status <> 'sold' THEN RAISE EXCEPTION 'FAIL: Product failed resale after reversal!'; END IF;
END $$;

-- Test 13: Uncategorized product (category_id IS NULL) honors sales_workflow_override = 'reservation_hold'
DO $$
DECLARE
  v_prod_hold uuid := gen_random_uuid();
  v_prod_default uuid := gen_random_uuid();
  v_wf text;
  v_ord uuid;
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, sales_workflow_override, is_one_of_one, stock_quantity, status)
  VALUES
    (v_prod_hold, NULL, 'Uncat Hold', 'uncat-hold-t13', 'No cat hold', 'thrift', 'mint', 'S', 1900000, 'reservation_hold', true, 1, 'active'),
    (v_prod_default, NULL, 'Uncat Default', 'uncat-def-t13', 'No cat default', 'thrift', 'mint', 'S', 1900000, NULL, true, 1, 'active');

  SELECT effective_workflow INTO v_wf FROM public.get_public_product_availability(ARRAY[v_prod_hold]);
  IF v_wf <> 'reservation_hold' THEN RAISE EXCEPTION 'FAIL: Null-category override resolved to %!', v_wf; END IF;

  v_ord := public.create_guest_order_with_reservation(
    'Pemi', '+2348012349999', NULL, 'whatsapp_only', 'pickup', NULL, NULL,
    pg_catalog.now(), 'TE-ORD-20261211-T131', pg_catalog.repeat('g', 64),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod_hold, 'quantity', 1))
  );
  IF v_ord IS NULL THEN RAISE EXCEPTION 'FAIL: Null-category reservation_hold order failed!'; END IF;

  BEGIN
    PERFORM public.create_guest_order_with_reservation(
      'Pemi', '+2348012349999', NULL, 'whatsapp_only', 'pickup', NULL, NULL,
      pg_catalog.now(), 'TE-ORD-20261211-T132', pg_catalog.repeat('h', 64),
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod_default, 'quantity', 1))
    );
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Null-category NULL override allowed reservation_hold!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;
END $$;

-- Test 14: Payment-agreement active-version, ownership, full_upfront schedule, and cumulative overpayment guards
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cust uuid := gen_random_uuid();
  v_req uuid := gen_random_uuid();
  v_req_other uuid := gen_random_uuid();
  v_ver1 uuid;
  v_ver2 uuid;
  v_pay1 uuid;
  v_sched1 uuid;
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES
    (v_admin, 'adm_t14@example.com', pg_catalog.now()),
    (v_cust, 'cust_t14@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin', whatsapp_number = '+2348022223333', notification_preference = 'whatsapp_only' WHERE id = v_admin;
  UPDATE public.profiles SET whatsapp_number = '+2348044445555', notification_preference = 'whatsapp_only' WHERE id = v_cust;

  INSERT INTO public.custom_requests (id, request_number, customer_id, notification_preference, service_type, deliverable_type, garment_type, style_notes, measurements_in)
  VALUES
    (v_req, 'TE-CUS-20261211-T141', v_cust, 'whatsapp_only', 'custom_dressmaking', 'physical_garment', 'Gown', 'Silk', '{"bust":36}'::jsonb),
    (v_req_other, 'TE-CUS-20261211-T142', v_cust, 'whatsapp_only', 'custom_dressmaking', 'physical_garment', 'Skirt', 'Silk', '{"waist":28}'::jsonb);

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);

  v_ver1 := public.record_agreement_version(
    NULL, v_req, 'original', 5000000, 0, 0, 0, 'full_upfront', CURRENT_DATE, 'pickup', CURRENT_DATE + 7, 'Full upfront',
    NULL, '[]'::jsonb, '[]'::jsonb
  );
  BEGIN
    PERFORM public.admin_record_payment_evidence(NULL, v_req, v_ver1, NULL, 'full', 'bank_transfer', 5000000, 'REF-1', NULL);
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Payment against unconfirmed agreement succeeded!';
  EXCEPTION WHEN SQLSTATE '23514' OR SQLSTATE 'P0001' THEN NULL;
  END;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_cust::text, true);
  PERFORM public.confirm_my_agreement_version(v_ver1, 'confirmed', NULL);

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  v_ver2 := public.record_agreement_version(
    NULL, v_req, 'revised', 6000000, 0, 0, 0, 'deposit_and_balance', CURRENT_DATE, 'pickup', CURRENT_DATE + 10, 'Split',
    'Customer changed fabric', '[]'::jsonb,
    pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('installment_number', 1, 'label', 'Deposit', 'amount_minor', 3000000, 'due_date', CURRENT_DATE),
      pg_catalog.jsonb_build_object('installment_number', 2, 'label', 'Balance', 'amount_minor', 3000000, 'due_date', CURRENT_DATE + 5)
    )
  );

  BEGIN
    PERFORM public.admin_record_payment_evidence(NULL, v_req, v_ver1, NULL, 'full', 'bank_transfer', 5000000, 'OLD-V1', NULL);
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Payment against stale v1 succeeded while v2 is current!';
  EXCEPTION WHEN SQLSTATE 'P0001' OR SQLSTATE '23514' THEN NULL;
  END;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_cust::text, true);
  PERFORM public.confirm_my_agreement_version(v_ver2, 'confirmed', NULL);
  SELECT id INTO v_sched1 FROM public.payment_schedule_items WHERE agreement_version_id = v_ver2 AND installment_number = 1;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  BEGIN
    PERFORM public.admin_record_payment_evidence(NULL, v_req_other, v_ver2, v_sched1, 'deposit', 'bank_transfer', 3000000, 'MISMATCH', NULL);
    RAISE EXCEPTION 'FAIL: Mismatched custom_request_id passed!';
  EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
  END;

  v_pay1 := public.admin_record_payment_evidence(NULL, v_req, v_ver2, v_sched1, 'deposit', 'bank_transfer', 3000000, 'DEP-1', NULL);
  PERFORM public.verify_payment(v_pay1, 'Deposit verified');
  BEGIN
    PERFORM public.admin_record_payment_evidence(NULL, v_req, v_ver2, NULL, 'amendment_extra', 'bank_transfer', 3500000, 'OVERPAY', NULL);
    RAISE EXCEPTION 'FAIL: Overpayment beyond total_agreed_minor succeeded!';
  EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
  END;
END $$;

-- Test 15: Return category-type matrix, exchange replacement & condition notes, and refund cap enforcement
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_prod uuid := gen_random_uuid();
  v_repl uuid := gen_random_uuid();
  v_tok text := pg_catalog.repeat('k', 64);
  v_ord uuid;
  v_oi uuid;
  v_ver uuid;
  v_pay uuid;
  v_ret uuid;
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_admin, 'adm_t15@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES (v_cat, 'RetMat T15', 'retmat-t15', 'reservation_hold');
  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES
    (v_prod, v_cat, 'Orig Skirt', 'orig-t15', 'Skirt', 'thrift', 'mint', 'S', 2000000, true, 1, 'active'),
    (v_repl, v_cat, 'Repl Skirt', 'repl-t15', 'Replacement', 'thrift', 'mint', 'M', 2000000, true, 1, 'active');

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);

  v_ord := public.create_guest_order_with_reservation(
    'Sade', '+2348088887777', NULL, 'whatsapp_only', 'pickup', NULL, NULL,
    pg_catalog.now(), 'TE-ORD-20261211-T151', v_tok,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );
  SELECT id INTO v_oi FROM public.order_items WHERE order_id = v_ord;
  v_ver := public.record_agreement_version(v_ord, NULL, 'original', 2000000, 0, 0, 0, 'full_upfront', CURRENT_DATE, 'pickup', CURRENT_DATE + 1, 'Terms');
  PERFORM public.confirm_guest_agreement_version(v_ver, 'confirmed', v_tok, NULL);
  v_pay := public.submit_guest_payment_claim(v_ord, v_ver, 'full', 'bank_transfer', 2000000, 'TRF-T15', NULL, v_tok);
  PERFORM public.verify_payment(v_pay, 'Paid');

  INSERT INTO public.deliveries (order_id, agreement_version_id, fulfilment_method, status, collected_at, updated_by_admin_id)
  VALUES (v_ord, v_ver, 'pickup', 'collected', pg_catalog.now() - interval '4 hours', v_admin);

  BEGIN
    PERFORM public.submit_guest_thrift_return_request(
      'TE-RET-20261211-T150', v_ord, v_oi, 'general_exchange', 'misdescribed_item',
      'exchange', 'Bad pair',
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('storage_path', 'orders/' || v_ord::text || '/returns/ev0.jpg', 'mime_type', 'image/jpeg', 'file_size_bytes', 50000)),
      v_tok
    );
    RAISE EXCEPTION 'FAIL: Invalid category-type pair succeeded!';
  EXCEPTION WHEN check_violation THEN NULL;
  END;

  v_ret := public.submit_guest_thrift_return_request(
    'TE-RET-20261211-T151', v_ord, v_oi, 'general_exchange', 'exchange',
    'exchange', 'Need M instead of S',
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('storage_path', 'orders/' || v_ord::text || '/returns/ev1.jpg', 'mime_type', 'image/jpeg', 'file_size_bytes', 50000)),
    v_tok
  );

  BEGIN
    PERFORM public.decide_thrift_return_request(v_ret, 'approved_exchange', 'Approved', NULL, NULL, '', NULL);
    RAISE EXCEPTION 'FAIL: Approved exchange missing replacement/notes succeeded!';
  EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
  END;

  BEGIN
    PERFORM public.decide_thrift_return_request(v_ret, 'approved_misdescribed_refund', 'Refund', 2500000, NULL, NULL, NULL);
    RAISE EXCEPTION 'FAIL: Wrong category refund / excess amount succeeded!';
  EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
  END;

  PERFORM public.decide_thrift_return_request(v_ret, 'approved_exchange', 'Approved clean swap', NULL, v_repl, 'Tags intact, unworn', NULL);
END $$;

-- Test 16: Direct [T5] trigger block on setting products.status = 'reserved' without an active hold
DO $$
DECLARE
  v_prod uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.products (id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES (v_prod, 'Orphan Reserved Test', 'orphan-res-t16', 'Silk', 'thrift', 'mint', 'S', 1500000, true, 1, 'active');

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'inventory_rpc', true);
  BEGIN
    UPDATE public.products SET status = 'reserved' WHERE id = v_prod;
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Trigger [T5] allowed orphan products.status=reserved with zero active holds!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
END $$;

-- Test 17 (V7): Reservation workflow enforcement in enquiry creation & mid-flight workflow change sale-confirmation gate
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cust uuid := gen_random_uuid();
  v_cat_hold uuid := gen_random_uuid();
  v_cat_enq uuid := gen_random_uuid();
  v_p_hold uuid := gen_random_uuid();
  v_p_shift uuid := gen_random_uuid();
  v_enq uuid;
  v_ei uuid;
  v_enq_status text;
  v_snap text;
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES
    (v_admin, 'adm_t17@example.com', pg_catalog.now()),
    (v_cust, 'cust_t17@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;

  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES
    (v_cat_hold, 'HoldWF T17', 'holdwf-t17', 'reservation_hold'),
    (v_cat_enq, 'EnqWF T17', 'enqwf-t17', 'whatsapp_enquiry');

  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES
    (v_p_hold, v_cat_hold, 'Hold Gown', 'hold-gown-t17', 'Silk', 'thrift', 'mint', 'M', 2800000, true, 1, 'active'),
    (v_p_shift, v_cat_enq, 'Shift Gown', 'shift-gown-t17', 'Silk', 'thrift', 'mint', 'S', 2600000, true, 1, 'active');

  -- 1. Guest WhatsApp enquiry MUST reject reservation_hold product
  BEGIN
    PERFORM public.create_guest_whatsapp_enquiry(
      'TE-ENQ-20261211-T170', 'Guest Hold', '+2348011119991', NULL, 'whatsapp_only', NULL,
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_p_hold, 'quantity', 1))
    );
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Guest enquiry accepted a reservation_hold product!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  -- 2. Authenticated WhatsApp enquiry MUST also reject reservation_hold product
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_cust::text, true);
  BEGIN
    PERFORM public.create_my_whatsapp_enquiry(
      'TE-ENQ-20261211-T171', 'Cust Hold', '+2348011119992', 'cust_t17@example.com', 'both', NULL,
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_p_hold, 'quantity', 1))
    );
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Authenticated enquiry accepted a reservation_hold product!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  -- 3. Create valid enquiry while whatsapp_enquiry; verify sales_workflow_snapshot
  v_enq := public.create_my_whatsapp_enquiry(
    'TE-ENQ-20261211-T172', 'Cust Shift', '+2348011119992', 'cust_t17@example.com', 'both', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_p_shift, 'quantity', 1))
  );
  SELECT id, sales_workflow_snapshot INTO v_ei, v_snap FROM public.enquiry_items WHERE enquiry_id = v_enq;
  IF v_snap <> 'whatsapp_enquiry' THEN RAISE EXCEPTION 'FAIL: Expected workflow snapshot whatsapp_enquiry, got %!', v_snap; END IF;

  -- 4. Admin changes product override to reservation_hold while enquiry is open
  UPDATE public.products SET sales_workflow_override = 'reservation_hold' WHERE id = v_p_shift;
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);

  -- Both record_enquiry_item_outcomes('confirmed_sold') AND record_enquiry_outcome('sale_confirmed') MUST block with P0001
  BEGIN
    PERFORM public.record_enquiry_item_outcomes(
      v_enq,
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('enquiry_item_id', v_ei, 'item_outcome', 'confirmed_sold', 'agreed_line_total_minor', 2600000))
    );
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Item outcome bypassed reservation_hold shift!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  BEGIN
    PERFORM public.record_enquiry_outcome(v_enq, 'sale_confirmed', 2600000, 'Bypass workflow test');
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Enquiry outcome bypassed reservation_hold shift!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  -- Cancelling the shifted enquiry item remains cleanly permitted
  PERFORM public.record_enquiry_item_outcomes(
    v_enq,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('enquiry_item_id', v_ei, 'item_outcome', 'cancelled', 'outcome_notes', 'Moved to 24h hold'))
  );
  SELECT status INTO v_enq_status FROM public.enquiries WHERE id = v_enq;
  IF v_enq_status <> 'cancelled' THEN RAISE EXCEPTION 'FAIL: Expected enquiry status=cancelled, got %!', v_enq_status; END IF;
END $$;

-- Test 18 (V7): Full reversal of a converted-order sale cancels order/agreement, rejects pending claim, preserves history & allows resale
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_prod uuid := gen_random_uuid();
  v_tok text := pg_catalog.repeat('m', 64);
  v_enq1 uuid;
  v_enq2 uuid;
  v_ei1 uuid;
  v_ord uuid;
  v_ver uuid;
  v_pay uuid;
  v_ord_status text;
  v_ord_listed integer;
  v_ord_agreed integer;
  v_oi_status text;
  v_agr_status text;
  v_pay_status text;
  v_prod_status text;
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_admin, 'adm_t18@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES (v_cat, 'FullRev T18', 'fullrev-t18', 'whatsapp_enquiry');
  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES (v_prod, v_cat, 'Converted Gown', 'conv-gown-t18', 'Silk', 'thrift', 'mint', 'M', 3200000, true, 1, 'active');

  v_enq1 := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T181', 'Tolu', '+2348011122233', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );
  SELECT id INTO v_ei1 FROM public.enquiry_items WHERE enquiry_id = v_enq1;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM public.record_enquiry_outcome(v_enq1, 'sale_confirmed', 3000000, 'Agreed 30k');
  v_ord := public.convert_confirmed_enquiry_to_order(v_enq1, 'TE-ORD-20261211-T181', 'pickup', NULL, v_tok);
  v_ver := public.record_agreement_version(v_ord, NULL, 'original', 3000000, 0, 0, 0, 'full_upfront', CURRENT_DATE, 'pickup', CURRENT_DATE + 1, 'Terms');
  PERFORM public.confirm_guest_agreement_version(v_ver, 'confirmed', v_tok, NULL);
  v_pay := public.submit_guest_payment_claim(v_ord, v_ver, 'full', 'bank_transfer', 3000000, 'TRF-T18', NULL, v_tok);

  -- Admin reverses sale of converted single-item order while payment claim is still pending
  PERFORM public.admin_reverse_enquiry_item_sale(v_ei1, 'Buyer walked away before payment verification', true);

  SELECT status, listed_subtotal_minor, agreed_total_minor INTO v_ord_status, v_ord_listed, v_ord_agreed
  FROM public.orders WHERE id = v_ord;
  SELECT item_status INTO v_oi_status FROM public.order_items WHERE order_id = v_ord AND product_id = v_prod;
  SELECT status INTO v_agr_status FROM public.agreements WHERE order_id = v_ord;
  SELECT status INTO v_pay_status FROM public.payments WHERE id = v_pay;
  SELECT status INTO v_prod_status FROM public.products WHERE id = v_prod;

  IF v_ord_status <> 'cancelled' OR v_ord_listed <> 0 OR v_ord_agreed <> 0
     OR v_oi_status <> 'reversed' OR v_agr_status <> 'cancelled'
     OR v_pay_status <> 'rejected' OR v_prod_status <> 'active' THEN
    RAISE EXCEPTION 'FAIL: Converted order full reversal state invalid (ord=%, listed=%, agreed=%, oi=%, agr=%, pay=%, prod=%)!',
      v_ord_status, v_ord_listed, v_ord_agreed, v_oi_status, v_agr_status, v_pay_status, v_prod_status;
  END IF;

  -- Stale rejected claim MUST NOT verify
  BEGIN
    PERFORM public.verify_payment(v_pay, 'Should fail after reversal');
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Rejected payment on reversed converted order was verified!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  -- Resell product cleanly to new customer while historical enquiry/order records stay intact
  v_enq2 := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T182', 'Zainab', '+2348044455566', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );
  PERFORM public.record_enquiry_outcome(v_enq2, 'sale_confirmed', 3200000, 'Resold after reversal');
  SELECT status INTO v_prod_status FROM public.products WHERE id = v_prod;
  IF v_prod_status <> 'sold' THEN RAISE EXCEPTION 'FAIL: Product failed resale after converted order cancellation!'; END IF;
END $$;

-- Test 19 (V7): Partial reversal of multi-item converted order recomputes totals, supersedes agreement, requires v2 quote, and reconciles on availability override
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_p1 uuid := gen_random_uuid();
  v_p2 uuid := gen_random_uuid();
  v_p3 uuid := gen_random_uuid();
  v_tok1 text := pg_catalog.repeat('n', 64);
  v_tok2 text := pg_catalog.repeat('p', 64);
  v_enq1 uuid;
  v_enq2 uuid;
  v_ei1 uuid;
  v_ord1 uuid;
  v_ord2 uuid;
  v_ver1 uuid;
  v_ver2 uuid;
  v_pay1 uuid;
  v_pay2 uuid;
  v_ord_status text;
  v_ord_listed integer;
  v_ord_agreed integer;
  v_oi1_status text;
  v_oi2_status text;
  v_agr_status text;
  v_pay1_status text;
  v_p1_status text;
  v_p2_stock integer;
  v_p3_status text;
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_admin, 'adm_t19@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES (v_cat, 'PartRev T19', 'partrev-t19', 'whatsapp_enquiry');
  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES
    (v_p1, v_cat, 'Part Item 1', 'part-1-t19', 'Top', 'thrift', 'mint', 'S', 1500000, true, 1, 'active'),
    (v_p2, v_cat, 'Part Item 2', 'part-2-t19', 'Skirt', 'thrift', 'mint', 'M', 2500000, true, 1, 'active'),
    (v_p3, v_cat, 'Override Item 3', 'ovr-3-t19', 'Coat', 'thrift', 'mint', 'L', 4000000, true, 1, 'active');

  v_enq1 := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T191', 'Amaka', '+2348099900011', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('product_id', v_p1, 'quantity', 1),
      pg_catalog.jsonb_build_object('product_id', v_p2, 'quantity', 1)
    )
  );
  SELECT id INTO v_ei1 FROM public.enquiry_items WHERE enquiry_id = v_enq1 AND product_id = v_p1;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM public.record_enquiry_outcome(v_enq1, 'sale_confirmed', 4000000, 'Two items confirmed at listed prices');
  v_ord1 := public.convert_confirmed_enquiry_to_order(v_enq1, 'TE-ORD-20261211-T191', 'delivery', '{"city":"Lagos"}'::jsonb, v_tok1);
  v_ver1 := public.record_agreement_version(v_ord1, NULL, 'original', 4000000, 0, 0, 0, 'full_upfront', CURRENT_DATE, 'delivery', CURRENT_DATE + 3, 'Initial terms');
  PERFORM public.confirm_guest_agreement_version(v_ver1, 'confirmed', v_tok1, NULL);
  v_pay1 := public.submit_guest_payment_claim(v_ord1, v_ver1, 'full', 'bank_transfer', 4000000, 'TRF-T19-OLD', NULL, v_tok1);

  -- Reverse ONLY Item 1 from the 2-item converted order
  PERFORM public.admin_reverse_enquiry_item_sale(v_ei1, 'Customer dropped Item 1 only', true);

  SELECT status, listed_subtotal_minor, agreed_total_minor INTO v_ord_status, v_ord_listed, v_ord_agreed FROM public.orders WHERE id = v_ord1;
  SELECT item_status INTO v_oi1_status FROM public.order_items WHERE order_id = v_ord1 AND product_id = v_p1;
  SELECT item_status INTO v_oi2_status FROM public.order_items WHERE order_id = v_ord1 AND product_id = v_p2;
  SELECT status INTO v_agr_status FROM public.agreements WHERE order_id = v_ord1;
  SELECT status INTO v_pay1_status FROM public.payments WHERE id = v_pay1;

  IF v_oi1_status <> 'reversed' OR v_oi2_status <> 'active'
     OR v_ord_listed <> 2500000 OR v_ord_agreed <> 2500000 OR v_ord_status <> 'negotiating'
     OR v_agr_status <> 'superseded' OR v_pay1_status <> 'rejected' THEN
    RAISE EXCEPTION 'FAIL: Partial order reconciliation mismatch (oi1=%, oi2=%, listed=%, agreed=%, ord=%, agr=%, pay=%)!',
      v_oi1_status, v_oi2_status, v_ord_listed, v_ord_agreed, v_ord_status, v_agr_status, v_pay1_status;
  END IF;

  -- New payment claim against superseded agreement v1 MUST be rejected
  BEGIN
    PERFORM public.submit_guest_payment_claim(v_ord1, v_ver1, 'full', 'bank_transfer', 4000000, 'TRF-STALE', NULL, v_tok1);
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Claim against superseded agreement succeeded after partial reversal!';
  EXCEPTION WHEN SQLSTATE 'P0001' OR SQLSTATE '23514' THEN NULL;
  END;

  -- Record revised Agreement v2 for remaining 2,500,000, confirm, submit & verify
  v_ver2 := public.record_agreement_version(v_ord1, NULL, 'revised', 2500000, 0, 0, 0, 'full_upfront', CURRENT_DATE, 'delivery', CURRENT_DATE + 3, 'Revised for remaining item', 'Item 1 removed');
  PERFORM public.confirm_guest_agreement_version(v_ver2, 'confirmed', v_tok1, NULL);
  v_pay2 := public.submit_guest_payment_claim(v_ord1, v_ver2, 'full', 'bank_transfer', 2500000, 'TRF-T19-NEW', NULL, v_tok1);
  PERFORM public.verify_payment(v_pay2, 'Verified remaining item total');

  SELECT status INTO v_ord_status FROM public.orders WHERE id = v_ord1;
  SELECT stock_quantity INTO v_p2_stock FROM public.products WHERE id = v_p2;
  SELECT status INTO v_p1_status FROM public.products WHERE id = v_p1;
  IF v_ord_status <> 'payment_verified' OR v_p2_stock <> 0 OR v_p1_status <> 'active' THEN
    RAISE EXCEPTION 'FAIL: Revised order payment or stock invalid (ord=%, p2_stock=%, p1=%)!', v_ord_status, v_p2_stock, v_p1_status;
  END IF;

  -- Verify admin_update_product_availability(..., p_override_confirmed_sale => true) reconciles a converted order identically
  v_enq2 := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T192', 'Seyi', '+2348099900022', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_p3, 'quantity', 1))
  );
  PERFORM public.record_enquiry_outcome(v_enq2, 'sale_confirmed', 4000000, 'Sold p3');
  v_ord2 := public.convert_confirmed_enquiry_to_order(v_enq2, 'TE-ORD-20261211-T192', 'pickup', NULL, v_tok2);
  PERFORM public.admin_update_product_availability(v_p3, 'active', 1, 'Admin reopened converted item', true);

  SELECT status INTO v_ord_status FROM public.orders WHERE id = v_ord2;
  SELECT status INTO v_p3_status FROM public.products WHERE id = v_p3;
  IF v_ord_status <> 'cancelled' OR v_p3_status <> 'active' THEN
    RAISE EXCEPTION 'FAIL: admin_update_product_availability did not cancel converted order (ord=%, p3=%)!', v_ord_status, v_p3_status;
  END IF;
END $$;

-- Test 20 (V7.1): Separated Refund & Selective Item Reversal Lifecycle on Multi-Item Converted Enquiry Order
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_p1 uuid := gen_random_uuid();
  v_p2 uuid := gen_random_uuid();
  v_tok text := pg_catalog.repeat('q', 64);
  v_enq uuid;
  v_enq2 uuid;
  v_ei1 uuid;
  v_ei2 uuid;
  v_ord uuid;
  v_agr uuid;
  v_ver uuid;
  v_pay uuid;
  v_del uuid := gen_random_uuid();
  v_pay_status text;
  v_ord_status text;
  v_ord_sub integer;
  v_ord_agr integer;
  v_agr_status text;
  v_del_status text;
  v_p1_status text;
  v_p1_stock integer;
  v_p1_enq uuid;
  v_p1_ord uuid;
  v_p2_status text;
  v_p2_stock integer;
  v_p2_enq uuid;
  v_oi1_status text;
  v_oi2_status text;
  v_ei1_outcome text;
  v_ei2_outcome text;
  v_enq_status text;
  v_enq_outcome text;
  v_enq_total integer;
  v_rev_pay_audit integer;
  v_rev_item_audit integer;
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_admin, 'adm_t20@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES (v_cat, 'PaidRev T20', 'paidrev-t20', 'whatsapp_enquiry');
  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES
    (v_p1, v_cat, 'Paid Gown 1', 'paid-gown-1-t20', 'Silk', 'thrift', 'mint', 'M', 2000000, true, 1, 'active'),
    (v_p2, v_cat, 'Paid Gown 2', 'paid-gown-2-t20', 'Velvet', 'thrift', 'mint', 'L', 1500000, true, 1, 'active');

  v_enq := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T201', 'Bola', '+2348077711122', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('product_id', v_p1, 'quantity', 1),
      pg_catalog.jsonb_build_object('product_id', v_p2, 'quantity', 1)
    )
  );
  SELECT id INTO v_ei1 FROM public.enquiry_items WHERE enquiry_id = v_enq AND product_id = v_p1;
  SELECT id INTO v_ei2 FROM public.enquiry_items WHERE enquiry_id = v_enq AND product_id = v_p2;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM public.record_enquiry_item_outcomes(
    v_enq,
    pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('enquiry_item_id', v_ei1, 'item_outcome', 'confirmed_sold', 'agreed_line_total_minor', 2000000),
      pg_catalog.jsonb_build_object('enquiry_item_id', v_ei2, 'item_outcome', 'confirmed_sold', 'agreed_line_total_minor', 1500000)
    ),
    'Confirmed both gowns'
  );
  v_ord := public.convert_confirmed_enquiry_to_order(v_enq, 'TE-ORD-20261211-T201', 'pickup', NULL, v_tok);
  v_ver := public.record_agreement_version(v_ord, NULL, 'original', 3500000, 0, 0, 0, 'full_upfront', CURRENT_DATE, 'pickup', CURRENT_DATE + 1, 'Terms');
  SELECT agreement_id INTO v_agr FROM public.agreement_versions WHERE id = v_ver;
  PERFORM public.confirm_guest_agreement_version(v_ver, 'confirmed', v_tok, NULL);
  v_pay := public.submit_guest_payment_claim(v_ord, v_ver, 'full', 'bank_transfer', 3500000, 'TRF-T20', NULL, v_tok);
  PERFORM public.verify_payment(v_pay, 'Verified full payment');

  -- Pre-dispatch delivery record exists before refund
  INSERT INTO public.deliveries (id, order_id, agreement_version_id, fulfilment_method, status, updated_by_admin_id)
  VALUES (v_del, v_ord, v_ver, 'pickup', 'preparing', v_admin);

  -- 1. Direct sale reversal / manual reopen MUST block while verified payment exists
  BEGIN
    PERFORM public.admin_reverse_enquiry_item_sale(v_ei1, 'Illegal reversal of verified-paid order', true);
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Reversed enquiry item on verified-paid converted order!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  BEGIN
    PERFORM public.admin_update_product_availability(v_p1, 'active', 1, 'Illegal reopen of verified-paid order', true);
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Reopened product on verified-paid converted order!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  -- 2. Step 1 Financial Refund via reverse_payment(): cancels order, agreement, & pre-dispatch delivery WITHOUT auto-restocking products or flipping items
  PERFORM public.reverse_payment(v_pay, 'Customer requested pre-dispatch refund', 'REF-T20');

  SELECT status INTO v_pay_status FROM public.payments WHERE id = v_pay;
  SELECT status INTO v_ord_status FROM public.orders WHERE id = v_ord;
  SELECT status INTO v_agr_status FROM public.agreements WHERE id = v_agr;
  SELECT status INTO v_del_status FROM public.deliveries WHERE id = v_del;
  SELECT status, stock_quantity, confirmed_sale_enquiry_id INTO v_p1_status, v_p1_stock, v_p1_enq FROM public.products WHERE id = v_p1;
  SELECT status, stock_quantity, confirmed_sale_enquiry_id INTO v_p2_status, v_p2_stock, v_p2_enq FROM public.products WHERE id = v_p2;
  SELECT item_status INTO v_oi1_status FROM public.order_items WHERE order_id = v_ord AND product_id = v_p1;
  SELECT item_status INTO v_oi2_status FROM public.order_items WHERE order_id = v_ord AND product_id = v_p2;
  SELECT item_outcome INTO v_ei1_outcome FROM public.enquiry_items WHERE id = v_ei1;
  SELECT item_outcome INTO v_ei2_outcome FROM public.enquiry_items WHERE id = v_ei2;

  IF v_pay_status <> 'refunded' OR v_ord_status <> 'cancelled' OR v_agr_status <> 'cancelled' OR v_del_status <> 'cancelled' THEN
    RAISE EXCEPTION 'FAIL: reverse_payment failed to cancel payable/pre-dispatch state (pay=%, ord=%, agr=%, del=%)!',
      v_pay_status, v_ord_status, v_agr_status, v_del_status;
  END IF;
  IF v_p1_status <> 'sold' OR v_p1_stock <> 0 OR v_p1_enq IS DISTINCT FROM v_enq
     OR v_p2_status <> 'sold' OR v_p2_stock <> 0 OR v_p2_enq IS DISTINCT FROM v_enq
     OR v_oi1_status <> 'active' OR v_oi2_status <> 'active'
     OR v_ei1_outcome <> 'confirmed_sold' OR v_ei2_outcome <> 'confirmed_sold' THEN
    RAISE EXCEPTION 'FAIL: reverse_payment unexpectedly modified inventory or sale items before admin inspection!';
  END IF;

  -- Refunded order cannot be re-verified, receive new payment claims, or create new deliveries
  BEGIN
    PERFORM public.verify_payment(v_pay, 'Illegal re-verify after refund');
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Re-verified a refunded payment!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  BEGIN
    PERFORM public.submit_guest_payment_claim(v_ord, v_ver, 'full', 'bank_transfer', 3500000, 'TRF-LATE', NULL, v_tok);
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: Accepted new payment claim on cancelled/refunded order!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  BEGIN
    INSERT INTO public.deliveries (order_id, agreement_version_id, fulfilment_method, status, updated_by_admin_id)
    VALUES (v_ord, v_ver, 'pickup', 'ready_for_pickup', v_admin);
    RAISE EXCEPTION 'FAIL: Accepted new delivery on cancelled/refunded order!';
  EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
  END;

  -- 3. Step 2 Selective Reversal on P1 ONLY (p_restock => true): reconciles P1 while preserving P2 untouched
  PERFORM public.admin_reverse_enquiry_item_sale(v_ei1, 'Item 1 returned/inspected and approved for resale', true);

  SELECT status, listed_subtotal_minor, agreed_total_minor INTO v_ord_status, v_ord_sub, v_ord_agr FROM public.orders WHERE id = v_ord;
  SELECT item_status INTO v_oi1_status FROM public.order_items WHERE order_id = v_ord AND product_id = v_p1;
  SELECT item_status INTO v_oi2_status FROM public.order_items WHERE order_id = v_ord AND product_id = v_p2;
  SELECT item_outcome INTO v_ei1_outcome FROM public.enquiry_items WHERE id = v_ei1;
  SELECT item_outcome INTO v_ei2_outcome FROM public.enquiry_items WHERE id = v_ei2;
  SELECT status, stock_quantity, confirmed_sale_enquiry_id, confirmed_sale_order_id
    INTO v_p1_status, v_p1_stock, v_p1_enq, v_p1_ord FROM public.products WHERE id = v_p1;
  SELECT status, stock_quantity, confirmed_sale_enquiry_id
    INTO v_p2_status, v_p2_stock, v_p2_enq FROM public.products WHERE id = v_p2;
  SELECT status, outcome_status, agreed_final_price_minor INTO v_enq_status, v_enq_outcome, v_enq_total FROM public.enquiries WHERE id = v_enq;

  IF v_oi1_status <> 'reversed' OR v_oi2_status <> 'active'
     OR v_ei1_outcome <> 'reversed' OR v_ei2_outcome <> 'confirmed_sold' THEN
    RAISE EXCEPTION 'FAIL: Selective reversal affected wrong item rows (oi1=%, oi2=%, ei1=%, ei2=%)!',
      v_oi1_status, v_oi2_status, v_ei1_outcome, v_ei2_outcome;
  END IF;
  IF v_p1_status <> 'active' OR v_p1_stock <> 1 OR v_p1_enq IS NOT NULL OR v_p1_ord IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: P1 was not cleanly reopened for resale!';
  END IF;
  IF v_p2_status <> 'sold' OR v_p2_stock <> 0 OR v_p2_enq IS DISTINCT FROM v_enq THEN
    RAISE EXCEPTION 'FAIL: Unaffected P2 was altered during selective reversal of P1!';
  END IF;
  IF v_ord_status <> 'cancelled' OR v_ord_sub <> 1500000 OR v_ord_agr <> 1500000 THEN
    RAISE EXCEPTION 'FAIL: Order totals/status mismatch after partial reversal on refunded order (status=%, sub=%, agr=%)!',
      v_ord_status, v_ord_sub, v_ord_agr;
  END IF;
  IF v_enq_status <> 'converted_to_order' OR v_enq_outcome <> 'partial_sale' OR v_enq_total <> 1500000 THEN
    RAISE EXCEPTION 'FAIL: Enquiry summary mismatch after partial reversal (status=%, outcome=%, total=%)!',
      v_enq_status, v_enq_outcome, v_enq_total;
  END IF;

  -- Confirm audit log entries for both steps and clean resale of P1
  SELECT COUNT(*) INTO v_rev_pay_audit FROM public.admin_audit_logs WHERE action = 'payment.reversed' AND entity_id = v_pay;
  SELECT COUNT(*) INTO v_rev_item_audit FROM public.admin_audit_logs WHERE action = 'enquiry.item_sale_reversed' AND entity_id = v_ei1;
  IF v_rev_pay_audit <> 1 OR v_rev_item_audit <> 1 THEN
    RAISE EXCEPTION 'FAIL: Missing audit logs for refund/reversal sequence!';
  END IF;

  v_enq2 := public.create_guest_whatsapp_enquiry(
    'TE-ENQ-20261211-T202', 'Sade', '+2348099988877', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_p1, 'quantity', 1))
  );
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM public.record_enquiry_outcome(v_enq2, 'sale_confirmed', 1950000, 'Clean resale after refund + reversal');

  -- 4. Reverse remaining P2 with p_restock => false (routes to draft, zeroes cancelled order totals, marks enquiry sale_reversed)
  PERFORM public.admin_reverse_enquiry_item_sale(v_ei2, 'Item 2 held in draft for alteration after refund', false);
  SELECT status, stock_quantity, confirmed_sale_enquiry_id INTO v_p2_status, v_p2_stock, v_p2_enq FROM public.products WHERE id = v_p2;
  SELECT status, listed_subtotal_minor, agreed_total_minor INTO v_ord_status, v_ord_sub, v_ord_agr FROM public.orders WHERE id = v_ord;
  SELECT status, outcome_status, agreed_final_price_minor INTO v_enq_status, v_enq_outcome, v_enq_total FROM public.enquiries WHERE id = v_enq;
  IF v_p2_status <> 'draft' OR v_p2_stock <> 1 OR v_p2_enq IS NOT NULL OR v_ord_status <> 'cancelled' OR v_ord_sub <> 0 OR v_enq_status <> 'sale_reversed' THEN
    RAISE EXCEPTION 'FAIL: Full reversal post-refund failed (p2=%, ord=%, sub=%, enq=%)!',
      v_p2_status, v_ord_status, v_ord_sub, v_enq_status;
  END IF;
END $$;

-- Test 21 (V7): Payment schedule integrity in record_agreement_version() and [T17] deferred commit trigger
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cust uuid := gen_random_uuid();
  v_req uuid := gen_random_uuid();
  v_ver uuid;
  v_agr uuid;
  v_bad_ver uuid := gen_random_uuid();
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES
    (v_admin, 'adm_t21@example.com', pg_catalog.now()),
    (v_cust, 'cust_t21@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  UPDATE public.profiles SET whatsapp_number = '+2348066677788', notification_preference = 'whatsapp_only' WHERE id = v_cust;

  INSERT INTO public.custom_requests (id, request_number, customer_id, notification_preference, service_type, deliverable_type, garment_type, style_notes, measurements_in)
  VALUES (v_req, 'TE-CUS-20261211-T211', v_cust, 'whatsapp_only', 'custom_dressmaking', 'physical_garment', 'Bridal Dress', 'Lace', '{"bust":35,"waist":27}'::jsonb);

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);

  -- 1. Reject non-empty schedule on full_upfront
  BEGIN
    PERFORM public.record_agreement_version(
      NULL, v_req, 'original', 6000000, 0, 0, 0, 'full_upfront', CURRENT_DATE, 'pickup', CURRENT_DATE + 14, 'Terms',
      NULL, '[]'::jsonb,
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('installment_number', 1, 'label', 'Single', 'amount_minor', 6000000, 'due_date', CURRENT_DATE))
    );
    RAISE EXCEPTION 'FAIL: full_upfront accepted non-empty schedule!';
  EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
  END;

  -- 2. Reject empty schedule on deposit_and_balance and instalments
  BEGIN
    PERFORM public.record_agreement_version(
      NULL, v_req, 'original', 6000000, 0, 0, 0, 'deposit_and_balance', CURRENT_DATE, 'pickup', CURRENT_DATE + 14, 'Terms',
      NULL, '[]'::jsonb, '[]'::jsonb
    );
    RAISE EXCEPTION 'FAIL: deposit_and_balance accepted empty schedule!';
  EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
  END;

  BEGIN
    PERFORM public.record_agreement_version(
      NULL, v_req, 'original', 6000000, 0, 0, 0, 'instalments', CURRENT_DATE, 'pickup', CURRENT_DATE + 14, 'Terms',
      NULL, '[]'::jsonb, '[]'::jsonb
    );
    RAISE EXCEPTION 'FAIL: instalments accepted empty schedule!';
  EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
  END;

  -- 3. Reject sum mismatch (5,000,000 vs 6,000,000)
  BEGIN
    PERFORM public.record_agreement_version(
      NULL, v_req, 'original', 6000000, 0, 0, 0, 'instalments', CURRENT_DATE, 'pickup', CURRENT_DATE + 14, 'Terms',
      NULL, '[]'::jsonb,
      pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('installment_number', 1, 'label', 'Part 1', 'amount_minor', 2500000, 'due_date', CURRENT_DATE),
        pg_catalog.jsonb_build_object('installment_number', 2, 'label', 'Part 2', 'amount_minor', 2500000, 'due_date', CURRENT_DATE + 7)
      )
    );
    RAISE EXCEPTION 'FAIL: Schedule sum mismatch accepted!';
  EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
  END;

  -- 4. Reject duplicate installment_number & non-positive amount_minor
  BEGIN
    PERFORM public.record_agreement_version(
      NULL, v_req, 'original', 6000000, 0, 0, 0, 'instalments', CURRENT_DATE, 'pickup', CURRENT_DATE + 14, 'Terms',
      NULL, '[]'::jsonb,
      pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('installment_number', 1, 'label', 'Part 1', 'amount_minor', 3000000, 'due_date', CURRENT_DATE),
        pg_catalog.jsonb_build_object('installment_number', 1, 'label', 'Dup 1', 'amount_minor', 3000000, 'due_date', CURRENT_DATE + 7)
      )
    );
    RAISE EXCEPTION 'FAIL: Duplicate installment_number accepted!';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;

  BEGIN
    PERFORM public.record_agreement_version(
      NULL, v_req, 'original', 6000000, 0, 0, 0, 'instalments', CURRENT_DATE, 'pickup', CURRENT_DATE + 14, 'Terms',
      NULL, '[]'::jsonb,
      pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('installment_number', 1, 'label', 'Zero', 'amount_minor', 0, 'due_date', CURRENT_DATE),
        pg_catalog.jsonb_build_object('installment_number', 2, 'label', 'Rest', 'amount_minor', 6000000, 'due_date', CURRENT_DATE + 7)
      )
    );
    RAISE EXCEPTION 'FAIL: Zero amount_minor schedule item accepted!';
  EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
  END;

  -- 5. Valid 3-instalment schedule succeeds & clears deferred trigger [T17] cleanly
  v_ver := public.record_agreement_version(
    NULL, v_req, 'original', 6000000, 0, 0, 0, 'instalments', CURRENT_DATE, 'pickup', CURRENT_DATE + 14, '3 equal payments',
    NULL, '[]'::jsonb,
    pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('installment_number', 1, 'label', 'Deposit 1', 'amount_minor', 2000000, 'due_date', CURRENT_DATE),
      pg_catalog.jsonb_build_object('installment_number', 2, 'label', 'Fitting 2', 'amount_minor', 2000000, 'due_date', CURRENT_DATE + 7),
      pg_catalog.jsonb_build_object('installment_number', 3, 'label', 'Balance 3', 'amount_minor', 2000000, 'due_date', CURRENT_DATE + 14)
    )
  );
  SET CONSTRAINTS trg_verify_payment_schedule_commit_parent, trg_verify_payment_schedule_commit_child IMMEDIATE;
  SET CONSTRAINTS trg_verify_payment_schedule_commit_parent, trg_verify_payment_schedule_commit_child DEFERRED;

  -- 6. Direct deferred trigger [T17] blocks staged agreement_versions row lacking schedule items on commit check
  SELECT agreement_id INTO v_agr FROM public.agreement_versions WHERE id = v_ver;
  BEGIN
    INSERT INTO public.agreement_versions (
      id, agreement_id, version_number, quote_kind, base_price_minor, additional_charges_minor,
      amendment_fee_minor, delivery_fee_minor, total_agreed_minor, payment_arrangement,
      payment_deadline, fulfilment_method, expected_fulfilment_date, agreed_terms_summary, created_by_admin_id
    ) VALUES (
      v_bad_ver, v_agr, 99, 'revised', 6000000, 0, 0, 0, 6000000, 'instalments',
      CURRENT_DATE, 'pickup', CURRENT_DATE + 14, 'Missing schedule check', v_admin
    );
    SET CONSTRAINTS trg_verify_payment_schedule_commit_parent, trg_verify_payment_schedule_commit_child IMMEDIATE;
    RAISE EXCEPTION 'FAIL: Deferred trigger [T17] allowed staged agreement without schedule rows!';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    SET CONSTRAINTS trg_verify_payment_schedule_commit_parent, trg_verify_payment_schedule_commit_child DEFERRED;
  END;
END $$;

-- Test 22 (V7.1): record_enquiry_outcome() explicit whitelist validation (negative zero-mutation checks + all 6 valid inputs)
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_p_bad uuid := gen_random_uuid();
  v_p_sale uuid := gen_random_uuid();
  v_p_c1 uuid := gen_random_uuid();
  v_p_c2 uuid := gen_random_uuid();
  v_p_c3 uuid := gen_random_uuid();
  v_p_c4 uuid := gen_random_uuid();
  v_p_c5 uuid := gen_random_uuid();
  v_e_bad uuid;
  v_e_sale uuid;
  v_e_c1 uuid;
  v_e_c2 uuid;
  v_e_c3 uuid;
  v_e_c4 uuid;
  v_e_c5 uuid;
  v_bad_input text;
  v_log_before integer;
  v_audit_before integer;
  v_log_after integer;
  v_audit_after integer;
  v_st text;
  v_out text;
  v_ei_out text;
  v_prod_st text;
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_admin, 'adm_t22@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES (v_cat, 'Outcome T22', 'outcome-t22', 'whatsapp_enquiry');
  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES
    (v_p_bad, v_cat, 'T22 Guard', 't22-guard', 'Silk', 'thrift', 'mint', 'M', 1000000, true, 1, 'active'),
    (v_p_sale, v_cat, 'T22 Sale', 't22-sale', 'Silk', 'thrift', 'mint', 'M', 1000000, true, 1, 'active'),
    (v_p_c1, v_cat, 'T22 Cancel', 't22-c1', 'Silk', 'thrift', 'mint', 'M', 1000000, true, 1, 'active'),
    (v_p_c2, v_cat, 'T22 NoResp', 't22-c2', 'Silk', 'thrift', 'mint', 'M', 1000000, true, 1, 'active'),
    (v_p_c3, v_cat, 'T22 Price', 't22-c3', 'Silk', 'thrift', 'mint', 'M', 1000000, true, 1, 'active'),
    (v_p_c4, v_cat, 'T22 Unavail', 't22-c4', 'Silk', 'thrift', 'mint', 'M', 1000000, true, 1, 'active'),
    (v_p_c5, v_cat, 'T22 Other', 't22-c5', 'Silk', 'thrift', 'mint', 'M', 1000000, true, 1, 'active');

  v_e_bad := public.create_guest_whatsapp_enquiry('TE-ENQ-20261211-T220', 'Kemi', '+2348010002200', NULL, 'whatsapp_only', NULL, jsonb_build_array(jsonb_build_object('product_id', v_p_bad, 'quantity', 1)));
  v_e_sale := public.create_guest_whatsapp_enquiry('TE-ENQ-20261211-T221', 'Kemi', '+2348010002201', NULL, 'whatsapp_only', NULL, jsonb_build_array(jsonb_build_object('product_id', v_p_sale, 'quantity', 1)));
  v_e_c1 := public.create_guest_whatsapp_enquiry('TE-ENQ-20261211-T222', 'Kemi', '+2348010002202', NULL, 'whatsapp_only', NULL, jsonb_build_array(jsonb_build_object('product_id', v_p_c1, 'quantity', 1)));
  v_e_c2 := public.create_guest_whatsapp_enquiry('TE-ENQ-20261211-T223', 'Kemi', '+2348010002203', NULL, 'whatsapp_only', NULL, jsonb_build_array(jsonb_build_object('product_id', v_p_c2, 'quantity', 1)));
  v_e_c3 := public.create_guest_whatsapp_enquiry('TE-ENQ-20261211-T224', 'Kemi', '+2348010002204', NULL, 'whatsapp_only', NULL, jsonb_build_array(jsonb_build_object('product_id', v_p_c3, 'quantity', 1)));
  v_e_c4 := public.create_guest_whatsapp_enquiry('TE-ENQ-20261211-T225', 'Kemi', '+2348010002205', NULL, 'whatsapp_only', NULL, jsonb_build_array(jsonb_build_object('product_id', v_p_c4, 'quantity', 1)));
  v_e_c5 := public.create_guest_whatsapp_enquiry('TE-ENQ-20261211-T226', 'Kemi', '+2348010002206', NULL, 'whatsapp_only', NULL, jsonb_build_array(jsonb_build_object('product_id', v_p_c5, 'quantity', 1)));

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);

  SELECT COUNT(*) INTO v_log_before FROM public.communication_logs WHERE enquiry_id = v_e_bad;
  SELECT COUNT(*) INTO v_audit_before FROM public.admin_audit_logs WHERE entity_id = v_e_bad;

  -- Negative checks: NULL, unknown string, and derived-only statuses MUST fail upfront (22023)
  FOREACH v_bad_input IN ARRAY ARRAY[NULL::text, 'bogus_status', 'partial_sale', 'converted_to_order', 'sale_reversed'] LOOP
    BEGIN
      PERFORM public.record_enquiry_outcome(v_e_bad, v_bad_input, NULL, 'Invalid input test');
      RAISE EXCEPTION 'FAIL: record_enquiry_outcome accepted invalid input (%)!', COALESCE(v_bad_input, '<NULL>');
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;
  END LOOP;

  -- Negative check: sale_confirmed with NULL price fails upfront (22023)
  BEGIN
    PERFORM public.record_enquiry_outcome(v_e_bad, 'sale_confirmed', NULL, 'Missing price');
    RAISE EXCEPTION 'FAIL: record_enquiry_outcome accepted sale_confirmed with NULL price!';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  -- Assert ZERO partial DB mutations occurred on v_e_bad / v_p_bad
  SELECT status, outcome_status INTO v_st, v_out FROM public.enquiries WHERE id = v_e_bad;
  SELECT item_outcome INTO v_ei_out FROM public.enquiry_items WHERE enquiry_id = v_e_bad;
  SELECT status INTO v_prod_st FROM public.products WHERE id = v_p_bad;
  SELECT COUNT(*) INTO v_log_after FROM public.communication_logs WHERE enquiry_id = v_e_bad;
  SELECT COUNT(*) INTO v_audit_after FROM public.admin_audit_logs WHERE entity_id = v_e_bad;
  IF v_st <> 'initiated' OR v_out IS NOT NULL OR v_ei_out <> 'pending' OR v_prod_st <> 'active'
     OR v_log_after <> v_log_before OR v_audit_after <> v_audit_before THEN
    RAISE EXCEPTION 'FAIL: Rejected record_enquiry_outcome call mutated DB state!';
  END IF;

  -- Positive checks for all 6 whitelisted outcomes
  PERFORM public.record_enquiry_outcome(v_e_sale, 'sale_confirmed', 950000, 'Sold');
  SELECT status, outcome_status INTO v_st, v_out FROM public.enquiries WHERE id = v_e_sale;
  SELECT item_outcome INTO v_ei_out FROM public.enquiry_items WHERE enquiry_id = v_e_sale;
  SELECT status INTO v_prod_st FROM public.products WHERE id = v_p_sale;
  IF v_st <> 'sale_confirmed' OR v_out <> 'sale_confirmed' OR v_ei_out <> 'confirmed_sold' OR v_prod_st <> 'sold' THEN
    RAISE EXCEPTION 'FAIL: sale_confirmed state invalid!';
  END IF;

  PERFORM public.record_enquiry_outcome(v_e_c1, 'customer_cancelled', NULL, 'Cancelled by customer');
  SELECT status, outcome_status INTO v_st, v_out FROM public.enquiries WHERE id = v_e_c1;
  SELECT item_outcome INTO v_ei_out FROM public.enquiry_items WHERE enquiry_id = v_e_c1;
  IF v_st <> 'cancelled' OR v_out <> 'customer_cancelled' OR v_ei_out <> 'cancelled' THEN
    RAISE EXCEPTION 'FAIL: customer_cancelled state invalid!';
  END IF;

  PERFORM public.record_enquiry_outcome(v_e_c2, 'no_response', NULL, 'No reply');
  PERFORM public.record_enquiry_outcome(v_e_c3, 'price_not_agreed', NULL, 'Price mismatch');
  PERFORM public.record_enquiry_outcome(v_e_c4, 'item_unavailable', NULL, 'Sold elsewhere');
  PERFORM public.record_enquiry_outcome(v_e_c5, 'other', NULL, 'Other reason');

  FOR v_e_bad IN SELECT unnest(ARRAY[v_e_c2, v_e_c3, v_e_c4, v_e_c5]) LOOP
    SELECT status INTO v_st FROM public.enquiries WHERE id = v_e_bad;
    SELECT item_outcome INTO v_ei_out FROM public.enquiry_items WHERE enquiry_id = v_e_bad;
    IF v_st <> 'unsuccessful' OR v_ei_out <> 'unsuccessful' THEN
      RAISE EXCEPTION 'FAIL: Unsuccessful enquiry % yielded (status=%, item=%)!', v_e_bad, v_st, v_ei_out;
    END IF;
  END LOOP;
END $$;

-- Test 23 (Step 4B.2): get_public_product_availability() calculated remaining_stock, effective_status, GREATEST() clamp & anon execution
DO $$
DECLARE
  v_cat uuid := gen_random_uuid();
  v_p_active uuid := gen_random_uuid();
  v_p_held uuid := gen_random_uuid();
  v_p_multi uuid := gen_random_uuid();
  v_p_expired uuid := gen_random_uuid();
  v_p_sold uuid := gen_random_uuid();
  v_ord_held uuid;
  v_ord_multi uuid;
  v_ord_exp uuid := gen_random_uuid();
  v_wf text;
  v_rem integer;
  v_st text;
  v_cnt integer;
BEGIN
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  INSERT INTO public.categories (id, name, slug, default_sales_workflow)
  VALUES (v_cat, 'Avail T23', 'avail-t23', 'reservation_hold');

  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES
    (v_p_active, v_cat, 'T23 Active', 't23-active', 'Silk', 'thrift', 'mint', 'S', 1500000, true, 1, 'active'),
    (v_p_held, v_cat, 'T23 Held', 't23-held', 'Silk', 'thrift', 'mint', 'M', 1800000, true, 1, 'active'),
    (v_p_multi, v_cat, 'T23 Multi', 't23-multi', 'Silk', 'thrift', 'mint', 'L', 2000000, false, 3, 'active'),
    (v_p_expired, v_cat, 'T23 Expired', 't23-expired', 'Silk', 'thrift', 'mint', 'S', 2100000, true, 1, 'reserved'),
    (v_p_sold, v_cat, 'T23 Sold', 't23-sold', 'Silk', 'thrift', 'mint', 'M', 2200000, true, 0, 'sold');

  v_ord_held := public.create_guest_order_with_reservation(
    'Ada', '+2348011123001', NULL, 'whatsapp_only', 'pickup', NULL, NULL,
    pg_catalog.now(), 'TE-ORD-20261212-T231', pg_catalog.repeat('r', 64),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_p_held, 'quantity', 1))
  );

  v_ord_multi := public.create_guest_order_with_reservation(
    'Bola', '+2348011123002', NULL, 'whatsapp_only', 'pickup', NULL, NULL,
    pg_catalog.now(), 'TE-ORD-20261212-T232', pg_catalog.repeat('s', 64),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_p_multi, 'quantity', 2))
  );

  -- Insert an expired held reservation for v_p_expired to test effective_status recovery & expired hold exclusion
  INSERT INTO public.orders (
    id, order_number, origin_workflow, customer_name, customer_whatsapp, notification_preference,
    requested_fulfilment_preference, listed_subtotal_minor, reservation_expires_at, status,
    returns_policy_acknowledged_at, created_at, updated_at
  ) VALUES (
    v_ord_exp, 'TE-ORD-20261212-T233', 'reservation_hold', 'Chika', '+2348011123003', 'whatsapp_only',
    'pickup', 2100000, pg_catalog.now() - interval '1 hour', 'pending_whatsapp',
    pg_catalog.now() - interval '25 hours', pg_catalog.now() - interval '25 hours', pg_catalog.now() - interval '25 hours'
  );

  INSERT INTO public.inventory_reservations (order_id, product_id, is_one_of_one, quantity, status, expires_at, created_at)
  VALUES (v_ord_exp, v_p_expired, true, 1, 'held', pg_catalog.now() - interval '1 hour', pg_catalog.now() - interval '25 hours');

  EXECUTE 'SET LOCAL ROLE anon';
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'anon', true);

  SELECT effective_workflow, remaining_stock, effective_status INTO v_wf, v_rem, v_st
  FROM public.get_public_product_availability(ARRAY[v_p_active]);
  IF v_wf <> 'reservation_hold' OR v_rem <> 1 OR v_st <> 'active' THEN
    RAISE EXCEPTION 'FAIL: T23 active availability mismatch (wf=%, rem=%, st=%)!', v_wf, v_rem, v_st;
  END IF;

  SELECT remaining_stock, effective_status INTO v_rem, v_st
  FROM public.get_public_product_availability(ARRAY[v_p_held]);
  IF v_rem <> 0 OR v_st <> 'reserved' THEN
    RAISE EXCEPTION 'FAIL: T23 held availability mismatch (rem=%, st=%)!', v_rem, v_st;
  END IF;

  SELECT remaining_stock, effective_status INTO v_rem, v_st
  FROM public.get_public_product_availability(ARRAY[v_p_multi]);
  IF v_rem <> 1 OR v_st <> 'active' THEN
    RAISE EXCEPTION 'FAIL: T23 multi-unit availability mismatch (rem=%, st=%)!', v_rem, v_st;
  END IF;

  SELECT remaining_stock, effective_status INTO v_rem, v_st
  FROM public.get_public_product_availability(ARRAY[v_p_expired]);
  IF v_rem <> 1 OR v_st <> 'active' THEN
    RAISE EXCEPTION 'FAIL: T23 expired hold availability mismatch (rem=%, st=%)!', v_rem, v_st;
  END IF;

  SELECT COUNT(*) INTO v_cnt FROM public.get_public_product_availability(ARRAY[v_p_sold]);
  IF v_cnt <> 0 THEN
    RAISE EXCEPTION 'FAIL: T23 sold product returned by public availability RPC!';
  END IF;

  RESET ROLE;
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  -- Test GREATEST(..., 0) clamp when held sum > physical stock_quantity
  INSERT INTO public.inventory_reservations (order_id, product_id, is_one_of_one, quantity, status, expires_at, created_at)
  VALUES (v_ord_held, v_p_multi, false, 5, 'held', pg_catalog.now() + interval '24 hours', pg_catalog.now());

  SELECT remaining_stock INTO v_rem FROM public.get_public_product_availability(ARRAY[v_p_multi]);
  IF v_rem <> 0 THEN
    RAISE EXCEPTION 'FAIL: T23 GREATEST() did not clamp negative remaining_stock to 0 (got %)!', v_rem;
  END IF;
END $$;

-- Test 24 (Step 4B.2): Migration 07 verify_storage_buckets_and_policies() enforcement, conflict remediation & isolation
DO $$
DECLARE
  v_pub boolean;
  v_lim bigint;
  v_mimes text[];
BEGIN
  -- 1. Least-privilege EXECUTE assertions on verify_storage_buckets_and_policies()
  IF pg_catalog.has_function_privilege('anon', 'public.verify_storage_buckets_and_policies()', 'EXECUTE')
     OR pg_catalog.has_function_privilege('authenticated', 'public.verify_storage_buckets_and_policies()', 'EXECUTE')
     OR NOT pg_catalog.has_function_privilege('service_role', 'public.verify_storage_buckets_and_policies()', 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: T24 verify_storage_buckets_and_policies() EXECUTE grants violate least privilege!';
  END IF;

  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);
  BEGIN
    PERFORM public.verify_storage_buckets_and_policies();
    RAISE EXCEPTION 'FAIL: T24 authenticated caller executed verify_storage_buckets_and_policies()!';
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '42501' THEN NULL;
  END;
  RESET ROLE;
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  -- 2. Valid post-Migration 07 state passes actual Migration 07 verification function cleanly & preserves settings
  PERFORM public.verify_storage_buckets_and_policies();

  SELECT public, file_size_limit, allowed_mime_types INTO v_pub, v_lim, v_mimes
  FROM storage.buckets WHERE id = 'pattern-deliverables';
  IF v_pub IS DISTINCT FROM false OR v_lim IS DISTINCT FROM 52428800
     OR v_mimes IS DISTINCT FROM ARRAY['application/pdf', 'image/png', 'image/jpeg', 'application/zip']::text[] THEN
    RAISE EXCEPTION 'FAIL: T24 valid pattern-deliverables settings altered unexpectedly (public=%, limit=%, mimes=%)!', v_pub, v_lim, v_mimes;
  END IF;

  -- 3. Simulate pre-existing misconfigured buckets; actual Migration 07 verifier must reject (P0001),
  --    then Migration 07 ON CONFLICT (id) DO UPDATE remediates and verifier passes again
  INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  VALUES
    ('pattern-deliverables', 'pattern-deliverables', true, 1048576, ARRAY['text/plain']),
    ('product-media', 'product-media', false, 1024, ARRAY['image/gif'])
  ON CONFLICT (id) DO UPDATE
  SET name = EXCLUDED.name, public = EXCLUDED.public, file_size_limit = EXCLUDED.file_size_limit, allowed_mime_types = EXCLUDED.allowed_mime_types;

  BEGIN
    PERFORM public.verify_storage_buckets_and_policies();
    RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: T24 Migration 07 verifier did not reject pre-remediation misconfigured buckets!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  VALUES
    ('product-media', 'product-media', true, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
    ('custom-references', 'custom-references', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
    ('payment-proofs', 'payment-proofs', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']),
    ('return-evidence', 'return-evidence', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
    ('pattern-deliverables', 'pattern-deliverables', false, 52428800, ARRAY['application/pdf', 'image/png', 'image/jpeg', 'application/zip'])
  ON CONFLICT (id) DO UPDATE
  SET name = EXCLUDED.name, public = EXCLUDED.public, file_size_limit = EXCLUDED.file_size_limit, allowed_mime_types = EXCLUDED.allowed_mime_types;

  PERFORM public.verify_storage_buckets_and_policies();

  -- 4. Incompatible drift scenarios must all be rejected (P0001) by verify_storage_buckets_and_policies()
  --    and rolled back cleanly via isolated sub-blocks (P0999)
  -- 4a. Privacy violation on pattern-deliverables (public = true)
  BEGIN
    UPDATE storage.buckets SET public = true WHERE id = 'pattern-deliverables';
    BEGIN
      PERFORM public.verify_storage_buckets_and_policies();
      RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: T24 verifier accepted public=true on pattern-deliverables!';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
    END;
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
  END;

  -- 4b. File-size limit drift on pattern-deliverables (deviation from 52428800 / 50 MiB)
  BEGIN
    UPDATE storage.buckets SET file_size_limit = 104857600 WHERE id = 'pattern-deliverables';
    BEGIN
      PERFORM public.verify_storage_buckets_and_policies();
      RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: T24 verifier accepted non-50MiB limit on pattern-deliverables!';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
    END;
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
  END;

  -- 4c. MIME restriction drift on pattern-deliverables
  BEGIN
    UPDATE storage.buckets SET allowed_mime_types = ARRAY['application/pdf']::text[] WHERE id = 'pattern-deliverables';
    BEGIN
      PERFORM public.verify_storage_buckets_and_policies();
      RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: T24 verifier accepted altered MIME types on pattern-deliverables!';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
    END;
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
  END;

  -- 4d. Bucket identity mismatch (id IS DISTINCT FROM name)
  BEGIN
    UPDATE storage.buckets SET name = 'custom-references-mismatch' WHERE id = 'custom-references';
    BEGIN
      PERFORM public.verify_storage_buckets_and_policies();
      RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: T24 verifier accepted bucket id/name mismatch!';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
    END;
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
  END;

  -- 4e. Direct storage.objects policy exposing a private bucket
  BEGIN
    EXECUTE 'CREATE POLICY t24_private_leak_test ON storage.objects FOR SELECT TO public USING (bucket_id = ''pattern-deliverables'')';
    BEGIN
      PERFORM public.verify_storage_buckets_and_policies();
      RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: T24 verifier accepted direct private-bucket storage.objects policy!';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
    END;
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
  END;

  -- 4f. Missing product-media admin ownership policy
  BEGIN
    EXECUTE 'DROP POLICY product_media_admin_insert ON storage.objects';
    BEGIN
      PERFORM public.verify_storage_buckets_and_policies();
      RAISE EXCEPTION USING ERRCODE = 'P0998', MESSAGE = 'FAIL: T24 verifier accepted missing product-media admin insert policy!';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
    END;
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
  END;

  -- 5. Confirm all 5 buckets & policies remain valid and intact after sub-block rollbacks
  PERFORM public.verify_storage_buckets_and_policies();
END $$;

ROLLBACK;

-- Test 25 (Bootstrap Security — Isolated Rollback Transaction, Zero Pre-Existing Admins):
-- Verifies service_role-only execution, customer/anon/spoofed-JWT rejection, zero email parameter,
-- verified/active/unbanned owner account checks, normalization, failure rollback, one-time lock, and PII-free audit log.
BEGIN;

DO $$
DECLARE
  v_other_uid uuid := gen_random_uuid();
  v_alias_uid uuid := gen_random_uuid();
  v_owner_uid uuid := gen_random_uuid();
  v_bootstrapped_id uuid;
  v_fn_count integer;
  v_fn_sig text;
  v_admin_count integer;
  v_audit_count integer;
  v_owner_role text;
  v_owner_email text;
  v_other_role text;
  v_alias_role text;
  v_audit_changes jsonb;
  v_profiles_rls boolean;
  v_audit_rls boolean;
BEGIN
  -- 1. Static privilege, zero-arg signature, RLS, and unique index assertions
  SELECT pg_catalog.count(*)::integer, pg_catalog.min(oid::regprocedure::text)
  INTO v_fn_count, v_fn_sig
  FROM pg_catalog.pg_proc p
  JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'bootstrap_initial_admin';

  IF v_fn_count <> 1 OR v_fn_sig <> 'bootstrap_initial_admin()' THEN
    RAISE EXCEPTION 'FAIL: T25 expected single 0-arg bootstrap_initial_admin() signature (count=%, sig=%)!', v_fn_count, v_fn_sig;
  END IF;

  IF pg_catalog.has_function_privilege('anon', 'public.bootstrap_initial_admin()', 'EXECUTE')
     OR pg_catalog.has_function_privilege('authenticated', 'public.bootstrap_initial_admin()', 'EXECUTE')
     OR NOT pg_catalog.has_function_privilege('service_role', 'public.bootstrap_initial_admin()', 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: T25 bootstrap_initial_admin() EXECUTE grants violate least privilege!';
  END IF;

  SELECT c.relrowsecurity INTO v_profiles_rls
  FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname = 'profiles';

  SELECT c.relrowsecurity INTO v_audit_rls
  FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname = 'admin_audit_logs';

  IF v_profiles_rls IS DISTINCT FROM true OR v_audit_rls IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'FAIL: T25 RLS not enabled on profiles or admin_audit_logs!';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_indexes
    WHERE schemaname = 'public' AND tablename = 'admin_audit_logs' AND indexname = 'uq_admin_audit_logs_single_bootstrap'
  ) THEN
    RAISE EXCEPTION 'FAIL: T25 uq_admin_audit_logs_single_bootstrap index missing!';
  END IF;

  -- 2. Seed unrelated verified customer, verified similar-alias customer, and UNCONFIRMED owner account
  INSERT INTO auth.users (id, email, email_confirmed_at)
  VALUES
    (v_other_uid, 'other_customer_t25@example.com', pg_catalog.now()),
    (v_alias_uid, 'seyontovisode2+alias@gmail.com', pg_catalog.now()),
    (v_owner_uid, 'seyontovisode2@gmail.com', NULL);

  -- 3. Reject anon, authenticated, customer direct role update, and non-service JWT claims
  EXECUTE 'SET LOCAL ROLE anon';
  BEGIN
    PERFORM public.bootstrap_initial_admin();
    RAISE EXCEPTION 'FAIL: T25 anon executed bootstrap_initial_admin()!';
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '42501' THEN NULL;
  END;
  RESET ROLE;

  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_owner_uid::text, true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);
  BEGIN
    PERFORM public.bootstrap_initial_admin();
    RAISE EXCEPTION 'FAIL: T25 authenticated customer executed bootstrap_initial_admin()!';
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '42501' THEN NULL;
  END;

  BEGIN
    UPDATE public.profiles SET role = 'admin' WHERE id = v_owner_uid;
    RAISE EXCEPTION 'FAIL: T25 authenticated owner self-promoted via profiles!';
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '42501' THEN NULL;
  END;
  RESET ROLE;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);
  BEGIN
    PERFORM public.bootstrap_initial_admin();
    RAISE EXCEPTION 'FAIL: T25 request.jwt.claim.role=authenticated accepted!';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM pg_catalog.set_config('request.jwt.claim.role', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"authenticated"}', true);
  BEGIN
    PERFORM public.bootstrap_initial_admin();
    RAISE EXCEPTION 'FAIL: T25 request.jwt.claims authenticated accepted!';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM pg_catalog.set_config('request.jwt.claims', '', true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  -- 4. Reject unconfirmed owner (and prove +alias verified account cannot match) & verify clean failure state
  BEGIN
    PERFORM public.bootstrap_initial_admin();
    RAISE EXCEPTION 'FAIL: T25 unconfirmed owner account succeeded!';
  EXCEPTION WHEN SQLSTATE 'P0002' THEN NULL;
  END;

  SELECT pg_catalog.count(*)::integer INTO v_admin_count FROM public.profiles WHERE role = 'admin';
  SELECT pg_catalog.count(*)::integer INTO v_audit_count FROM public.admin_audit_logs WHERE action = 'admin.bootstrapped';
  IF v_admin_count <> 0 OR v_audit_count <> 0 THEN
    RAISE EXCEPTION 'FAIL: T25 failed bootstrap mutated admin/audit state (admins=%, audits=%)!', v_admin_count, v_audit_count;
  END IF;

  -- 5. Reject confirmed-but-deleted, confirmed-but-banned, and confirmed-but-anonymous owner accounts
  UPDATE auth.users SET email_confirmed_at = pg_catalog.now(), deleted_at = pg_catalog.now() WHERE id = v_owner_uid;
  BEGIN
    PERFORM public.bootstrap_initial_admin();
    RAISE EXCEPTION 'FAIL: T25 deleted owner account succeeded!';
  EXCEPTION WHEN SQLSTATE 'P0002' THEN NULL;
  END;

  UPDATE auth.users SET deleted_at = NULL, banned_until = pg_catalog.now() + interval '1 day' WHERE id = v_owner_uid;
  BEGIN
    PERFORM public.bootstrap_initial_admin();
    RAISE EXCEPTION 'FAIL: T25 banned owner account succeeded!';
  EXCEPTION WHEN SQLSTATE 'P0002' THEN NULL;
  END;

  UPDATE auth.users SET banned_until = NULL, is_anonymous = true WHERE id = v_owner_uid;
  BEGIN
    PERFORM public.bootstrap_initial_admin();
    RAISE EXCEPTION 'FAIL: T25 anonymous owner account succeeded!';
  EXCEPTION WHEN SQLSTATE 'P0002' THEN NULL;
  END;

  -- 6. Pre-existing admin profile blocks bootstrap even when audit ledger is empty (rolled back via sub-block)
  UPDATE auth.users SET is_anonymous = false WHERE id = v_owner_uid;
  BEGIN
    UPDATE public.profiles SET role = 'admin' WHERE id = v_other_uid;
    BEGIN
      PERFORM public.bootstrap_initial_admin();
      RAISE EXCEPTION 'FAIL: T25 pre-existing admin did not block bootstrap!';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
  END;

  -- 7. Mixed-case + padded email normalizes and promotes ONLY verified active owner once
  UPDATE auth.users SET email = '  SEYONTOVISODE2@GMAIL.COM  ' WHERE id = v_owner_uid;

  v_bootstrapped_id := public.bootstrap_initial_admin();
  IF v_bootstrapped_id IS DISTINCT FROM v_owner_uid THEN
    RAISE EXCEPTION 'FAIL: T25 returned wrong profile UUID (%)!', v_bootstrapped_id;
  END IF;

  SELECT role, email INTO v_owner_role, v_owner_email FROM public.profiles WHERE id = v_owner_uid;
  SELECT role INTO v_other_role FROM public.profiles WHERE id = v_other_uid;
  SELECT role INTO v_alias_role FROM public.profiles WHERE id = v_alias_uid;
  SELECT pg_catalog.count(*)::integer INTO v_admin_count FROM public.profiles WHERE role = 'admin';
  SELECT pg_catalog.count(*)::integer INTO v_audit_count FROM public.admin_audit_logs WHERE action = 'admin.bootstrapped';
  SELECT changes INTO v_audit_changes FROM public.admin_audit_logs WHERE action = 'admin.bootstrapped';

  IF v_owner_role <> 'admin' OR v_owner_email <> 'seyontovisode2@gmail.com'
     OR v_other_role <> 'customer' OR v_alias_role <> 'customer'
     OR v_admin_count <> 1 OR v_audit_count <> 1
     OR (v_audit_changes ->> 'to_role') <> 'admin'
     OR (v_audit_changes ->> 'from_role') <> 'customer'
     OR (v_audit_changes ? 'email') THEN
    RAISE EXCEPTION 'FAIL: T25 post-bootstrap assertions failed (role=%, email=%, admins=%, audits=%, changes=%)!',
      v_owner_role, v_owner_email, v_admin_count, v_audit_count, v_audit_changes;
  END IF;

  -- 8. Second invocation and duplicate bootstrap audit row are both strictly blocked
  BEGIN
    PERFORM public.bootstrap_initial_admin();
    RAISE EXCEPTION 'FAIL: T25 repeat bootstrap invocation succeeded!';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  BEGIN
    INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
    VALUES (v_owner_uid, 'admin.bootstrapped', 'profiles', v_owner_uid, '{}'::jsonb);
    RAISE EXCEPTION 'FAIL: T25 duplicate admin.bootstrapped audit insert bypassed unique index!';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;
END $$;

ROLLBACK;
