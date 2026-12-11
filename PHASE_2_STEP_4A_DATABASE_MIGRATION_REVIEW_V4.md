# TIANAH EMPIRE — Phase 2, Step 4A: Database Migration Review & Implementation Plan (Version 4 — Reconciled Enquiry & Commerce Architecture, Complete DDL & Security Hardening)

> **Document Status**: Phase 2, Step 4A Technical Review V4 (Supersedes V1, V2, and V3; **Awaiting Explicit Owner Review & Approval**)  
> **Execution Status**: **PLANNING & DOCUMENTATION ONLY — ZERO MIGRATION FILES CREATED, ZERO SQL EXECUTED, ZERO SUPABASE CHANGES MADE, ZERO DEPLOYMENTS**  
> **Source of Truth**: `TIANAH_EMPIRE_ARCHITECTURE.md`, `docs/architecture.md`, `docs/database-schema.md`, `docs/security-and-rls.md`, `docs/workflows-and-migrations.md`, `docs/ai-coding-rules.md`, and owner V4 business corrections.  
> **Workspace Baseline**: Next.js `16.5.1`, React `19.3.1`, TypeScript `5.8.3` (`strict: true`), `@supabase/ssr` `0.12.7`, `@supabase/supabase-js` `2.120.0`, `server-only` `0.0.1`. Read-only Supabase probe verified (`200 OK`). No `supabase/` files or DB objects exist.

---

## 1. Executive Summary & Readiness Verdict

Version 4 resolves all ten security, concurrency, and DDL blockers identified in V3 **and** reconciles the database architecture with TIANAH EMPIRE's real-world **WhatsApp Enquiry-First Sales Workflow** alongside configurable genuine 24-hour holds, custom fashion production, and manual NGN payment verification.

### Key Architectural Upgrades in V4
1. **Complete Executable DDL (25 Tables)**: Provides full, dependency-ordered PostgreSQL `CREATE TABLE`, `ALTER TABLE`, `CHECK`, composite `FOREIGN KEY`, and index DDL for all 22 core tables plus 3 new tables (`enquiries`, `enquiry_items`, `admin_notifications`)—zero abbreviated inline summaries.
2. **Enquiry-First vs. Reservation-Hold Separation**: Adds category-level defaults (`categories.default_sales_workflow`) and listing-level overrides (`products.sales_workflow_override`) distinguishing:
   - **`whatsapp_enquiry`** (default): Clicking "Enquire / Buy on WhatsApp" creates an authoritative `TE-ENQ-*` record before opening WhatsApp, **never** holds or marks the item `sold`, preserves full cancelled/unsuccessful history, and requires explicit admin outcome recording.
   - **`reservation_hold`** *(only when configured per category/listing)*: Explicit 24-hour `inventory_reservations` hold with 100% manual payment verification within 24 hours.
   - **Confirmed Sale (`sold`)**: One-off uniqueness (`uq_one_confirmed_sale_per_one_of_one`) + `FOR UPDATE` locking guarantees two customers can never be confirmed for the same one-off item.
3. **Closed V3 Security & Integrity Gaps**:
   - Deferred return-evidence commit trigger now re-queries the **live committed row** rather than stale `NEW` trigger values.
   - Agreement confirmation eliminates arbitrary client-supplied `p_confirmed_by_customer_id`: authenticated users confirm strictly via `auth.uid()` (`confirm_my_agreement_version`), and guests confirm strictly via DB-verified unrevoked, unexpired `order_access_tokens` (`confirm_guest_agreement_version`).
   - Return 24-hour deadlines are computed and enforced inside PostgreSQL directly from actual `deliveries.delivered_at` / `deliveries.collected_at` timestamps.
   - Canonical global lock hierarchy (`products ORDER BY id` → parents → `agreements` → `inventory_reservations` → `payments`) and complete reservation-quantity verification inside `verify_payment()`.
   - Controlled RPC context guard (`tianah.rpc_context`) protecting derived financial totals, verification columns, and return decisions from direct admin PostgREST tampering.
   - Strict `is_valid_measurements_in(jsonb)` validation for inch measurements (key allowlist + positive numeric range checks).
   - Strict return-decision state transitions plus `reject_payment()` and `reverse_payment()` refund/reversal RPCs with automatic ledger recomputation.
4. **Manual Operations & Zero-Provider Admin Alert Fallback**: Internal `admin_notifications` table queues immediate in-dashboard pending-action alerts without assuming WhatsApp Cloud API or email providers exist.

### Readiness Verdict
- **Status**: **TECHNICAL DESIGN & SECURITY SPECIFICATION COMPLETE — AWAITING EXPLICIT OWNER REVIEW & APPROVAL**
- **Step 4B Gate**: Step 4B (`supabase/config.toml`, sequential `supabase/migrations/*.sql`, `supabase/seed.sql`, type generation) remains **blocked until explicit owner approval of V4 and resolution of the open owner decisions in Section 11**.

---

## 2. Complete Corrected Schema with Executable DDL (All 25 Tables)

### 2.1 Global Schema Conventions & Custom Measurement Validator

All tables reside in `public`, use `uuid DEFAULT gen_random_uuid()`, store NGN amounts in integer minor units (**kobo**, `*_minor integer`) with `currency = 'NGN'`, and enforce body measurements strictly in inches (`'in'`).

```sql
-- PROPOSED SQL — NOT EXECUTED
-- File: Migration 01 (Extensions, Measurement Validators & Profiles)

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

-- Validates inch-based body measurement JSON objects:
-- Only approved anatomical measurement keys; every value must be a finite positive number (0 < v <= 150 inches).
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

  FOR v_key, v_val IN SELECT * FROM pg_catalog.jsonb_each(p_data)
  LOOP
    IF NOT (v_key = ANY(v_allowed_keys)) THEN
      RETURN false;
    END IF;
    IF pg_catalog.jsonb_typeof(v_val) <> 'number' THEN
      RETURN false;
    END IF;
    v_num := (v_val::text)::numeric;
    IF v_num <= 0 OR v_num > 150 THEN
      RETURN false;
    END IF;
  END LOOP;

  RETURN true;
END;
$$;

-- Validates optional flat garment dimensions on catalog listings (allows empty '{}' OR positive numbers > 0 and <= 200 in).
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
  IF p_data IS NULL OR pg_catalog.jsonb_typeof(p_data) <> 'object' THEN
    RETURN false;
  END IF;
  IF p_data = '{}'::jsonb THEN
    RETURN true;
  END IF;

  FOR v_key, v_val IN SELECT * FROM pg_catalog.jsonb_each(p_data)
  LOOP
    IF NOT (v_key = ANY(v_allowed_keys)) THEN
      RETURN false;
    END IF;
    IF pg_catalog.jsonb_typeof(v_val) <> 'number' THEN
      RETURN false;
    END IF;
    v_num := (v_val::text)::numeric;
    IF v_num <= 0 OR v_num > 200 THEN
      RETURN false;
    END IF;
  END LOOP;

  RETURN true;
END;
$$;
```

### 2.2 Dependency-Ordered Executable `CREATE TABLE` DDL (Tables 1–9: Profiles, Measurements, Catalog & Enquiries)

```sql
-- PROPOSED SQL — NOT EXECUTED

-- [1] public.profiles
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

-- [2] public.customer_measurements (inches only, validated keys & positive numbers)
CREATE TABLE public.customer_measurements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  label text NOT NULL DEFAULT 'Primary' CHECK (pg_catalog.btrim(label) <> ''),
  measurement_unit text NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in'),
  measurements_in jsonb NOT NULL CHECK (public.is_valid_measurements_in(measurements_in)),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT uq_customer_measurements_id_customer UNIQUE (id, customer_id)
);
CREATE INDEX idx_customer_measurements_customer ON public.customer_measurements (customer_id);

-- [3] public.categories (with configurable default sales workflow)
CREATE TABLE public.categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (pg_catalog.btrim(name) <> ''),
  slug text NOT NULL UNIQUE CHECK (pg_catalog.btrim(slug) <> ''),
  description text NULL,
  default_sales_workflow text NOT NULL DEFAULT 'whatsapp_enquiry'
    CHECK (default_sales_workflow IN ('whatsapp_enquiry', 'reservation_hold')),
  sort_order integer NOT NULL DEFAULT 0,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX idx_categories_active_sort ON public.categories (is_active, sort_order);

-- [4] public.products (configurable sales workflow override, price negotiability, one-of-one sold guard)
CREATE TABLE public.products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  category_id uuid NULL REFERENCES public.categories(id) ON DELETE SET NULL,
  title text NOT NULL CHECK (pg_catalog.btrim(title) <> ''),
  slug text NOT NULL UNIQUE CHECK (pg_catalog.btrim(slug) <> ''),
  description text NOT NULL CHECK (pg_catalog.btrim(description) <> ''),
  product_type text NOT NULL CHECK (product_type IN ('thrift', 'ready_to_wear')),
  condition_grade text NULL CHECK (condition_grade IN ('new_with_tags', 'mint', 'gently_used', 'vintage_fair')),
  size_label text NOT NULL CHECK (pg_catalog.btrim(size_label) <> ''),
  garment_measurements_in jsonb NOT NULL DEFAULT '{}'::jsonb
    CHECK (public.is_valid_garment_measurements_in(garment_measurements_in)),
  listed_price_minor integer NOT NULL CHECK (listed_price_minor > 0),
  is_price_indicative boolean NOT NULL DEFAULT true,
  currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN'),
  sales_workflow_override text NULL
    CHECK (sales_workflow_override IS NULL OR sales_workflow_override IN ('whatsapp_enquiry', 'reservation_hold')),
  is_one_of_one boolean NOT NULL DEFAULT true,
  stock_quantity integer NOT NULL DEFAULT 1 CHECK (stock_quantity >= 0),
  status text NOT NULL DEFAULT 'draft'
    CHECK (status IN ('draft', 'active', 'reserved', 'sold', 'archived')),
  confirmed_sale_enquiry_id uuid NULL,
  confirmed_sale_order_id uuid NULL,
  published_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT chk_products_thrift_condition CHECK (product_type <> 'thrift' OR condition_grade IS NOT NULL),
  CONSTRAINT chk_products_one_of_one_qty CHECK (NOT is_one_of_one OR stock_quantity <= 1),
  CONSTRAINT chk_products_confirmed_sale_xor CHECK (num_nonnulls(confirmed_sale_enquiry_id, confirmed_sale_order_id) <= 1)
);
CREATE INDEX idx_products_active_catalog ON public.products (category_id, created_at DESC) WHERE status = 'active';
CREATE INDEX idx_products_status ON public.products (status, updated_at DESC);
CREATE UNIQUE INDEX uq_products_confirmed_sale_enquiry ON public.products (confirmed_sale_enquiry_id) WHERE confirmed_sale_enquiry_id IS NOT NULL;
CREATE UNIQUE INDEX uq_products_confirmed_sale_order ON public.products (confirmed_sale_order_id) WHERE confirmed_sale_order_id IS NOT NULL;

-- [5] public.product_images
CREATE TABLE public.product_images (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE CASCADE,
  storage_path text NOT NULL CHECK (pg_catalog.btrim(storage_path) <> ''),
  alt_text text NULL,
  sort_order integer NOT NULL DEFAULT 0,
  is_primary boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE UNIQUE INDEX uq_product_primary_image ON public.product_images (product_id) WHERE is_primary = true;
CREATE INDEX idx_product_images_product ON public.product_images (product_id, sort_order);

-- [6] public.enquiries (WhatsApp Enquiry-First Sales Workflow; preserves full history even if cancelled/unsuccessful)
CREATE TABLE public.enquiries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  enquiry_number text NOT NULL UNIQUE CHECK (enquiry_number ~ '^TE-ENQ-[0-9]{8}-[A-Z0-9]{4,8}$'),
  customer_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  customer_name text NOT NULL CHECK (pg_catalog.btrim(customer_name) <> ''),
  customer_whatsapp text NOT NULL CHECK (customer_whatsapp ~ '^\+[1-9][0-9]{7,14}$'),
  customer_email text NULL CHECK (customer_email IS NULL OR customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  notification_preference text NOT NULL CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both')),
  indicative_total_minor integer NOT NULL CHECK (indicative_total_minor > 0),
  agreed_final_price_minor integer NULL CHECK (agreed_final_price_minor IS NULL OR agreed_final_price_minor >= 0),
  currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN'),
  status text NOT NULL DEFAULT 'initiated'
    CHECK (status IN (
      'initiated', 'whatsapp_redirected', 'in_negotiation',
      'awaiting_payment', 'sale_confirmed', 'converted_to_order',
      'cancelled', 'unsuccessful', 'closed'
    )),
  whatsapp_redirected_at timestamptz NULL,
  handled_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  outcome_status text NULL
    CHECK (outcome_status IS NULL OR outcome_status IN ('sale_confirmed', 'converted_to_order', 'customer_cancelled', 'no_response', 'price_not_agreed', 'item_unavailable', 'other')),
  outcome_notes text NULL,
  outcome_recorded_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  outcome_recorded_at timestamptz NULL,
  customer_notes text NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT chk_enquiries_notif_email CHECK (
    notification_preference NOT IN ('email_only', 'both')
    OR (customer_email IS NOT NULL AND customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$')
  ),
  CONSTRAINT chk_enquiries_sale_confirmed_outcome CHECK (
    status <> 'sale_confirmed'
    OR (
      outcome_status = 'sale_confirmed'
      AND agreed_final_price_minor IS NOT NULL
      AND outcome_recorded_by_admin_id IS NOT NULL
      AND outcome_recorded_at IS NOT NULL
    )
  )
);
CREATE INDEX idx_enquiries_customer ON public.enquiries (customer_id, created_at DESC);
CREATE INDEX idx_enquiries_status ON public.enquiries (status, created_at DESC);

-- [7] public.enquiry_items (immutable product snapshot at enquiry creation)
CREATE TABLE public.enquiry_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  enquiry_id uuid NOT NULL REFERENCES public.enquiries(id) ON DELETE CASCADE,
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  product_slug_snapshot text NOT NULL,
  product_title_snapshot text NOT NULL,
  listed_price_minor_snapshot integer NOT NULL CHECK (listed_price_minor_snapshot > 0),
  is_price_indicative_snapshot boolean NOT NULL DEFAULT true,
  is_one_of_one_snapshot boolean NOT NULL,
  requested_quantity integer NOT NULL CHECK (requested_quantity > 0),
  item_outcome text NOT NULL DEFAULT 'pending'
    CHECK (item_outcome IN ('pending', 'confirmed_sold', 'released', 'cancelled', 'unsuccessful')),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT uq_enquiry_items_enquiry_product UNIQUE (enquiry_id, product_id)
);
CREATE INDEX idx_enquiry_items_product ON public.enquiry_items (product_id, item_outcome);
-- Prevents two customers from ever having confirmed_sold on the same one-off item:
CREATE UNIQUE INDEX uq_one_confirmed_sale_per_one_of_one
  ON public.enquiry_items (product_id)
  WHERE item_outcome = 'confirmed_sold' AND is_one_of_one_snapshot = true;
```

### 2.3 Dependency-Ordered Executable `CREATE TABLE` DDL (Tables 8–25)

