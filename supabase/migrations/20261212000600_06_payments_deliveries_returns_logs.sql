-- =============================================================================
-- TIANAH EMPIRE — Migration 06: Payments, Deliveries, Returns, Logs & Audit
-- Authoritative Spec: PHASE_2_STEP_4A_DATABASE_MIGRATION_REVIEW_V7_1.md
-- Depends On: Migrations 03, 04, 05
-- Status: Authored SQL — NOT EXECUTED
-- =============================================================================

-- [18] public.payments
CREATE TABLE public.payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  custom_request_id uuid NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE,
  agreement_version_id uuid NOT NULL REFERENCES public.agreement_versions(id) ON DELETE RESTRICT,
  payment_schedule_item_id uuid NULL,
  payment_type text NOT NULL CHECK (payment_type IN ('full', 'deposit', 'instalment', 'balance', 'amendment_extra')),
  method text NOT NULL DEFAULT 'bank_transfer' CHECK (method IN ('bank_transfer', 'manual_studio_prepayment')),
  amount_minor integer NOT NULL CHECK (amount_minor > 0),
  currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN'),
  status text NOT NULL DEFAULT 'claimed' CHECK (status IN ('claimed', 'proof_submitted', 'verified', 'rejected', 'refunded')),
  customer_claim_reference text NULL,
  proof_storage_path text NULL CHECK (proof_storage_path IS NULL OR proof_storage_path !~ '\.\.'),
  submitted_by_profile_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  recorded_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  verified_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  verified_at timestamptz NULL,
  verification_note text NULL,
  rejected_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  rejected_at timestamptz NULL,
  rejection_reason text NULL,
  refunded_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  refunded_at timestamptz NULL,
  refund_reference text NULL,
  refund_reason text NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT chk_payments_xor_parent CHECK (num_nonnulls(order_id, custom_request_id) = 1),
  CONSTRAINT chk_payments_thrift_full_only CHECK (order_id IS NULL OR payment_type = 'full'),
  CONSTRAINT chk_payments_verified_metadata CHECK (status <> 'verified' OR (verified_by_admin_id IS NOT NULL AND verified_at IS NOT NULL)),
  CONSTRAINT chk_payments_rejected_metadata CHECK (status <> 'rejected' OR (rejected_by_admin_id IS NOT NULL AND rejected_at IS NOT NULL AND pg_catalog.btrim(COALESCE(rejection_reason, '')) <> '')),
  CONSTRAINT chk_payments_refunded_metadata CHECK (status <> 'refunded' OR (refunded_by_admin_id IS NOT NULL AND refunded_at IS NOT NULL AND pg_catalog.btrim(COALESCE(refund_reason, '')) <> '')),
  CONSTRAINT fk_payments_schedule_item_version FOREIGN KEY (payment_schedule_item_id, agreement_version_id)
    REFERENCES public.payment_schedule_items (id, agreement_version_id)
);
CREATE UNIQUE INDEX uq_payments_one_verified_per_thrift_order
  ON public.payments (order_id) WHERE order_id IS NOT NULL AND status = 'verified';
CREATE UNIQUE INDEX uq_payments_verified_schedule_item
  ON public.payments (payment_schedule_item_id) WHERE status = 'verified' AND payment_schedule_item_id IS NOT NULL;
CREATE INDEX idx_payments_order ON public.payments (order_id, created_at DESC);
CREATE INDEX idx_payments_custom ON public.payments (custom_request_id, created_at DESC);

REVOKE ALL ON public.payments FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.payments TO service_role;
GRANT SELECT ON public.payments TO authenticated;
ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;

CREATE POLICY payments_select_owner_or_admin ON public.payments FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = payments.order_id AND o.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = payments.custom_request_id AND cr.customer_id = auth.uid())
  );

CREATE TRIGGER trg_payments_updated_at
  BEFORE UPDATE ON public.payments
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- [19] public.deliveries
CREATE TABLE public.deliveries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  custom_request_id uuid NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE,
  agreement_version_id uuid NOT NULL REFERENCES public.agreement_versions(id) ON DELETE RESTRICT,
  fulfilment_method text NOT NULL CHECK (fulfilment_method IN ('delivery', 'pickup', 'digital_delivery', 'digital_and_physical')),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'preparing', 'ready_for_pickup', 'dispatched', 'digital_delivered', 'delivered', 'collected', 'failed', 'cancelled')),
  courier_name text NULL,
  tracking_reference text NULL,
  digital_asset_storage_path text NULL CHECK (digital_asset_storage_path IS NULL OR digital_asset_storage_path !~ '\.\.'),
  dispatched_at timestamptz NULL,
  delivered_at timestamptz NULL,
  collected_at timestamptz NULL,
  updated_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT chk_deliveries_xor_parent CHECK (num_nonnulls(order_id, custom_request_id) = 1),
  CONSTRAINT chk_deliveries_delivered_at CHECK (status <> 'delivered' OR delivered_at IS NOT NULL),
  CONSTRAINT chk_deliveries_collected_at CHECK (status <> 'collected' OR collected_at IS NOT NULL)
);
CREATE INDEX idx_deliveries_order ON public.deliveries (order_id);
CREATE INDEX idx_deliveries_custom ON public.deliveries (custom_request_id);

REVOKE ALL ON public.deliveries FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.deliveries TO service_role;
GRANT SELECT, INSERT, UPDATE ON public.deliveries TO authenticated;
ALTER TABLE public.deliveries ENABLE ROW LEVEL SECURITY;

CREATE POLICY deliveries_select_owner_or_admin ON public.deliveries FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = deliveries.order_id AND o.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = deliveries.custom_request_id AND cr.customer_id = auth.uid())
  );
CREATE POLICY deliveries_admin_insert ON public.deliveries FOR INSERT TO authenticated WITH CHECK (public.is_admin());
CREATE POLICY deliveries_admin_update ON public.deliveries FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

