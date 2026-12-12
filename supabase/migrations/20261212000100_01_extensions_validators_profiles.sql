-- =============================================================================
-- TIANAH EMPIRE — Migration 01: Extensions, Validators, Helpers & Profiles
-- Authoritative Spec: PHASE_2_STEP_4A_DATABASE_MIGRATION_REVIEW_V7_1.md
-- Status: Authored SQL — NOT EXECUTED
-- =============================================================================

-- 1. Schema & Default Privilege Hardening
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON SEQUENCES FROM PUBLIC, anon, authenticated;

-- 2. Extensions
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

-- 3. Inch-Only Measurement Validators
-- [R1] Validates anatomical body measurements strictly in inches (whitelisted keys, finite numbers 0 < v <= 150)
CREATE OR REPLACE FUNCTION public.is_valid_measurements_in(p_data jsonb)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_key text;
  v_val jsonb;
  v_num numeric;
  v_allowed_keys constant text[] := ARRAY[
    'bust', 'underbust', 'waist', 'high_hip', 'hip', 'shoulder',
    'across_front', 'across_back', 'armhole', 'bicep', 'elbow', 'wrist',
    'sleeve_length', 'bodice_length', 'back_length', 'front_length',
    'dress_length', 'skirt_length', 'trouser_length', 'inseam', 'outseam',
    'thigh', 'knee', 'ankle', 'neck', 'hollow_to_hem', 'crotch_depth',
    'apex_to_apex', 'shoulder_to_apex'
  ];
BEGIN
  IF p_data IS NULL OR pg_catalog.jsonb_typeof(p_data) <> 'object' OR p_data = '{}'::jsonb THEN
    RETURN false;
  END IF;

  FOR v_key, v_val IN SELECT * FROM pg_catalog.jsonb_each(p_data) LOOP
    IF NOT (v_key = ANY(v_allowed_keys)) THEN RETURN false; END IF;
    IF pg_catalog.jsonb_typeof(v_val) <> 'number' THEN RETURN false; END IF;
    v_num := (v_val::text)::numeric;
    IF v_num <= 0 OR v_num > 150 THEN RETURN false; END IF;
  END LOOP;

  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION public.is_valid_measurements_in(jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_valid_measurements_in(jsonb) TO anon, authenticated, service_role;

-- [R2] Validates flat garment measurements on catalog listings (allows '{}' OR whitelisted keys 0 < v <= 200 in)
CREATE OR REPLACE FUNCTION public.is_valid_garment_measurements_in(p_data jsonb)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_key text;
  v_val jsonb;
  v_num numeric;
  v_allowed_keys constant text[] := ARRAY[
    'bust', 'waist', 'hip', 'shoulder', 'sleeve_length', 'length',
    'inseam', 'thigh', 'pit_to_pit', 'armhole', 'hem_width', 'neck'
  ];
BEGIN
  IF p_data IS NULL OR pg_catalog.jsonb_typeof(p_data) <> 'object' THEN RETURN false; END IF;
  IF p_data = '{}'::jsonb THEN RETURN true; END IF;

  FOR v_key, v_val IN SELECT * FROM pg_catalog.jsonb_each(p_data) LOOP
    IF NOT (v_key = ANY(v_allowed_keys)) THEN RETURN false; END IF;
    IF pg_catalog.jsonb_typeof(v_val) <> 'number' THEN RETURN false; END IF;
    v_num := (v_val::text)::numeric;
    IF v_num <= 0 OR v_num > 200 THEN RETURN false; END IF;
  END LOOP;

  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION public.is_valid_garment_measurements_in(jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_valid_garment_measurements_in(jsonb) TO anon, authenticated, service_role;

-- 4. Shared Timestamp Trigger Helper
-- [T1] set_updated_at()
CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
BEGIN
  NEW.updated_at := pg_catalog.now();
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.set_updated_at() FROM PUBLIC, anon, authenticated;

-- 5. Table [1] public.profiles
CREATE TABLE public.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name text NOT NULL CHECK (pg_catalog.btrim(full_name) <> ''),
  email text NULL CHECK (email IS NULL OR email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  phone text NULL,
  whatsapp_number text NULL CHECK (whatsapp_number IS NULL OR whatsapp_number ~ '^\+[1-9][0-9]{7,14}$'),
  notification_preference text NULL CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both')),
  role text NOT NULL DEFAULT 'customer' CHECK (role IN ('customer', 'admin')),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX idx_profiles_role ON public.profiles (role);

REVOKE ALL ON public.profiles FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.profiles TO service_role;
GRANT SELECT, INSERT ON public.profiles TO authenticated;
GRANT UPDATE (full_name, email, phone, whatsapp_number, notification_preference) ON public.profiles TO authenticated;

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

-- 6. Non-Recursive Role Helpers (must precede policies)
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RETURN false;
  END IF;
  RETURN EXISTS (
    SELECT 1 FROM public.profiles p WHERE p.id = v_uid AND p.role = 'admin'
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.get_my_profile_role()
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_role text;
BEGIN
  IF v_uid IS NULL THEN
    RETURN NULL;
  END IF;
  SELECT p.role INTO v_role FROM public.profiles p WHERE p.id = v_uid;
  RETURN v_role;
END;
$$;

REVOKE ALL ON FUNCTION public.is_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_admin() TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_my_profile_role() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_profile_role() TO authenticated, service_role;

-- 7. RLS Policies for public.profiles
CREATE POLICY profiles_select_self_or_admin ON public.profiles FOR SELECT TO authenticated
  USING (id = auth.uid() OR public.is_admin());
CREATE POLICY profiles_insert_self_customer ON public.profiles FOR INSERT TO authenticated
  WITH CHECK (id = auth.uid() AND role = 'customer');
CREATE POLICY profiles_update_self_role_locked ON public.profiles FOR UPDATE TO authenticated
  USING (id = auth.uid() OR public.is_admin())
  WITH CHECK (public.is_admin() OR (id = auth.uid() AND role = public.get_my_profile_role()));

-- 8. Triggers for profiles & auth.users
CREATE TRIGGER trg_profiles_updated_at
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- [T2] handle_new_user()
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_full_name text;
BEGIN
  v_full_name := COALESCE(
    NULLIF(pg_catalog.btrim(NEW.raw_user_meta_data ->> 'full_name'), ''),
    NULLIF(pg_catalog.split_part(COALESCE(NEW.email, ''), '@', 1), ''),
    'Customer'
  );
  INSERT INTO public.profiles (id, full_name, email, role)
  VALUES (NEW.id, v_full_name, NEW.email, 'customer')
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_auth_users_handle_new_user
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

-- [T3] prevent_role_escalation() (SECURITY INVOKER so current_user reflects actual invoking role)
CREATE OR REPLACE FUNCTION public.prevent_role_escalation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NEW.role IS DISTINCT FROM OLD.role THEN
    IF current_user NOT IN ('postgres', 'supabase_admin', 'service_role')
       AND NOT public.is_admin() THEN
      RAISE EXCEPTION 'Unauthorized modification of profiles.role.' USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.prevent_role_escalation() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_profiles_prevent_role_escalation
  BEFORE UPDATE OF role ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.prevent_role_escalation();

-- Note: [T4] validate_profile_contact_guard() queries public.custom_requests and is
-- created and attached in Migration 04 immediately after public.custom_requests exists.