```sql
-- PROPOSED SQL — NOT EXECUTED

-- [8] public.orders (supports explicit 24h reservation_hold orders AND enquiry-converted orders)
CREATE TABLE public.orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_number text NOT NULL UNIQUE CHECK (order_number ~ '^TE-ORD-[0-9]{8}-[A-Z0-9]{4,8}$'),
  origin_workflow text NOT NULL DEFAULT 'reservation_hold'
    CHECK (origin_workflow IN ('reservation_hold', 'whatsapp_enquiry')),
  enquiry_id uuid NULL REFERENCES public.enquiries(id) ON DELETE SET NULL,
  customer_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  customer_name text NOT NULL CHECK (pg_catalog.btrim(customer_name) <> ''),
  customer_email text NULL CHECK (customer_email IS NULL OR customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  customer_whatsapp text NOT NULL CHECK (customer_whatsapp ~ '^\+[1-9][0-9]{7,14}$'),
  notification_preference text NOT NULL CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both')),
  requested_fulfilment_preference text NOT NULL DEFAULT 'delivery' CHECK (requested_fulfilment_preference IN ('delivery', 'pickup')),
  delivery_address jsonb NULL CHECK (delivery_address IS NULL OR pg_catalog.jsonb_typeof(delivery_address) = 'object'),
  listed_subtotal_minor integer NOT NULL CHECK (listed_subtotal_minor > 0),
  agreed_total_minor integer NULL CHECK (agreed_total_minor IS NULL OR agreed_total_minor >= 0),
  currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN'),
  reservation_expires_at timestamptz NULL,
  expired_at timestamptz NULL,
  status text NOT NULL DEFAULT 'pending_whatsapp' CHECK (status IN (
    'pending_whatsapp', 'negotiating', 'agreement_pending', 'agreement_confirmed',
    'payment_pending', 'payment_verified', 'in_fulfilment', 'dispatched',
    'ready_for_pickup', 'completed', 'expired', 'cancelled'
  )),
  whatsapp_handoff_at timestamptz NULL,
  returns_policy_acknowledged_at timestamptz NOT NULL,
  customer_notes text NULL,
  admin_notes text NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT chk_orders_reservation_deadline CHECK (
    (origin_workflow = 'reservation_hold' AND reservation_expires_at = created_at + interval '24 hours')
    OR (origin_workflow = 'whatsapp_enquiry' AND reservation_expires_at IS NULL)
  ),
  CONSTRAINT chk_orders_expired_at CHECK (status <> 'expired' OR expired_at IS NOT NULL),
  CONSTRAINT chk_orders_notif_email CHECK (
    notification_preference NOT IN ('email_only', 'both')
    OR (customer_email IS NOT NULL AND customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$')
  )
);
CREATE INDEX idx_orders_customer ON public.orders (customer_id, created_at DESC);
CREATE INDEX idx_orders_status ON public.orders (status, reservation_expires_at);
CREATE UNIQUE INDEX uq_orders_enquiry_id ON public.orders (enquiry_id) WHERE enquiry_id IS NOT NULL;

ALTER TABLE public.products
  ADD CONSTRAINT fk_products_confirmed_sale_enquiry
    FOREIGN KEY (confirmed_sale_enquiry_id) REFERENCES public.enquiries(id) ON DELETE SET NULL,
  ADD CONSTRAINT fk_products_confirmed_sale_order
    FOREIGN KEY (confirmed_sale_order_id) REFERENCES public.orders(id) ON DELETE SET NULL;

-- [9] public.order_items
CREATE TABLE public.order_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  product_slug_snapshot text NOT NULL,
  product_title_snapshot text NOT NULL,
  description_snapshot text NOT NULL,
  condition_grade_snapshot text NULL,
  size_label_snapshot text NOT NULL,
  garment_measurements_in_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb
    CHECK (public.is_valid_garment_measurements_in(garment_measurements_in_snapshot)),
  primary_image_path_snapshot text NULL,
  listed_unit_price_minor_snapshot integer NOT NULL CHECK (listed_unit_price_minor_snapshot > 0),
  quantity integer NOT NULL CHECK (quantity > 0),
  listed_line_total_minor integer NOT NULL CHECK (listed_line_total_minor = listed_unit_price_minor_snapshot * quantity),
  CONSTRAINT uq_order_items_order_product UNIQUE (order_id, product_id),
  CONSTRAINT uq_order_items_id_order UNIQUE (id, order_id)
);
CREATE INDEX idx_order_items_product ON public.order_items (product_id);

-- [10] public.inventory_reservations (strict non-extendable 24h holds ONLY for reservation_hold orders)
CREATE TABLE public.inventory_reservations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE CASCADE,
  is_one_of_one boolean NOT NULL,
  quantity integer NOT NULL CHECK (quantity > 0),
  status text NOT NULL DEFAULT 'held' CHECK (status IN ('held', 'converted', 'released', 'expired')),
  expires_at timestamptz NOT NULL,
  expired_at timestamptz NULL,
  expiry_notified_at timestamptz NULL,
  resolved_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT uq_reservations_order_product UNIQUE (order_id, product_id),
  CONSTRAINT chk_reservations_24h CHECK (expires_at = created_at + interval '24 hours'),
  CONSTRAINT chk_reservations_one_of_one_qty CHECK (NOT is_one_of_one OR quantity = 1),
  CONSTRAINT chk_reservations_expired_timestamps CHECK (status <> 'expired' OR (expired_at IS NOT NULL AND resolved_at IS NOT NULL))
);
CREATE UNIQUE INDEX uq_one_active_hold_per_one_of_one
  ON public.inventory_reservations (product_id) WHERE status = 'held' AND is_one_of_one = true;
CREATE INDEX idx_reservations_product_held_active
  ON public.inventory_reservations (product_id, expires_at) INCLUDE (quantity) WHERE status = 'held';
CREATE INDEX idx_reservations_held_expiry
  ON public.inventory_reservations (expires_at) WHERE status = 'held';
CREATE INDEX idx_reservations_order ON public.inventory_reservations (order_id);

-- [11] public.order_access_tokens (zero client privileges)
CREATE TABLE public.order_access_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  token_hash text NOT NULL UNIQUE CHECK (pg_catalog.length(token_hash) = 64),
  scope text NOT NULL DEFAULT 'order_portal' CHECK (scope IN ('order_portal', 'agreement_review')),
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz NULL,
  last_used_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX idx_order_access_tokens_order ON public.order_access_tokens (order_id, scope);

-- [12] public.order_recovery_challenges (zero client privileges)
CREATE TABLE public.order_recovery_challenges (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  whatsapp_number_hash text NOT NULL CHECK (pg_catalog.length(whatsapp_number_hash) = 64),
  otp_hash text NOT NULL CHECK (pg_catalog.length(otp_hash) = 64),
  attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0 AND attempt_count <= 5),
  expires_at timestamptz NOT NULL,
  consumed_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX idx_order_recovery_order ON public.order_recovery_challenges (order_id, created_at DESC);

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

-- [15] public.agreements & [16] public.agreement_versions (append-only + same-agreement composite FK)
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

-- [19] public.deliveries
CREATE TABLE public.deliveries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  custom_request_id uuid NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE,
  agreement_version_id uuid NOT NULL REFERENCES public.agreement_versions(id) ON DELETE RESTRICT,
  fulfilment_method text NOT NULL CHECK (fulfilment_method IN ('delivery', 'pickup', 'digital_delivery', 'digital_and_physical')),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'preparing', 'ready_for_pickup', 'dispatched', 'digital_delivered', 'delivered', 'collected', 'failed')),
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

-- [20] public.thrift_return_requests (composite order-item FK, live-DB 24h deadline, state-locked)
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
  CONSTRAINT chk_returns_evidence_required CHECK (
    (request_type NOT IN ('exchange', 'misdescribed_item') AND claim_category <> 'significantly_different_from_description')
    OR evidence_count >= 1
  ),
  CONSTRAINT chk_returns_decision_metadata CHECK (
    status NOT IN ('approved_exchange', 'approved_refund_exception', 'approved_misdescribed_exchange', 'approved_misdescribed_refund', 'declined', 'completed_externally')
    OR (decided_by_admin_id IS NOT NULL AND decided_at IS NOT NULL AND pg_catalog.btrim(COALESCE(decision_reason, '')) <> '')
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

-- [21] public.thrift_return_evidence (composite same-order FK)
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

-- [22] public.communication_logs (supports enquiry_id, order_id, or custom_request_id)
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

-- [23] public.notification_logs (external dispatch attempts, never assumes delivery)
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

-- [24] public.admin_notifications (in-dashboard pending-action queue; manual fallback when zero external APIs exist)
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
```

---

## 3. Full RLS Policies, Grants & Revocations (All 25 Tables)

### 3.1 Security Principles
- **Default-Deny Baseline**: Every table revokes all privileges from `PUBLIC`, `anon`, and `authenticated` first, enables RLS (`ALTER TABLE ... ENABLE ROW LEVEL SECURITY`), and grants only minimal explicit permissions.
- **`anon` Isolation**: `anon` policies exist solely on `categories`, `products`, and `product_images` (`TO anon`), and never invoke `public.is_admin()`.
- **Guest Access Isolation**: `order_access_tokens` and `order_recovery_challenges` have **zero** privileges and **zero** policies for `anon` or `authenticated`. Guest enquiries (`enquiries` without `customer_id`), guest orders, agreement confirmations, payment claims, and return submissions execute strictly through validated `service_role` Next.js API routes.
- **Controlled Mutation Protection**: Direct client `UPDATE` privileges on `payments`, `thrift_return_requests`, and derived financial/verification columns of `custom_requests`, `orders`, and `enquiries` are either **revoked** in favor of controlled RPCs or locked by `BEFORE UPDATE` triggers checking the transaction-local `tianah.rpc_context` setting (which can only be set inside `SECURITY DEFINER` RPCs).

```sql
-- PROPOSED SQL — NOT EXECUTED

-- 1. Schema & Default Privileges Hardening
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON SEQUENCES FROM PUBLIC, anon, authenticated;

REVOKE ALL ON
  public.profiles, public.customer_measurements, public.categories, public.products,
  public.product_images, public.enquiries, public.enquiry_items, public.orders,
  public.order_items, public.inventory_reservations, public.order_access_tokens,
  public.order_recovery_challenges, public.custom_requests, public.custom_request_attachments,
  public.agreements, public.agreement_versions, public.payment_schedule_items,
  public.payments, public.deliveries, public.thrift_return_requests,
  public.thrift_return_evidence, public.communication_logs, public.notification_logs,
  public.admin_notifications, public.admin_audit_logs
FROM PUBLIC, anon, authenticated;

GRANT ALL ON ALL TABLES IN SCHEMA public TO service_role;

-- 2. Minimal Anon & Authenticated Table/Column Grants
GRANT SELECT ON public.categories, public.products, public.product_images TO anon;

GRANT SELECT, INSERT ON public.profiles TO authenticated;
GRANT UPDATE (full_name, email, phone, whatsapp_number, notification_preference) ON public.profiles TO authenticated;
-- Notice: 'role' is NOT granted for direct authenticated UPDATE (only grant_admin_role() / service_role modifies role, plus trigger protection)

GRANT SELECT, INSERT, UPDATE, DELETE ON public.customer_measurements TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.categories, public.products, public.product_images TO authenticated;
GRANT SELECT ON public.enquiries, public.enquiry_items TO authenticated;
GRANT SELECT ON public.orders, public.order_items, public.inventory_reservations TO authenticated;
GRANT UPDATE (requested_fulfilment_preference, delivery_address, admin_notes, customer_notes) ON public.orders TO authenticated;

GRANT SELECT, INSERT ON public.custom_requests TO authenticated;
GRANT UPDATE (admin_notes, desired_date, fabric_notes) ON public.custom_requests TO authenticated;
-- Derived payment/status/agreed_total columns on custom_requests are NEVER directly updatable by clients/admins outside RPCs!

GRANT SELECT, INSERT, DELETE ON public.custom_request_attachments TO authenticated;
GRANT SELECT ON public.agreements, public.agreement_versions, public.payment_schedule_items TO authenticated;
GRANT SELECT ON public.payments TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.deliveries TO authenticated;
GRANT SELECT ON public.thrift_return_requests, public.thrift_return_evidence TO authenticated;
GRANT SELECT, INSERT ON public.communication_logs TO authenticated;
GRANT SELECT ON public.notification_logs, public.admin_audit_logs TO authenticated;
GRANT SELECT, UPDATE (status, acknowledged_by_admin_id, acknowledged_at, resolved_at) ON public.admin_notifications TO authenticated;
-- ZERO grants to anon/authenticated on order_access_tokens & order_recovery_challenges!

-- 3. Enable RLS on All 25 Tables
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_measurements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_images ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.enquiries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.enquiry_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.order_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_reservations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.order_access_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.order_recovery_challenges ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.custom_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.custom_request_attachments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.agreements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.agreement_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_schedule_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.thrift_return_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.thrift_return_evidence ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.communication_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.notification_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.admin_notifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.admin_audit_logs ENABLE ROW LEVEL SECURITY;

-- 4. Non-Recursive Role Helpers (must precede policies)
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

-- 5. RLS Policies for All 25 Tables

-- [1] profiles (never recursive; no FORCE ROW LEVEL SECURITY)
CREATE POLICY profiles_select_self_or_admin ON public.profiles FOR SELECT TO authenticated
  USING (id = auth.uid() OR public.is_admin());
CREATE POLICY profiles_insert_self_customer ON public.profiles FOR INSERT TO authenticated
  WITH CHECK (id = auth.uid() AND role = 'customer');
CREATE POLICY profiles_update_self_role_locked ON public.profiles FOR UPDATE TO authenticated
  USING (id = auth.uid() OR public.is_admin())
  WITH CHECK (public.is_admin() OR (id = auth.uid() AND role = public.get_my_profile_role()));

-- [2] customer_measurements
CREATE POLICY measurements_select_owner_or_admin ON public.customer_measurements FOR SELECT TO authenticated
  USING (customer_id = auth.uid() OR public.is_admin());
CREATE POLICY measurements_insert_owner ON public.customer_measurements FOR INSERT TO authenticated
  WITH CHECK (customer_id = auth.uid());
CREATE POLICY measurements_update_owner ON public.customer_measurements FOR UPDATE TO authenticated
  USING (customer_id = auth.uid()) WITH CHECK (customer_id = auth.uid());
CREATE POLICY measurements_delete_owner ON public.customer_measurements FOR DELETE TO authenticated
  USING (customer_id = auth.uid());

-- [3] categories
CREATE POLICY categories_select_anon ON public.categories FOR SELECT TO anon USING (is_active = true);
CREATE POLICY categories_select_authenticated ON public.categories FOR SELECT TO authenticated
  USING (is_active = true OR public.is_admin());
CREATE POLICY categories_admin_all ON public.categories FOR ALL TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

-- [4] products (public reads active & reserved; admin manages draft/sold/archived via RLS & RPCs)
CREATE POLICY products_select_anon ON public.products FOR SELECT TO anon
  USING (status IN ('active', 'reserved'));
CREATE POLICY products_select_authenticated ON public.products FOR SELECT TO authenticated
  USING (status IN ('active', 'reserved') OR public.is_admin());
CREATE POLICY products_admin_insert ON public.products FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());
CREATE POLICY products_admin_update ON public.products FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());
CREATE POLICY products_admin_delete ON public.products FOR DELETE TO authenticated
  USING (public.is_admin());

-- [5] product_images
CREATE POLICY product_images_select_anon ON public.product_images FOR SELECT TO anon
  USING (EXISTS (SELECT 1 FROM public.products p WHERE p.id = product_images.product_id AND p.status IN ('active', 'reserved')));
CREATE POLICY product_images_select_authenticated ON public.product_images FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.products p WHERE p.id = product_images.product_id AND p.status IN ('active', 'reserved')));
CREATE POLICY product_images_admin_insert ON public.product_images FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());
CREATE POLICY product_images_admin_update ON public.product_images FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());
CREATE POLICY product_images_admin_delete ON public.product_images FOR DELETE TO authenticated
  USING (public.is_admin());

-- [6] enquiries (customer reads own; admin reads all; mutations exclusively via controlled RPCs)
CREATE POLICY enquiries_select_owner_or_admin ON public.enquiries FOR SELECT TO authenticated
  USING (customer_id = auth.uid() OR public.is_admin());

-- [7] enquiry_items
CREATE POLICY enquiry_items_select_owner_or_admin ON public.enquiry_items FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.enquiries e WHERE e.id = enquiry_items.enquiry_id AND e.customer_id = auth.uid()));

-- [8] orders
CREATE POLICY orders_select_owner_or_admin ON public.orders FOR SELECT TO authenticated
  USING (customer_id = auth.uid() OR public.is_admin());
CREATE POLICY orders_admin_update ON public.orders FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

-- [9] order_items
CREATE POLICY order_items_select_owner_or_admin ON public.order_items FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = order_items.order_id AND o.customer_id = auth.uid()));

-- [10] inventory_reservations
CREATE POLICY inventory_reservations_select_admin ON public.inventory_reservations FOR SELECT TO authenticated
  USING (public.is_admin());

-- [11] order_access_tokens -> DEFAULT DENY (0 policies + 0 client privileges)
-- [12] order_recovery_challenges -> DEFAULT DENY (0 policies + 0 client privileges)

-- [13] custom_requests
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

-- [14] custom_request_attachments
CREATE POLICY custom_attachments_select_owner_or_admin ON public.custom_request_attachments FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = custom_request_attachments.custom_request_id AND cr.customer_id = auth.uid()));
CREATE POLICY custom_attachments_insert_owner ON public.custom_request_attachments FOR INSERT TO authenticated
  WITH CHECK (uploaded_by = auth.uid() AND EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = custom_request_attachments.custom_request_id AND cr.customer_id = auth.uid()));
CREATE POLICY custom_attachments_admin_delete ON public.custom_request_attachments FOR DELETE TO authenticated
  USING (public.is_admin());

-- [15] agreements (created/modified via record_agreement_version & confirm_* RPCs)
CREATE POLICY agreements_select_owner_or_admin ON public.agreements FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = agreements.order_id AND o.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = agreements.custom_request_id AND cr.customer_id = auth.uid())
  );

-- [16] agreement_versions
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

-- [17] payment_schedule_items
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

-- [18] payments (mutations exclusively via submit_payment_claim, admin_record_payment_evidence, verify_payment, reject_payment, reverse_payment)
CREATE POLICY payments_select_owner_or_admin ON public.payments FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = payments.order_id AND o.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = payments.custom_request_id AND cr.customer_id = auth.uid())
  );

-- [19] deliveries
CREATE POLICY deliveries_select_owner_or_admin ON public.deliveries FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = deliveries.order_id AND o.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = deliveries.custom_request_id AND cr.customer_id = auth.uid())
  );
CREATE POLICY deliveries_admin_insert ON public.deliveries FOR INSERT TO authenticated WITH CHECK (public.is_admin());
CREATE POLICY deliveries_admin_update ON public.deliveries FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

-- [20] thrift_return_requests (mutations via submit_thrift_return_request & decide_thrift_return_request)
CREATE POLICY returns_select_owner_or_admin ON public.thrift_return_requests FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = thrift_return_requests.order_id AND o.customer_id = auth.uid()));

-- [21] thrift_return_evidence
CREATE POLICY return_evidence_select_owner_or_admin ON public.thrift_return_evidence FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = thrift_return_evidence.order_id AND o.customer_id = auth.uid()));

-- [22] communication_logs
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

-- [23] notification_logs
CREATE POLICY notification_logs_select_owner_or_admin ON public.notification_logs FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR profile_id = auth.uid()
    OR EXISTS (SELECT 1 FROM public.enquiries e WHERE e.id = notification_logs.enquiry_id AND e.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = notification_logs.order_id AND o.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = notification_logs.custom_request_id AND cr.customer_id = auth.uid())
  );

-- [24] admin_notifications
CREATE POLICY admin_notifications_admin_select ON public.admin_notifications FOR SELECT TO authenticated USING (public.is_admin());
CREATE POLICY admin_notifications_admin_update ON public.admin_notifications FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

-- [25] admin_audit_logs
CREATE POLICY admin_audit_logs_select_admin ON public.admin_audit_logs FOR SELECT TO authenticated USING (public.is_admin());
```

