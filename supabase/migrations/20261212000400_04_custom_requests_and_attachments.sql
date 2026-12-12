-- =============================================================================
-- TIANAH EMPIRE — Migration 04: Custom Requests & Attachments
-- Authoritative Spec: PHASE_2_STEP_4A_DATABASE_MIGRATION_REVIEW_V7_1.md
-- Depends On: Migrations 01, 02
-- Status: Authored SQL — NOT EXECUTED
-- =============================================================================

-- [13] public.custom_requests (registration mandatory, inches only, 100% production gate)
CREATE TABLE public.custom_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  request_number text NOT NULL UNIQUE CHECK (request_number ~ '^TE-CUS-[0-9]{8}-[A-Z0-9]{4,8}$'),
  customer_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  saved_measurement_id uuid NULL REFERENCES public.customer_measurements(id) ON DELETE SET NULL,
  notification_preference text NOT NULL CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both')),
  service_type text NOT NULL CHECK (service_type IN ('custom_dressmaking', 'pattern_drafting')),
  deliverable_type text NOT NULL CHECK (deliverable_type IN ('physical_garment', 'digital_pattern', 'physical_pattern', 'digital_and_physical_pattern')),
  garment_type text NOT NULL CHECK (pg_catalog.btrim(garment_type) <> ''),
  style_notes text NOT NULL CHECK (pg_catalog.btrim(style_notes) <> ''),
  fabric_notes text NULL,
  measurement_unit text NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in'),
  measurements_in jsonb NOT NULL CHECK (public.is_valid_measurements_in(measurements_in)),
  desired_date date NULL,
  agreed_total_minor integer NULL CHECK (agreed_total_minor IS NULL OR agreed_total_minor >= 0),
  amount_verified_minor integer NOT NULL DEFAULT 0 CHECK (amount_verified_minor >= 0),
  outstanding_balance_minor integer NOT NULL DEFAULT 0 CHECK (outstanding_balance_minor >= 0),
  payment_verification_status text NOT NULL DEFAULT 'unpaid' CHECK (payment_verification_status IN ('unpaid', 'partially_verified', 'fully_verified')),
  next_payment_deadline date NULL,
  currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN'),
  status text NOT NULL DEFAULT 'submitted' CHECK (status IN (
    'submitted', 'negotiating', 'agreement_pending', 'agreement_confirmed',
    'payment_pending', 'in_production', 'fitting_ready', 'ready_for_delivery',
    'completed', 'declined', 'cancelled'
  )),
  admin_notes text NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT chk_custom_service_deliverable CHECK (
    (service_type = 'custom_dressmaking' AND deliverable_type = 'physical_garment')
    OR (service_type = 'pattern_drafting' AND deliverable_type IN ('digital_pattern', 'physical_pattern', 'digital_and_physical_pattern'))
  ),
  CONSTRAINT chk_custom_100pct_production_gate CHECK (
    status NOT IN ('in_production', 'fitting_ready', 'ready_for_delivery', 'completed')
    OR (
      agreed_total_minor IS NOT NULL
      AND amount_verified_minor >= agreed_total_minor
      AND outstanding_balance_minor = 0
      AND payment_verification_status = 'fully_verified'
    )
  )
);
CREATE INDEX idx_custom_requests_customer ON public.custom_requests (customer_id, created_at DESC);
CREATE INDEX idx_custom_requests_status ON public.custom_requests (status, created_at DESC);

REVOKE ALL ON public.custom_requests FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.custom_requests TO service_role;
GRANT SELECT, INSERT ON public.custom_requests TO authenticated;
GRANT UPDATE (admin_notes, desired_date, fabric_notes) ON public.custom_requests TO authenticated;
ALTER TABLE public.custom_requests ENABLE ROW LEVEL SECURITY;

CREATE POLICY custom_requests_select_owner_or_admin ON public.custom_requests FOR SELECT TO authenticated
  USING (customer_id = auth.uid() OR public.is_admin());
CREATE POLICY custom_requests_insert_owner ON public.custom_requests FOR INSERT TO authenticated
  WITH CHECK (
    customer_id = auth.uid()
    AND agreed_total_minor IS NULL
    AND amount_verified_minor = 0
    AND outstanding_balance_minor = 0
    AND payment_verification_status = 'unpaid'
    AND status = 'submitted'
  );
CREATE POLICY custom_requests_admin_update ON public.custom_requests FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