CREATE TRIGGER trg_deliveries_updated_at
  BEFORE UPDATE ON public.deliveries
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- [20] public.thrift_return_requests (enforces 24h deadline, category-type pairing, and decision/resolution integrity)
CREATE TABLE public.thrift_return_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  request_number text NOT NULL UNIQUE CHECK (request_number ~ '^TE-RET-[0-9]{8}-[A-Z0-9]{4,8}$'),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE RESTRICT,
  order_item_id uuid NULL,
  original_product_id uuid NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  original_listing_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (pg_catalog.jsonb_typeof(original_listing_snapshot) = 'object'),
  customer_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  customer_name text NOT NULL CHECK (pg_catalog.btrim(customer_name) <> ''),
  customer_whatsapp text NOT NULL CHECK (customer_whatsapp ~ '^\+[1-9][0-9]{7,14}$'),
  claim_category text NOT NULL CHECK (claim_category IN ('change_of_mind', 'general_exchange', 'significantly_different_from_description')),
  request_type text NOT NULL CHECK (request_type IN ('return', 'exchange', 'refund_exception', 'misdescribed_item')),
  requested_resolution text NULL CHECK (requested_resolution IS NULL OR requested_resolution IN ('exchange', 'refund', 'owner_determination')),
  customer_reason text NOT NULL CHECK (pg_catalog.btrim(customer_reason) <> ''),
  delivered_or_collected_at timestamptz NOT NULL,
  exchange_deadline_at timestamptz NOT NULL,
  submitted_within_24h boolean NOT NULL,
  is_late_submission boolean NOT NULL DEFAULT false,
  evidence_count integer NOT NULL DEFAULT 0 CHECK (evidence_count >= 0),
  status text NOT NULL DEFAULT 'submitted' CHECK (status IN (
    'submitted', 'under_review', 'approved_exchange', 'approved_refund_exception',
    'approved_misdescribed_exchange', 'approved_misdescribed_refund',
    'declined', 'completed_externally', 'cancelled'
  )),
  returned_item_condition_notes text NULL,
  exchange_replacement_product_id uuid NULL REFERENCES public.products(id) ON DELETE SET NULL,
  decision_reason text NULL,
  approved_amount_minor integer NULL CHECK (approved_amount_minor IS NULL OR approved_amount_minor > 0),
  currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN'),
  decided_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  decided_at timestamptz NULL,
  completed_externally_at timestamptz NULL,
  external_handling_note text NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT uq_thrift_returns_id_order UNIQUE (id, order_id),
  CONSTRAINT fk_thrift_returns_order_item FOREIGN KEY (order_item_id, order_id) REFERENCES public.order_items (id, order_id),
  CONSTRAINT chk_returns_category_type_matrix CHECK (
    (claim_category = 'general_exchange' AND request_type = 'exchange')
    OR (claim_category = 'significantly_different_from_description' AND request_type = 'misdescribed_item')
    OR (claim_category = 'change_of_mind' AND request_type IN ('return', 'refund_exception'))
  ),
  CONSTRAINT chk_returns_item_required CHECK (
    (claim_category NOT IN ('general_exchange', 'significantly_different_from_description') AND request_type NOT IN ('exchange', 'misdescribed_item'))
    OR order_item_id IS NOT NULL
  ),
  CONSTRAINT chk_returns_misdescribed_integrity CHECK (
    claim_category <> 'significantly_different_from_description'
    OR (request_type = 'misdescribed_item' AND order_item_id IS NOT NULL AND original_product_id IS NOT NULL)
  ),
  CONSTRAINT chk_returns_24h_deadline CHECK (exchange_deadline_at = delivered_or_collected_at + interval '24 hours'),
  CONSTRAINT chk_returns_late_flag CHECK (is_late_submission = NOT submitted_within_24h),
  CONSTRAINT chk_returns_24h_eligibility CHECK (
    claim_category = 'change_of_mind'
    OR (submitted_within_24h = true AND is_late_submission = false)
  ),
  CONSTRAINT chk_returns_evidence_required CHECK (
    (request_type NOT IN ('exchange', 'misdescribed_item') AND claim_category <> 'significantly_different_from_description')
    OR evidence_count >= 1
  ),
  CONSTRAINT chk_returns_decision_metadata CHECK (
    status NOT IN ('approved_exchange', 'approved_refund_exception', 'approved_misdescribed_exchange', 'approved_misdescribed_refund', 'declined', 'completed_externally')
    OR (decided_by_admin_id IS NOT NULL AND decided_at IS NOT NULL AND pg_catalog.btrim(COALESCE(decision_reason, '')) <> '')
  ),
  CONSTRAINT chk_returns_decision_resolution_rules CHECK (
    (status <> 'approved_exchange' OR (
      claim_category = 'general_exchange'
      AND exchange_replacement_product_id IS NOT NULL
      AND exchange_replacement_product_id IS DISTINCT FROM original_product_id
      AND pg_catalog.btrim(COALESCE(returned_item_condition_notes, '')) <> ''
    ))
    AND (status <> 'approved_misdescribed_exchange' OR (
      claim_category = 'significantly_different_from_description'
      AND exchange_replacement_product_id IS NOT NULL
      AND exchange_replacement_product_id IS DISTINCT FROM original_product_id
      AND pg_catalog.btrim(COALESCE(returned_item_condition_notes, '')) <> ''
    ))
    AND (status <> 'approved_misdescribed_refund' OR claim_category = 'significantly_different_from_description')
    AND (status <> 'approved_refund_exception' OR claim_category = 'change_of_mind')
    AND (status <> 'completed_externally' OR (
      completed_externally_at IS NOT NULL
      AND pg_catalog.btrim(COALESCE(external_handling_note, '')) <> ''
    ))
  ),
  CONSTRAINT chk_returns_refund_amount_req CHECK (
    status NOT IN ('approved_refund_exception', 'approved_misdescribed_refund')
    OR approved_amount_minor IS NOT NULL
  ),
  CONSTRAINT chk_returns_no_amount_for_non_refund CHECK (
    status NOT IN ('submitted', 'under_review', 'approved_exchange', 'approved_misdescribed_exchange', 'declined', 'cancelled')
    OR approved_amount_minor IS NULL
  )
);
CREATE INDEX idx_thrift_returns_order ON public.thrift_return_requests (order_id, created_at DESC);
CREATE INDEX idx_thrift_returns_status ON public.thrift_return_requests (claim_category, status, is_late_submission, created_at DESC);

REVOKE ALL ON public.thrift_return_requests FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.thrift_return_requests TO service_role;
GRANT SELECT ON public.thrift_return_requests TO authenticated;
ALTER TABLE public.thrift_return_requests ENABLE ROW LEVEL SECURITY;

