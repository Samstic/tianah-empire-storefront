-- =============================================================================
-- TIANAH EMPIRE — Migration 05: Agreements & Payment Schedules
-- Authoritative Spec: PHASE_2_STEP_4A_DATABASE_MIGRATION_REVIEW_V7_1.md
-- Depends On: Migrations 03, 04
-- Status: Authored SQL — NOT EXECUTED
-- =============================================================================

-- [15] public.agreements
CREATE TABLE public.agreements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NULL UNIQUE REFERENCES public.orders(id) ON DELETE CASCADE,
  custom_request_id uuid NULL UNIQUE REFERENCES public.custom_requests(id) ON DELETE CASCADE,
  current_version_id uuid NULL,
  status text NOT NULL DEFAULT 'pending_customer_confirmation'
    CHECK (status IN ('pending_customer_confirmation', 'confirmed', 'declined', 'superseded', 'expired', 'cancelled')),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT chk_agreements_xor_parent CHECK (num_nonnulls(order_id, custom_request_id) = 1)
);

REVOKE ALL ON public.agreements FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.agreements TO service_role;
GRANT SELECT ON public.agreements TO authenticated;
ALTER TABLE public.agreements ENABLE ROW LEVEL SECURITY;

CREATE POLICY agreements_select_owner_or_admin ON public.agreements FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = agreements.order_id AND o.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = agreements.custom_request_id AND cr.customer_id = auth.uid())
  );

CREATE TRIGGER trg_agreements_updated_at
  BEFORE UPDATE ON public.agreements
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- [16] public.agreement_versions
CREATE TABLE public.agreement_versions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  agreement_id uuid NOT NULL REFERENCES public.agreements(id) ON DELETE CASCADE,
  version_number integer NOT NULL CHECK (version_number >= 1),
  quote_kind text NOT NULL CHECK (quote_kind IN ('original', 'revised', 'amendment')),
  base_price_minor integer NOT NULL CHECK (base_price_minor >= 0),
  additional_charges_minor integer NOT NULL DEFAULT 0 CHECK (additional_charges_minor >= 0),
  amendment_fee_minor integer NOT NULL DEFAULT 0 CHECK (amendment_fee_minor >= 0),
  delivery_fee_minor integer NOT NULL DEFAULT 0 CHECK (delivery_fee_minor >= 0),
  total_agreed_minor integer NOT NULL
    CHECK (total_agreed_minor = base_price_minor + additional_charges_minor + amendment_fee_minor + delivery_fee_minor),
  payment_arrangement text NOT NULL DEFAULT 'full_upfront'
    CHECK (payment_arrangement IN ('full_upfront', 'deposit_and_balance', 'instalments')),
  payment_deadline date NULL,
  currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN'),
  fulfilment_method text NOT NULL
    CHECK (fulfilment_method IN ('delivery', 'pickup', 'digital_delivery', 'digital_and_physical')),
  expected_fulfilment_date date NOT NULL,
  agreed_terms_summary text NOT NULL CHECK (pg_catalog.btrim(agreed_terms_summary) <> ''),
  revision_reason text NULL,
  charge_breakdown jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (pg_catalog.jsonb_typeof(charge_breakdown) = 'array'),
  created_by_admin_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  customer_decision text NOT NULL DEFAULT 'pending'
    CHECK (customer_decision IN ('pending', 'confirmed', 'declined', 'superseded')),
  confirmed_by_customer_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  confirmed_via text NULL CHECK (confirmed_via IS NULL OR confirmed_via IN ('authenticated_portal', 'secure_guest_link')),
  confirmed_token_id uuid NULL REFERENCES public.order_access_tokens(id) ON DELETE SET NULL,
  customer_decided_at timestamptz NULL,
  customer_decision_note text NULL,
  CONSTRAINT uq_agreement_versions_num UNIQUE (agreement_id, version_number),
  CONSTRAINT uq_agreement_versions_id_agreement UNIQUE (id, agreement_id),
  CONSTRAINT chk_agreement_versions_revision_reason CHECK (version_number = 1 OR pg_catalog.btrim(COALESCE(revision_reason, '')) <> '')
);