CREATE TRIGGER trg_custom_requests_updated_at
  BEFORE UPDATE ON public.custom_requests
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- [T4] validate_profile_contact_guard() (defined here after public.custom_requests exists)
CREATE OR REPLACE FUNCTION public.validate_profile_contact_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_needs_wa boolean := (NEW.notification_preference IN ('whatsapp_only', 'both'));
  v_needs_em boolean := (NEW.notification_preference IN ('email_only', 'both'));
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.custom_requests cr
    WHERE cr.customer_id = NEW.id
      AND cr.status NOT IN ('completed', 'declined', 'cancelled')
      AND cr.notification_preference IN ('whatsapp_only', 'both')
  ) THEN v_needs_wa := true; END IF;

  IF EXISTS (
    SELECT 1 FROM public.custom_requests cr
    WHERE cr.customer_id = NEW.id
      AND cr.status NOT IN ('completed', 'declined', 'cancelled')
      AND cr.notification_preference IN ('email_only', 'both')
  ) THEN v_needs_em := true; END IF;

  IF v_needs_wa AND (NEW.whatsapp_number IS NULL OR NEW.whatsapp_number !~ '^\+[1-9][0-9]{7,14}$') THEN
    RAISE EXCEPTION 'Valid E.164 WhatsApp required while profile/active custom requests depend on it.' USING ERRCODE = '23514';
  END IF;
  IF v_needs_em AND (NEW.email IS NULL OR NEW.email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$') THEN
    RAISE EXCEPTION 'Valid email required while profile/active custom requests depend on it.' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.validate_profile_contact_guard() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_profiles_contact_guard
  BEFORE UPDATE OF email, whatsapp_number, notification_preference ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.validate_profile_contact_guard();

-- [T6] validate_custom_request_integrity()
CREATE OR REPLACE FUNCTION public.validate_custom_request_integrity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_meas_owner uuid;
BEGIN
  SELECT * INTO v_profile FROM public.profiles WHERE id = NEW.customer_id FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Customer profile not found.' USING ERRCODE = '23503'; END IF;

  IF NEW.notification_preference IN ('whatsapp_only', 'both')
     AND (v_profile.whatsapp_number IS NULL OR v_profile.whatsapp_number !~ '^\+[1-9][0-9]{7,14}$') THEN
    RAISE EXCEPTION 'Valid E.164 WhatsApp number required on profile.' USING ERRCODE = '23514';
  END IF;
  IF NEW.notification_preference IN ('email_only', 'both')
     AND (v_profile.email IS NULL OR v_profile.email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$') THEN
    RAISE EXCEPTION 'Valid email address required on profile.' USING ERRCODE = '23514';
  END IF;

  IF NEW.saved_measurement_id IS NOT NULL THEN
    SELECT cm.customer_id INTO v_meas_owner FROM public.customer_measurements cm WHERE cm.id = NEW.saved_measurement_id;
    IF v_meas_owner IS DISTINCT FROM NEW.customer_id THEN
      RAISE EXCEPTION 'saved_measurement_id does not belong to customer_id.' USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.validate_custom_request_integrity() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_custom_requests_integrity
  BEFORE INSERT OR UPDATE OF notification_preference, customer_id, saved_measurement_id ON public.custom_requests
  FOR EACH ROW EXECUTE FUNCTION public.validate_custom_request_integrity();

-- [14] public.custom_request_attachments
CREATE TABLE public.custom_request_attachments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  custom_request_id uuid NOT NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE,
  storage_path text NOT NULL UNIQUE CHECK (storage_path !~ '\.\.'),
  file_type text NOT NULL CHECK (file_type IN ('image/jpeg', 'image/png', 'image/webp')),
  file_size_bytes integer NOT NULL CHECK (file_size_bytes > 0 AND file_size_bytes <= 5242880),
  uploaded_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX idx_custom_request_attachments_req ON public.custom_request_attachments (custom_request_id);

REVOKE ALL ON public.custom_request_attachments FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.custom_request_attachments TO service_role;
GRANT SELECT, INSERT, DELETE ON public.custom_request_attachments TO authenticated;
ALTER TABLE public.custom_request_attachments ENABLE ROW LEVEL SECURITY;

CREATE POLICY custom_attachments_select_owner_or_admin ON public.custom_request_attachments FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = custom_request_attachments.custom_request_id AND cr.customer_id = auth.uid()));
CREATE POLICY custom_attachments_insert_owner ON public.custom_request_attachments FOR INSERT TO authenticated
  WITH CHECK (uploaded_by = auth.uid() AND EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = custom_request_attachments.custom_request_id AND cr.customer_id = auth.uid()));
CREATE POLICY custom_attachments_admin_delete ON public.custom_request_attachments FOR DELETE TO authenticated
  USING (public.is_admin());

-- [T7] validate_custom_attachment_ownership()
CREATE OR REPLACE FUNCTION public.validate_custom_attachment_ownership()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_customer_id uuid;
  v_role text;
BEGIN
  SELECT cr.customer_id INTO v_customer_id FROM public.custom_requests cr WHERE cr.id = NEW.custom_request_id;
  IF v_customer_id IS NULL THEN RAISE EXCEPTION 'Custom request not found.' USING ERRCODE = '23503'; END IF;

  IF NEW.storage_path ~ '\.\.' OR NEW.storage_path NOT LIKE ('custom-requests/' || v_customer_id::text || '/' || NEW.custom_request_id::text || '/%') THEN
    RAISE EXCEPTION 'Invalid custom-references path.' USING ERRCODE = '22023';
  END IF;

  IF NEW.uploaded_by IS DISTINCT FROM v_customer_id THEN
    SELECT p.role INTO v_role FROM public.profiles p WHERE p.id = NEW.uploaded_by;
    IF v_role IS DISTINCT FROM 'admin' THEN
      RAISE EXCEPTION 'Attachment uploader must be owner or admin.' USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.validate_custom_attachment_ownership() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_custom_attachments_ownership
  BEFORE INSERT OR UPDATE ON public.custom_request_attachments
  FOR EACH ROW EXECUTE FUNCTION public.validate_custom_attachment_ownership();