CREATE POLICY returns_select_owner_or_admin ON public.thrift_return_requests FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = thrift_return_requests.order_id AND o.customer_id = auth.uid()));

CREATE TRIGGER trg_returns_updated_at
  BEFORE UPDATE ON public.thrift_return_requests
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- [21] public.thrift_return_evidence
CREATE TABLE public.thrift_return_evidence (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  return_request_id uuid NOT NULL,
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE RESTRICT,
  storage_path text NOT NULL UNIQUE CHECK (storage_path !~ '\.\.'),
  mime_type text NOT NULL CHECK (mime_type IN ('image/jpeg', 'image/png', 'image/webp')),
  file_size_bytes integer NOT NULL CHECK (file_size_bytes > 0 AND file_size_bytes <= 5242880),
  uploaded_by_profile_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT fk_return_evidence_same_order FOREIGN KEY (return_request_id, order_id)
    REFERENCES public.thrift_return_requests (id, order_id) ON DELETE CASCADE
);
CREATE INDEX idx_return_evidence_request ON public.thrift_return_evidence (return_request_id);
CREATE INDEX idx_return_evidence_order ON public.thrift_return_evidence (order_id);

REVOKE ALL ON public.thrift_return_evidence FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.thrift_return_evidence TO service_role;
GRANT SELECT ON public.thrift_return_evidence TO authenticated;
ALTER TABLE public.thrift_return_evidence ENABLE ROW LEVEL SECURITY;

CREATE POLICY return_evidence_select_owner_or_admin ON public.thrift_return_evidence FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = thrift_return_evidence.order_id AND o.customer_id = auth.uid()));

-- [22] public.communication_logs
CREATE TABLE public.communication_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  enquiry_id uuid NULL REFERENCES public.enquiries(id) ON DELETE CASCADE,
  order_id uuid NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  custom_request_id uuid NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE,
  channel text NOT NULL CHECK (channel IN ('whatsapp', 'website_portal', 'internal_note')),
  event_type text NOT NULL CHECK (pg_catalog.btrim(event_type) <> ''),
  summary text NOT NULL CHECK (pg_catalog.btrim(summary) <> ''),
  actor_profile_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT chk_comm_logs_xor_parent CHECK (num_nonnulls(enquiry_id, order_id, custom_request_id) = 1)
);
CREATE INDEX idx_comm_logs_enquiry ON public.communication_logs (enquiry_id, created_at DESC);
CREATE INDEX idx_comm_logs_order ON public.communication_logs (order_id, created_at DESC);
CREATE INDEX idx_comm_logs_custom ON public.communication_logs (custom_request_id, created_at DESC);

REVOKE ALL ON public.communication_logs FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.communication_logs TO service_role;
GRANT SELECT, INSERT ON public.communication_logs TO authenticated;
ALTER TABLE public.communication_logs ENABLE ROW LEVEL SECURITY;

CREATE POLICY comm_logs_select_owner_or_admin ON public.communication_logs FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR (
      channel <> 'internal_note'
      AND (
        EXISTS (SELECT 1 FROM public.enquiries e WHERE e.id = communication_logs.enquiry_id AND e.customer_id = auth.uid())
        OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = communication_logs.order_id AND o.customer_id = auth.uid())
        OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = communication_logs.custom_request_id AND cr.customer_id = auth.uid())
      )
    )
  );
CREATE POLICY comm_logs_admin_insert ON public.communication_logs FOR INSERT TO authenticated WITH CHECK (public.is_admin());

-- [23] public.notification_logs
CREATE TABLE public.notification_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  enquiry_id uuid NULL REFERENCES public.enquiries(id) ON DELETE CASCADE,
  order_id uuid NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  custom_request_id uuid NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE,
  profile_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  channel text NOT NULL CHECK (channel IN ('whatsapp', 'email')),
  event_type text NOT NULL CHECK (pg_catalog.btrim(event_type) <> ''),
  attempt_status text NOT NULL CHECK (attempt_status IN ('queued', 'sent_to_provider', 'failed', 'skipped_no_provider')),
  provider_name text NULL,
  provider_message_id text NULL,
  error_message text NULL,
  attempted_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT chk_notification_logs_parent CHECK (
    num_nonnulls(enquiry_id, order_id, custom_request_id) <= 1
    AND num_nonnulls(enquiry_id, order_id, custom_request_id, profile_id) >= 1
  )
);
CREATE INDEX idx_notification_logs_enquiry ON public.notification_logs (enquiry_id, attempted_at DESC);
CREATE INDEX idx_notification_logs_order ON public.notification_logs (order_id, attempted_at DESC);
CREATE INDEX idx_notification_logs_custom ON public.notification_logs (custom_request_id, attempted_at DESC);
CREATE INDEX idx_notification_logs_profile ON public.notification_logs (profile_id, attempted_at DESC);

REVOKE ALL ON public.notification_logs FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.notification_logs TO service_role;
GRANT SELECT ON public.notification_logs TO authenticated;
ALTER TABLE public.notification_logs ENABLE ROW LEVEL SECURITY;

CREATE POLICY notification_logs_select_owner_or_admin ON public.notification_logs FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR profile_id = auth.uid()
    OR EXISTS (SELECT 1 FROM public.enquiries e WHERE e.id = notification_logs.enquiry_id AND e.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = notification_logs.order_id AND o.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = notification_logs.custom_request_id AND cr.customer_id = auth.uid())
  );

-- [24] public.admin_notifications
CREATE TABLE public.admin_notifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  alert_type text NOT NULL CHECK (alert_type IN (
    'new_enquiry', 'new_reservation_order', 'new_custom_request',
    'agreement_confirmed', 'agreement_declined', 'payment_claim_submitted',
    'return_requested', 'reservation_expiring_or_expired'
  )),
  entity_type text NOT NULL CHECK (entity_type IN ('enquiries', 'orders', 'custom_requests', 'agreements', 'payments', 'thrift_return_requests')),
  entity_id uuid NOT NULL,
  reference_number text NOT NULL,
  title text NOT NULL,
  summary text NOT NULL,
  status text NOT NULL DEFAULT 'unread' CHECK (status IN ('unread', 'acknowledged', 'resolved')),
  acknowledged_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  acknowledged_at timestamptz NULL,
  resolved_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX idx_admin_notifications_unread ON public.admin_notifications (status, created_at DESC);