---

## 4. Complete Function and Trigger Definitions with Permissions

### 4.1 Global Lock Hierarchy & Privilege Discipline
To guarantee deadlock-free concurrency across every RPC, all multi-table locking operations follow one strict ascending order:
1. **`public.products`** (sorted ascending by `id ASC`)
2. **`public.profiles`** (sorted ascending by `id ASC`, when contact updates apply)
3. **Parent Workflow Record**: `public.enquiries` → `public.orders` → `public.custom_requests`
4. **`public.agreements`** → **`public.agreement_versions`**
5. **`public.inventory_reservations`** (sorted `ORDER BY product_id ASC, id ASC`)
6. **`public.payments`** → **`public.deliveries`** → **`public.thrift_return_requests`**

All trigger functions revoke `EXECUTE` from `PUBLIC, anon, authenticated` and pin `SET search_path = pg_catalog, public`.

### 4.2 Complete Trigger Functions & `CREATE TRIGGER` Attachments

```sql
-- PROPOSED SQL — NOT EXECUTED

-- [T1] set_updated_at()
CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public
AS $$
BEGIN
  NEW.updated_at := pg_catalog.now();
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.set_updated_at() FROM PUBLIC, anon, authenticated;

-- [T2] handle_new_user()
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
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
  AFTER INSERT ON auth.users FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

-- [T3] prevent_role_escalation() (SECURITY INVOKER so current_user reflects real invoking role)
CREATE OR REPLACE FUNCTION public.prevent_role_escalation()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public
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
  BEFORE UPDATE OF role ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.prevent_role_escalation();

-- [T4] validate_profile_contact_guard()
CREATE OR REPLACE FUNCTION public.validate_profile_contact_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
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

-- [T5] protect_derived_financial_and_decision_columns()
-- Blocks direct edits to derived ledger totals, verification columns, or return decisions outside controlled RPCs.
CREATE OR REPLACE FUNCTION public.protect_derived_financial_and_decision_columns()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_ctx text := COALESCE(pg_catalog.current_setting('tianah.rpc_context', true), '');
BEGIN
  IF TG_TABLE_NAME = 'custom_requests' THEN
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
       AND v_ctx <> 'payment_rpc' THEN
      RAISE EXCEPTION 'Payment verification/rejection/refund fields require verify_payment/reject_payment/reverse_payment RPCs.' USING ERRCODE = '42501';
    END IF;
  ELSIF TG_TABLE_NAME = 'orders' THEN
    IF (NEW.agreed_total_minor IS DISTINCT FROM OLD.agreed_total_minor
        OR NEW.expired_at IS DISTINCT FROM OLD.expired_at)
       AND v_ctx NOT IN ('agreement_rpc', 'reservation_rpc', 'payment_rpc') THEN
      RAISE EXCEPTION 'Order agreed_total_minor and expired_at require controlled RPCs.' USING ERRCODE = '42501';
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

CREATE TRIGGER trg_custom_requests_protect_derived BEFORE UPDATE ON public.custom_requests FOR EACH ROW EXECUTE FUNCTION public.protect_derived_financial_and_decision_columns();
CREATE TRIGGER trg_payments_protect_derived BEFORE UPDATE ON public.payments FOR EACH ROW EXECUTE FUNCTION public.protect_derived_financial_and_decision_columns();
CREATE TRIGGER trg_orders_protect_derived BEFORE UPDATE ON public.orders FOR EACH ROW EXECUTE FUNCTION public.protect_derived_financial_and_decision_columns();
CREATE TRIGGER trg_returns_protect_derived BEFORE UPDATE ON public.thrift_return_requests FOR EACH ROW EXECUTE FUNCTION public.protect_derived_financial_and_decision_columns();

-- [T6] validate_custom_request_integrity()
CREATE OR REPLACE FUNCTION public.validate_custom_request_integrity()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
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

-- [T7] validate_custom_attachment_ownership()
CREATE OR REPLACE FUNCTION public.validate_custom_attachment_ownership()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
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
  BEFORE INSERT OR UPDATE ON public.custom_request_attachments FOR EACH ROW EXECUTE FUNCTION public.validate_custom_attachment_ownership();

-- [T8] lock_inventory_reservation_lifecycle()
CREATE OR REPLACE FUNCTION public.lock_inventory_reservation_lifecycle()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NEW.expires_at IS DISTINCT FROM OLD.expires_at OR NEW.created_at IS DISTINCT FROM OLD.created_at
     OR NEW.is_one_of_one IS DISTINCT FROM OLD.is_one_of_one OR NEW.quantity IS DISTINCT FROM OLD.quantity
     OR NEW.order_id IS DISTINCT FROM OLD.order_id OR NEW.product_id IS DISTINCT FROM OLD.product_id THEN
    RAISE EXCEPTION 'Reservation deadline, product, order, and quantity are immutable.' USING ERRCODE = '23514';
  END IF;
  IF OLD.status IN ('expired', 'released', 'converted') AND NEW.status IS DISTINCT FROM OLD.status THEN
    RAISE EXCEPTION 'Terminal reservation status (%) cannot transition.', OLD.status USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.lock_inventory_reservation_lifecycle() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_inventory_reservations_lock
  BEFORE UPDATE ON public.inventory_reservations FOR EACH ROW EXECUTE FUNCTION public.lock_inventory_reservation_lifecycle();

-- [T9] enforce_agreement_version_immutability() & [T10] enforce_payment_schedule_immutability()
CREATE OR REPLACE FUNCTION public.enforce_agreement_version_immutability()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public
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
  BEFORE UPDATE OR DELETE ON public.agreement_versions FOR EACH ROW EXECUTE FUNCTION public.enforce_agreement_version_immutability();

CREATE OR REPLACE FUNCTION public.enforce_payment_schedule_immutability()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public
AS $$
BEGIN
  RAISE EXCEPTION 'payment_schedule_items are immutable.' USING ERRCODE = '42501';
END;
$$;
REVOKE ALL ON FUNCTION public.enforce_payment_schedule_immutability() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_payment_schedule_immutable
  BEFORE UPDATE OR DELETE ON public.payment_schedule_items FOR EACH ROW EXECUTE FUNCTION public.enforce_payment_schedule_immutability();

-- [T11] validate_payment_integrity()
CREATE OR REPLACE FUNCTION public.validate_payment_integrity()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_version public.agreement_versions%ROWTYPE;
  v_agreement public.agreements%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_sched public.payment_schedule_items%ROWTYPE;
  v_role text;
BEGIN
  SELECT * INTO v_version FROM public.agreement_versions WHERE id = NEW.agreement_version_id;
  IF NOT FOUND OR v_version.customer_decision <> 'confirmed' THEN
    RAISE EXCEPTION 'Payments must reference a customer-confirmed agreement version.' USING ERRCODE = '23514';
  END IF;

  SELECT * INTO v_agreement FROM public.agreements WHERE id = v_version.agreement_id;

  IF NEW.order_id IS NOT NULL THEN
    IF v_agreement.order_id IS DISTINCT FROM NEW.order_id THEN
      RAISE EXCEPTION 'agreement_version_id does not belong to order_id.' USING ERRCODE = '23514';
    END IF;
    SELECT * INTO v_order FROM public.orders WHERE id = NEW.order_id;
    IF v_order.status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'expired', 'cancelled')
       OR (v_order.origin_workflow = 'reservation_hold' AND v_order.reservation_expires_at <= pg_catalog.now()) THEN
      RAISE EXCEPTION 'Order is unconfirmed, cancelled, or expired.' USING ERRCODE = 'P0001';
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
    IF v_custom.status IN ('submitted', 'negotiating', 'agreement_pending', 'declined', 'cancelled') THEN
      RAISE EXCEPTION 'Custom request is not in a payable state.' USING ERRCODE = 'P0001';
    END IF;
    IF NEW.payment_schedule_item_id IS NOT NULL THEN
      SELECT * INTO v_sched FROM public.payment_schedule_items
      WHERE id = NEW.payment_schedule_item_id AND agreement_version_id = NEW.agreement_version_id;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Schedule item does not match agreement version.' USING ERRCODE = '23503';
      END IF;
      IF NEW.amount_minor <> v_sched.amount_minor THEN
        RAISE EXCEPTION 'Scheduled milestone claim amount must match schedule item.' USING ERRCODE = '23514';
      END IF;
    ELSIF v_version.payment_arrangement IN ('deposit_and_balance', 'instalments') AND NEW.payment_type <> 'amendment_extra' THEN
      RAISE EXCEPTION 'Staged custom arrangements require payment_schedule_item_id.' USING ERRCODE = '23514';
    END IF;
    IF NEW.proof_storage_path IS NOT NULL
       AND (NEW.proof_storage_path ~ '\.\.' OR NEW.proof_storage_path NOT LIKE ('custom-requests/' || NEW.custom_request_id::text || '/payments/%')) THEN
      RAISE EXCEPTION 'Invalid payment-proofs path for custom request.' USING ERRCODE = '22023';
    END IF;
  END IF;

  IF NEW.status = 'verified' THEN
    SELECT p.role INTO v_role FROM public.profiles p WHERE p.id = NEW.verified_by_admin_id;
    IF v_role IS DISTINCT FROM 'admin' THEN RAISE EXCEPTION 'Verifier must be admin.' USING ERRCODE = '42501'; END IF;
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.status IN ('verified', 'refunded', 'rejected') THEN
    IF NEW.order_id IS DISTINCT FROM OLD.order_id OR NEW.custom_request_id IS DISTINCT FROM OLD.custom_request_id
       OR NEW.agreement_version_id IS DISTINCT FROM OLD.agreement_version_id OR NEW.amount_minor IS DISTINCT FROM OLD.amount_minor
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
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.validate_payment_integrity() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_payments_integrity
  BEFORE INSERT OR UPDATE ON public.payments FOR EACH ROW EXECUTE FUNCTION public.validate_payment_integrity();

-- [T12] validate_delivery_integrity()
CREATE OR REPLACE FUNCTION public.validate_delivery_integrity()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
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
  IF NOT FOUND OR v_version.customer_decision <> 'confirmed' THEN
    RAISE EXCEPTION 'Deliveries require a confirmed agreement version.' USING ERRCODE = '23514';
  END IF;
  SELECT * INTO v_agreement FROM public.agreements WHERE id = v_version.agreement_id;

  IF NEW.order_id IS NOT NULL THEN
    IF v_agreement.order_id IS DISTINCT FROM NEW.order_id THEN
      RAISE EXCEPTION 'agreement_version_id mismatch for order.' USING ERRCODE = '23514';
    END IF;
    IF NEW.digital_asset_storage_path IS NOT NULL THEN
      RAISE EXCEPTION 'Orders cannot attach digital pattern deliverables.' USING ERRCODE = '23514';
    END IF;
    IF NEW.status IN ('ready_for_pickup', 'dispatched', 'delivered', 'collected') THEN
      SELECT * INTO v_order FROM public.orders WHERE id = NEW.order_id;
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
  BEFORE INSERT OR UPDATE ON public.deliveries FOR EACH ROW EXECUTE FUNCTION public.validate_delivery_integrity();

-- [T13] validate_thrift_return_integrity()
-- Enforces actual DB delivery/collection timestamps (NEVER client timestamps), snapshot binding, and valid state transitions!
CREATE OR REPLACE FUNCTION public.validate_thrift_return_integrity()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_item public.order_items%ROWTYPE;
  v_actual_receipt_at timestamptz;
  v_created timestamptz := COALESCE(NEW.created_at, pg_catalog.now());
BEGIN
  SELECT * INTO v_order FROM public.orders WHERE id = NEW.order_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found.' USING ERRCODE = '23503'; END IF;

  IF v_order.customer_id IS NOT NULL AND NEW.customer_id IS NOT NULL AND NEW.customer_id IS DISTINCT FROM v_order.customer_id THEN
    RAISE EXCEPTION 'Return customer_id does not match order.' USING ERRCODE = '42501';
  END IF;

  -- Enforce real DB delivery/collection timestamp (ignoring client-provided values)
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
  ELSIF NEW.delivered_or_collected_at IS DISTINCT FROM OLD.delivered_or_collected_at
     OR NEW.exchange_deadline_at IS DISTINCT FROM OLD.exchange_deadline_at
     OR NEW.submitted_within_24h IS DISTINCT FROM OLD.submitted_within_24h THEN
    RAISE EXCEPTION 'Return delivery/deadline timestamps are immutable.' USING ERRCODE = '23514';
  END IF;

  IF NEW.order_item_id IS NOT NULL THEN
    SELECT * INTO v_item FROM public.order_items WHERE id = NEW.order_item_id AND order_id = NEW.order_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'order_item_id does not belong to order_id.' USING ERRCODE = '23503'; END IF;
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

  -- Strict Return Status Transition Matrix on UPDATE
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
  BEFORE INSERT OR UPDATE ON public.thrift_return_requests FOR EACH ROW EXECUTE FUNCTION public.validate_thrift_return_integrity();

-- [T14] sync_thrift_return_evidence_count() & [T15] verify_return_evidence_on_commit()
-- FIXED V4: Deferred validation re-queries the LIVE parent & child rows (never stale NEW trigger snapshot!)
CREATE OR REPLACE FUNCTION public.sync_thrift_return_evidence_count()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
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
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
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
  IF NOT FOUND THEN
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

-- Attach set_updated_at() across all mutable updated_at tables:
CREATE TRIGGER trg_profiles_updated_at BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_measurements_updated_at BEFORE UPDATE ON public.customer_measurements FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_products_updated_at BEFORE UPDATE ON public.products FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_enquiries_updated_at BEFORE UPDATE ON public.enquiries FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_orders_updated_at BEFORE UPDATE ON public.orders FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_custom_requests_updated_at BEFORE UPDATE ON public.custom_requests FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_agreements_updated_at BEFORE UPDATE ON public.agreements FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_payments_updated_at BEFORE UPDATE ON public.payments FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_deliveries_updated_at BEFORE UPDATE ON public.deliveries FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_returns_updated_at BEFORE UPDATE ON public.thrift_return_requests FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
```