REVOKE ALL ON public.agreement_versions FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.agreement_versions TO service_role;
GRANT SELECT ON public.agreement_versions TO authenticated;
ALTER TABLE public.agreement_versions ENABLE ROW LEVEL SECURITY;

CREATE POLICY agreement_versions_select_owner_or_admin ON public.agreement_versions FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.agreements a
      LEFT JOIN public.orders o ON o.id = a.order_id
      LEFT JOIN public.custom_requests cr ON cr.id = a.custom_request_id
      WHERE a.id = agreement_versions.agreement_id
        AND (o.customer_id = auth.uid() OR cr.customer_id = auth.uid())
    )
  );

-- Deferred same-agreement pointer constraint
ALTER TABLE public.agreements
  ADD CONSTRAINT fk_agreements_current_version_same_agreement
  FOREIGN KEY (current_version_id, id)
  REFERENCES public.agreement_versions (id, agreement_id)
  DEFERRABLE INITIALLY DEFERRED;

-- [17] public.payment_schedule_items
CREATE TABLE public.payment_schedule_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  agreement_version_id uuid NOT NULL REFERENCES public.agreement_versions(id) ON DELETE CASCADE,
  installment_number integer NOT NULL CHECK (installment_number >= 1),
  label text NOT NULL CHECK (pg_catalog.btrim(label) <> ''),
  amount_minor integer NOT NULL CHECK (amount_minor > 0),
  currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN'),
  due_date date NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT uq_schedule_version_installment UNIQUE (agreement_version_id, installment_number),
  CONSTRAINT uq_schedule_id_version UNIQUE (id, agreement_version_id)
);
CREATE INDEX idx_payment_schedule_version ON public.payment_schedule_items (agreement_version_id, due_date);

REVOKE ALL ON public.payment_schedule_items FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.payment_schedule_items TO service_role;
GRANT SELECT ON public.payment_schedule_items TO authenticated;
ALTER TABLE public.payment_schedule_items ENABLE ROW LEVEL SECURITY;

CREATE POLICY schedule_items_select_owner_or_admin ON public.payment_schedule_items FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.agreement_versions av
      JOIN public.agreements a ON a.id = av.agreement_id
      LEFT JOIN public.orders o ON o.id = a.order_id
      LEFT JOIN public.custom_requests cr ON cr.id = a.custom_request_id
      WHERE av.id = payment_schedule_items.agreement_version_id
        AND (o.customer_id = auth.uid() OR cr.customer_id = auth.uid())
    )
  );

-- [T9] enforce_agreement_version_immutability() & [T10] enforce_payment_schedule_immutability()
CREATE OR REPLACE FUNCTION public.enforce_agreement_version_immutability()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'agreement_versions are append-only.' USING ERRCODE = '42501';
  END IF;
  IF OLD.customer_decision <> 'pending' THEN
    RAISE EXCEPTION 'Decided/superseded agreement versions are frozen.' USING ERRCODE = '42501';
  END IF;
  IF NEW.agreement_id IS DISTINCT FROM OLD.agreement_id OR NEW.version_number IS DISTINCT FROM OLD.version_number
     OR NEW.quote_kind IS DISTINCT FROM OLD.quote_kind OR NEW.base_price_minor IS DISTINCT FROM OLD.base_price_minor
     OR NEW.additional_charges_minor IS DISTINCT FROM OLD.additional_charges_minor
     OR NEW.amendment_fee_minor IS DISTINCT FROM OLD.amendment_fee_minor OR NEW.delivery_fee_minor IS DISTINCT FROM OLD.delivery_fee_minor
     OR NEW.total_agreed_minor IS DISTINCT FROM OLD.total_agreed_minor OR NEW.payment_arrangement IS DISTINCT FROM OLD.payment_arrangement
     OR NEW.payment_deadline IS DISTINCT FROM OLD.payment_deadline OR NEW.currency IS DISTINCT FROM OLD.currency
     OR NEW.fulfilment_method IS DISTINCT FROM OLD.fulfilment_method OR NEW.expected_fulfilment_date IS DISTINCT FROM OLD.expected_fulfilment_date
     OR NEW.agreed_terms_summary IS DISTINCT FROM OLD.agreed_terms_summary OR NEW.revision_reason IS DISTINCT FROM OLD.revision_reason
     OR NEW.charge_breakdown IS DISTINCT FROM OLD.charge_breakdown OR NEW.created_by_admin_id IS DISTINCT FROM OLD.created_by_admin_id
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'Agreement terms and pricing are immutable; append a new version.' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.enforce_agreement_version_immutability() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_agreement_versions_immutable
  BEFORE UPDATE OR DELETE ON public.agreement_versions
  FOR EACH ROW EXECUTE FUNCTION public.enforce_agreement_version_immutability();