REVOKE ALL ON public.admin_notifications FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.admin_notifications TO service_role;
GRANT SELECT, UPDATE (status, acknowledged_by_admin_id, acknowledged_at, resolved_at) ON public.admin_notifications TO authenticated;
ALTER TABLE public.admin_notifications ENABLE ROW LEVEL SECURITY;

CREATE POLICY admin_notifications_admin_select ON public.admin_notifications FOR SELECT TO authenticated USING (public.is_admin());
CREATE POLICY admin_notifications_admin_update ON public.admin_notifications FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

-- [25] public.admin_audit_logs (append-only immutable operational ledger)
CREATE TABLE public.admin_audit_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  action text NOT NULL CHECK (pg_catalog.btrim(action) <> ''),
  entity_type text NOT NULL CHECK (pg_catalog.btrim(entity_type) <> ''),
  entity_id uuid NOT NULL,
  changes jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (pg_catalog.jsonb_typeof(changes) = 'object'),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX idx_admin_audit_entity ON public.admin_audit_logs (entity_type, entity_id, created_at DESC);
CREATE INDEX idx_admin_audit_actor ON public.admin_audit_logs (actor_id, created_at DESC);

REVOKE ALL ON public.admin_audit_logs FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.admin_audit_logs TO service_role;
GRANT SELECT ON public.admin_audit_logs TO authenticated;
ALTER TABLE public.admin_audit_logs ENABLE ROW LEVEL SECURITY;

CREATE POLICY admin_audit_logs_select_admin ON public.admin_audit_logs FOR SELECT TO authenticated USING (public.is_admin());

-- =============================================================================
-- Protected Derived Columns & Integrity Triggers ([T5], [T11]–[T16])
-- =============================================================================

-- [T5] protect_derived_financial_and_decision_columns()
-- Enforces controlled RPC mutations, guards order_items reversal columns, and prevents orphan 'reserved' products without active unexpired holds.
CREATE OR REPLACE FUNCTION public.protect_derived_financial_and_decision_columns()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_ctx text := COALESCE(pg_catalog.current_setting('tianah.rpc_context', true), '');
BEGIN
  IF TG_TABLE_NAME = 'products' THEN
    IF (NEW.status IS DISTINCT FROM OLD.status
        OR NEW.stock_quantity IS DISTINCT FROM OLD.stock_quantity
        OR NEW.is_one_of_one IS DISTINCT FROM OLD.is_one_of_one
        OR NEW.confirmed_sale_enquiry_id IS DISTINCT FROM OLD.confirmed_sale_enquiry_id
        OR NEW.confirmed_sale_order_id IS DISTINCT FROM OLD.confirmed_sale_order_id)
       AND v_ctx NOT IN ('inventory_rpc', 'enquiry_rpc', 'reservation_rpc', 'payment_rpc') THEN
      RAISE EXCEPTION 'Product inventory status, stock_quantity, and confirmed sale locks require controlled RPCs.' USING ERRCODE = '42501';
    END IF;
    IF NEW.status = 'reserved' AND NOT EXISTS (
      SELECT 1 FROM public.inventory_reservations r
      WHERE r.product_id = NEW.id AND r.status = 'held' AND r.expires_at > pg_catalog.now()
    ) THEN
      RAISE EXCEPTION 'Product % cannot enter or remain in status=reserved without an active unexpired inventory_reservations hold.', NEW.id
        USING ERRCODE = 'P0001';
    END IF;
  ELSIF TG_TABLE_NAME = 'enquiries' THEN
    IF (NEW.status IS DISTINCT FROM OLD.status
        OR NEW.indicative_total_minor IS DISTINCT FROM OLD.indicative_total_minor
        OR NEW.agreed_final_price_minor IS DISTINCT FROM OLD.agreed_final_price_minor
        OR NEW.outcome_status IS DISTINCT FROM OLD.outcome_status
        OR NEW.outcome_recorded_by_admin_id IS DISTINCT FROM OLD.outcome_recorded_by_admin_id
        OR NEW.outcome_recorded_at IS DISTINCT FROM OLD.outcome_recorded_at
        OR NEW.whatsapp_redirected_at IS DISTINCT FROM OLD.whatsapp_redirected_at
        OR NEW.converted_order_id IS DISTINCT FROM OLD.converted_order_id
        OR NEW.converted_at IS DISTINCT FROM OLD.converted_at)
       AND v_ctx NOT IN ('enquiry_rpc', 'inventory_rpc') THEN
      RAISE EXCEPTION 'Enquiry state, outcome, and conversion fields require controlled enquiry RPCs.' USING ERRCODE = '42501';
    END IF;
  ELSIF TG_TABLE_NAME = 'order_items' THEN
    IF (NEW.item_status IS DISTINCT FROM OLD.item_status
        OR NEW.sale_reversed_by_admin_id IS DISTINCT FROM OLD.sale_reversed_by_admin_id
        OR NEW.sale_reversed_at IS DISTINCT FROM OLD.sale_reversed_at
        OR NEW.sale_reversal_reason IS DISTINCT FROM OLD.sale_reversal_reason)
       AND v_ctx NOT IN ('enquiry_rpc', 'inventory_rpc') THEN
      RAISE EXCEPTION 'Order item reversal fields require controlled inventory/enquiry reversal RPCs.' USING ERRCODE = '42501';
    END IF;
  ELSIF TG_TABLE_NAME = 'custom_requests' THEN
    IF (NEW.agreed_total_minor IS DISTINCT FROM OLD.agreed_total_minor
        OR NEW.amount_verified_minor IS DISTINCT FROM OLD.amount_verified_minor
        OR NEW.outstanding_balance_minor IS DISTINCT FROM OLD.outstanding_balance_minor
        OR NEW.payment_verification_status IS DISTINCT FROM OLD.payment_verification_status
        OR NEW.next_payment_deadline IS DISTINCT FROM OLD.next_payment_deadline)
       AND v_ctx NOT IN ('agreement_rpc', 'payment_rpc') THEN
      RAISE EXCEPTION 'Derived custom_requests payment/agreement columns require controlled RPCs.' USING ERRCODE = '42501';
    END IF;
  ELSIF TG_TABLE_NAME = 'payments' THEN
    IF (NEW.status IS DISTINCT FROM OLD.status
        OR NEW.verified_by_admin_id IS DISTINCT FROM OLD.verified_by_admin_id
        OR NEW.verified_at IS DISTINCT FROM OLD.verified_at
        OR NEW.rejected_by_admin_id IS DISTINCT FROM OLD.rejected_by_admin_id
        OR NEW.refunded_by_admin_id IS DISTINCT FROM OLD.refunded_by_admin_id)
       AND v_ctx NOT IN ('payment_rpc', 'enquiry_rpc', 'inventory_rpc') THEN
      RAISE EXCEPTION 'Payment verification/rejection/refund fields require controlled payment RPCs.' USING ERRCODE = '42501';
    END IF;
  ELSIF TG_TABLE_NAME = 'orders' THEN
    IF (NEW.origin_workflow IS DISTINCT FROM OLD.origin_workflow
        OR NEW.enquiry_id IS DISTINCT FROM OLD.enquiry_id
        OR NEW.inventory_allocated IS DISTINCT FROM OLD.inventory_allocated
        OR NEW.listed_subtotal_minor IS DISTINCT FROM OLD.listed_subtotal_minor
        OR NEW.agreed_total_minor IS DISTINCT FROM OLD.agreed_total_minor
        OR NEW.expired_at IS DISTINCT FROM OLD.expired_at
        OR NEW.status IS DISTINCT FROM OLD.status)
       AND v_ctx NOT IN ('enquiry_rpc', 'agreement_rpc', 'reservation_rpc', 'payment_rpc', 'inventory_rpc') THEN
      RAISE EXCEPTION 'Order workflow, inventory allocation, status, and totals require controlled RPCs.' USING ERRCODE = '42501';
    END IF;
  ELSIF TG_TABLE_NAME = 'thrift_return_requests' THEN
    IF (NEW.status IS DISTINCT FROM OLD.status
        OR NEW.decided_by_admin_id IS DISTINCT FROM OLD.decided_by_admin_id
        OR NEW.decided_at IS DISTINCT FROM OLD.decided_at
        OR NEW.approved_amount_minor IS DISTINCT FROM OLD.approved_amount_minor)
       AND v_ctx <> 'return_rpc' THEN
      RAISE EXCEPTION 'Return decision fields require decide_thrift_return_request RPC.' USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.protect_derived_financial_and_decision_columns() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_products_protect_derived BEFORE UPDATE ON public.products FOR EACH ROW EXECUTE FUNCTION public.protect_derived_financial_and_decision_columns();