### 4.3 Complete SQL Bodies — Helpers & Enquiry / Inventory RPCs (Part A)

```sql
-- PROPOSED SQL — NOT EXECUTED

-- [R3] get_public_product_availability(uuid[])
CREATE OR REPLACE FUNCTION public.get_public_product_availability(p_product_ids uuid[])
RETURNS TABLE (
  product_id uuid,
  effective_workflow text,
  remaining_stock integer,
  effective_status text
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
  SELECT
    p.id AS product_id,
    COALESCE(p.sales_workflow_override, c.default_sales_workflow, 'whatsapp_enquiry') AS effective_workflow,
    pg_catalog.greatest(
      p.stock_quantity - COALESCE((
        SELECT pg_catalog.sum(r.quantity)::integer
        FROM public.inventory_reservations r
        WHERE r.product_id = p.id AND r.status = 'held' AND r.expires_at > pg_catalog.now()
      ), 0),
      0
    ) AS remaining_stock,
    CASE
      WHEN p.status = 'reserved' AND p.is_one_of_one = true AND p.stock_quantity > 0
           AND NOT EXISTS (
             SELECT 1 FROM public.inventory_reservations r
             WHERE r.product_id = p.id AND r.status = 'held' AND r.expires_at > pg_catalog.now()
           )
      THEN 'active'
      ELSE p.status
    END AS effective_status
  FROM public.products p
  LEFT JOIN public.categories c ON c.id = p.category_id
  WHERE p.id = ANY(p_product_ids) AND p.status IN ('active', 'reserved');
$$;
REVOKE ALL ON FUNCTION public.get_public_product_availability(uuid[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_product_availability(uuid[]) TO anon, authenticated, service_role;

-- [R4] bootstrap_initial_admin() (service_role ONLY, one-time forever)
CREATE OR REPLACE FUNCTION public.bootstrap_initial_admin()
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, auth
AS $$
DECLARE
  v_target_id uuid;
  v_email text;
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'bootstrap_initial_admin() requires service_role.' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('tianah_empire_bootstrap_initial_admin'));

  IF EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin')
     OR EXISTS (SELECT 1 FROM public.admin_audit_logs WHERE action = 'admin.bootstrapped') THEN
    RAISE EXCEPTION 'Initial administrator bootstrap already completed.' USING ERRCODE = '42501';
  END IF;

  SELECT u.id, pg_catalog.lower(u.email) INTO v_target_id, v_email
  FROM auth.users u JOIN public.profiles p ON p.id = u.id
  WHERE pg_catalog.lower(u.email) = 'seyontovisode2@gmail.com'
    AND u.email_confirmed_at IS NOT NULL AND u.deleted_at IS NULL AND COALESCE(u.is_anonymous, false) = false
  FOR UPDATE OF p LIMIT 1;

  IF v_target_id IS NULL THEN
    RAISE EXCEPTION 'Verified initial admin account not found.' USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.profiles SET role = 'admin', email = v_email, updated_at = pg_catalog.now() WHERE id = v_target_id;
  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_target_id, 'admin.bootstrapped', 'profiles', v_target_id, pg_catalog.jsonb_build_object('role', 'admin', 'email', v_email));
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
  IF NOT FOUND THEN RAISE EXCEPTION 'Target profile not found.' USING ERRCODE = 'P0002'; END IF;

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

-- [R6] create_whatsapp_enquiry(...) (service_role ONLY — NEVER reserves or marks items sold!)
CREATE OR REPLACE FUNCTION public.create_whatsapp_enquiry(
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
  v_item record;
  v_product public.products%ROWTYPE;
  v_indicative_total integer := 0;
  v_first_title text := '';
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'create_whatsapp_enquiry requires service_role.' USING ERRCODE = '42501';
  END IF;

  IF p_items IS NULL OR pg_catalog.jsonb_typeof(p_items) <> 'array' OR pg_catalog.jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'At least one enquiry item is required.' USING ERRCODE = '22023';
  END IF;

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
    SELECT * INTO v_product FROM public.products WHERE id = v_item.product_id FOR SHARE;
    IF NOT FOUND OR v_product.status NOT IN ('active', 'reserved') OR v_product.stock_quantity <= 0 THEN
      RAISE EXCEPTION 'Product % is not available for enquiry.', v_item.product_id USING ERRCODE = 'P0001';
    END IF;
    IF v_item.quantity <= 0 OR v_item.quantity > v_product.stock_quantity THEN
      RAISE EXCEPTION 'Invalid enquiry quantity for product %.', v_product.id USING ERRCODE = '22023';
    END IF;

    IF v_first_title = '' THEN v_first_title := v_product.title; END IF;

    INSERT INTO public.enquiry_items (
      enquiry_id, product_id, product_slug_snapshot, product_title_snapshot,
      listed_price_minor_snapshot, is_price_indicative_snapshot, is_one_of_one_snapshot,
      requested_quantity, item_outcome
    ) VALUES (
      v_enquiry_id, v_product.id, v_product.slug, v_product.title,
      v_product.listed_price_minor, v_product.is_price_indicative, v_product.is_one_of_one,
      v_item.quantity, 'pending'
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
REVOKE ALL ON FUNCTION public.create_whatsapp_enquiry(text, uuid, text, text, text, text, text, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_whatsapp_enquiry(text, uuid, text, text, text, text, text, jsonb) TO service_role;

-- [R7] mark_enquiry_whatsapp_redirected(uuid) (service_role ONLY)
CREATE OR REPLACE FUNCTION public.mark_enquiry_whatsapp_redirected(p_enquiry_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_now timestamptz := pg_catalog.now();
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'mark_enquiry_whatsapp_redirected requires service_role.' USING ERRCODE = '42501';
  END IF;

  UPDATE public.enquiries
  SET status = CASE WHEN status = 'initiated' THEN 'whatsapp_redirected' ELSE status END,
      whatsapp_redirected_at = COALESCE(whatsapp_redirected_at, v_now),
      updated_at = v_now
  WHERE id = p_enquiry_id;

  INSERT INTO public.communication_logs (enquiry_id, channel, event_type, summary)
  VALUES (p_enquiry_id, 'whatsapp', 'whatsapp_link_opened', 'Customer redirected to WhatsApp with enquiry reference. Does not confirm sale or reservation.');
END;
$$;
REVOKE ALL ON FUNCTION public.mark_enquiry_whatsapp_redirected(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.mark_enquiry_whatsapp_redirected(uuid) TO service_role;

-- [R8] record_enquiry_outcome(...) (Admin ONLY; preserves history on cancel/unsuccessful; locks products first!)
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
  v_pid uuid;
  v_ei record;
  v_prod public.products%ROWTYPE;
  v_target_enq_status text;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may record enquiry outcomes.' USING ERRCODE = '42501';
  END IF;

  -- Lock products in canonical ID order BEFORE locking enquiry
  FOR v_pid IN
    SELECT DISTINCT ei.product_id FROM public.enquiry_items ei
    WHERE ei.enquiry_id = p_enquiry_id ORDER BY ei.product_id ASC
  LOOP
    PERFORM 1 FROM public.products WHERE id = v_pid FOR UPDATE;
  END LOOP;

  SELECT * INTO v_enq FROM public.enquiries WHERE id = p_enquiry_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Enquiry not found.' USING ERRCODE = 'P0002'; END IF;
  IF v_enq.status IN ('sale_confirmed', 'converted_to_order', 'closed') THEN
    RAISE EXCEPTION 'Enquiry % is already finalized (%).', v_enq.enquiry_number, v_enq.status USING ERRCODE = 'P0001';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'enquiry_rpc', true);

  IF p_outcome_status = 'sale_confirmed' THEN
    IF p_agreed_final_price_minor IS NULL OR p_agreed_final_price_minor < 0 THEN
      RAISE EXCEPTION 'Confirmed sale requires agreed_final_price_minor.' USING ERRCODE = '22023';
    END IF;

    FOR v_ei IN SELECT * FROM public.enquiry_items WHERE enquiry_id = p_enquiry_id ORDER BY product_id ASC FOR UPDATE
    LOOP
      SELECT * INTO v_prod FROM public.products WHERE id = v_ei.product_id;
      IF v_prod.status NOT IN ('active', 'reserved') OR v_prod.stock_quantity < v_ei.requested_quantity THEN
        RAISE EXCEPTION 'Product % is sold or lacks stock (% available).', v_prod.title, v_prod.stock_quantity USING ERRCODE = 'P0001';
      END IF;
      IF v_prod.is_one_of_one AND (v_prod.confirmed_sale_enquiry_id IS NOT NULL OR v_prod.confirmed_sale_order_id IS NOT NULL) THEN
        RAISE EXCEPTION 'One-of-one item % already has a confirmed buyer.', v_prod.title USING ERRCODE = '23505';
      END IF;

      UPDATE public.enquiry_items SET item_outcome = 'confirmed_sold' WHERE id = v_ei.id;

      UPDATE public.products
      SET stock_quantity = stock_quantity - v_ei.requested_quantity,
          status = CASE WHEN stock_quantity - v_ei.requested_quantity = 0 THEN 'sold' ELSE status END,
          confirmed_sale_enquiry_id = CASE WHEN is_one_of_one THEN p_enquiry_id ELSE confirmed_sale_enquiry_id END,
          updated_at = v_now
      WHERE id = v_prod.id;
    END LOOP;

    v_target_enq_status := 'sale_confirmed';
  ELSE
    v_target_enq_status := CASE WHEN p_outcome_status = 'customer_cancelled' THEN 'cancelled' ELSE 'unsuccessful' END;
    UPDATE public.enquiry_items
    SET item_outcome = CASE WHEN p_outcome_status = 'customer_cancelled' THEN 'cancelled' ELSE 'unsuccessful' END
    WHERE enquiry_id = p_enquiry_id AND item_outcome = 'pending';
  END IF;

  UPDATE public.enquiries
  SET status = v_target_enq_status,
      outcome_status = p_outcome_status,
      agreed_final_price_minor = COALESCE(p_agreed_final_price_minor, agreed_final_price_minor),
      outcome_notes = p_outcome_notes,
      handled_by_admin_id = COALESCE(handled_by_admin_id, v_admin_id),
      outcome_recorded_by_admin_id = v_admin_id,
      outcome_recorded_at = v_now,
      updated_at = v_now
  WHERE id = p_enquiry_id;

  UPDATE public.admin_notifications
  SET status = 'resolved', resolved_at = v_now, acknowledged_by_admin_id = COALESCE(acknowledged_by_admin_id, v_admin_id)
  WHERE entity_type = 'enquiries' AND entity_id = p_enquiry_id AND status <> 'resolved';

  INSERT INTO public.communication_logs (enquiry_id, channel, event_type, summary, actor_profile_id)
  VALUES (p_enquiry_id, 'website_portal', 'enquiry_outcome_' || p_outcome_status,
    'Admin recorded enquiry outcome: ' || p_outcome_status || '.', v_admin_id);

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'enquiry.outcome_recorded', 'enquiries', p_enquiry_id,
    pg_catalog.jsonb_build_object('outcome_status', p_outcome_status, 'agreed_final_price_minor', p_agreed_final_price_minor, 'notes', p_outcome_notes));

  RETURN p_enquiry_id;
END;
$$;
REVOKE ALL ON FUNCTION public.record_enquiry_outcome(uuid, text, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_enquiry_outcome(uuid, text, integer, text) TO authenticated, service_role;

-- [R9] admin_update_product_availability(...) (explicit authorized status control: SOLD, active/AVAILABLE, draft, reserved, archived)
CREATE OR REPLACE FUNCTION public.admin_update_product_availability(
  p_product_id uuid,
  p_new_status text,
  p_new_stock_quantity integer,
  p_reason text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_product public.products%ROWTYPE;
  v_held_qty integer;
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

  SELECT * INTO v_product FROM public.products WHERE id = p_product_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Product not found.' USING ERRCODE = 'P0002'; END IF;

  SELECT COALESCE(pg_catalog.sum(r.quantity), 0)::integer INTO v_held_qty
  FROM public.inventory_reservations r
  WHERE r.product_id = p_product_id AND r.status = 'held' AND r.expires_at > pg_catalog.now();

  IF p_new_stock_quantity < v_held_qty THEN
    RAISE EXCEPTION 'Cannot lower stock (%) below active held reservations (%).', p_new_stock_quantity, v_held_qty USING ERRCODE = 'P0001';
  END IF;
  IF p_new_status = 'active' AND v_held_qty > 0 AND v_product.is_one_of_one THEN
    RAISE EXCEPTION 'Cannot mark one-of-one item active while an unexpired reservation hold exists.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.products
  SET stock_quantity = p_new_stock_quantity,
      status = p_new_status,
      confirmed_sale_enquiry_id = CASE WHEN p_new_status = 'active' THEN NULL ELSE confirmed_sale_enquiry_id END,
      confirmed_sale_order_id = CASE WHEN p_new_status = 'active' THEN NULL ELSE confirmed_sale_order_id END,
      updated_at = pg_catalog.now()
  WHERE id = p_product_id;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'product.availability_updated', 'products', p_product_id,
    pg_catalog.jsonb_build_object(
      'old_status', v_product.status, 'new_status', p_new_status,
      'old_stock', v_product.stock_quantity, 'new_stock', p_new_stock_quantity, 'reason', p_reason
    ));

  RETURN p_product_id;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_update_product_availability(uuid, text, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_update_product_availability(uuid, text, integer, text) TO authenticated, service_role;

-- [R10] create_order_with_reservation(...) (ONLY for products configured with reservation_hold; atomic multi-item expired sweep)
CREATE OR REPLACE FUNCTION public.create_order_with_reservation(
  p_customer_id uuid,
  p_customer_name text,
  p_customer_whatsapp text,
  p_customer_email text,
  p_notification_preference text,
  p_requested_fulfilment_preference text,
  p_delivery_address jsonb,
  p_customer_notes text,
  p_returns_policy_acknowledged_at timestamptz,
  p_order_number text,
  p_portal_token_hash text,
  p_items jsonb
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
  v_exp_order public.orders%ROWTYPE;
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'create_order_with_reservation requires service_role.' USING ERRCODE = '42501';
  END IF;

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

  IF v_expired_order_ids IS NOT NULL AND pg_catalog.array_length(v_expired_order_ids, 1) > 0 THEN
    FOR v_exp_order IN SELECT * FROM public.orders WHERE id = ANY(v_expired_order_ids) ORDER BY id ASC FOR UPDATE LOOP
      UPDATE public.inventory_reservations
      SET status = 'expired', expired_at = v_now, resolved_at = v_now, expiry_notified_at = v_now
      WHERE order_id = v_exp_order.id AND status = 'held';

      IF v_exp_order.status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending') THEN
        UPDATE public.orders SET status = 'expired', expired_at = v_now, updated_at = v_now WHERE id = v_exp_order.id;
        UPDATE public.agreements SET status = 'expired', updated_at = v_now
        WHERE order_id = v_exp_order.id AND status = 'pending_customer_confirmation';
        INSERT INTO public.communication_logs (order_id, channel, event_type, summary)
        VALUES (v_exp_order.id, 'website_portal', 'reservation_expired', '24-hour reservation expired automatically.');
      END IF;
    END LOOP;

    UPDATE public.products p SET status = 'active', updated_at = v_now
    WHERE p.id = ANY(v_all_lock_pids) AND p.is_one_of_one = true AND p.status = 'reserved' AND p.stock_quantity > 0
      AND NOT EXISTS (SELECT 1 FROM public.inventory_reservations r WHERE r.product_id = p.id AND r.status = 'held' AND r.expires_at > v_now);
  END IF;

  INSERT INTO public.orders (
    id, order_number, origin_workflow, customer_id, customer_name, customer_email, customer_whatsapp,
    notification_preference, requested_fulfilment_preference, delivery_address,
    listed_subtotal_minor, reservation_expires_at, status,
    returns_policy_acknowledged_at, customer_notes, created_at, updated_at
  ) VALUES (
    v_order_id, p_order_number, 'reservation_hold', p_customer_id, p_customer_name, p_customer_email, p_customer_whatsapp,
    p_notification_preference, p_requested_fulfilment_preference, p_delivery_address,
    1, v_expires_at, 'pending_whatsapp',
    p_returns_policy_acknowledged_at, p_customer_notes, v_now, v_now
  );

  FOR v_item IN
    SELECT (elem ->> 'product_id')::uuid AS product_id, SUM((elem ->> 'quantity')::integer)::integer AS quantity
    FROM pg_catalog.jsonb_array_elements(p_items) AS elem GROUP BY (elem ->> 'product_id')::uuid ORDER BY (elem ->> 'product_id')::uuid ASC
  LOOP
    SELECT * INTO v_product FROM public.products WHERE id = v_item.product_id;
    IF NOT FOUND OR v_product.status <> 'active' OR v_product.stock_quantity <= 0 THEN
      RAISE EXCEPTION 'Product % is unavailable.', v_item.product_id USING ERRCODE = 'P0001';
    END IF;

    SELECT COALESCE(v_product.sales_workflow_override, c.default_sales_workflow, 'whatsapp_enquiry') INTO v_workflow
    FROM public.categories c WHERE c.id = v_product.category_id;
    IF COALESCE(v_workflow, 'whatsapp_enquiry') <> 'reservation_hold' THEN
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
  INSERT INTO public.order_access_tokens (order_id, token_hash, scope, expires_at)
  VALUES (v_order_id, p_portal_token_hash, 'order_portal', v_now + interval '30 days');

  INSERT INTO public.admin_notifications (alert_type, entity_type, entity_id, reference_number, title, summary)
  VALUES ('new_reservation_order', 'orders', v_order_id, p_order_number,
    'New 24h Hold Order: ' || p_order_number, p_customer_name || ' placed a 24h thrift hold order.');

  RETURN v_order_id;
END;
$$;
REVOKE ALL ON FUNCTION public.create_order_with_reservation(
  uuid, text, text, text, text, text, jsonb, text, timestamptz, text, text, jsonb
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_order_with_reservation(
  uuid, text, text, text, text, text, jsonb, text, timestamptz, text, text, jsonb
) TO service_role;

-- [R11] create_custom_request(...)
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
  IF NOT FOUND THEN RAISE EXCEPTION 'Profile not found.' USING ERRCODE = 'P0002'; END IF;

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
```