CREATE OR REPLACE FUNCTION public.enforce_payment_schedule_immutability()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
BEGIN
  RAISE EXCEPTION 'payment_schedule_items are immutable.' USING ERRCODE = '42501';
END;
$$;
REVOKE ALL ON FUNCTION public.enforce_payment_schedule_immutability() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_payment_schedule_immutable
  BEFORE UPDATE OR DELETE ON public.payment_schedule_items
  FOR EACH ROW EXECUTE FUNCTION public.enforce_payment_schedule_immutability();

-- [T17] verify_payment_schedule_on_commit() (DEFERRABLE INITIALLY DEFERRED commit guard for schedule integrity)
CREATE OR REPLACE FUNCTION public.verify_payment_schedule_on_commit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_ver_id uuid;
  v_ver public.agreement_versions%ROWTYPE;
  v_sched_count integer;
  v_sched_sum integer;
BEGIN
  v_ver_id := CASE
    WHEN TG_TABLE_NAME = 'agreement_versions' THEN NEW.id
    ELSE COALESCE(NEW.agreement_version_id, OLD.agreement_version_id)
  END;

  SELECT * INTO v_ver FROM public.agreement_versions WHERE id = v_ver_id;
  IF v_ver.id IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT pg_catalog.count(*)::integer, COALESCE(pg_catalog.sum(psi.amount_minor), 0)::integer
  INTO v_sched_count, v_sched_sum
  FROM public.payment_schedule_items psi
  WHERE psi.agreement_version_id = v_ver_id;

  IF v_ver.payment_arrangement = 'full_upfront' AND v_sched_count <> 0 THEN
    RAISE EXCEPTION 'full_upfront agreement version % must have 0 payment_schedule_items (found %).',
      v_ver.id, v_sched_count USING ERRCODE = '23514';
  END IF;

  IF v_ver.payment_arrangement IN ('deposit_and_balance', 'instalments') THEN
    IF v_sched_count < 1 THEN
      RAISE EXCEPTION '% agreement version % requires at least 1 payment_schedule_items row.',
        v_ver.payment_arrangement, v_ver.id USING ERRCODE = '23514';
    END IF;
    IF v_sched_sum <> v_ver.total_agreed_minor THEN
      RAISE EXCEPTION 'Payment schedule sum (%) mismatches agreement version total_agreed_minor (%).',
        v_sched_sum, v_ver.total_agreed_minor USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.verify_payment_schedule_on_commit() FROM PUBLIC, anon, authenticated;

CREATE CONSTRAINT TRIGGER trg_verify_payment_schedule_commit_parent
  AFTER INSERT ON public.agreement_versions
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.verify_payment_schedule_on_commit();

CREATE CONSTRAINT TRIGGER trg_verify_payment_schedule_commit_child
  AFTER INSERT OR DELETE ON public.payment_schedule_items
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.verify_payment_schedule_on_commit();