CREATE TRIGGER trg_enquiries_protect_derived BEFORE UPDATE ON public.enquiries FOR EACH ROW EXECUTE FUNCTION public.protect_derived_financial_and_decision_columns();
CREATE TRIGGER trg_order_items_protect_derived BEFORE UPDATE ON public.order_items FOR EACH ROW EXECUTE FUNCTION public.protect_derived_financial_and_decision_columns();
CREATE TRIGGER trg_custom_requests_protect_derived BEFORE UPDATE ON public.custom_requests FOR EACH ROW EXECUTE FUNCTION public.protect_derived_financial_and_decision_columns();
CREATE TRIGGER trg_payments_protect_derived BEFORE UPDATE ON public.payments FOR EACH ROW EXECUTE FUNCTION public.protect_derived_financial_and_decision_columns();
CREATE TRIGGER trg_orders_protect_derived BEFORE UPDATE ON public.orders FOR EACH ROW EXECUTE FUNCTION public.protect_derived_financial_and_decision_columns();
CREATE TRIGGER trg_returns_protect_derived BEFORE UPDATE ON public.thrift_return_requests FOR EACH ROW EXECUTE FUNCTION public.protect_derived_financial_and_decision_columns();

-- [T11] validate_payment_integrity()
-- Enforces active confirmed agreement, current_version_id parity, parent ownership, full_upfront vs schedule checks,
-- and cumulative overpayment cap whenever status IN ('claimed', 'proof_submitted', 'verified'), while allowing valid 'rejected'/'refunded' transitions.
CREATE OR REPLACE FUNCTION public.validate_payment_integrity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_version public.agreement_versions%ROWTYPE;
  v_agreement public.agreements%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_sched public.payment_schedule_items%ROWTYPE;
  v_verified_sum integer := 0;
  v_role text;
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.status IN ('verified', 'refunded', 'rejected') THEN
    IF NEW.order_id IS DISTINCT FROM OLD.order_id OR NEW.custom_request_id IS DISTINCT FROM OLD.custom_request_id
       OR NEW.agreement_version_id IS DISTINCT FROM OLD.agreement_version_id
       OR NEW.payment_schedule_item_id IS DISTINCT FROM OLD.payment_schedule_item_id
       OR NEW.amount_minor IS DISTINCT FROM OLD.amount_minor
       OR NEW.payment_type IS DISTINCT FROM OLD.payment_type THEN
      RAISE EXCEPTION 'Settled payment ledger attributes are immutable.' USING ERRCODE = '42501';
    END IF;
    IF OLD.status = 'refunded' AND NEW.status IS DISTINCT FROM 'refunded' THEN
      RAISE EXCEPTION 'Refunded payments are terminal.' USING ERRCODE = 'P0001';
    END IF;
    IF OLD.status = 'rejected' AND NEW.status IS DISTINCT FROM 'rejected' THEN
      RAISE EXCEPTION 'Rejected payments cannot transition; submit a new claim.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF NEW.status IN ('claimed', 'proof_submitted', 'verified') THEN
    SELECT * INTO v_version FROM public.agreement_versions WHERE id = NEW.agreement_version_id;
    IF v_version.id IS NULL OR v_version.customer_decision <> 'confirmed' THEN
      RAISE EXCEPTION 'Payments must reference a customer-confirmed agreement version.' USING ERRCODE = '23514';
    END IF;

    SELECT * INTO v_agreement FROM public.agreements WHERE id = v_version.agreement_id;
    IF v_agreement.id IS NULL OR v_agreement.status <> 'confirmed' THEN
      RAISE EXCEPTION 'Payments require an active confirmed agreement.' USING ERRCODE = 'P0001';
    END IF;

    IF (TG_OP = 'INSERT' OR OLD.status IN ('claimed', 'proof_submitted'))
       AND v_agreement.current_version_id IS DISTINCT FROM NEW.agreement_version_id THEN
      RAISE EXCEPTION 'Payment must reference the current active confirmed agreement version (%).',
        v_agreement.current_version_id USING ERRCODE = '23514';
    END IF;

    IF NEW.order_id IS NOT NULL THEN
      IF v_agreement.order_id IS DISTINCT FROM NEW.order_id THEN
        RAISE EXCEPTION 'agreement_version_id does not belong to order_id.' USING ERRCODE = '23514';
      END IF;
      SELECT * INTO v_order FROM public.orders WHERE id = NEW.order_id;
      IF v_order.id IS NULL OR v_order.status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'expired', 'cancelled', 'completed')
         OR (v_order.origin_workflow = 'reservation_hold' AND v_order.reservation_expires_at <= pg_catalog.now()) THEN
        RAISE EXCEPTION 'Order is unconfirmed, completed, cancelled, or expired.' USING ERRCODE = 'P0001';
      END IF;
      IF NEW.payment_schedule_item_id IS NOT NULL THEN
        RAISE EXCEPTION 'Thrift orders cannot reference custom payment schedule items.' USING ERRCODE = '23514';
      END IF;
      IF NEW.payment_type <> 'full' OR NEW.amount_minor <> v_version.total_agreed_minor THEN
        RAISE EXCEPTION 'Order payments require 100%% of confirmed agreed total.' USING ERRCODE = '23514';
      END IF;
      IF NEW.proof_storage_path IS NOT NULL
         AND (NEW.proof_storage_path ~ '\.\.' OR NEW.proof_storage_path NOT LIKE ('orders/' || NEW.order_id::text || '/payments/%')) THEN
        RAISE EXCEPTION 'Invalid payment-proofs path for order.' USING ERRCODE = '22023';
      END IF;
    ELSE
      IF v_agreement.custom_request_id IS DISTINCT FROM NEW.custom_request_id THEN
        RAISE EXCEPTION 'agreement_version_id does not belong to custom_request_id.' USING ERRCODE = '23514';
      END IF;
      SELECT * INTO v_custom FROM public.custom_requests WHERE id = NEW.custom_request_id;
      IF v_custom.id IS NULL OR v_custom.status IN ('submitted', 'negotiating', 'agreement_pending', 'declined', 'cancelled') THEN
        RAISE EXCEPTION 'Custom request is not in a payable state.' USING ERRCODE = 'P0001';
      END IF;

      IF v_version.payment_arrangement = 'full_upfront' THEN
        IF NEW.payment_schedule_item_id IS NOT NULL THEN
          RAISE EXCEPTION 'full_upfront agreements cannot reference a payment_schedule_item_id.' USING ERRCODE = '23514';
        END IF;
        IF NEW.payment_type NOT IN ('full', 'amendment_extra') THEN
          RAISE EXCEPTION 'full_upfront agreements accept only full or amendment_extra payment types.' USING ERRCODE = '23514';
        END IF;
      ELSIF NEW.payment_schedule_item_id IS NOT NULL THEN
        SELECT * INTO v_sched FROM public.payment_schedule_items
        WHERE id = NEW.payment_schedule_item_id AND agreement_version_id = NEW.agreement_version_id;
        IF v_sched.id IS NULL THEN
          RAISE EXCEPTION 'Schedule item does not match agreement version.' USING ERRCODE = '23503';
        END IF;
        IF NEW.amount_minor <> v_sched.amount_minor THEN
          RAISE EXCEPTION 'Scheduled milestone claim amount must match schedule item.' USING ERRCODE = '23514';
        END IF;
      ELSIF NEW.payment_type <> 'amendment_extra' THEN
        RAISE EXCEPTION 'Staged custom arrangements require payment_schedule_item_id.' USING ERRCODE = '23514';
      END IF;

      SELECT COALESCE(pg_catalog.sum(p.amount_minor), 0)::integer INTO v_verified_sum
      FROM public.payments p
      WHERE p.custom_request_id = NEW.custom_request_id AND p.status = 'verified' AND p.id IS DISTINCT FROM NEW.id;
      IF (v_verified_sum + NEW.amount_minor) > v_version.total_agreed_minor THEN
        RAISE EXCEPTION 'Payment amount (%) plus verified sum (%) exceeds confirmed agreement total (%).',
          NEW.amount_minor, v_verified_sum, v_version.total_agreed_minor USING ERRCODE = '23514';
      END IF;

      IF NEW.proof_storage_path IS NOT NULL
         AND (NEW.proof_storage_path ~ '\.\.' OR NEW.proof_storage_path NOT LIKE ('custom-requests/' || NEW.custom_request_id::text || '/payments/%')) THEN
        RAISE EXCEPTION 'Invalid payment-proofs path for custom request.' USING ERRCODE = '22023';
      END IF;
    END IF;
  END IF;

  IF NEW.status = 'verified' THEN
    SELECT p.role INTO v_role FROM public.profiles p WHERE p.id = NEW.verified_by_admin_id;
    IF v_role IS DISTINCT FROM 'admin' THEN RAISE EXCEPTION 'Verifier must be admin.' USING ERRCODE = '42501'; END IF;
  END IF;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.validate_payment_integrity() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_payments_integrity
  BEFORE INSERT OR UPDATE ON public.payments
  FOR EACH ROW EXECUTE FUNCTION public.validate_payment_integrity();