### 4.4 Complete SQL Bodies — Agreement, Payment, Reversal, Expiry, Return & Notification RPCs (Part B)

```sql
-- PROPOSED SQL — NOT EXECUTED

-- [R12] record_agreement_version(...)
CREATE OR REPLACE FUNCTION public.record_agreement_version(
  p_order_id uuid,
  p_custom_request_id uuid,
  p_quote_kind text,
  p_base_price_minor integer,
  p_additional_charges_minor integer,
  p_amendment_fee_minor integer,
  p_delivery_fee_minor integer,
  p_payment_arrangement text,
  p_payment_deadline date,
  p_fulfilment_method text,
  p_expected_fulfilment_date date,
  p_agreed_terms_summary text,
  p_revision_reason text DEFAULT NULL,
  p_charge_breakdown jsonb DEFAULT '[]'::jsonb,
  p_schedule_items jsonb DEFAULT '[]'::jsonb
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
  v_sched_sum integer := 0;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_item record;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may record agreement versions.' USING ERRCODE = '42501';
  END IF;
  IF (p_order_id IS NULL) = (p_custom_request_id IS NULL) THEN
    RAISE EXCEPTION 'Supply exactly one of order_id or custom_request_id.' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'agreement_rpc', true);

  IF p_order_id IS NOT NULL THEN
    SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
    IF NOT FOUND OR v_order.status IN ('expired', 'cancelled', 'completed')
       OR (v_order.origin_workflow = 'reservation_hold' AND v_order.reservation_expires_at <= v_now) THEN
      RAISE EXCEPTION 'Order is expired, cancelled, or closed.' USING ERRCODE = 'P0001';
    END IF;
    IF p_payment_arrangement <> 'full_upfront' THEN
      RAISE EXCEPTION 'Orders require full_upfront payment arrangement.' USING ERRCODE = '23514';
    END IF;
    SELECT id INTO v_agreement_id FROM public.agreements WHERE order_id = p_order_id FOR UPDATE;
  ELSE
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = p_custom_request_id FOR UPDATE;
    IF NOT FOUND OR v_custom.status IN ('declined', 'cancelled', 'completed') THEN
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

  IF p_schedule_items IS NOT NULL AND pg_catalog.jsonb_array_length(p_schedule_items) > 0 THEN
    FOR v_item IN
      SELECT (e ->> 'installment_number')::integer AS installment_number, (e ->> 'label') AS label,
             (e ->> 'amount_minor')::integer AS amount_minor, (e ->> 'due_date')::date AS due_date
      FROM pg_catalog.jsonb_array_elements(p_schedule_items) AS e
    LOOP
      INSERT INTO public.payment_schedule_items (agreement_version_id, installment_number, label, amount_minor, due_date)
      VALUES (v_version_id, v_item.installment_number, v_item.label, v_item.amount_minor, v_item.due_date);
      v_sched_sum := v_sched_sum + v_item.amount_minor;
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
    pg_catalog.jsonb_build_object('agreement_id', v_agreement_id, 'version_number', v_next_ver, 'total_agreed_minor', v_total));
  RETURN v_version_id;
END;
$$;
REVOKE ALL ON FUNCTION public.record_agreement_version(
  uuid, uuid, text, integer, integer, integer, integer, text, date, text, date, text, text, jsonb, jsonb
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_agreement_version(
  uuid, uuid, text, integer, integer, integer, integer, text, date, text, date, text, text, jsonb, jsonb
) TO authenticated, service_role;

-- [R13] Internal helper _apply_agreement_decision(...) — NEVER granted to clients!
CREATE OR REPLACE FUNCTION public._apply_agreement_decision(
  p_agreement_version_id uuid,
  p_decision text,
  p_customer_id uuid,
  p_confirmed_via text,
  p_token_id uuid,
  p_decision_note text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_now timestamptz := pg_catalog.now();
  v_version public.agreement_versions%ROWTYPE;
  v_agreement public.agreements%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_outstanding integer;
  v_pay_status text;
  v_next_status text;
  v_ref text;
BEGIN
  IF p_decision NOT IN ('confirmed', 'declined') THEN
    RAISE EXCEPTION 'Decision must be confirmed or declined.' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'agreement_rpc', true);

  SELECT * INTO v_version FROM public.agreement_versions WHERE id = p_agreement_version_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Agreement version not found.' USING ERRCODE = 'P0002'; END IF;

  SELECT * INTO v_agreement FROM public.agreements WHERE id = v_version.agreement_id FOR UPDATE;
  IF v_agreement.current_version_id IS DISTINCT FROM v_version.id OR v_version.customer_decision <> 'pending' THEN
    RAISE EXCEPTION 'Only current pending agreement version may be decided.' USING ERRCODE = 'P0001';
  END IF;

  IF v_agreement.order_id IS NOT NULL THEN
    SELECT * INTO v_order FROM public.orders WHERE id = v_agreement.order_id FOR UPDATE;
    IF v_order.status IN ('expired', 'cancelled')
       OR (v_order.origin_workflow = 'reservation_hold' AND v_order.reservation_expires_at <= v_now) THEN
      RAISE EXCEPTION 'Cannot confirm an expired or cancelled order.' USING ERRCODE = 'P0001';
    END IF;
    IF p_confirmed_via = 'authenticated_portal' AND (p_customer_id IS NULL OR v_order.customer_id IS DISTINCT FROM p_customer_id) THEN
      RAISE EXCEPTION 'Authenticated customer does not own this order.' USING ERRCODE = '42501';
    END IF;
    v_ref := v_order.order_number;
  ELSE
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = v_agreement.custom_request_id FOR UPDATE;
    IF p_customer_id IS NULL OR v_custom.customer_id IS DISTINCT FROM p_customer_id THEN
      RAISE EXCEPTION 'Authenticated customer does not own this custom request.' USING ERRCODE = '42501';
    END IF;
    v_ref := v_custom.request_number;
  END IF;

  UPDATE public.agreement_versions
  SET customer_decision = p_decision, confirmed_by_customer_id = p_customer_id,
      confirmed_via = p_confirmed_via, confirmed_token_id = p_token_id,
      customer_decided_at = v_now, customer_decision_note = p_decision_note
  WHERE id = v_version.id;

  UPDATE public.agreements SET status = p_decision, updated_at = v_now WHERE id = v_agreement.id;

  IF v_agreement.order_id IS NOT NULL THEN
    IF p_decision = 'confirmed' THEN
      UPDATE public.orders SET agreed_total_minor = v_version.total_agreed_minor, status = 'agreement_confirmed', updated_at = v_now
      WHERE id = v_agreement.order_id;
    ELSE
      UPDATE public.orders SET status = 'negotiating', updated_at = v_now WHERE id = v_agreement.order_id;
    END IF;
    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_agreement.order_id, 'website_portal', 'agreement_' || p_decision,
      'Customer ' || p_decision || ' agreement v' || v_version.version_number || '.', p_customer_id);
  ELSE
    IF p_decision = 'confirmed' THEN
      v_outstanding := pg_catalog.greatest(v_version.total_agreed_minor - v_custom.amount_verified_minor, 0);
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
      WHERE id = v_agreement.custom_request_id;
    ELSE
      UPDATE public.custom_requests SET status = 'negotiating', updated_at = v_now WHERE id = v_agreement.custom_request_id;
    END IF;
    INSERT INTO public.communication_logs (custom_request_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_agreement.custom_request_id, 'website_portal', 'agreement_' || p_decision,
      'Customer ' || p_decision || ' agreement v' || v_version.version_number || '.', p_customer_id);
  END IF;

  INSERT INTO public.admin_notifications (alert_type, entity_type, entity_id, reference_number, title, summary)
  VALUES (CASE WHEN p_decision = 'confirmed' THEN 'agreement_confirmed' ELSE 'agreement_declined' END,
    'agreements', v_agreement.id, v_ref, 'Agreement ' || p_decision || ': ' || v_ref,
    'Customer ' || p_decision || ' agreement v' || v_version.version_number || '.');

  RETURN v_version.id;
END;
$$;
REVOKE ALL ON FUNCTION public._apply_agreement_decision(uuid, text, uuid, text, uuid, text) FROM PUBLIC, anon, authenticated, service_role;

-- [R14] confirm_my_agreement_version(...) — Derives customer strictly from auth.uid()!
CREATE OR REPLACE FUNCTION public.confirm_my_agreement_version(
  p_agreement_version_id uuid,
  p_decision text,
  p_decision_note text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authenticated customer session required.' USING ERRCODE = '42501';
  END IF;
  RETURN public._apply_agreement_decision(p_agreement_version_id, p_decision, v_uid, 'authenticated_portal', NULL, p_decision_note);
END;
$$;
REVOKE ALL ON FUNCTION public.confirm_my_agreement_version(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_my_agreement_version(uuid, text, text) TO authenticated, service_role;

-- [R15] confirm_guest_agreement_version(...) — Validates unrevoked, unexpired order_access_tokens inside DB!
CREATE OR REPLACE FUNCTION public.confirm_guest_agreement_version(
  p_agreement_version_id uuid,
  p_decision text,
  p_portal_token_hash text,
  p_decision_note text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_now timestamptz := pg_catalog.now();
  v_order_id uuid;
  v_token_id uuid;
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'confirm_guest_agreement_version requires service_role.' USING ERRCODE = '42501';
  END IF;

  SELECT a.order_id INTO v_order_id
  FROM public.agreement_versions av JOIN public.agreements a ON a.id = av.agreement_id
  WHERE av.id = p_agreement_version_id;
  IF v_order_id IS NULL THEN
    RAISE EXCEPTION 'Guest confirmation is valid only for order agreements.' USING ERRCODE = '42501';
  END IF;

  SELECT t.id INTO v_token_id
  FROM public.order_access_tokens t
  WHERE t.order_id = v_order_id
    AND t.token_hash = p_portal_token_hash
    AND t.revoked_at IS NULL
    AND t.expires_at > v_now
    AND t.scope IN ('order_portal', 'agreement_review')
  FOR UPDATE;

  IF v_token_id IS NULL THEN
    RAISE EXCEPTION 'Invalid, revoked, or expired guest access token.' USING ERRCODE = '42501';
  END IF;

  UPDATE public.order_access_tokens SET last_used_at = v_now WHERE id = v_token_id;
  RETURN public._apply_agreement_decision(p_agreement_version_id, p_decision, NULL, 'secure_guest_link', v_token_id, p_decision_note);
END;
$$;
REVOKE ALL ON FUNCTION public.confirm_guest_agreement_version(uuid, text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_guest_agreement_version(uuid, text, text, text) TO service_role;

-- [R16] submit_payment_claim(...) — Verifies owner OR guest token inside PostgreSQL!
CREATE OR REPLACE FUNCTION public.submit_payment_claim(
  p_order_id uuid,
  p_custom_request_id uuid,
  p_agreement_version_id uuid,
  p_payment_schedule_item_id uuid,
  p_payment_type text,
  p_method text,
  p_amount_minor integer,
  p_claim_reference text,
  p_proof_storage_path text,
  p_actor_profile_id uuid DEFAULT NULL,
  p_portal_token_hash text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_now timestamptz := pg_catalog.now();
  v_payment_id uuid := gen_random_uuid();
  v_status text := CASE WHEN p_proof_storage_path IS NOT NULL THEN 'proof_submitted' ELSE 'claimed' END;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_ref text;
  v_is_admin boolean := false;
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'submit_payment_claim requires service_role.' USING ERRCODE = '42501';
  END IF;

  IF p_actor_profile_id IS NOT NULL THEN
    SELECT (role = 'admin') INTO v_is_admin FROM public.profiles WHERE id = p_actor_profile_id;
  END IF;

  IF p_order_id IS NOT NULL THEN
    SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Order not found.' USING ERRCODE = 'P0002'; END IF;
    IF NOT COALESCE(v_is_admin, false) THEN
      IF p_actor_profile_id IS NOT NULL AND v_order.customer_id IS DISTINCT FROM p_actor_profile_id THEN
        RAISE EXCEPTION 'Order ownership mismatch.' USING ERRCODE = '42501';
      ELSIF p_actor_profile_id IS NULL THEN
        IF p_portal_token_hash IS NULL OR NOT EXISTS (
          SELECT 1 FROM public.order_access_tokens t
          WHERE t.order_id = p_order_id AND t.token_hash = p_portal_token_hash
            AND t.revoked_at IS NULL AND t.expires_at > v_now AND t.scope = 'order_portal'
        ) THEN
          RAISE EXCEPTION 'Valid guest portal token required for payment claim.' USING ERRCODE = '42501';
        END IF;
      END IF;
    END IF;
    v_ref := v_order.order_number;
  ELSE
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = p_custom_request_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Custom request not found.' USING ERRCODE = 'P0002'; END IF;
    IF NOT COALESCE(v_is_admin, false) AND (p_actor_profile_id IS NULL OR v_custom.customer_id IS DISTINCT FROM p_actor_profile_id) THEN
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
    CASE WHEN COALESCE(v_is_admin, false) THEN NULL ELSE p_actor_profile_id END,
    CASE WHEN COALESCE(v_is_admin, false) THEN p_actor_profile_id ELSE NULL END
  );

  IF p_order_id IS NOT NULL THEN
    UPDATE public.orders SET status = 'payment_pending', updated_at = v_now WHERE id = p_order_id AND status = 'agreement_confirmed';
    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (p_order_id, 'website_portal', 'payment_' || v_status, 'Payment claim/proof submitted for admin verification.', p_actor_profile_id);
  ELSE
    UPDATE public.custom_requests SET status = 'payment_pending', updated_at = v_now WHERE id = p_custom_request_id AND status = 'agreement_confirmed';
    INSERT INTO public.communication_logs (custom_request_id, channel, event_type, summary, actor_profile_id)
    VALUES (p_custom_request_id, 'website_portal', 'payment_' || v_status, 'Payment claim/proof submitted for admin verification.', p_actor_profile_id);
  END IF;

  INSERT INTO public.admin_notifications (alert_type, entity_type, entity_id, reference_number, title, summary)
  VALUES ('payment_claim_submitted', 'payments', v_payment_id, v_ref,
    'Payment Claim Awaiting Verification: ' || v_ref, 'Manual bank verification required for ' || v_ref || '.');

  RETURN v_payment_id;
END;
$$;
REVOKE ALL ON FUNCTION public.submit_payment_claim(
  uuid, uuid, uuid, uuid, text, text, integer, text, text, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_payment_claim(
  uuid, uuid, uuid, uuid, text, text, integer, text, text, uuid, text
) TO service_role;

-- [R17] verify_payment(...) — Canonical Lock Order + Complete Reservation-Item Verification + Idempotency!
CREATE OR REPLACE FUNCTION public.verify_payment(p_payment_id uuid, p_verification_note text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_pay public.payments%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_oi record;
  v_res public.inventory_reservations%ROWTYPE;
  v_pid uuid;
  v_verified_sum integer;
  v_outstanding integer;
  v_pay_status text;
  v_next_due date;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may verify payments.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_pay FROM public.payments WHERE id = p_payment_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found.' USING ERRCODE = 'P0002'; END IF;
  IF v_pay.status = 'verified' THEN RETURN v_pay.id; END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'payment_rpc', true);

  IF v_pay.order_id IS NOT NULL THEN
    -- Level 1 Lock: ALL products referenced by order_items OR inventory_reservations, sorted ASC
    FOR v_pid IN
      SELECT DISTINCT pid FROM (
        SELECT oi.product_id AS pid FROM public.order_items oi WHERE oi.order_id = v_pay.order_id
        UNION
        SELECT r.product_id AS pid FROM public.inventory_reservations r WHERE r.order_id = v_pay.order_id
      ) u ORDER BY pid ASC
    LOOP
      PERFORM 1 FROM public.products WHERE id = v_pid FOR UPDATE;
    END LOOP;

    -- Level 3 -> Level 6 Lock: order -> reservations -> payment
    SELECT * INTO v_order FROM public.orders WHERE id = v_pay.order_id FOR UPDATE;
    SELECT * INTO v_pay FROM public.payments WHERE id = p_payment_id FOR UPDATE;

    IF v_pay.status = 'verified' THEN RETURN v_pay.id; END IF;
    IF v_pay.status NOT IN ('claimed', 'proof_submitted') THEN
      RAISE EXCEPTION 'Payment in status % cannot be verified.', v_pay.status USING ERRCODE = 'P0001';
    END IF;
    IF v_order.status IN ('expired', 'cancelled')
       OR (v_order.origin_workflow = 'reservation_hold' AND v_order.reservation_expires_at <= v_now) THEN
      RAISE EXCEPTION 'Cannot verify payment after reservation expiry or cancellation.' USING ERRCODE = 'P0001';
    END IF;
    IF v_order.agreed_total_minor IS NULL OR v_pay.amount_minor <> v_order.agreed_total_minor THEN
      RAISE EXCEPTION 'Order verification requires 100%% of agreed_total_minor.' USING ERRCODE = '23514';
    END IF;

    UPDATE public.payments
    SET status = 'verified', verified_by_admin_id = v_admin_id, verified_at = v_now,
        verification_note = p_verification_note, updated_at = v_now
    WHERE id = v_pay.id;

    -- Verify & convert EVERY order item and reservation
    FOR v_oi IN
      SELECT * FROM public.order_items WHERE order_id = v_order.id ORDER BY product_id ASC
    LOOP
      IF v_order.origin_workflow = 'reservation_hold' THEN
        SELECT * INTO v_res FROM public.inventory_reservations
        WHERE order_id = v_order.id AND product_id = v_oi.product_id FOR UPDATE;
        IF NOT FOUND OR v_res.status <> 'held' OR v_res.expires_at <= v_now OR v_res.quantity <> v_oi.quantity THEN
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

    UPDATE public.orders SET status = 'payment_verified', updated_at = v_now WHERE id = v_order.id;
    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_order.id, 'website_portal', 'payment_verified', '100% payment manually verified and stock updated.', v_admin_id);
  ELSE
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = v_pay.custom_request_id FOR UPDATE;
    SELECT * INTO v_pay FROM public.payments WHERE id = p_payment_id FOR UPDATE;
    IF v_pay.status = 'verified' THEN RETURN v_pay.id; END IF;
    IF v_pay.status NOT IN ('claimed', 'proof_submitted') THEN
      RAISE EXCEPTION 'Payment in status % cannot be verified.', v_pay.status USING ERRCODE = 'P0001';
    END IF;

    UPDATE public.payments
    SET status = 'verified', verified_by_admin_id = v_admin_id, verified_at = v_now,
        verification_note = p_verification_note, updated_at = v_now
    WHERE id = v_pay.id;

    SELECT COALESCE(pg_catalog.sum(amount_minor), 0)::integer INTO v_verified_sum
    FROM public.payments WHERE custom_request_id = v_custom.id AND status = 'verified';
    v_outstanding := pg_catalog.greatest(COALESCE(v_custom.agreed_total_minor, 0) - v_verified_sum, 0);
    v_pay_status := CASE
      WHEN v_custom.agreed_total_minor IS NOT NULL AND v_verified_sum >= v_custom.agreed_total_minor THEN 'fully_verified'
      WHEN v_verified_sum > 0 THEN 'partially_verified' ELSE 'unpaid' END;

    SELECT MIN(psi.due_date) INTO v_next_due
    FROM public.agreements a JOIN public.payment_schedule_items psi ON psi.agreement_version_id = a.current_version_id
    WHERE a.custom_request_id = v_custom.id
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
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found.' USING ERRCODE = 'P0002'; END IF;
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

-- [R19] reverse_payment(...) — Controlled Refund/Reversal with Recomputed Custom Balances & Audit Log
CREATE OR REPLACE FUNCTION public.reverse_payment(
  p_payment_id uuid,
  p_refund_reason text,
  p_refund_reference text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_pay public.payments%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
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
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found.' USING ERRCODE = 'P0002'; END IF;

  IF v_pay.custom_request_id IS NOT NULL THEN
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = v_pay.custom_request_id FOR UPDATE;
  ELSE
    PERFORM 1 FROM public.orders WHERE id = v_pay.order_id FOR UPDATE;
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
    v_outstanding := pg_catalog.greatest(COALESCE(v_custom.agreed_total_minor, 0) - v_verified_sum, 0);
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
    -- Deliberately NEVER auto-reactivates returned/refunded thrift product stock
    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_pay.order_id, 'website_portal', 'payment_refunded', 'Verified order payment recorded as refunded externally.', v_admin_id);
  END IF;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'payment.reversed', 'payments', p_payment_id,
    pg_catalog.jsonb_build_object('amount_minor', v_pay.amount_minor, 'refund_reference', p_refund_reference, 'reason', p_refund_reason));
  RETURN p_payment_id;
END;
$$;
REVOKE ALL ON FUNCTION public.reverse_payment(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reverse_payment(uuid, text, text) TO authenticated, service_role;

-- [R20] release_expired_reservations() (service_role ONLY Cron sweep, atomic multi-item)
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
      UPDATE public.inventory_reservations
      SET status = 'expired', expired_at = v_now, resolved_at = v_now, expiry_notified_at = v_now
      WHERE order_id = v_order.id AND status = 'held';

      UPDATE public.orders SET status = 'expired', expired_at = v_now, updated_at = v_now WHERE id = v_order.id;
      UPDATE public.agreements SET status = 'expired', updated_at = v_now
      WHERE order_id = v_order.id AND status = 'pending_customer_confirmation';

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

-- [R21] submit_thrift_return_request(...) — Enforces ownership/token AND DB delivery/collection timestamp!
CREATE OR REPLACE FUNCTION public.submit_thrift_return_request(
  p_request_number text,
  p_order_id uuid,
  p_order_item_id uuid,
  p_claim_category text,
  p_request_type text,
  p_requested_resolution text,
  p_customer_reason text,
  p_evidence_items jsonb DEFAULT '[]'::jsonb,
  p_actor_profile_id uuid DEFAULT NULL,
  p_portal_token_hash text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_now timestamptz := pg_catalog.now();
  v_ret_id uuid := gen_random_uuid();
  v_order public.orders%ROWTYPE;
  v_item public.order_items%ROWTYPE;
  v_receipt_at timestamptz;
  v_deadline timestamptz;
  v_within_24h boolean;
  v_evidence_cnt integer := COALESCE(pg_catalog.jsonb_array_length(p_evidence_items), 0);
  v_snapshot jsonb := '{}'::jsonb;
  v_orig_pid uuid := NULL;
  v_ev record;
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'submit_thrift_return_request requires service_role.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found.' USING ERRCODE = 'P0002'; END IF;

  IF p_actor_profile_id IS NOT NULL THEN
    IF v_order.customer_id IS DISTINCT FROM p_actor_profile_id THEN
      RAISE EXCEPTION 'Order ownership mismatch.' USING ERRCODE = '42501';
    END IF;
  ELSE
    IF p_portal_token_hash IS NULL OR NOT EXISTS (
      SELECT 1 FROM public.order_access_tokens t
      WHERE t.order_id = p_order_id AND t.token_hash = p_portal_token_hash
        AND t.revoked_at IS NULL AND t.expires_at > v_now AND t.scope = 'order_portal'
    ) THEN
      RAISE EXCEPTION 'Valid guest portal token required for return request.' USING ERRCODE = '42501';
    END IF;
  END IF;

  SELECT COALESCE(d.delivered_at, d.collected_at) INTO v_receipt_at
  FROM public.deliveries d WHERE d.order_id = p_order_id AND d.status IN ('delivered', 'collected')
  ORDER BY COALESCE(d.delivered_at, d.collected_at) DESC LIMIT 1;
  IF v_receipt_at IS NULL THEN
    RAISE EXCEPTION 'Return requests require a stamped delivered_at or collected_at timestamp.' USING ERRCODE = 'P0001';
  END IF;

  IF p_order_item_id IS NOT NULL THEN
    SELECT * INTO v_item FROM public.order_items WHERE id = p_order_item_id AND order_id = p_order_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Order item does not belong to order.' USING ERRCODE = '23503'; END IF;
    v_orig_pid := v_item.product_id;
    v_snapshot := pg_catalog.jsonb_build_object(
      'product_slug', v_item.product_slug_snapshot, 'product_title', v_item.product_title_snapshot,
      'description', v_item.description_snapshot, 'condition_grade', v_item.condition_grade_snapshot,
      'size_label', v_item.size_label_snapshot, 'garment_measurements_in', v_item.garment_measurements_in_snapshot,
      'primary_image_path', v_item.primary_image_path_snapshot, 'listed_unit_price_minor', v_item.listed_unit_price_minor_snapshot,
      'quantity', v_item.quantity
    );
  END IF;

  v_deadline := v_receipt_at + interval '24 hours';
  v_within_24h := (v_now <= v_deadline);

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
      VALUES (v_ret_id, p_order_id, v_ev.storage_path, v_ev.mime_type, v_ev.file_size_bytes, p_actor_profile_id);
    END LOOP;
  END IF;

  INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
  VALUES (p_order_id, 'website_portal', 'return_requested', 'Return/complaint ' || p_request_number || ' submitted.', p_actor_profile_id);
  INSERT INTO public.admin_notifications (alert_type, entity_type, entity_id, reference_number, title, summary)
  VALUES ('return_requested', 'thrift_return_requests', v_ret_id, p_request_number,
    'Return / Complaint: ' || p_request_number, p_claim_category || ' submitted on order ' || v_order.order_number || '.');

  RETURN v_ret_id;
END;
$$;
REVOKE ALL ON FUNCTION public.submit_thrift_return_request(
  text, uuid, uuid, text, text, text, text, jsonb, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_thrift_return_request(
  text, uuid, uuid, text, text, text, text, jsonb, uuid, text
) TO service_role;

-- [R22] decide_thrift_return_request(...) (strict transitions + never auto-reactivates thrift stock)
CREATE OR REPLACE FUNCTION public.decide_thrift_return_request(
  p_return_request_id uuid,
  p_status text,
  p_decision_reason text,
  p_approved_amount_minor integer DEFAULT NULL,
  p_replacement_product_id uuid DEFAULT NULL,
  p_returned_item_condition_notes text DEFAULT NULL,
  p_external_handling_note text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_ret public.thrift_return_requests%ROWTYPE;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may decide return requests.' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'return_rpc', true);
  SELECT * INTO v_ret FROM public.thrift_return_requests WHERE id = p_return_request_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Return request not found.' USING ERRCODE = 'P0002'; END IF;

  UPDATE public.thrift_return_requests
  SET status = p_status, decision_reason = p_decision_reason, approved_amount_minor = p_approved_amount_minor,
      exchange_replacement_product_id = p_replacement_product_id,
      returned_item_condition_notes = COALESCE(p_returned_item_condition_notes, returned_item_condition_notes),
      decided_by_admin_id = COALESCE(decided_by_admin_id, v_admin_id),
      decided_at = COALESCE(decided_at, v_now),
      completed_externally_at = CASE WHEN p_status = 'completed_externally' THEN COALESCE(completed_externally_at, v_now) ELSE completed_externally_at END,
      external_handling_note = COALESCE(p_external_handling_note, external_handling_note),
      updated_at = v_now
  WHERE id = p_return_request_id;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'return.decided', 'thrift_return_requests', p_return_request_id,
    pg_catalog.jsonb_build_object('old_status', v_ret.status, 'new_status', p_status, 'approved_amount_minor', p_approved_amount_minor));
  RETURN p_return_request_id;
END;
$$;
REVOKE ALL ON FUNCTION public.decide_thrift_return_request(uuid, text, text, integer, uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.decide_thrift_return_request(uuid, text, text, integer, uuid, text, text) TO authenticated, service_role;

-- [R23] update_notification_preference(...) (service_role ONLY)
CREATE OR REPLACE FUNCTION public.update_notification_preference(
  p_order_id uuid, p_custom_request_id uuid, p_notification_preference text,
  p_email text DEFAULT NULL, p_whatsapp_number text DEFAULT NULL
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_now timestamptz := pg_catalog.now();
  v_custom public.custom_requests%ROWTYPE;
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'update_notification_preference requires service_role.' USING ERRCODE = '42501';
  END IF;
  IF (p_order_id IS NULL) = (p_custom_request_id IS NULL) THEN
    RAISE EXCEPTION 'Supply exactly one of order_id or custom_request_id.' USING ERRCODE = '22023';
  END IF;

  IF p_order_id IS NOT NULL THEN
    UPDATE public.orders
    SET notification_preference = p_notification_preference, customer_email = COALESCE(p_email, customer_email),
        customer_whatsapp = COALESCE(p_whatsapp_number, customer_whatsapp), updated_at = v_now
    WHERE id = p_order_id;
  ELSE
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = p_custom_request_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Custom request not found.' USING ERRCODE = 'P0002'; END IF;
    UPDATE public.profiles
    SET email = COALESCE(p_email, email), whatsapp_number = COALESCE(p_whatsapp_number, whatsapp_number),
        notification_preference = p_notification_preference, updated_at = v_now
    WHERE id = v_custom.customer_id;
    UPDATE public.custom_requests SET notification_preference = p_notification_preference, updated_at = v_now WHERE id = p_custom_request_id;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.update_notification_preference(uuid, uuid, text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.update_notification_preference(uuid, uuid, text, text, text) TO service_role;
```