-- [T12] validate_delivery_integrity()
CREATE OR REPLACE FUNCTION public.validate_delivery_integrity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_version public.agreement_versions%ROWTYPE;
  v_agreement public.agreements%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_role text;
BEGIN
  IF NEW.updated_by_admin_id IS NOT NULL THEN
    SELECT p.role INTO v_role FROM public.profiles p WHERE p.id = NEW.updated_by_admin_id;
    IF v_role IS DISTINCT FROM 'admin' THEN RAISE EXCEPTION 'Only admin may update deliveries.' USING ERRCODE = '42501'; END IF;
  END IF;

  SELECT * INTO v_version FROM public.agreement_versions WHERE id = NEW.agreement_version_id;
  IF v_version.id IS NULL OR v_version.customer_decision <> 'confirmed' THEN
    RAISE EXCEPTION 'Deliveries require a confirmed agreement version.' USING ERRCODE = '23514';
  END IF;
  SELECT * INTO v_agreement FROM public.agreements WHERE id = v_version.agreement_id;

  IF NEW.order_id IS NOT NULL THEN
    IF TG_OP = 'UPDATE' AND NEW.status = 'cancelled'
       AND OLD.status IN ('pending', 'preparing', 'ready_for_pickup')
       AND pg_catalog.current_setting('tianah.rpc_context', true) = 'payment_rpc' THEN
      RETURN NEW;
    END IF;
    IF v_agreement.order_id IS DISTINCT FROM NEW.order_id OR v_agreement.status IN ('cancelled', 'superseded', 'expired') THEN
      RAISE EXCEPTION 'agreement_version_id invalid or superseded/cancelled for order.' USING ERRCODE = '23514';
    END IF;
    SELECT * INTO v_order FROM public.orders WHERE id = NEW.order_id;
    IF v_order.id IS NULL OR v_order.status IN ('cancelled', 'expired') THEN
      RAISE EXCEPTION 'Deliveries are blocked on cancelled or expired orders.' USING ERRCODE = 'P0001';
    END IF;
    IF NEW.digital_asset_storage_path IS NOT NULL THEN
      RAISE EXCEPTION 'Orders cannot attach digital pattern deliverables.' USING ERRCODE = '23514';
    END IF;
    IF NEW.status IN ('ready_for_pickup', 'dispatched', 'delivered', 'collected') THEN
      IF NOT EXISTS (
        SELECT 1 FROM public.payments pay
        WHERE pay.order_id = NEW.order_id AND pay.status = 'verified' AND pay.amount_minor >= v_order.agreed_total_minor
      ) THEN
        RAISE EXCEPTION 'Order fulfilment blocked until 100%% of agreed total is verified.' USING ERRCODE = 'P0001';
      END IF;
    END IF;
  ELSE
    IF v_agreement.custom_request_id IS DISTINCT FROM NEW.custom_request_id THEN
      RAISE EXCEPTION 'agreement_version_id mismatch for custom request.' USING ERRCODE = '23514';
    END IF;
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = NEW.custom_request_id;
    IF NEW.digital_asset_storage_path IS NOT NULL
       AND (NEW.digital_asset_storage_path ~ '\.\.'
            OR NEW.digital_asset_storage_path NOT LIKE ('custom-requests/' || v_custom.customer_id::text || '/' || NEW.custom_request_id::text || '/deliverables/%')) THEN
      RAISE EXCEPTION 'Invalid pattern-deliverables storage path.' USING ERRCODE = '22023';
    END IF;
    IF NEW.status IN ('preparing', 'ready_for_pickup', 'dispatched', 'digital_delivered', 'delivered', 'collected') THEN
      IF v_custom.payment_verification_status <> 'fully_verified' OR v_custom.outstanding_balance_minor <> 0 THEN
        RAISE EXCEPTION 'Custom fulfilment blocked until 100%% of agreed total is verified.' USING ERRCODE = 'P0001';
      END IF;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.validate_delivery_integrity() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_deliveries_integrity
  BEFORE INSERT OR UPDATE ON public.deliveries
  FOR EACH ROW EXECUTE FUNCTION public.validate_delivery_integrity();

-- [T13] validate_thrift_return_integrity()
CREATE OR REPLACE FUNCTION public.validate_thrift_return_integrity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_item public.order_items%ROWTYPE;
  v_actual_receipt_at timestamptz;
  v_created timestamptz := COALESCE(NEW.created_at, pg_catalog.now());
  v_max_refundable integer;
BEGIN
  SELECT * INTO v_order FROM public.orders WHERE id = NEW.order_id;
  IF v_order.id IS NULL THEN RAISE EXCEPTION 'Order not found.' USING ERRCODE = '23503'; END IF;

  IF (v_order.customer_id IS NOT NULL AND NEW.customer_id IS DISTINCT FROM v_order.customer_id)
     OR (v_order.customer_id IS NULL AND NEW.customer_id IS NOT NULL) THEN
    RAISE EXCEPTION 'Return customer_id must match order ownership.' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(d.delivered_at, d.collected_at) INTO v_actual_receipt_at
  FROM public.deliveries d
  WHERE d.order_id = NEW.order_id AND d.status IN ('delivered', 'collected')
  ORDER BY COALESCE(d.delivered_at, d.collected_at) DESC
  LIMIT 1;

  IF v_actual_receipt_at IS NULL THEN
    RAISE EXCEPTION 'Return request requires a verified delivered_at or collected_at timestamp on deliveries.' USING ERRCODE = 'P0001';
  END IF;

  IF TG_OP = 'INSERT' THEN
    NEW.delivered_or_collected_at := v_actual_receipt_at;
    NEW.exchange_deadline_at := v_actual_receipt_at + interval '24 hours';
    NEW.submitted_within_24h := (v_created <= NEW.exchange_deadline_at);
    NEW.is_late_submission := NOT NEW.submitted_within_24h;

    IF NEW.claim_category IN ('general_exchange', 'significantly_different_from_description')
       AND NOT NEW.submitted_within_24h THEN
      RAISE EXCEPTION '24-hour post-delivery/collection return window expired at % (submitted at %).',
        NEW.exchange_deadline_at, v_created USING ERRCODE = 'P0001';
    END IF;
  ELSIF NEW.delivered_or_collected_at IS DISTINCT FROM OLD.delivered_or_collected_at
     OR NEW.exchange_deadline_at IS DISTINCT FROM OLD.exchange_deadline_at
     OR NEW.submitted_within_24h IS DISTINCT FROM OLD.submitted_within_24h THEN
    RAISE EXCEPTION 'Return delivery/deadline timestamps are immutable.' USING ERRCODE = '23514';
  END IF;

  IF NEW.order_item_id IS NOT NULL THEN
    SELECT * INTO v_item FROM public.order_items WHERE id = NEW.order_item_id AND order_id = NEW.order_id;
    IF v_item.id IS NULL THEN RAISE EXCEPTION 'order_item_id does not belong to order_id.' USING ERRCODE = '23503'; END IF;
    IF v_item.item_status <> 'active' THEN
      RAISE EXCEPTION 'Cannot submit return/exchange for a reversed order item (%).', v_item.id USING ERRCODE = 'P0001';
    END IF;
    NEW.original_product_id := v_item.product_id;
    IF NEW.original_listing_snapshot = '{}'::jsonb THEN
      NEW.original_listing_snapshot := pg_catalog.jsonb_build_object(
        'product_slug', v_item.product_slug_snapshot,
        'product_title', v_item.product_title_snapshot,
        'description', v_item.description_snapshot,
        'condition_grade', v_item.condition_grade_snapshot,
        'size_label', v_item.size_label_snapshot,
        'garment_measurements_in', v_item.garment_measurements_in_snapshot,
        'primary_image_path', v_item.primary_image_path_snapshot,
        'listed_unit_price_minor', v_item.listed_unit_price_minor_snapshot,
        'quantity', v_item.quantity
      );
    END IF;
  END IF;

  IF NEW.approved_amount_minor IS NOT NULL THEN
    v_max_refundable := COALESCE(v_order.agreed_total_minor, v_order.listed_subtotal_minor);
    IF NEW.approved_amount_minor > v_max_refundable THEN
      RAISE EXCEPTION 'approved_amount_minor (%) exceeds order total (%).',
        NEW.approved_amount_minor, v_max_refundable USING ERRCODE = '23514';
    END IF;
  END IF;

  IF TG_OP = 'UPDATE' AND NEW.status IS DISTINCT FROM OLD.status THEN
    IF OLD.status IN ('declined', 'completed_externally', 'cancelled') THEN
      RAISE EXCEPTION 'Terminal return status (%) cannot transition to %.', OLD.status, NEW.status USING ERRCODE = 'P0001';
    ELSIF OLD.status = 'submitted' AND NEW.status NOT IN ('under_review', 'approved_exchange', 'approved_refund_exception', 'approved_misdescribed_exchange', 'approved_misdescribed_refund', 'declined', 'cancelled') THEN
      RAISE EXCEPTION 'Invalid return transition from submitted to %.', NEW.status USING ERRCODE = 'P0001';
    ELSIF OLD.status = 'under_review' AND NEW.status NOT IN ('approved_exchange', 'approved_refund_exception', 'approved_misdescribed_exchange', 'approved_misdescribed_refund', 'declined', 'cancelled') THEN
      RAISE EXCEPTION 'Invalid return transition from under_review to %.', NEW.status USING ERRCODE = 'P0001';
    ELSIF OLD.status IN ('approved_exchange', 'approved_refund_exception', 'approved_misdescribed_exchange', 'approved_misdescribed_refund')
          AND NEW.status <> 'completed_externally' THEN
      RAISE EXCEPTION 'Approved return (%) may only advance to completed_externally.', OLD.status USING ERRCODE = 'P0001';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.validate_thrift_return_integrity() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_thrift_returns_integrity
  BEFORE INSERT OR UPDATE ON public.thrift_return_requests
  FOR EACH ROW EXECUTE FUNCTION public.validate_thrift_return_integrity();