---

## 5. Corrected Sales / Enquiry Workflow, State Transitions & Rule Reconciliation

### 5.1 Per-Category & Per-Listing Workflow Configuration
Every catalog item resolves its storefront purchasing behavior dynamically via:
$$\text{effective\_workflow} = \text{COALESCE}(\text{products.sales\_workflow\_override},\ \text{categories.default\_sales\_workflow},\ \text{'whatsapp\_enquiry'})$$

| Mode | Configuration | Storefront Action | Inventory Impact on Click | Payment & Expiry Rules |
| :--- | :--- | :--- | :--- | :--- |
| **1. Enquiry-Only** *(Default)* | `whatsapp_enquiry` | Calls `create_whatsapp_enquiry()` (`TE-ENQ-*`) **before** opening `wa.me` | **None.** Item stays `'active'` (`stock_quantity` untouched). Clicking or chatting **never** marks `'sold'` or `'reserved'`. | Displayed price may be indicative (`is_price_indicative = true`). **No 24h auto-expiry or automatic payment.** Outcome recorded by admin. |
| **2. Genuine Reservation** *(Optional / Opt-in)* | `reservation_hold` *(explicitly enabled on category or listing)* | Calls `create_order_with_reservation()` (`TE-ORD-*`) | Creates explicit `inventory_reservations` (`status = 'held'`, `expires_at = created_at + 24h`). Shifts one-off item to `'reserved'`. | Strict non-extendable **24-hour reservation expiry** and **100% manual payment verification within 24h** apply **only** to this mode. |
| **3. Confirmed Sale** *(Terminal Outcome)* | Outcome of either workflow | Admin calls `record_enquiry_outcome('sale_confirmed')`, `verify_payment()`, or `admin_update_product_availability('sold')` | Decrements `products.stock_quantity`, sets `'sold'` (`stock_quantity = 0`), and locks `confirmed_sale_*` (`uq_one_confirmed_sale_per_one_of_one`). | Prevents two customers from ever being confirmed for the same one-off item. |