-- [T14] sync_thrift_return_evidence_count() & [T15] verify_return_evidence_on_commit()
CREATE OR REPLACE FUNCTION public.sync_thrift_return_evidence_count()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_req_id uuid := COALESCE(NEW.return_request_id, OLD.return_request_id);
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.storage_path ~ '\.\.' OR NEW.storage_path NOT LIKE ('orders/' || NEW.order_id::text || '/returns/%') THEN
      RAISE EXCEPTION 'Invalid return-evidence storage path.' USING ERRCODE = '22023';
    END IF;
  END IF;

  UPDATE public.thrift_return_requests r
  SET evidence_count = (
        SELECT pg_catalog.count(*)::integer
        FROM public.thrift_return_evidence e
        WHERE e.return_request_id = v_req_id
      ),
      updated_at = pg_catalog.now()
  WHERE r.id = v_req_id;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.verify_return_evidence_on_commit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_req_id uuid;
  v_live public.thrift_return_requests%ROWTYPE;
  v_actual_count integer;
BEGIN
  v_req_id := CASE
    WHEN TG_TABLE_NAME = 'thrift_return_requests' THEN NEW.id
    ELSE COALESCE(NEW.return_request_id, OLD.return_request_id)
  END;

  SELECT * INTO v_live FROM public.thrift_return_requests WHERE id = v_req_id;
  IF v_live.id IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT pg_catalog.count(*)::integer INTO v_actual_count
  FROM public.thrift_return_evidence e
  WHERE e.return_request_id = v_req_id;

  IF v_live.evidence_count IS DISTINCT FROM v_actual_count THEN
    RAISE EXCEPTION 'Committed return evidence_count (%) mismatches actual rows (%).',
      v_live.evidence_count, v_actual_count USING ERRCODE = '23514';
  END IF;

  IF (v_live.request_type IN ('exchange', 'misdescribed_item')
      OR v_live.claim_category = 'significantly_different_from_description')
     AND v_actual_count < 1 THEN
    RAISE EXCEPTION 'Committed exchange/misdescribed return requires >= 1 evidence row.' USING ERRCODE = '23514';
  END IF;

  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.sync_thrift_return_evidence_count() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.verify_return_evidence_on_commit() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_sync_return_evidence_count
  AFTER INSERT OR DELETE ON public.thrift_return_evidence
  FOR EACH ROW EXECUTE FUNCTION public.sync_thrift_return_evidence_count();

CREATE CONSTRAINT TRIGGER trg_verify_return_evidence_commit_parent
  AFTER INSERT OR UPDATE ON public.thrift_return_requests
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.verify_return_evidence_on_commit();

CREATE CONSTRAINT TRIGGER trg_verify_return_evidence_commit_child
  AFTER INSERT OR DELETE ON public.thrift_return_evidence
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.verify_return_evidence_on_commit();

-- [T16] enforce_admin_audit_immutability()
CREATE OR REPLACE FUNCTION public.enforce_admin_audit_immutability()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
BEGIN
  RAISE EXCEPTION 'admin_audit_logs are append-only and immutable.' USING ERRCODE = '42501';
END;
$$;
REVOKE ALL ON FUNCTION public.enforce_admin_audit_immutability() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_admin_audit_logs_immutable
  BEFORE UPDATE OR DELETE ON public.admin_audit_logs
  FOR EACH ROW EXECUTE FUNCTION public.enforce_admin_audit_immutability();