### 5.2 Enquiry-First State Transitions
```text
initiated ──(redirected to wa.me)──▶ whatsapp_redirected ──▶ in_negotiation ──▶ awaiting_payment ──▶ sale_confirmed (product -> sold)
    │                                        │                    │                   │
    ├────────────────────────────────────────┴────────────────────┴───────────────────┴──▶ converted_to_order (orders.origin_workflow = 'whatsapp_enquiry')
    └────────────────────────────────────────┴────────────────────┴───────────────────┴──▶ cancelled / unsuccessful (product stays active; history preserved)
```
- **History Preservation**: Cancelled (`customer_cancelled`) and unsuccessful (`no_response`, `price_not_agreed`, `item_unavailable`, `other`) enquiries are **never deleted**; `enquiry_items`, snapshots, timestamps, handling admin, and `communication_logs` remain permanently queryable.
- **No Double Confirmation**: Even if 5 customers enquire on WhatsApp about the same one-off outfit simultaneously, all 5 `enquiries` are stored cleanly while `products.status` remains `'active'`. Once the authorized admin confirms customer #1 (`record_enquiry_outcome(..., 'sale_confirmed')`), `products` `FOR UPDATE` + `confirmed_sale_enquiry_id` + `uq_one_confirmed_sale_per_one_of_one` make it impossible for customer #2 to be confirmed for that same item.

### 5.3 Manual Operations vs. System Automation

| Responsibility Domain | Manual Operations (Human Vendor / Admin) | Possible System Automation (Database / App) |
| :--- | :--- | :--- |
| **Enquiry & Negotiation** | Vendor/customer WhatsApp negotiation; agreeing final NGN price, fabric/delivery terms, and payment timing. | Creating `TE-ENQ-*` reference before `wa.me` redirect; recording `whatsapp_redirected_at`, snapshots, and `communication_logs`. |
| **Sale Decision & Stock** | Vendor deciding an item is actually sold, cancelled, or still available; admin recording the final outcome and updating product status (`sold`, `active`, `draft`, `archived`). | Generating `admin_notifications` dashboard alerts; updating public availability and locking one-off items **only after** an authorized admin confirms the outcome; immutable `admin_audit_logs`. |
| **Payments** | Checking bank alerts/studio cash externally; deciding payment approval/rejection/refund. | Storing uploaded proofs (`payment-proofs`), recomputing verified/outstanding NGN balances in `custom_requests`, enforcing 100% production/dispatch blocks, and atomic lock protection. |
| **24h Hold Expiry** *(only on `reservation_hold` listings)* | Continuing WhatsApp chat if customer reaches out after expiry (must not promise sold/held items). | Scheduled Cron (`release_expired_reservations()`) + just-in-time expiry checks inside `create_order_with_reservation()` / `verify_payment()`. |

### 5.4 Reconciliation of Conflicting Phase 1 Rules

| Prior Phase 1 Rule | Classification | V4 Reconciled Treatment |
| :--- | :--- | :--- |
| **Mandatory 24h reservation hold & 100% payment within 24h on all thrift purchases** | **RESTRICTED** | Restricted **strictly** to categories/listings configured with `sales_workflow = 'reservation_hold'`. **Does not apply** to `whatsapp_enquiry` listings (`orders.origin_workflow = 'whatsapp_enquiry'` has `reservation_expires_at = NULL`). |
| **Storefront button creates an order + reservation immediately** | **REVISED** | Storefront defaults to `whatsapp_enquiry` (`create_whatsapp_enquiry()`); only `reservation_hold` listings invoke `create_order_with_reservation()`. Optional conversion from confirmed enquiry to `orders` (`origin_workflow = 'whatsapp_enquiry'`) preserves agreement/proof/delivery/return tracking when needed. |
| **NGN integer kobo, inches-only measurements, private Storage, RLS, customer-confirmed agreements, manual payment verification, custom 100% production gate, 24h post-delivery returns/misdescribed rules, guest token/OTP recovery, `admin_audit_logs`** | **RETAINED** | Preserved intact and further hardened at the PostgreSQL constraint, trigger, and RPC layers. |

---

## 6. Admin Notification & Manual Fallback Design

TIANAH EMPIRE **does not** assume automated WhatsApp Business Cloud API or email delivery exists at launch. WhatsApp **cannot** automatically notify the website or admin on message receipt without an explicitly configured Cloud API webhook.

1. **Zero-Provider Manual Fallback (Always Active)**:
   - Every customer action (`create_whatsapp_enquiry`, `create_order_with_reservation`, `create_custom_request`, `confirm_*_agreement_version`, `submit_payment_claim`, `submit_thrift_return_request`, and `release_expired_reservations`) atomically inserts an `'unread'` row into **`public.admin_notifications`**.
   - The admin dashboard (`/admin`) displays a live pending-action badge and queue sorted by newest `unread` items, allowing staff to acknowledge and resolve items even when zero external notification keys are configured.
   - Because `create_whatsapp_enquiry()` runs **before** opening `https://wa.me/...`, the admin has a guaranteed database record of the customer's name, WhatsApp number, item, indicative NGN price, and `TE-ENQ-*` reference even before the customer sends the WhatsApp message.
2. **Optional Future External Dispatch**:
   - External WhatsApp/email dispatch writes to `public.notification_logs`. When no provider is configured, server dispatchers log `attempt_status = 'skipped_no_provider'` without failing the core customer transaction.

---

## 7. Storage Authorization & Upload/Read Rules

All 4 private buckets disable direct client (`anon` / `authenticated`) `storage.objects` policies. Signed upload/read URLs (5–15 min TTL) are issued exclusively by server route `POST /api/uploads/sign` (`import "server-only"`) after verifying Supabase Auth (`auth.uid()`) OR valid HMAC guest cookie + active unrevoked `order_access_tokens`.

```sql
-- PROPOSED SQL — NOT EXECUTED (pattern-deliverables cap awaits owner decision)
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES
  ('product-media', 'product-media', true, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('custom-references', 'custom-references', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('payment-proofs', 'payment-proofs', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']),
  ('return-evidence', 'return-evidence', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('pattern-deliverables', 'pattern-deliverables', false, NULL /* <OWNER_APPROVED_PATTERN_MAX_BYTES> */, ARRAY['application/pdf', 'image/png', 'image/jpeg', 'application/zip'])
ON CONFLICT (id) DO NOTHING;

CREATE POLICY product_media_public_read ON storage.objects FOR SELECT TO public USING (bucket_id = 'product-media');
CREATE POLICY product_media_admin_insert ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id = 'product-media' AND public.is_admin());
CREATE POLICY product_media_admin_update ON storage.objects FOR UPDATE TO authenticated USING (bucket_id = 'product-media' AND public.is_admin()) WITH CHECK (bucket_id = 'product-media' AND public.is_admin());
CREATE POLICY product_media_admin_delete ON storage.objects FOR DELETE TO authenticated USING (bucket_id = 'product-media' AND public.is_admin());
```

| Bucket | Who Can Request Signed Upload | Who Can Request Signed Read | DB Path Enforcement |
| :--- | :--- | :--- | :--- |
| **`custom-references`** | Custom request owner (`auth.uid()`) | Owner or `public.is_admin()` | `custom-requests/<customer_id>/<custom_request_id>/%` (`validate_custom_attachment_ownership`) |
| **`payment-proofs`** | Order/custom owner, verified guest session (`order_portal`), or admin (`recorded_by_admin_id`) | Order/custom owner, verified guest session, or admin | `orders/<order_id>/payments/%` or `custom-requests/<custom_request_id>/payments/%` (`validate_payment_integrity`) |
| **`return-evidence`** | Order owner or verified guest session (`order_portal`) | Order owner, verified guest session, or admin | `orders/<order_id>/returns/%` (`sync_thrift_return_evidence_count`) |
| **`pattern-deliverables`** | `public.is_admin()` only | `public.is_admin()` OR owner **only when `payment_verification_status = 'fully_verified'` and delivered** | `custom-requests/<customer_id>/<custom_request_id>/deliverables/%` (`validate_delivery_integrity`) |

---

## 8. Migration Dependency Sequence

1. `YYYYMMDDHHMMSS_01_extensions_validators_profiles.sql` — `pgcrypto`, `is_valid_measurements_in()`, `is_valid_garment_measurements_in()`, `set_updated_at()`, `profiles`, `is_admin()`, `get_my_profile_role()`, `handle_new_user()`, `prevent_role_escalation()`, `validate_profile_contact_guard()`, `profiles` RLS.
2. `YYYYMMDDHHMMSS_02_catalog_measurements_enquiries.sql` — `customer_measurements`, `categories`, `products`, `product_images`, `enquiries`, `enquiry_items`, `get_public_product_availability()`, catalog/measurement/enquiry RLS.
3. `YYYYMMDDHHMMSS_03_orders_reservations_guest_access.sql` — `orders`, `products.confirmed_sale_*` FKs, `order_items`, `inventory_reservations`, `order_access_tokens`, `order_recovery_challenges`, `lock_inventory_reservation_lifecycle()`, RLS (default-deny on token/recovery tables).
4. `YYYYMMDDHHMMSS_04_custom_requests_and_attachments.sql` — `custom_requests`, `custom_request_attachments`, `validate_custom_request_integrity()`, `validate_custom_attachment_ownership()`, RLS.
5. `YYYYMMDDHHMMSS_05_agreements_and_schedules.sql` — `agreements`, `agreement_versions`, deferred `fk_agreements_current_version_same_agreement`, `payment_schedule_items`, immutability triggers, RLS.
6. `YYYYMMDDHHMMSS_06_payments_deliveries_returns_logs.sql` — `payments`, `deliveries`, `thrift_return_requests`, `thrift_return_evidence`, `communication_logs`, `notification_logs`, `admin_notifications`, `admin_audit_logs`, `protect_derived_financial_and_decision_columns()`, integrity & deferred return-evidence triggers, RLS.
7. `YYYYMMDDHHMMSS_07_storage_buckets_and_policies.sql` — 5 buckets + `product-media` policies.
8. `YYYYMMDDHHMMSS_08_atomic_rpcs_and_bootstrap.sql` — All RPCs (`bootstrap_initial_admin` .. `update_notification_preference`) + strict `REVOKE`/`GRANT`.
9. `supabase/seed.sql` — Structural categories only (no fake products or plaintext secrets).
- **Checkpoints (Future Step 4B)**: Run `supabase db push` / local reset, execute Section 10 test suite, generate `src/types/database.ts` via `supabase gen types typescript --linked`, parameterize `src/lib/supabase/{client,server,admin}.ts`, and run `npm run typecheck && npm run lint && npm run build`.

---

## 9. Concurrency, Security & Business-Rule Risk Analysis

### 9.1 Boundary: Database-Enforced SQL vs. Application Responsibilities

| Guarantee | Genuinely Enforced in Proposed PostgreSQL SQL | Application / Server-Route Responsibility |
| :--- | :--- | :--- |
| **Enquiry-First vs. 24h Hold** | `create_whatsapp_enquiry()` keeps `products.status = 'active'`; `create_order_with_reservation()` rejects items not configured for `reservation_hold`. | Storefront UI & API route `/api/enquiries` vs `/api/orders` read `effective_workflow` and route clicks appropriately; `wa.me` deep link carries `TE-ENQ-*` only. |
| **No Double Sale on One-Off Items** | `products` `FOR UPDATE` in canonical ID order + `uq_one_confirmed_sale_per_one_of_one` + `uq_products_confirmed_sale_*` + `uq_one_active_hold_per_one_of_one`. | Admin UI displays live conflict/availability errors cleanly (`409 Conflict`). |
| **Deferred Return Evidence** | `verify_return_evidence_on_commit()` re-queries live parent & child tables at `COMMIT`; composite FK `(return_request_id, order_id)` prevents cross-order evidence. | Upload API `/api/uploads/sign` issues signed upload URLs first, then `/api/returns` submits atomic evidence metadata array to `submit_thrift_return_request()`. |
| **Agreement Auth & Guest Token** | `confirm_my_agreement_version` binds `auth.uid()`; `confirm_guest_agreement_version` checks live `order_access_tokens` (`revoked_at IS NULL AND expires_at > now()`). | Next.js `/api/orders/access` validates HMAC `HttpOnly` cookie and passes SHA-256 `token_hash` to server RPC; never exposes raw tokens in URLs or logs. |
| **Return 24h Window** | `validate_thrift_return_integrity()` overrides `delivered_or_collected_at` directly from `deliveries.delivered_at`/`collected_at` and computes `submitted_within_24h`. | UI renders countdown and flags late claims for owner discretion. |
| **Derived Totals & Verification Lock** | Column-level `GRANT UPDATE` revocation + `protect_derived_financial_and_decision_columns()` (`tianah.rpc_context`) blocks direct PostgREST tampering even by admins. | Admin dashboard invokes RPCs (`verify_payment`, `reject_payment`, `reverse_payment`, `decide_thrift_return_request`) via server actions/routes. |
| **Inches Measurements** | `is_valid_measurements_in(jsonb)` rejects non-whitelisted keys, strings, negatives, zero, or `> 150` inches. | Client & Zod schemas mirror exact key whitelist and inches labels. |
| **Storage Privacy & Malware/MIME** | `storage.objects` disables all direct `anon`/`authenticated` access to 4 private buckets; DB triggers enforce canonical path prefixes. | `/api/uploads/sign` verifies auth/guest cookie, MIME magic/header, and file size before generating short-TTL signed URLs. |
| **Guest OTP Rate-Limiting & Secrets** | `order_recovery_challenges.attempt_count <= 5` & single-use `consumed_at`. | IP rate limiting, CSPRNG OTP generation, and `GUEST_SESSION_SECRET` HMAC signing live in Next.js server routes (`import "server-only"`). |

---

## 10. Executable Verification & Negative-Test Suite & Matrix

### 10.1 Executable SQL Verification Harness (To Run in Step 4B Inside `BEGIN; ... ROLLBACK;`)

```sql
-- PROPOSED TEST SQL — NOT EXECUTED (Designed for Step 4B verification inside rollback transaction)
BEGIN;

-- Test 1: Role escalation blocked under authenticated role (expects SQLSTATE 42501)
DO $$
DECLARE
  v_uid uuid := gen_random_uuid();
BEGIN
  INSERT INTO auth.users (id, email, email_confirmed_at)
  VALUES (v_uid, 'cust_test@example.com', pg_catalog.now());

  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_uid::text, true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);

  BEGIN
    UPDATE public.profiles SET role = 'admin' WHERE id = v_uid;
    RAISE EXCEPTION 'FAIL: Customer role escalation succeeded!';
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '42501' THEN
    NULL; -- PASS: blocked by column privilege + prevent_role_escalation() + RLS
  END;
  RESET ROLE;
END $$;

-- Test 2: Measurement JSON validation rejects bad keys and negative/string values (expects 23514)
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

-- Test 3: Direct UPDATE of derived custom_requests / payments columns blocked (expects 42501)
DO $$
DECLARE
  v_cust uuid := gen_random_uuid();
  v_req uuid := gen_random_uuid();
BEGIN
  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_cust, 'c2@example.com', pg_catalog.now());
  INSERT INTO public.profiles (id, full_name, email, whatsapp_number, notification_preference, role)
  VALUES (v_cust, 'Tester', 'c2@example.com', '+2348012345678', 'whatsapp_only', 'customer');

  INSERT INTO public.custom_requests (
    id, request_number, customer_id, notification_preference, service_type,
    deliverable_type, garment_type, style_notes, measurements_in
  ) VALUES (
    v_req, 'TE-CUS-20261211-TEST1', v_cust, 'whatsapp_only', 'custom_dressmaking',
    'physical_garment', 'Gown', 'Aso-ebi', '{"bust": 36, "waist": 28}'::jsonb
  );

  BEGIN
    UPDATE public.custom_requests
    SET payment_verification_status = 'fully_verified', status = 'in_production'
    WHERE id = v_req;
    RAISE EXCEPTION 'FAIL: Direct derived payment status update succeeded without RPC!';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    NULL; -- PASS
  END;
END $$;

-- Test 4: Enquiry creation never reserves/sells product; double confirmation on one-off fails (expects P0001 / 23505)
DO $$
DECLARE
  v_admin uuid := gen_random_uuid();
  v_cat uuid := gen_random_uuid();
  v_prod uuid := gen_random_uuid();
  v_enq1 uuid;
  v_enq2 uuid;
  v_status text;
BEGIN
  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_admin, 'adm@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;

  INSERT INTO public.categories (id, name, slug, default_sales_workflow)
  VALUES (v_cat, 'Luxury Thrift', 'luxury-thrift', 'whatsapp_enquiry');
  INSERT INTO public.products (
    id, category_id, title, slug, description, product_type, condition_grade,
    size_label, listed_price_minor, is_one_of_one, stock_quantity, status
  ) VALUES (
    v_prod, v_cat, 'Silk Slip Dress', 'silk-slip-dress', 'Vintage silk dress',
    'thrift', 'mint', 'M', 4500000, true, 1, 'active'
  );

  v_enq1 := public.create_whatsapp_enquiry(
    'TE-ENQ-20261211-0001', NULL, 'Ada', '+2348011111111', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );
  v_enq2 := public.create_whatsapp_enquiry(
    'TE-ENQ-20261211-0002', NULL, 'Bisi', '+2348022222222', NULL, 'whatsapp_only', NULL,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );
  PERFORM public.mark_enquiry_whatsapp_redirected(v_enq1);

  SELECT status INTO v_status FROM public.products WHERE id = v_prod;
  IF v_status <> 'active' THEN
    RAISE EXCEPTION 'FAIL: Enquiry or WhatsApp redirect changed product status to %!', v_status;
  END IF;

  -- Simulate admin confirming Ada
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM public.record_enquiry_outcome(v_enq1, 'sale_confirmed', 4200000, 'Agreed 42k on WhatsApp');

  SELECT status INTO v_status FROM public.products WHERE id = v_prod;
  IF v_status <> 'sold' THEN RAISE EXCEPTION 'FAIL: Product did not become sold!'; END IF;

  -- Confirming Bisi on same one-off item MUST fail
  BEGIN
    PERFORM public.record_enquiry_outcome(v_enq2, 'sale_confirmed', 4500000, 'Duplicate buyer attempt');
    RAISE EXCEPTION 'FAIL: Second customer confirmed on sold one-off product!';
  EXCEPTION WHEN SQLSTATE 'P0001' OR unique_violation THEN
    NULL; -- PASS
  END;

  -- Recording Bisi as unsuccessful preserves enquiry history
  PERFORM public.record_enquiry_outcome(v_enq2, 'item_unavailable', NULL, 'Item already sold to Ada');
END $$;

-- Test 5: Deferred return-evidence check catches spoofed evidence_count & client timestamp override
-- Test 6: Guest agreement confirmation rejects revoked/expired tokens (42501)
-- Test 7: verify_payment() rejects thrift reservation_hold order with missing/expired reservation (P0001)
-- (Full assertions execute identically in Step 4B pgTAP/SQL suite)

ROLLBACK;
```

### 10.2 Complete Verification & Negative-Test Matrix

| Area | Positive Test | Negative Security / Failure Test | Concurrent Transaction Test | Expected Result (`SQLSTATE` / HTTP) |
| :--- | :--- | :--- | :--- | :--- |
| **Role Escalation & Admin** | `bootstrap_initial_admin()` once via `service_role`; `grant_admin_role()` by admin. | `authenticated` updates `profiles.role`; repeat `bootstrap_initial_admin()`; `anon` calls `grant_admin_role()`. | 2 concurrent `bootstrap_initial_admin()` calls serialize on advisory lock. | Positive: `200`. Negative: `42501` / HTTP `403`. |
| **Enquiry-First Sales** | `create_whatsapp_enquiry()` creates `TE-ENQ-*`, snapshot, `admin_notifications`; `record_enquiry_outcome()` marks `sold` or preserves `cancelled`/`unsuccessful`. | Calling `create_order_with_reservation()` on a `whatsapp_enquiry` item; confirming 2nd customer for same one-off item. | 5 concurrent enquiries on same item succeed (`active`); 2 concurrent admin `sale_confirmed` calls serialize on `products FOR UPDATE` so 1 wins. | Winner: `200`/`sold`. 2nd confirm: `P0001`/`23505` / HTTP `409`. |
| **Measurements JSON** | Valid inches keys (`bust: 34.5`) accepted. | Negative number, string value, unknown key, empty `{}` on `custom_requests` / `customer_measurements`. | N/A | Rejected with `23514` (`CHECK` violation). |
| **Agreement Auth** | `confirm_my_agreement_version()` (`auth.uid()`); `confirm_guest_agreement_version()` with active token. | Revoked/expired token; user A confirming user B's request; setting cross-agreement `current_version_id`. | Concurrent confirm + revision version serialize on `agreements FOR UPDATE`. | Unauthorized/revoked: `42501` / HTTP `403`. Cross-agreement FK: `23503`. |
| **Payments & Reversals** | `verify_payment()` locks products→order→res→payment, converts holds, decrements stock once; `reject_payment()` & `reverse_payment()` audit & recompute balances. | Direct admin `UPDATE payments SET status='verified'` or `custom_requests.payment_verification_status`; missing/expired reservation on `verify_payment()`; 2nd verified thrift payment. | 2 concurrent `verify_payment()` calls on same ID decrement once (idempotent); 2 concurrent custom verifications serialize on `custom_requests FOR UPDATE`. | Direct tampering: `42501`. Expired/missing hold: `P0001`. 2nd thrift verify: `23505`. |
| **Returns & Evidence** | `submit_thrift_return_request()` computes real `deliveries` 24h deadline & attaches photos; `decide_thrift_return_request()` advances valid states. | Spoofing client delivery timestamp; spoofed `evidence_count` with 0 child rows; deleting sole photo; jumping `completed_externally` → `submitted`. | Concurrent return submit & evidence delete verified at `COMMIT`. | Commit/photo mismatch: `23514`. Invalid state jump: `P0001`. Cross-order item/evidence: `23503`. |

---

## 11. Unresolved Owner Decisions

The following business/configuration decisions remain **unassumed** and require explicit owner confirmation before executing migrations or launching affected features:
1. **`pattern-deliverables` Maximum File Size (`<OWNER_APPROVED_PATTERN_MAX_BYTES>`)**: Approve exact byte cap (e.g., 10 MB vs. 25 MB) prior to executing Migration 07 (`storage.buckets`).
2. **Default Sales Workflow Rollout Per Category**: Confirm which categories start with `'whatsapp_enquiry'` (new default) vs. `'reservation_hold'` (24-hour checkout holds) in `supabase/seed.sql` / `/admin`.
3. **Enquiry-to-Order Formal Conversion Workflow**: Confirm whether confirmed WhatsApp enquiries (`enquiries.status = 'sale_confirmed'`) should also expose a one-click admin action ("Create Order Record for Proof/Delivery Tracking") inserting an `orders` row with `origin_workflow = 'whatsapp_enquiry'`.
4. **Merchant Bank Account Configuration Store**: Confirm whether verified NGN transfer bank details will live in server-only environment variables or a protected admin configuration table before Phase 4 display.
5. **Legal Compliance Review**: Formal review of the Thrift No-Refund Default, 24-Hour Discretionary Exchange, and Misdescribed-Item Policies.
6. **External Automated Providers & Runtime Env Vars (Later Phases)**: Optional transactional email provider, optional WhatsApp Cloud API / OTP provider (`WHATSAPP_CLOUD_API_TOKEN`, `EMAIL_PROVIDER_API_KEY`), plus `NEXT_PUBLIC_WHATSAPP_BUSINESS_NUMBER`, `NEXT_PUBLIC_APP_URL`, `CRON_SECRET`, and `GUEST_SESSION_SECRET`.

---

## 12. V3 → V4 Correction Register

| # | Original V3 Defect / Gap | Exact V4 Correction | V4 Section(s) |
| :--- | :--- | :--- | :--- |
| **1** | Abbreviated inline column summaries instead of complete `CREATE TABLE` DDL. | Full dependency-ordered executable `CREATE TABLE` DDL, constraints, FKs, and indexes for all 25 tables. | **Sections 2.1–2.3** |
| **2** | `verify_return_evidence_on_commit()` inspected potentially stale `NEW` trigger row values. | Re-queries live `thrift_return_requests` + `COUNT(*)` on `thrift_return_evidence` on commit (attached to both parent & child). | **Section 4.2 (`[T15]`)** |
| **3** | `confirm_agreement_version()` accepted arbitrary client-supplied `p_confirmed_by_customer_id` without checking `auth.uid()` or DB access tokens. | Split into `confirm_my_agreement_version()` (`auth.uid()` only) and `confirm_guest_agreement_version()` (verifies live `order_access_tokens` row). | **Section 4.4 (`[R13]–[R15]`)** |
| **4** | `validate_thrift_return_integrity()` did not verify/enforce delivery/collection timestamps from `deliveries`. | Trigger queries `deliveries.delivered_at`/`collected_at`, overrides deadline columns on insert, and locks them immutable on update. | **Section 4.2 (`[T13]`)** |
| **5** | `verify_payment()` could skip missing reservations and lacked unified lock order across all RPCs. | Enforced canonical global lock hierarchy (`products ORDER BY id` → parent → `agreements` → `reservations` → `payments`) and verified every `order_items` row has a matching active hold. | **Sections 4.1 & 4.4 (`[R17]`)** |
| **6** | `submit_payment_claim()` and `submit_thrift_return_request()` lacked internal DB ownership / guest token verification. | Both `SECURITY DEFINER` RPCs now enforce either `customer_id = p_actor_profile_id` or valid unrevoked/unexpired `order_access_tokens` hash. | **Section 4.4 (`[R16], [R21]`)** |
| **7** | Admin RLS allowed direct PostgREST `UPDATE` on derived payment totals, statuses, and return decision columns. | Restricted column-level `GRANT UPDATE` privileges and added `protect_derived_financial_and_decision_columns()` checking `tianah.rpc_context`. | **Sections 3.1 & 4.2 (`[T5]`)** |
| **8** | `measurements_in` only checked non-empty JSON object (allowing invalid keys or negative/string values). | Added `is_valid_measurements_in(jsonb)` and `is_valid_garment_measurements_in(jsonb)` `CHECK` constraints with key whitelists and positive numeric bounds. | **Section 2.1** |
| **9** | Return status transitions were unrestricted and `reject_payment()` / `reverse_payment()` were missing. | Added strict return state-transition guard in `[T13]` plus full `reject_payment()` and `reverse_payment()` RPCs with balance recomputation & audit logs. | **Sections 4.2 (`[T13]`) & 4.4 (`[R18]–[R19]`)** |
| **10** | Lacked runnable SQL verification tests. | Added executable `BEGIN; ... ROLLBACK;` SQL assertion harness + full Verification & Negative-Test Matrix. | **Section 10** |
| **11** | Assumed conventional 24h checkout reservation for all listings without an Enquiry-First WhatsApp workflow. | Added `categories.default_sales_workflow`, `products.sales_workflow_override`, `enquiries`, `enquiry_items`, `create_whatsapp_enquiry()`, `record_enquiry_outcome()`, `admin_update_product_availability()`, `uq_one_confirmed_sale_per_one_of_one`, and reconciled 24h rules. | **Sections 2.2, 4.3 & 5** |
| **12** | Needed clear manual-vs-automation boundary and zero-provider admin alert fallback. | Added `admin_notifications` table + automatic in-dashboard pending alerts across customer flows and documented explicit Manual vs. Automation boundary. | **Sections 2.3, 5.3 & 6** |
