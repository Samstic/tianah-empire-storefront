# TIANAH EMPIRE — Phase 2, Step 4A: Database Migration Review & Implementation Plan (Version 7.1 — Targeted Post-Audit Corrections)

> **Document Status**: Phase 2, Step 4A V7.1 Targeted Correction Specification (Preserves V7 Architecture & Business Rules; **Awaiting Independent Review & Explicit Owner Approval**)  
> **Execution Status**: **PLANNING & DOCUMENTATION ONLY — ZERO MIGRATION FILES CREATED, ZERO SQL EXECUTED, ZERO SUPABASE CHANGES MADE, ZERO DEPLOYMENTS**  
> **Verification Boundary**: All SQL in this document is **PROPOSED SQL — NOT EXECUTED**. Conformance claims in Section 12 reflect static architectural and SQL review, **not** executed database test runs.  
> **Source of Truth**: `TIANAH_EMPIRE_ARCHITECTURE.md`, `docs/architecture.md`, `docs/database-schema.md`, `docs/security-and-rls.md`, `docs/workflows-and-migrations.md`, `docs/ai-coding-rules.md`, and owner V4–V7.1 corrections.  
> **Workspace Baseline**: Next.js `16.5.1`, React `19.3.1`, TypeScript `5.8.3` (`strict: true`), `@supabase/ssr` `0.12.7`, `@supabase/supabase-js` `2.120.0`, `server-only` `0.0.1`. Read-only Supabase probe verified (`200 OK`). No `supabase/` files or DB objects exist.

---

## 1. Executive Summary & Readiness Verdict

Version 7.1 applies targeted corrections to V7 while preserving TIANAH EMPIRE's approved architecture, **WhatsApp Enquiry-First default sales model**, optional **24-hour reservation holds**, **manual bank transfer verification**, **NGN integer kobo**, **inches-only measurements**, and **strict RLS & private Storage architecture**.

### Summary of V7 Baseline & V7.1 Targeted Corrections
1. **Refund vs. Sale-Reversal Lifecycle Separation *(V7.1 Correction)***:
   - `[R19] reverse_payment()` strictly records financial refunds: for thrift orders (`order_id IS NOT NULL`), it marks the verified payment `'refunded'`, rejects lingering unverified payment claims, cancels the order (`orders.status = 'cancelled'`) and active agreement (`agreements.status = 'cancelled'`), and cancels any un-dispatched `'pending'`/`'preparing'`/`'ready_for_pickup'` delivery—ensuring a refunded order never remains in a misleading payable or fulfilment-ready state.
   - `reverse_payment()` **never** automatically restores `products.stock_quantity`, resets `products.status = 'active'`, clears `confirmed_sale_*`, or alters `order_items`/`enquiry_items`—preserving manual administrator control over garment inspection and product reopening.
   - Item-level sale/inventory reversal (`[R9C] admin_reverse_enquiry_item_sale()` or `[R9] admin_update_product_availability(..., p_override_confirmed_sale => true)`) via `[R9-INTERNAL] _reverse_order_impact_for_item_locked()` executes as a separate authorized step after refund, reconciling affected items while preserving unaffected items in multi-item orders.
   - `Test 20` is updated to match this exact lifecycle across pre-refund blocking, post-refund state & guards, selective multi-item reversal, preserved unaffected items, and manual restock vs. `'draft'` hold control.
2. **Strict Enquiry Outcome Input Validation *(V7.1 Correction)***:
   - `[R8B] record_enquiry_outcome()` now validates `p_outcome_status` at entry (before lock acquisition or table mutation) against the exact six owner-approved outcomes (`'sale_confirmed'`, `'customer_cancelled'`, `'no_response'`, `'price_not_agreed'`, `'item_unavailable'`, `'other'`), rejecting `NULL`, unknown values, and derived-only statuses (`'partial_sale'`, `'converted_to_order'`, `'sale_reversed'`) with `SQLSTATE '22023'` and zero partial changes, verified by new executable `Test 22`.
3. **Reassessed Owner Decision Register *(V7.1 Correction)***:
   - Approves `pattern-deliverables` maximum file size at **`52428800` bytes (50 MiB)** with private access (`public = false`) in Migration `07` (`Step 4B.2`).
   - Reclassifies initial catalog category lists and category-level workflow overrides as non-blocking seed-data/catalog configuration decisions (`supabase/seed.sql`), preserving `'whatsapp_enquiry'` as the schema default workflow and inventing no categories or reservation policies.
4. **Preserved V7 Hardening**:
   - Retains V7 reservation workflow enforcement (`_create_whatsapp_enquiry_core()`, `[R8A]`, `[R8B]`), `_reverse_order_impact_for_item_locked()` converted-order reconciliation, strict payment schedule validation (`[R12]` + deferred `[T17]`), `[T11]` scoping, `[R17]` explicit null check, V6 blocker fixes, and V7 Tests 1–19 & 21.

### Readiness Verdict
- **Status**: **V7.1 TARGETED SPECIFICATION COMPLETE — AWAITING INDEPENDENT REVIEW & EXPLICIT OWNER APPROVAL**
- **Verification Status**: Static SQL & architectural audit completed; **zero SQL tests or migrations have been executed yet**.
- **Step 4B Gate**: Zero migration files, SQL executions, Storage mutations, or deployments will occur until independent review and explicit owner approval.

---

## 2. Complete Corrected Schema with Executable DDL (All 25 Tables)

### 2.1 Global Conventions, Inch Validators & Workflow Resolver

All tables reside in `public`, use `uuid DEFAULT gen_random_uuid()`, store NGN amounts as integer minor units (`*_minor integer`, `currency = 'NGN'`), and restrict body measurements exclusively to inches (`'in'`).

```sql
-- PROPOSED SQL — NOT EXECUTED

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

-- [R1] Validates anatomical body measurements strictly in inches (whitelisted keys, finite numbers 0 < v <= 150)
CREATE OR REPLACE FUNCTION public.is_valid_measurements_in(p_data jsonb)
RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, public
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

-- [R2] Validates flat garment measurements on catalog listings (allows '{}' OR whitelisted keys 0 < v <= 200 in)
CREATE OR REPLACE FUNCTION public.is_valid_garment_measurements_in(p_data jsonb)
RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, public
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
```

### 2.2 Dependency-Ordered Executable `CREATE TABLE` DDL (Tables 1–7: Profiles, Measurements, Catalog & Enquiries)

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

-- [2] public.customer_measurements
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

-- [3] public.categories (configurable sales workflow default)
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

-- Workflow resolution helper (explicit product override beats category default even when category_id IS NULL)
CREATE OR REPLACE FUNCTION public.resolve_product_sales_workflow(
  p_sales_workflow_override text,
  p_category_id uuid
)
RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE
  v_cat_default text;
BEGIN
  IF p_sales_workflow_override IS NOT NULL THEN
    RETURN p_sales_workflow_override;
  END IF;
  IF p_category_id IS NOT NULL THEN
    SELECT c.default_sales_workflow INTO v_cat_default FROM public.categories c WHERE c.id = p_category_id;
  END IF;
  RETURN COALESCE(v_cat_default, 'whatsapp_enquiry');
END;
$$;
REVOKE ALL ON FUNCTION public.resolve_product_sales_workflow(text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resolve_product_sales_workflow(text, uuid) TO anon, authenticated, service_role;

-- [4] public.products (non-unique confirmed_sale_* lookup indexes allow multi-item sales; strict sold/stock invariants)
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
  CONSTRAINT chk_products_sold_zero_stock CHECK (status <> 'sold' OR stock_quantity = 0),
  CONSTRAINT chk_products_active_reserved_stock CHECK (status NOT IN ('active', 'reserved') OR stock_quantity > 0),
  CONSTRAINT chk_products_confirmed_sale_xor CHECK (num_nonnulls(confirmed_sale_enquiry_id, confirmed_sale_order_id) <= 1),
  CONSTRAINT chk_products_confirmed_sale_one_of_one CHECK (
    (confirmed_sale_enquiry_id IS NULL AND confirmed_sale_order_id IS NULL)
    OR (is_one_of_one = true AND status = 'sold' AND stock_quantity = 0)
  )
);
CREATE INDEX idx_products_active_catalog ON public.products (category_id, created_at DESC) WHERE status = 'active';
CREATE INDEX idx_products_status ON public.products (status, updated_at DESC);
CREATE INDEX idx_products_confirmed_sale_enquiry ON public.products (confirmed_sale_enquiry_id) WHERE confirmed_sale_enquiry_id IS NOT NULL;
CREATE INDEX idx_products_confirmed_sale_order ON public.products (confirmed_sale_order_id) WHERE confirmed_sale_order_id IS NOT NULL;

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

-- [6] public.enquiries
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
      'initiated', 'whatsapp_redirected', 'in_negotiation', 'partially_resolved',
      'awaiting_payment', 'sale_confirmed', 'converted_to_order',
      'sale_reversed', 'cancelled', 'unsuccessful', 'closed'
    )),
  whatsapp_redirected_at timestamptz NULL,
  handled_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  outcome_status text NULL
    CHECK (outcome_status IS NULL OR outcome_status IN (
      'sale_confirmed', 'partial_sale', 'converted_to_order', 'sale_reversed',
      'customer_cancelled', 'no_response', 'price_not_agreed', 'item_unavailable', 'other'
    )),
  outcome_notes text NULL,
  outcome_recorded_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  outcome_recorded_at timestamptz NULL,
  converted_order_id uuid NULL,
  converted_at timestamptz NULL,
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
      outcome_status IN ('sale_confirmed', 'partial_sale')
      AND agreed_final_price_minor IS NOT NULL
      AND outcome_recorded_by_admin_id IS NOT NULL
      AND outcome_recorded_at IS NOT NULL
    )
  )
);
CREATE INDEX idx_enquiries_customer ON public.enquiries (customer_id, created_at DESC);
CREATE INDEX idx_enquiries_status ON public.enquiries (status, created_at DESC);
CREATE UNIQUE INDEX uq_enquiries_converted_order_id ON public.enquiries (converted_order_id) WHERE converted_order_id IS NOT NULL;

-- [7] public.enquiry_items (tracks workflow snapshot, item outcomes, conversion timestamp, & audited reversals)
CREATE TABLE public.enquiry_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  enquiry_id uuid NOT NULL REFERENCES public.enquiries(id) ON DELETE CASCADE,
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  product_slug_snapshot text NOT NULL,
  product_title_snapshot text NOT NULL,
  listed_price_minor_snapshot integer NOT NULL CHECK (listed_price_minor_snapshot > 0),
  is_price_indicative_snapshot boolean NOT NULL DEFAULT true,
  is_one_of_one_snapshot boolean NOT NULL,
  sales_workflow_snapshot text NOT NULL DEFAULT 'whatsapp_enquiry'
    CHECK (sales_workflow_snapshot IN ('whatsapp_enquiry', 'reservation_hold')),
  requested_quantity integer NOT NULL CHECK (requested_quantity > 0),
  item_outcome text NOT NULL DEFAULT 'pending'
    CHECK (item_outcome IN ('pending', 'confirmed_sold', 'reversed', 'cancelled', 'unsuccessful')),
  agreed_unit_price_minor integer NULL CHECK (agreed_unit_price_minor IS NULL OR agreed_unit_price_minor >= 0),
  agreed_line_total_minor integer NULL CHECK (agreed_line_total_minor IS NULL OR agreed_line_total_minor >= 0),
  outcome_notes text NULL,
  outcome_recorded_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  outcome_recorded_at timestamptz NULL,
  converted_to_order_at timestamptz NULL,
  sale_reversed_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  sale_reversed_at timestamptz NULL,
  sale_reversal_reason text NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT uq_enquiry_items_enquiry_product UNIQUE (enquiry_id, product_id),
  CONSTRAINT chk_enquiry_items_sold_price CHECK (
    item_outcome <> 'confirmed_sold'
    OR (agreed_line_total_minor IS NOT NULL AND outcome_recorded_by_admin_id IS NOT NULL AND outcome_recorded_at IS NOT NULL)
  ),
  CONSTRAINT chk_enquiry_items_reversed_meta CHECK (
    item_outcome <> 'reversed'
    OR (
      sale_reversed_by_admin_id IS NOT NULL
      AND sale_reversed_at IS NOT NULL
      AND pg_catalog.btrim(COALESCE(sale_reversal_reason, '')) <> ''
    )
  ),
  CONSTRAINT chk_enquiry_items_converted_state CHECK (
    converted_to_order_at IS NULL OR item_outcome IN ('confirmed_sold', 'reversed')
  )
);
CREATE INDEX idx_enquiry_items_product ON public.enquiry_items (product_id, item_outcome);
CREATE UNIQUE INDEX uq_one_confirmed_sale_per_one_of_one
  ON public.enquiry_items (product_id)
  WHERE item_outcome = 'confirmed_sold' AND is_one_of_one_snapshot = true;
```

### 2.3 Dependency-Ordered Executable `CREATE TABLE` DDL (Tables 8–25)

```sql
-- PROPOSED SQL — NOT EXECUTED

-- [8] public.orders (supports 24h reservation_hold orders AND converted whatsapp_enquiry orders)
CREATE TABLE public.orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_number text NOT NULL UNIQUE CHECK (order_number ~ '^TE-ORD-[0-9]{8}-[A-Z0-9]{4,8}$'),
  origin_workflow text NOT NULL DEFAULT 'reservation_hold'
    CHECK (origin_workflow IN ('reservation_hold', 'whatsapp_enquiry')),
  enquiry_id uuid NULL REFERENCES public.enquiries(id) ON DELETE RESTRICT,
  customer_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  customer_name text NOT NULL CHECK (pg_catalog.btrim(customer_name) <> ''),
  customer_email text NULL CHECK (customer_email IS NULL OR customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  customer_whatsapp text NOT NULL CHECK (customer_whatsapp ~ '^\+[1-9][0-9]{7,14}$'),
  notification_preference text NOT NULL CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both')),
  requested_fulfilment_preference text NOT NULL DEFAULT 'delivery' CHECK (requested_fulfilment_preference IN ('delivery', 'pickup')),
  delivery_address jsonb NULL CHECK (delivery_address IS NULL OR pg_catalog.jsonb_typeof(delivery_address) = 'object'),
  listed_subtotal_minor integer NOT NULL CHECK (listed_subtotal_minor >= 0),
  agreed_total_minor integer NULL CHECK (agreed_total_minor IS NULL OR agreed_total_minor >= 0),
  currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN'),
  inventory_allocated boolean NOT NULL DEFAULT false,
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
  CONSTRAINT chk_orders_positive_listed_when_active CHECK (
    status IN ('cancelled', 'expired') OR listed_subtotal_minor > 0
  ),
  CONSTRAINT chk_orders_origin_enquiry CHECK (
    (origin_workflow = 'reservation_hold' AND enquiry_id IS NULL)
    OR (origin_workflow = 'whatsapp_enquiry' AND enquiry_id IS NOT NULL)
  ),
  CONSTRAINT chk_orders_reservation_deadline CHECK (
    (origin_workflow = 'reservation_hold' AND reservation_expires_at = created_at + interval '24 hours')
    OR (origin_workflow = 'whatsapp_enquiry' AND reservation_expires_at IS NULL AND inventory_allocated = true)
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

ALTER TABLE public.enquiries
  ADD CONSTRAINT fk_enquiries_converted_order
    FOREIGN KEY (converted_order_id) REFERENCES public.orders(id) ON DELETE RESTRICT;

ALTER TABLE public.products
  ADD CONSTRAINT fk_products_confirmed_sale_enquiry
    FOREIGN KEY (confirmed_sale_enquiry_id) REFERENCES public.enquiries(id) ON DELETE SET NULL,
  ADD CONSTRAINT fk_products_confirmed_sale_order
    FOREIGN KEY (confirmed_sale_order_id) REFERENCES public.orders(id) ON DELETE SET NULL;

-- [9] public.order_items (supports item_status = 'reversed' for audited pre-payment reversals without history loss)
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
  agreed_unit_price_minor_snapshot integer NULL CHECK (agreed_unit_price_minor_snapshot IS NULL OR agreed_unit_price_minor_snapshot >= 0),
  agreed_line_total_minor_snapshot integer NULL CHECK (agreed_line_total_minor_snapshot IS NULL OR agreed_line_total_minor_snapshot >= 0),
  quantity integer NOT NULL CHECK (quantity > 0),
  listed_line_total_minor integer NOT NULL CHECK (listed_line_total_minor = listed_unit_price_minor_snapshot * quantity),
  item_status text NOT NULL DEFAULT 'active' CHECK (item_status IN ('active', 'reversed')),
  sale_reversed_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL,
  sale_reversed_at timestamptz NULL,
  sale_reversal_reason text NULL,
  CONSTRAINT uq_order_items_order_product UNIQUE (order_id, product_id),
  CONSTRAINT uq_order_items_id_order UNIQUE (id, order_id),
  CONSTRAINT chk_order_items_reversed_meta CHECK (
    item_status <> 'reversed'
    OR (
      sale_reversed_by_admin_id IS NOT NULL
      AND sale_reversed_at IS NOT NULL
      AND pg_catalog.btrim(COALESCE(sale_reversal_reason, '')) <> ''
    )
  )
);
CREATE INDEX idx_order_items_product ON public.order_items (product_id);
CREATE INDEX idx_order_items_order_active ON public.order_items (order_id) WHERE item_status = 'active';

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

-- [15] public.agreements & [16] public.agreement_versions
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
## 3. Full RLS Policies, Column-Level Grants & Revocations (All 25 Tables)

### 3.1 Security Principles
- **Default-Deny Baseline**: Every table revokes all privileges from `PUBLIC`, `anon`, and `authenticated` first, enables RLS (`ALTER TABLE ... ENABLE ROW LEVEL SECURITY`), and grants only minimal explicit table/column permissions.
- **`anon` Isolation**: `anon` policies exist solely on `categories`, `products`, and `product_images` (`TO anon`), and never invoke `public.is_admin()`.
- **Guest Access Isolation**: `order_access_tokens` and `order_recovery_challenges` have **zero** privileges and **zero** policies for `anon` or `authenticated`. Guest enquiries, guest orders, guest agreement confirmations, guest payment claims, guest return submissions, and guest notification preference updates execute exclusively through `service_role`-only RPCs after server/DB validation (`customer_id` locked to `NULL` on creation; `order_access_tokens` verified in PostgreSQL for portal actions).
- **Controlled Inventory & Financial Mutation Protection**:
  - Direct client `UPDATE` privileges on `products.status`, `products.stock_quantity`, `products.is_one_of_one`, `products.confirmed_sale_enquiry_id`, and `products.confirmed_sale_order_id` are **revoked** from `authenticated` (admins update availability strictly via `admin_update_product_availability()`, and sales/holds/reversals update inventory strictly via enquiry/reservation/payment RPCs).
  - Direct client `UPDATE` privileges on `payments`, `thrift_return_requests`, `agreements`, `agreement_versions`, `enquiries` (`converted_order_id`, `converted_at`, `outcome_status`), `enquiry_items`, `order_items`, and derived financial/status columns of `custom_requests` and `orders` are **revoked** and enforced by `protect_derived_financial_and_decision_columns()` checking `tianah.rpc_context`.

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

GRANT SELECT, INSERT, UPDATE, DELETE ON public.customer_measurements TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.categories, public.product_images TO authenticated;

GRANT SELECT, INSERT, DELETE ON public.products TO authenticated;
GRANT UPDATE (
  category_id, title, slug, description, product_type, condition_grade,
  size_label, garment_measurements_in, listed_price_minor, is_price_indicative,
  sales_workflow_override, published_at
) ON public.products TO authenticated;

GRANT SELECT ON public.enquiries, public.enquiry_items TO authenticated;
GRANT SELECT ON public.orders, public.order_items, public.inventory_reservations TO authenticated;
GRANT UPDATE (requested_fulfilment_preference, delivery_address, admin_notes, customer_notes) ON public.orders TO authenticated;

GRANT SELECT, INSERT ON public.custom_requests TO authenticated;
GRANT UPDATE (admin_notes, desired_date, fabric_notes) ON public.custom_requests TO authenticated;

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

-- [1] profiles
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

-- [4] products
CREATE POLICY products_select_anon ON public.products FOR SELECT TO anon
  USING (status IN ('active', 'reserved'));
CREATE POLICY products_select_authenticated ON public.products FOR SELECT TO authenticated
  USING (status IN ('active', 'reserved') OR public.is_admin());
CREATE POLICY products_admin_insert ON public.products FOR INSERT TO authenticated
  WITH CHECK (
    public.is_admin()
    AND status IN ('draft', 'active')
    AND confirmed_sale_enquiry_id IS NULL
    AND confirmed_sale_order_id IS NULL
  );
CREATE POLICY products_admin_update ON public.products FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());
CREATE POLICY products_admin_delete ON public.products FOR DELETE TO authenticated
  USING (public.is_admin() AND confirmed_sale_enquiry_id IS NULL AND confirmed_sale_order_id IS NULL);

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

-- [6] enquiries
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

-- [11] order_access_tokens -> DEFAULT DENY
-- [12] order_recovery_challenges -> DEFAULT DENY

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

-- [15] agreements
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

-- [18] payments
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

-- [20] thrift_return_requests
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

### 4.1 Globally Audited Lock Hierarchy & Privilege Discipline
To guarantee deadlock-free concurrency across every RPC and trigger, **all multi-table locking operations follow one strict ascending lock order**:

1. **`public.products`** (always sorted ascending by `id ASC` before `FOR UPDATE`)
2. **`public.profiles`** (sorted ascending by `id ASC`, when contact/role updates apply)
3. **Parent Workflow Record**: `public.enquiries` → `public.orders` / `public.custom_requests`
4. **`public.agreements`** → **`public.agreement_versions`**
5. **`public.inventory_reservations`** (always sorted `ORDER BY product_id ASC, id ASC`) → **`public.order_access_tokens`**
6. **`public.payments`** → **`public.deliveries`** → **`public.thrift_return_requests`**

All trigger functions revoke `EXECUTE` from `PUBLIC, anon, authenticated` and pin `SET search_path = pg_catalog, public`.

### 4.2 Complete Trigger Functions & `CREATE TRIGGER` Attachments (`[T1]`–`[T17]`)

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

-- [T3] prevent_role_escalation() (SECURITY INVOKER so current_user reflects actual invoking role)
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
-- Enforces controlled RPC mutations, guards order_items reversal columns, and prevents orphan 'reserved' products without active unexpired holds.
CREATE OR REPLACE FUNCTION public.protect_derived_financial_and_decision_columns()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public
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
```
```sql
-- PROPOSED SQL — NOT EXECUTED

-- [T11] validate_payment_integrity()
-- Enforces active confirmed agreement, current_version_id parity, parent ownership, full_upfront vs schedule checks,
-- and cumulative overpayment cap whenever status IN ('claimed', 'proof_submitted', 'verified'), while allowing valid 'rejected'/'refunded' transitions.
CREATE OR REPLACE FUNCTION public.validate_payment_integrity()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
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
  BEFORE INSERT OR UPDATE ON public.deliveries FOR EACH ROW EXECUTE FUNCTION public.validate_delivery_integrity();

-- [T13] validate_thrift_return_integrity()
CREATE OR REPLACE FUNCTION public.validate_thrift_return_integrity()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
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
  BEFORE INSERT OR UPDATE ON public.thrift_return_requests FOR EACH ROW EXECUTE FUNCTION public.validate_thrift_return_integrity();

-- [T14] sync_thrift_return_evidence_count() & [T15] verify_return_evidence_on_commit()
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
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public
AS $$
BEGIN
  RAISE EXCEPTION 'admin_audit_logs are append-only and immutable.' USING ERRCODE = '42501';
END;
$$;
REVOKE ALL ON FUNCTION public.enforce_admin_audit_immutability() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_admin_audit_logs_immutable
  BEFORE UPDATE OR DELETE ON public.admin_audit_logs FOR EACH ROW EXECUTE FUNCTION public.enforce_admin_audit_immutability();

-- [T17] verify_payment_schedule_on_commit() (DEFERRABLE INITIALLY DEFERRED commit guard for schedule integrity)
CREATE OR REPLACE FUNCTION public.verify_payment_schedule_on_commit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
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
```

---
### 4.3 Complete SQL Bodies — Helpers, Enquiries, Outcomes, Reversal, Inventory & Order Creation (Part A)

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
    public.resolve_product_sales_workflow(p.sales_workflow_override, p.category_id) AS effective_workflow,
    GREATEST(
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
  WHERE p.id = ANY(p_product_ids) AND p.status IN ('active', 'reserved');
$$;
REVOKE ALL ON FUNCTION public.get_public_product_availability(uuid[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_product_availability(uuid[]) TO anon, authenticated, service_role;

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
```
```sql
-- PROPOSED SQL — NOT EXECUTED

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
```
```sql
-- PROPOSED SQL — NOT EXECUTED

-- [R9-INTERNAL] _reverse_order_impact_for_item_locked(...)
-- Caller MUST already hold Level 1 (products FOR UPDATE) lock and have set tianah.rpc_context.
-- V7.1: Strictly separated from financial refund recording (reverse_payment() moves paid orders to 'cancelled').
--       Guards against unrefunded verified payments or active fulfilment, marks only the target order_item = 'reversed',
--       rejects pending claims, supersedes/preserves cancelled agreement state, and recomputes active item totals
--       while leaving unaffected items in multi-item orders intact.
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
```
```sql
-- PROPOSED SQL — NOT EXECUTED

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
```

---
### 4.4 Complete SQL Bodies — Agreement, Payment, Expiry, Return & Notification RPCs (Part B)

```sql
-- PROPOSED SQL — NOT EXECUTED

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
```
```sql
-- PROPOSED SQL — NOT EXECUTED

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

-- [R18] reject_payment(...) & [R19] reverse_payment(...)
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
```

---

## 5. Corrected Sales / Enquiry Workflow, Partial Outcomes, Conversion, Reversal & Resale

### 5.1 Per-Category & Per-Listing Workflow Configuration
Every catalog item resolves its storefront purchasing behavior dynamically via `public.resolve_product_sales_workflow(products.sales_workflow_override, products.category_id)`:
$$\text{effective\_workflow} = \text{COALESCE}(\text{products.sales\_workflow\_override},\ \text{categories.default\_sales\_workflow},\ \text{'whatsapp\_enquiry'})$$
Even when `products.category_id IS NULL`, an explicit `products.sales_workflow_override = 'reservation_hold'` is strictly honored.

| Mode | Configuration | Storefront Action | Inventory & Hold Rules | Payment & Expiry Rules |
| :--- | :--- | :--- | :--- | :--- |
| **1. Enquiry-Only** *(Default)* | `whatsapp_enquiry` | Registered users call `create_my_whatsapp_enquiry()` (`auth.uid()`); guests call `create_guest_whatsapp_enquiry()` (`customer_id = NULL`) **before** `wa.me`. `_create_whatsapp_enquiry_core()` strictly **rejects** any product whose effective workflow is `'reservation_hold'`. | **No hold created**; item stays `'active'`. Enquiries and sale confirmations are **blocked** if an active unexpired `inventory_reservations` hold leaves insufficient unreserved stock, OR if the product/category workflow subsequently shifted to `'reservation_hold'`. | Displayed price may be indicative (`is_price_indicative = true`). **No 24h auto-expiry or automatic payment.** Outcome recorded by admin (bulk or item-by-item). |
| **2. Genuine Reservation** *(Optional / Opt-in)* | `reservation_hold` *(category or product override, incl. uncategorized)* | Registered users call `create_my_order_with_reservation()`; guests call `create_guest_order_with_reservation()`. Direct WhatsApp enquiries on these items are blocked (`P0001`). | Atomically creates `inventory_reservations` (`status = 'held'`, `expires_at = created_at + 24h`) and shifts one-off item to `'reserved'`. Manual `status = 'reserved'` without an active unexpired hold is blocked (`[T5]` & `[R9]`). | Strict non-extendable **24-hour reservation expiry** and **100% manual payment verification within 24h** apply **only** to this mode. |
| **3. Confirmed Sale, Financial Refund & Audited Reversal** | Outcome / Post-Sale Lifecycle | Admin calls `record_enquiry_item_outcomes()`, `record_enquiry_outcome('sale_confirmed')`, or `verify_payment()`. Financial refunds call `reverse_payment()`. Inventory/sale reversals call `admin_reverse_enquiry_item_sale()` or `admin_update_product_availability(..., p_override_confirmed_sale => true)`. | Multiple products can belong to one enquiry or order (`idx_products_confirmed_sale_*`). Confirmed one-off sales block duplicate active sales (`uq_one_confirmed_sale_per_one_of_one`). `reverse_payment()` strictly records the financial refund and closes payable/pre-dispatch order state without auto-restocking products or auto-reversing unaffected items; inventory reopening remains an explicit second admin step. | Separates financial refund accounting from physical garment inspection/restocking, guarantees refunded orders cannot accept new claims or pre-dispatch fulfilment, and preserves per-item audit trails and multi-item isolation. |

### 5.2 Multi-Item Partial Outcomes, Refund vs. Sale-Reversal Separation & Order Reconciliation

```text
initiated ──(wa.me)──▶ whatsapp_redirected ──▶ in_negotiation / awaiting_payment
   │                          │
   │   [Workflow shifted to reservation_hold after enquiry opened]
   │   ├─▶ sale confirmation BLOCKED (P0001); pending items can close as cancelled / unsuccessful
   │
   │   [Some items resolved as confirmed_sold (while workflow = whatsapp_enquiry), >=1 pending]
   ├──▶ partially_resolved ──(optional conversion of sold items only)──▶ partially_resolved (converted_order_id IS NOT NULL)
   │        │                                                                 │
   │        │                                  [Remaining pending items cancelled/unsuccessful]
   │        └──(all remaining resolved)──▶ sale_confirmed ──▶ converted_to_order ◀──────┘
   │                                            │
   │   [Unpaid converted order: direct pre-payment reversal via _reverse_order_impact_for_item_locked()]
   │   ├─ Partial reversal (active order_items > 0): target order_item='reversed' (others untouched), pending claims='rejected',
   │   │  agreement='superseded', orders totals recomputed, order='negotiating', target product restocked & resellable
   │   └─ Full reversal (active order_items = 0): order_items='reversed', pending claims='rejected',
   │      agreement='cancelled', orders.status='cancelled', products restocked & resellable
   │
   │   [Paid converted order: 2-step Refund -> Manual Inspection -> Selective Item Reversal]
   │   ├─ Step 1 — Financial Refund via [R19] reverse_payment():
   │   │  payments='refunded', lingering claims='rejected', pending agreement_versions='superseded',
   │   │  agreements='cancelled', orders='cancelled', pre-dispatch deliveries='cancelled'.
   │   │  (products stay 'sold'/stock=0, order_items stay 'active', enquiry_items stay 'confirmed_sold'!)
   │   └─ Step 2 — Manual Admin Inspection & Selective Reversal ([R9C] / [R9]):
   │      Admin chooses target item(s) + p_restock ('active' vs 'draft'); reverses ONLY chosen order_items/enquiry_items,
   │      recomputes orders totals (order stays 'cancelled'), clears confirmed_sale_* on target product ONLY,
   │      and leaves unaffected multi-item products/items untouched.
   │
   └──(all cancelled / unsuccessful)──▶ cancelled / unsuccessful (product remains active; history preserved)
```

- **Mid-Flight Workflow Shifts**: `enquiry_items.sales_workflow_snapshot` preserves the workflow active when the enquiry was created. If the product/category later shifts to `'reservation_hold'`, both `[R8A]` and `[R8B]` block `'confirmed_sold'` (`P0001`) so the reservation requirement cannot be bypassed; admins cleanly close the item as `'cancelled'`/`'unsuccessful'` and direct the customer to the 24-hour reservation checkout.
- **Exact Sequence for Refunded Converted Enquiry Orders**:
  1. **Before Refund**: `admin_reverse_enquiry_item_sale()` and `admin_update_product_availability(..., p_override_confirmed_sale => true)` are strictly **blocked** (`P0001`) while any `'verified'` payment exists on the order.
  2. **Step 1 — Financial Refund (`reverse_payment()`)**: Marks the verified `payments` row `'refunded'`, transitions `orders.status` to `'cancelled'` and `agreements.status` to `'cancelled'`, supersedes any `'pending'` quote versions, rejects any lingering `'claimed'`/`'proof_submitted'` claims, cancels any pre-dispatch `deliveries` (`'pending'`, `'preparing'`, `'ready_for_pickup'` -> `'cancelled'`), and records `admin_audit_logs` (`'payment.reversed'`, `order_cancelled: true`, `inventory_restored: false`). **It deliberately does NOT restock products, clear `confirmed_sale_*`, or flip `order_items`/`enquiry_items`**, so post-delivery/returned goods await physical inspection and unaffected items in multi-item orders are untouched. Because `orders.status = 'cancelled'` and `agreements.status = 'cancelled'`, `[T11]`, `[T12]`, `[R13]`, and `[R17]` prevent the refunded order from accepting new payment claims, payment verifications, agreement confirmations, or pre-dispatch deliveries.
  3. **Step 2 — Manual Inspection & Selective Reversal (`admin_reverse_enquiry_item_sale()` or `admin_update_product_availability()`)**: Once an admin inspects the item(s), they invoke `[R9C]` (or `[R9]`) per specific `enquiry_item_id` / `product_id`, choosing `p_restock => true` (`'active'`) or `p_restock => false` (`'draft'`). `_reverse_order_impact_for_item_locked()` sees zero `'verified'` payments, flips only that item's `order_items.item_status` to `'reversed'` (leaving any unaffected multi-item rows intact), recomputes active `orders` totals while preserving `orders.status = 'cancelled'`, updates `enquiry_items` / `enquiries`, clears `products.confirmed_sale_*` on that product alone, and permits clean resale. Note: if a `deliveries` row already reached `'delivered'` or `'collected'`, `[R9C]` requires using `[R9] admin_update_product_availability(..., p_override_confirmed_sale => true)` (`p_allow_post_delivery_reopen = true`) so post-delivery returns go through deliberate manual inventory inspection.

### 5.3 Manual Operations vs. System Automation & Rule Reconciliation

| Prior Phase 1 Rule | Classification | V7.1 Reconciled Treatment |
| :--- | :--- | :--- |
| **Mandatory 24h reservation hold & 100% payment within 24h on all thrift purchases** | **RESTRICTED** | Applied **strictly** to `reservation_hold` items resolved via `resolve_product_sales_workflow()`. Enquiry RPCs strictly reject `'reservation_hold'` items at both enquiry creation and sale confirmation. |
| **Storefront button creates an order + reservation immediately** | **REVISED** | Storefront defaults to `whatsapp_enquiry` (`create_my_whatsapp_enquiry` / `create_guest_whatsapp_enquiry`); confirmed enquiries convert optionally 1:1 via `convert_confirmed_enquiry_to_order()`. |
| **24h returns, NGN minor units, inches-only measurements, RLS, private Storage, manual bank verification, 100% custom gate, guest tokens, schedules, audit logs** | **RETAINED & HARDENED** | Enforced with strict DB 24h deadline rejection (`[T13]`, `chk_returns_24h_eligibility`), return category↔decision integrity, payment-agreement active version & overpayment guards (`[T11]`, `[R17]`), payment schedule parity (`[R12]`, `[T17]`), reservation-status coupling (`[T5]`, `[R9]`), explicit `[R8B]` input whitelisting, and separated financial refund (`[R19]`) vs. manual item/inventory reversal (`[R9C]`/`[R9]`). |

---

## 6. Admin Notification & Manual Fallback Design

1. **Zero-Provider Manual Fallback (Always Active)**: Every customer action (`create_*_whatsapp_enquiry`, `create_*_order_with_reservation`, `create_custom_request`, `confirm_*_agreement_version`, `submit_*_payment_claim`, `submit_*_thrift_return_request`, `release_expired_reservations`) atomically inserts an `'unread'` row into `public.admin_notifications` so `/admin` functions cleanly with zero external WhatsApp/email credentials.
2. **Partial Enquiry & Reversal Notification Sync**: `admin_notifications` for `'new_enquiry'` stay active while `'pending'` items exist; automatic payment claim rejections and full order cancellations during sale reversal resolve stale `'payment_claim_submitted'` / `'orders'` notifications atomically.
3. **Out-of-Band Dispatch Logs**: `public.notification_logs` logs `skipped_no_provider` if external providers are absent without blocking DB commits.

---

## 7. Storage Authorization & Upload/Read Rules

All 4 private buckets disable direct client (`anon` / `authenticated`) `storage.objects` policies. Signed upload/read URLs (5–15 min TTL) are issued exclusively by `POST /api/uploads/sign` (`import "server-only"`) after verifying `auth.uid()` OR valid HMAC guest cookie + active unrevoked `order_access_tokens`.

```sql
-- PROPOSED SQL — NOT EXECUTED (Owner-approved B1 cap: pattern-deliverables = 52428800 bytes / 50 MiB, private)
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES
  ('product-media', 'product-media', true, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('custom-references', 'custom-references', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('payment-proofs', 'payment-proofs', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']),
  ('return-evidence', 'return-evidence', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('pattern-deliverables', 'pattern-deliverables', false, 52428800, ARRAY['application/pdf', 'image/png', 'image/jpeg', 'application/zip'])
ON CONFLICT (id) DO UPDATE
SET
  name = EXCLUDED.name,
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS product_media_public_read ON storage.objects;
CREATE POLICY product_media_public_read ON storage.objects FOR SELECT TO public USING (bucket_id = 'product-media');
DROP POLICY IF EXISTS product_media_admin_insert ON storage.objects;
CREATE POLICY product_media_admin_insert ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id = 'product-media' AND public.is_admin());
DROP POLICY IF EXISTS product_media_admin_update ON storage.objects;
CREATE POLICY product_media_admin_update ON storage.objects FOR UPDATE TO authenticated USING (bucket_id = 'product-media' AND public.is_admin()) WITH CHECK (bucket_id = 'product-media' AND public.is_admin());
DROP POLICY IF EXISTS product_media_admin_delete ON storage.objects;
CREATE POLICY product_media_admin_delete ON storage.objects FOR DELETE TO authenticated USING (bucket_id = 'product-media' AND public.is_admin());

-- Reusable post-upsert verification function: ensures existing buckets can never silently retain
-- incompatible settings and private buckets retain zero direct storage.objects policies.
CREATE OR REPLACE FUNCTION public.verify_storage_buckets_and_policies()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, storage
AS $$
DECLARE
  v_jwt_role text := NULLIF(
    COALESCE(
      NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), ''),
      NULLIF(pg_catalog.current_setting('request.jwt.claims', true), '')::jsonb ->> 'role'
    ),
    ''
  );
  v_expected record;
  v_actual record;
  v_dup_name_cnt integer;
  v_bad_policy_cnt integer;
  v_public_policy_cnt integer;
  v_unexpected_product_policy_cnt integer;
  v_storage_rls boolean;
BEGIN
  IF NOT (
    v_jwt_role = 'service_role'
    OR (v_jwt_role IS NULL AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'verify_storage_buckets_and_policies() requires service_role.'
      USING ERRCODE = '42501';
  END IF;

  SELECT c.relrowsecurity
  INTO v_storage_rls
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'storage'
    AND c.relname = 'objects';

  IF v_storage_rls IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'RLS must remain enabled on storage.objects.'
      USING ERRCODE = 'P0001';
  END IF;

  FOR v_expected IN
    SELECT *
    FROM (
      VALUES
        ('product-media'::text, true, 5242880::bigint, ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]),
        ('custom-references'::text, false, 5242880::bigint, ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]),
        ('payment-proofs'::text, false, 5242880::bigint, ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']::text[]),
        ('return-evidence'::text, false, 5242880::bigint, ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]),
        ('pattern-deliverables'::text, false, 52428800::bigint, ARRAY['application/pdf', 'image/png', 'image/jpeg', 'application/zip']::text[])
    ) AS t(id, req_public, req_limit, req_mimes)
  LOOP
    SELECT id, name, public, file_size_limit, allowed_mime_types
    INTO v_actual
    FROM storage.buckets
    WHERE id = v_expected.id;

    IF v_actual.id IS NULL
       OR v_actual.name IS DISTINCT FROM v_expected.id
       OR v_actual.public IS DISTINCT FROM v_expected.req_public
       OR v_actual.file_size_limit IS DISTINCT FROM v_expected.req_limit
       OR v_actual.allowed_mime_types IS DISTINCT FROM v_expected.req_mimes THEN
      RAISE EXCEPTION 'Storage bucket % has missing or incompatible configuration (public=%, limit=%, mimes=%).',
        v_expected.id, v_actual.public, v_actual.file_size_limit, v_actual.allowed_mime_types
        USING ERRCODE = 'P0001';
    END IF;
  END LOOP;

  SELECT pg_catalog.count(*)::integer
  INTO v_dup_name_cnt
  FROM storage.buckets
  WHERE name IN ('product-media', 'custom-references', 'payment-proofs', 'return-evidence', 'pattern-deliverables')
    AND id IS DISTINCT FROM name;

  IF v_dup_name_cnt > 0 THEN
    RAISE EXCEPTION 'Conflicting storage.buckets row detected with mismatched id/name.'
      USING ERRCODE = 'P0001';
  END IF;

  SELECT pg_catalog.count(*)::integer
  INTO v_bad_policy_cnt
  FROM pg_catalog.pg_policies
  WHERE schemaname = 'storage'
    AND tablename = 'objects'
    AND (
      qual ILIKE '%custom-references%' OR with_check ILIKE '%custom-references%'
      OR qual ILIKE '%payment-proofs%' OR with_check ILIKE '%payment-proofs%'
      OR qual ILIKE '%return-evidence%' OR with_check ILIKE '%return-evidence%'
      OR qual ILIKE '%pattern-deliverables%' OR with_check ILIKE '%pattern-deliverables%'
    );

  IF v_bad_policy_cnt > 0 THEN
    RAISE EXCEPTION 'Unexpected direct storage.objects policy detected on private buckets.'
      USING ERRCODE = 'P0001';
  END IF;

  SELECT pg_catalog.count(*)::integer
  INTO v_public_policy_cnt
  FROM pg_catalog.pg_policies
  WHERE schemaname = 'storage'
    AND tablename = 'objects'
    AND (
      (policyname = 'product_media_public_read' AND cmd = 'SELECT' AND qual ILIKE '%product-media%')
      OR (policyname = 'product_media_admin_insert' AND cmd = 'INSERT' AND with_check ILIKE '%product-media%' AND with_check ILIKE '%is_admin()%')
      OR (policyname = 'product_media_admin_update' AND cmd = 'UPDATE' AND qual ILIKE '%product-media%' AND qual ILIKE '%is_admin()%' AND with_check ILIKE '%product-media%' AND with_check ILIKE '%is_admin()%')
      OR (policyname = 'product_media_admin_delete' AND cmd = 'DELETE' AND qual ILIKE '%product-media%' AND qual ILIKE '%is_admin()%')
    );

  IF v_public_policy_cnt <> 4 THEN
    RAISE EXCEPTION 'Missing or altered product-media storage.objects policies (expected 4, found %).', v_public_policy_cnt
      USING ERRCODE = 'P0001';
  END IF;

  SELECT pg_catalog.count(*)::integer
  INTO v_unexpected_product_policy_cnt
  FROM pg_catalog.pg_policies
  WHERE schemaname = 'storage'
    AND tablename = 'objects'
    AND (qual ILIKE '%product-media%' OR with_check ILIKE '%product-media%')
    AND policyname NOT IN (
      'product_media_public_read',
      'product_media_admin_insert',
      'product_media_admin_update',
      'product_media_admin_delete'
    );

  IF v_unexpected_product_policy_cnt > 0 THEN
    RAISE EXCEPTION 'Unexpected extra storage.objects policy detected for product-media.'
      USING ERRCODE = 'P0001';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.verify_storage_buckets_and_policies() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_storage_buckets_and_policies() TO service_role;

DO $$
BEGIN
  PERFORM public.verify_storage_buckets_and_policies();
END $$;
```

| Bucket | Who Can Request Signed Upload | Who Can Request Signed Read | DB Path & RPC Enforcement |
| :--- | :--- | :--- | :--- |
| **`custom-references`** | Custom request owner (`auth.uid()`) | Owner or `public.is_admin()` | `custom-requests/<customer_id>/<custom_request_id>/%` (`validate_custom_attachment_ownership`) |
| **`payment-proofs`** | Order/custom owner (`submit_my_payment_claim`), verified guest session (`submit_guest_payment_claim`), or admin (`admin_record_payment_evidence`) | Owner, verified guest session, or admin | `orders/<order_id>/payments/%` or `custom-requests/<custom_request_id>/payments/%` (`validate_payment_integrity`) |
| **`return-evidence`** | Order owner (`submit_my_thrift_return_request`) or verified guest session (`submit_guest_thrift_return_request`) | Owner, verified guest session, or admin | `orders/<order_id>/returns/%` (`sync_thrift_return_evidence_count`) |
| **`pattern-deliverables`** | `public.is_admin()` only | `public.is_admin()` OR owner **only when `payment_verification_status = 'fully_verified'` and delivered** | `custom-requests/<customer_id>/<custom_request_id>/deliverables/%` (`validate_delivery_integrity`) |

---

## 8. Migration Dependency Sequence

1. `YYYYMMDDHHMMSS_01_extensions_validators_profiles.sql` — `pgcrypto`, `is_valid_measurements_in()`, `is_valid_garment_measurements_in()`, `set_updated_at()`, `profiles`, `is_admin()`, `get_my_profile_role()`, `handle_new_user()`, `prevent_role_escalation()`, `validate_profile_contact_guard()`, `profiles` RLS.
2. `YYYYMMDDHHMMSS_02_catalog_measurements_enquiries.sql` — `customer_measurements`, `categories`, `resolve_product_sales_workflow()`, `products`, `product_images`, `enquiries`, `enquiry_items` (`sales_workflow_snapshot`, `'reversed'`, `converted_to_order_at`, `sale_reversed_*`, `uq_one_confirmed_sale_per_one_of_one`), `get_public_product_availability()`, catalog/measurement/enquiry RLS + column-level `products` `UPDATE` revocations.
3. `YYYYMMDDHHMMSS_03_orders_reservations_guest_access.sql` — `orders` (`chk_orders_positive_listed_when_active`, `inventory_allocated`, `chk_orders_origin_enquiry`), `fk_enquiries_converted_order`, `products.confirmed_sale_*` FKs, `order_items` (`item_status`, `sale_reversed_*`, `idx_order_items_order_active`), `inventory_reservations`, `order_access_tokens`, `order_recovery_challenges`, `lock_inventory_reservation_lifecycle()`, RLS.
4. `YYYYMMDDHHMMSS_04_custom_requests_and_attachments.sql` — `custom_requests`, `custom_request_attachments`, `validate_custom_request_integrity()`, `validate_custom_attachment_ownership()`, RLS.
5. `YYYYMMDDHHMMSS_05_agreements_and_schedules.sql` — `agreements`, `agreement_versions`, deferred `fk_agreements_current_version_same_agreement`, `payment_schedule_items`, immutability triggers (`[T9]`, `[T10]`), deferred `[T17] verify_payment_schedule_on_commit()` triggers, RLS.
6. `YYYYMMDDHHMMSS_06_payments_deliveries_returns_logs.sql` — `payments`, `deliveries`, `thrift_return_requests` (`chk_returns_category_type_matrix`, `chk_returns_24h_eligibility`, `chk_returns_decision_resolution_rules`), `thrift_return_evidence`, `communication_logs`, `notification_logs`, `admin_notifications`, `admin_audit_logs`, `protect_derived_financial_and_decision_columns()`, integrity/audit & deferred return-evidence triggers, RLS.
7. `YYYYMMDDHHMMSS_07_storage_buckets_and_policies.sql` — 5 buckets (`ON CONFLICT (id) DO UPDATE`, `pattern-deliverables` private `52428800` bytes / 50 MiB), repeatable `product-media` policies, and `service_role`-guarded `verify_storage_buckets_and_policies()` invoked post-upsert.
8. `YYYYMMDDHHMMSS_08_atomic_rpcs_and_bootstrap.sql` — All internal helpers & split RPCs (`bootstrap_initial_admin` .. `update_guest_notification_preference`, including `_reverse_order_impact_for_item_locked`, `admin_reverse_enquiry_item_sale`, hardened `record_enquiry_outcome`, and separated `reverse_payment`) + strict `REVOKE`/`GRANT`.
9. `supabase/seed.sql` — Non-blocking initial category configuration (`S1`–`S2` in Section 11.2, preserving `'whatsapp_enquiry'` default; optional and deferrable after Migrations `01`–`08`, with zero fake products or plaintext secrets).
- **Checkpoints (Future Step 4B)**: Execute Section 10.1 verification suite (`Tests 1–25`) in rollback/test DB, run concurrency tests (Section 10.2), generate `src/types/database.ts`, wire `src/lib/supabase/{client,server,admin}.ts`, and run `npm run typecheck && npm run lint && npm run build`.

---

## 9. Concurrency, Security & Business-Rule Risk Analysis

### 9.1 Boundary: Database-Enforced SQL vs. Application Responsibilities

| Guarantee | Genuinely Enforced in Proposed PostgreSQL SQL | Application / Server-Route Responsibility |
| :--- | :--- | :--- |
| **Workflow Gate & Hold Integrity** | `resolve_product_sales_workflow()` handles `category_id IS NULL`; `_create_whatsapp_enquiry_core()`, `[R8A]`, and `[R8B]` reject `'reservation_hold'` items; `[R8B]` whitelists `p_outcome_status` before locking/mutation; `products FOR UPDATE` + `_sweep_expired_reservations_locked()` prevent held-item bypass; `[T5]` & `[R9]` reject orphan `'reserved'`. | Storefront reads live effective workflow/stock from `get_public_product_availability()`; `/admin` disables derived-only enquiry outcome labels. |
| **Multi-Item Sales, Refund & Reversal Separation** | `uq_one_confirmed_sale_per_one_of_one` locks one-off sales while preserving history on `'reversed'`; `[R19] reverse_payment()` records refunds and cancels orders/agreements/lingering claims/pre-dispatch deliveries without touching stock or unaffected items; `[R9-INTERNAL]` + `[R9C]`/`[R9]` require no verified payments and perform selective per-item reversal & manual restock (`'active'`/`'draft'`). | `/admin` guides admins through Step 1 Refund → Step 2 Inspection & Selective Item Reversal / Availability Update (`[R9C]` or `[R9]`). |
| **Payment-Agreement & Schedule Integrity** | `[R12]` + deferred `[T17]` forbid schedule items on `full_upfront`, require `>= 1` positive item summing to `total_agreed_minor` on staged plans; `[T11]` & `[R17]` require `agreements.status = 'confirmed'`, `current_version_id` parity, ownership match, and cumulative zero-overpayment, and block `'refunded'`/`'rejected'`/`'superseded'` claims or `'completed'`/`'cancelled'` orders. | Quote builder & payment UI validate schedules/amounts client-side and render bank proof upload forms. |
| **24h Returns & Access Security** | `[T13]`/`[R21]` enforce DB receipt timestamps & 24h eligibility (`P0001`), active `order_items.item_status = 'active'`, and `[R22]` category↔decision/refund caps; `auth.uid()` `*_my_*` & `service_role` DB-token `*_guest_*` isolate callers. | Portal & server routes issue guest cookies, handle signed uploads (`server-only`), and display 24h countdowns. |

---
## 10. Executable Verification, Negative-Test & Concurrency Suite

> **Execution Notice**: All SQL in Section 10.1 is **PROPOSED SQL — NOT EXECUTED**. Static DDL/trigger/RPC consistency has been reviewed at the specification level only; **no live PostgreSQL execution has been performed yet**. Section 10.1 is authored as an atomic rollback transaction (`BEGIN; ... ROLLBACK;`) to run in Step 4B against a provisioned test/staging database once migrations 01–08 are applied.

### 10.1 Complete Executable SQL Verification Suite (`BEGIN; ... ROLLBACK;` — Tests 1–25)

```sql
-- PROPOSED TEST SQL — NOT EXECUTED (Run in Step 4B test/staging database)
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
    RAISE EXCEPTION 'FAIL: Second customer confirmed on sold one-off product!';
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
    RAISE EXCEPTION 'FAIL: Competing WhatsApp enquiry bypassed active reservation hold!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  BEGIN
    PERFORM public.record_enquiry_outcome(v_enq_early, 'sale_confirmed', 2500000, 'Bypass hold attempt');
    RAISE EXCEPTION 'FAIL: Enquiry sale confirmation bypassed active reservation hold!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  PERFORM pg_catalog.set_config('tianah.rpc_context', 'reservation_rpc', true);
  UPDATE public.inventory_reservations SET created_at = pg_catalog.now() - interval '25 hours', expires_at = pg_catalog.now() - interval '1 hour'
  WHERE order_id = v_order_hold;
  UPDATE public.orders SET created_at = pg_catalog.now() - interval '25 hours', reservation_expires_at = pg_catalog.now() - interval '1 hour'
  WHERE id = v_order_hold;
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
    RAISE EXCEPTION 'FAIL: Duplicate enquiry-to-order conversion succeeded!';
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
    RAISE EXCEPTION 'FAIL: Late (>24h) general_exchange submission succeeded!';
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
BEGIN
  INSERT INTO auth.users (id, email, email_confirmed_at) VALUES (v_admin, 'adm_t9@example.com', pg_catalog.now());
  UPDATE public.profiles SET role = 'admin' WHERE id = v_admin;
  INSERT INTO public.categories (id, name, slug, default_sales_workflow) VALUES (v_cat, 'Tok T9', 'tok-t9', 'reservation_hold');
  INSERT INTO public.products (id, category_id, title, slug, description, product_type, condition_grade, size_label, listed_price_minor, is_one_of_one, stock_quantity, status)
  VALUES (v_prod, v_cat, 'Token Dress', 'token-dress-t9', 'Dress', 'thrift', 'mint', 'S', 2000000, true, 1, 'active');

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);

  v_ord := public.create_guest_order_with_reservation(
    'Halima', '+2348088888888', NULL, 'whatsapp_only', 'pickup', NULL, NULL,
    pg_catalog.now(), 'TE-ORD-20261211-T901', v_tok,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_prod, 'quantity', 1))
  );
  v_ver := public.record_agreement_version(v_ord, NULL, 'original', 2000000, 0, 0, 0, 'full_upfront', CURRENT_DATE, 'pickup', CURRENT_DATE + 1, 'Terms');

  UPDATE public.order_access_tokens SET revoked_at = pg_catalog.now() WHERE order_id = v_ord;
  BEGIN
    PERFORM public.confirm_guest_agreement_version(v_ver, 'confirmed', v_tok, NULL);
    RAISE EXCEPTION 'FAIL: Revoked guest token was accepted!';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  UPDATE public.order_access_tokens SET revoked_at = NULL WHERE order_id = v_ord;
  PERFORM public.confirm_guest_agreement_version(v_ver, 'confirmed', v_tok, NULL);
  v_pay := public.submit_guest_payment_claim(v_ord, v_ver, 'full', 'bank_transfer', 2000000, 'TRF-T9', NULL, v_tok);
  PERFORM public.verify_payment(v_pay, 'First verify');
  PERFORM public.verify_payment(v_pay, 'Idempotent retry');

  UPDATE public.inventory_reservations SET status = 'expired', expired_at = pg_catalog.now(), resolved_at = pg_catalog.now() WHERE order_id = v_ord;
  PERFORM pg_catalog.set_config('tianah.rpc_context', 'payment_rpc', true);
  UPDATE public.payments SET status = 'claimed', verified_by_admin_id = NULL, verified_at = NULL WHERE id = v_pay;
  PERFORM pg_catalog.set_config('tianah.rpc_context', '', true);
  BEGIN
    PERFORM public.verify_payment(v_pay, 'Post-expiry verify attempt');
    RAISE EXCEPTION 'FAIL: Verified payment on non-held reservation!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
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
    RAISE EXCEPTION 'FAIL: Manual status=reserved succeeded with zero active holds!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  PERFORM public.record_enquiry_outcome(v_enq, 'sale_confirmed', 2100000, 'Sold on WhatsApp');
  BEGIN
    PERFORM public.admin_update_product_availability(v_prod, 'active', 1, 'Try reopen without flag', false);
    RAISE EXCEPTION 'FAIL: Reopened confirmed sale without explicit override!';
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
    RAISE EXCEPTION 'FAIL: Null-category NULL override allowed reservation_hold!';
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
    RAISE EXCEPTION 'FAIL: Payment against unconfirmed agreement succeeded!';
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
    RAISE EXCEPTION 'FAIL: Payment against stale v1 succeeded while v2 is current!';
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
    RAISE EXCEPTION 'FAIL: Trigger [T5] allowed orphan products.status=reserved with zero active holds!';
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
    RAISE EXCEPTION 'FAIL: Guest enquiry accepted a reservation_hold product!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  -- 2. Authenticated WhatsApp enquiry MUST also reject reservation_hold product
  PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_cust::text, true);
  BEGIN
    PERFORM public.create_my_whatsapp_enquiry(
      'TE-ENQ-20261211-T171', 'Cust Hold', '+2348011119992', 'cust_t17@example.com', 'both', NULL,
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('product_id', v_p_hold, 'quantity', 1))
    );
    RAISE EXCEPTION 'FAIL: Authenticated enquiry accepted a reservation_hold product!';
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
    RAISE EXCEPTION 'FAIL: Item outcome bypassed reservation_hold shift!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  BEGIN
    PERFORM public.record_enquiry_outcome(v_enq, 'sale_confirmed', 2600000, 'Bypass workflow test');
    RAISE EXCEPTION 'FAIL: Enquiry outcome bypassed reservation_hold shift!';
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
    RAISE EXCEPTION 'FAIL: Rejected payment on reversed converted order was verified!';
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
    RAISE EXCEPTION 'FAIL: Claim against superseded agreement succeeded after partial reversal!';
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
    RAISE EXCEPTION 'FAIL: Reversed enquiry item on verified-paid converted order!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  BEGIN
    PERFORM public.admin_update_product_availability(v_p1, 'active', 1, 'Illegal reopen of verified-paid order', true);
    RAISE EXCEPTION 'FAIL: Reopened product on verified-paid converted order!';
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
    RAISE EXCEPTION 'FAIL: Re-verified a refunded payment!';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
  END;

  BEGIN
    PERFORM public.submit_guest_payment_claim(v_ord, v_ver, 'full', 'bank_transfer', 3500000, 'TRF-LATE', NULL, v_tok);
    RAISE EXCEPTION 'FAIL: Accepted new payment claim on cancelled/refunded order!';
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

  -- Insert an expired held reservation for v_p_expired & an over-held quantity on v_p_multi to exercise GREATEST(..., 0)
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
    RAISE EXCEPTION 'FAIL: T24 Migration 07 verifier did not reject pre-remediation misconfigured buckets!';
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
      RAISE EXCEPTION 'FAIL: T24 verifier accepted public=true on pattern-deliverables!';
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
      RAISE EXCEPTION 'FAIL: T24 verifier accepted non-50MiB limit on pattern-deliverables!';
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
      RAISE EXCEPTION 'FAIL: T24 verifier accepted altered MIME types on pattern-deliverables!';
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
      RAISE EXCEPTION 'FAIL: T24 verifier accepted bucket id/name mismatch!';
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
      RAISE EXCEPTION 'FAIL: T24 verifier accepted direct private-bucket storage.objects policy!';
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
      RAISE EXCEPTION 'FAIL: T24 verifier accepted missing product-media admin insert policy!';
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
```
### 10.2 Multi-Session Concurrency & Deadlock Test Specifications (Separate Multi-Connection CI / Step 4B Harness)

> **Scope Distinction**: Section 10.1 tests run inside **one serial PostgreSQL session** (`BEGIN; ... ROLLBACK;`) and therefore cannot simulate concurrent transactions waiting on row locks or race conditions. The following **multi-session** specifications are designed for parallel client connections (`pgTAP` / `Vitest` + `pg` workers) in Step 4B CI after Migrations 01–08 are deployed:

1. **Reservation Hold vs. Concurrent WhatsApp Enquiry & Sale Confirmation Race**:
   - **Actors**: Connection A executes `create_guest_order_with_reservation(P1)`; Connection B simultaneously runs `create_guest_whatsapp_enquiry(P1)`; Connection C runs `record_enquiry_outcome(E_existing, 'sale_confirmed')` for an earlier open enquiry referencing `P1`.
   - **Expected Locking & Outcome**: All three serialize on Level 1 (`SELECT ... FROM public.products WHERE id = P1 FOR UPDATE`). If A wins first, `P1.status` becomes `'reserved'` and an unexpired `'held'` row exists; B and C wake cleanly after A's commit and fail with `SQLSTATE 'P0001'`. If C commits `'sold'` first, A and B fail with `'P0001'`. Never double-allocates.
2. **Concurrent One-of-One Sale Confirmations (Dual Admin Approval)**:
   - **Actors**: Admin Session A confirms Enquiry E1 for one-off `P1`; Admin Session B concurrently confirms Enquiry E2 for `P1`.
   - **Expected Locking & Outcome**: Ordered Level 1 `products FOR UPDATE` serializes B behind A. A commits `P1.status = 'sold'`, `confirmed_sale_enquiry_id = E1`; B observes `status = 'sold'` / non-null `confirmed_sale_enquiry_id` and fails with `P0001` / `23505`.
3. **Concurrent Agreement Confirmation vs. New Quote Revision (Zero `40P01` AB/BA Deadlock)**:
   - **Actors**: Customer Session A executes `confirm_my_agreement_version(v1)`; Admin Session B simultaneously executes `record_agreement_version(...)` creating `v2`.
   - **Expected Locking & Outcome**: Both acquire Level 3 (`orders` / `custom_requests` `FOR UPDATE`) before Level 4 (`agreements` → `agreement_versions` `FOR UPDATE`). Whichever acquires Level 3 first completes cleanly; the second reads updated state without a `40P01` deadlock.
4. **Concurrent `verify_payment()` + `release_expired_reservations()` Sweep**:
   - **Actors**: Admin Session A runs `verify_payment(pay_id)` near the 24h boundary while Cron Session B runs `release_expired_reservations()`.
   - **Expected Locking & Outcome**: Both acquire Level 1 (`products` ordered by `id ASC`) before Level 3 (`orders`) and Level 5 (`inventory_reservations`). Exactly one transitions the reservation (`'converted'` vs `'expired'`) and product (`'sold'` vs `'active'`).
5. **Concurrent Converted-Order Item Reversal vs. Customer Payment Claim Submission**:
   - **Actors**: Admin Session A executes `admin_reverse_enquiry_item_sale(ei_1)` while Customer Session B concurrently calls `submit_guest_payment_claim(ord_1, v1, ...)`.
   - **Expected Locking & Outcome**: If A commits first, `orders.status` is `'negotiating'`/`'cancelled'` and `agreements.status` is `'superseded'`/`'cancelled'`; B blocks behind Level 3 `orders FOR UPDATE` and then fails in `[T11]`/`[R15]`. If B commits first, A acquires Level 6 `payments FOR UPDATE`, atomically rejects B's `'claimed'` row (`status = 'rejected'`), and reconciles order/agreement totals.
6. **Concurrent `bootstrap_initial_admin()` Invocation Race**:
   - **Actors**: Server Admin Worker A and Server Admin Worker B invoke `bootstrap_initial_admin()` concurrently using `service_role`.
   - **Expected Locking & Outcome**: Both serialize on `pg_advisory_xact_lock(hashtext('tianah_empire_bootstrap_initial_admin'))` and `FOR UPDATE OF p`. Winner commits `role = 'admin'` and inserts the single `'admin.bootstrapped'` audit row; loser wakes after A's commit, sees `profiles.role = 'admin'` / `'admin.bootstrapped'`, and fails cleanly with `SQLSTATE '42501'`, backed by `uq_admin_audit_logs_single_bootstrap` (`23505`).

---

### 10.3 Complete Verification & Negative-Test Matrix

| Area | Positive Verification (Expected Pass) | Negative Security / Failure Test | Expected Result (`SQLSTATE` / HTTP) |
| :--- | :--- | :--- | :--- |
| **Workflow Gate (V7)** | Category/product on `whatsapp_enquiry` allows enquiry & confirmation; `category_id IS NULL` + `reservation_hold` override works (`Tests 4, 13, 17`). | `create_guest_whatsapp_enquiry` / `create_my_whatsapp_enquiry` on `reservation_hold`; confirming sale after product shifts to `reservation_hold`; manual `'reserved'` without hold (`Tests 5, 10, 16, 17`). | Rejected: `P0001` / HTTP `409`. Zero orphan `'reserved'`. |
| **Enquiry Outcome Input Whitelist (V7.1)** | All 6 allowed inputs (`'sale_confirmed'`, `'customer_cancelled'`, `'no_response'`, `'price_not_agreed'`, `'item_unavailable'`, `'other'`) resolve expected statuses cleanly (`Test 22`). | `NULL`, unknown strings, derived-only statuses (`'partial_sale'`, `'converted_to_order'`, `'sale_reversed'`), or `'sale_confirmed'` with `NULL` price (`Test 22`). | Rejected upfront: `22023` with zero partial DB mutations. |
| **Multi-Item Sales & Resale** | Multiple one-off items confirmed in 1 enquiry/order; `admin_reverse_enquiry_item_sale()` preserves `'reversed'` trail & allows clean resale (`Tests 11, 12, 18, 20`). | Confirming already-sold one-off item; reopening confirmed sale without `p_override_confirmed_sale` (`Tests 4, 10`). | Positive: `200`. Guarded fail: `23505` / `P0001`. |
| **Refund & Reversal Lifecycle Separation (V7.1)** | `reverse_payment()` records `'refunded'`, cancels order/agreement/pre-dispatch deliveries without altering products or unaffected items; follow-up `[R9C]`/`[R9]` selectively reverses inspected items, preserves unaffected multi-item rows, keeps cancelled order status, and enables resale (`Tests 18, 19, 20`). | Reversing while `'verified'` payment or active delivery exists; re-verifying refunded payment; submitting new claim or delivery on refunded/cancelled order; verifying rejected claim; claiming against superseded agreement (`Tests 18, 19, 20`). | Blocked: `P0001` / `23514`. Succeeds cleanly after `reverse_payment()` + explicit admin item reversal. |
| **Partial Conversion** | Partial conversion links `converted_order_id` while staying `'partially_resolved'` for pending siblings, then becomes `'converted_to_order'` (`Test 7`). | Duplicate conversion (`uq_orders_enquiry_id`); confirming new items post-conversion (`Test 7`). | Blocked: `23505` / `P0001`. |
| **Payment-Agreement & Schedule (V7)** | Current confirmed version + matching parent + cumulative sum <= total; valid staged schedules sum exactly to `total_agreed_minor` (`Tests 14, 21`). | Non-empty schedule on `full_upfront`; empty schedule on staged plan; sum mismatch; dup/zero milestone; missing `[T17]` schedule rows; stale version; overpayment (`Tests 14, 21`). | Rejected: `23514` / `23505` / `P0001`. |
| **24h Returns & Decisions** | Inside 24h succeeds with deferred evidence; distinct replacement + condition notes succeeds (`Tests 8, 15`). | Outside 24h `general_exchange` / misdescribed claim; zero evidence at commit; invalid category↔decision; excess refund; missing notes (`Tests 8, 15`). | Rejected: `P0001` / `23514` (`check_violation`). |
| **Identity, Grants & Storage Guards** | `auth.uid()` `*_my_*` & `service_role` DB-token `*_guest_*`; measurement inches validator; `get_public_product_availability()` `GREATEST()` clamp & anon visibility; Storage bucket `ON CONFLICT DO UPDATE`, `verify_storage_buckets_and_policies()` & private isolation (`Tests 1, 2, 6, 9, 23, 24`). | Non-admin role escalation; invalid inch keys/negatives; direct derived column edit; revoked token; `authenticated` calling `*_guest_*`; sold item exposure; incompatible Storage bucket/policy settings (`Tests 1, 2, 3, 6, 9, 23, 24`). | Blocked: `42501` / `insufficient_privilege` / `check_violation` / `P0001`. |
| **Initial Admin Bootstrap Security (Option A)** | `service_role` 0-arg `bootstrap_initial_admin()` matches confirmed, non-deleted, non-anonymous, unbanned owner via `lower(btrim(email))`, promotes once (`WHERE id = v_target_id AND role = 'customer'`), records PII-free `'admin.bootstrapped'` audit entry (`Test 25`). | `anon`/`authenticated`/spoofed-JWT callers; unconfirmed, deleted, banned, anonymous, or `+alias` accounts; pre-existing admin; repeat invocation; duplicate `'admin.bootstrapped'` insert (`Test 25`). | Blocked: `42501` / `insufficient_privilege` / `P0002` / `P0001` / `23505`. Zero role/audit mutation on failure. |

---

## 11. Owner Decision Register (Reassessed for Step 4B Readiness)

No unresolved technical contradictions remain in the schema, triggers, RLS, or RPC logic. Remaining owner business/configuration decisions are strictly grouped by whether they gate creating a schema/bucket artifact versus catalog seeding or Phase 3+ app features:

### 11.1 Storage Bucket Configuration Decision (`07_storage_buckets_and_policies.sql`)

| # | Decision Item | Impacted Migration Artifact | Owner-Approved Resolution (Step 4B.2) |
| :--- | :--- | :--- | :--- |
| **B1** | **`pattern-deliverables` Maximum File Size** | `07_storage_buckets_and_policies.sql` (`storage.buckets.file_size_limit`) | **Approved**: `52428800` bytes (50 MiB), `public = false` (private), enforced via `ON CONFLICT (id) DO UPDATE` + post-upsert verification guard. |

### 11.2 Seed-Data & Catalog Configuration Decisions (Non-Blocking for Schema Migrations `01`–`08`)

These catalog/content decisions **do not block** schema tables, constraints, triggers, RLS policies, RPCs, or type generation in Migrations `01`–`08`. Products work even with `category_id IS NULL` (`resolve_product_sales_workflow()` defaults to `'whatsapp_enquiry'`), and initial categories or per-category workflow overrides can be confirmed and seeded independently in `supabase/seed.sql` or created via `/admin` at catalog setup:

| # | Decision Item | Target Artifact / Phase | Approved Default & Governance Rule |
| :--- | :--- | :--- | :--- |
| **S1** | **Owner-Supplied Initial Category List** | `supabase/seed.sql` or `/admin` Catalog Setup (Post-Schema) | Confirm exact category names and slugs defined by the brand owner (no categories are invented in schema migrations). |
| **S2** | **Optional Category-Level Workflow Overrides** | `public.categories.default_sales_workflow` | `'whatsapp_enquiry'` remains the strict default everywhere; only categories explicitly designated by the owner should opt in to `'reservation_hold'`. |

### 11.3 Later Application Feature & Production Launch Decisions (Post-Step 4B)

| # | Decision Item | Target Phase | Notes |
| :--- | :--- | :--- | :--- |
| **L1** | **Merchant Bank Transfer Account Display Mechanism** | Payment Claim UI / Admin Settings (Phase 3) | Decide whether NGN bank name, account number, and account name are served from server environment variables (`BANK_*`) or a future admin-managed configuration record. |
| **L2** | **Legal Sign-Off on Return / Exchange & Thrift Copy** | Storefront Terms & Checkout Checkbox (Phase 3) | Finalize customer-facing legal phrasing for Thrift No-Refund Default, 24-Hour Discretionary Exchange Eligibility, and Significantly-Different-from-Description Escalation. |
| **L3** | **External Notification Providers & Runtime Credentials** | Notifications & Production Cutover (Phases 3–4) | Choose Email provider (Resend/Postmark) & WhatsApp Cloud API setup; configure `WHATSAPP_CLOUD_API_TOKEN`, `EMAIL_PROVIDER_API_KEY`, `NEXT_PUBLIC_WHATSAPP_BUSINESS_NUMBER`, `NEXT_PUBLIC_APP_URL`, `CRON_SECRET`, and `GUEST_SESSION_SECRET` (note `/admin` operates via DB notifications even with zero external providers). |

---

## 12. V7 → V7.1 Change Register & Regression Verification Summary

### 12.1 V7 → V7.1 Change Register

| # | V7 Issue / Finding | Exact V7.1 Correction & Synchronized Behavior | V7.1 Section(s) |
| :--- | :--- | :--- | :--- |
| **1** | **V7 Test 20 asserted `orders.status = 'cancelled'` after `reverse_payment()` while V7 `reverse_payment()` left thrift orders at `'payment_verified'` / agreements `'confirmed'`, leaving refunded orders payable/fulfilable.** | Separated financial refund recording from inventory/item reversal cleanly: updated `public.deliveries` `status` check to include `'cancelled'`, updated `[T11]`/`[R13]`/`[R17]` terminal order status guards to also block `'completed'`, updated `[T12]` to permit `'payment_rpc'` transitions of `'pending'`/`'preparing'`/`'ready_for_pickup'` deliveries to `'cancelled'`, updated `[R19] reverse_payment()` to cancel the thrift order, cancel the active agreement, supersede pending versions, reject lingering claims, cancel pre-dispatch deliveries, resolve stale notifications, and log `inventory_restored: false`—while keeping `products`, `order_items`, `enquiry_items`, and `enquiries` untouched. | **Sections 2.2 (`[19]`), 4.2 (`[T11]`, `[T12]`), 4.4 (`[R13]`, `[R17]`, `[R19]`), 5.1–5.3, 9.1, 10.1 (`Test 20`), 10.3** |
| **2** | **`_reverse_order_impact_for_item_locked()` and `admin_reverse_enquiry_item_sale()` needed aligned handling after `reverse_payment()` moves a refunded order to `'cancelled'`, plus post-delivery inspection safety and accurate log summaries.** | Kept `[R9-INTERNAL]` blocking unrefunded `'verified'` payments and pre-receipt `'preparing'`/`'ready_for_pickup'`/`'dispatched'` deliveries; added `p_allow_post_delivery_reopen` (`false` for `[R9C]`, `true` for manual `[R9]` availability inspection); simplified `v_order.status` guard to `'payment_verified'`, `'in_fulfilment'`, `'dispatched'`, `'ready_for_pickup'`, `'completed'` so refunded `'cancelled'` orders permit Step 2 selective per-item reversal while keeping unaffected multi-item `order_items`/`enquiry_items`/`products` untouched and keeping `orders.status = 'cancelled'`; fixed `[R9-INTERNAL]` `communication_logs` message to report actual `v_new_order_status` & `v_new_agr_status`. | **Sections 4.3 (`[R9-INTERNAL]`, `[R9]`, `[R9C]`), 5.2, 10.1 (`Test 20`)** |
| **3** | **`record_enquiry_outcome()` (`[R8B]`) lacked upfront input whitelisting, allowing invalid/derived statuses like `'partial_sale'` or `NULL` to fall into the unsuccessful `ELSE` branch.** | Added immediate upfront validation in `[R8B]` (after `is_admin()`, before `set_config` and row locks) rejecting `NULL`, non-whitelisted, and derived-only (`'partial_sale'`, `'converted_to_order'`, `'sale_reversed'`) `p_outcome_status` values with `SQLSTATE '22023'`, plus upfront `'sale_confirmed'` price validation (`22023`), guaranteeing zero partial DB mutations. | **Sections 4.3 (`[R8B]`), 9.1, 10.1 (`Test 22`), 10.3** |
| **4** | **V7 Test 20 was single-item and ended right after `reverse_payment()`, leaving the full multi-item `verify_payment -> block -> reverse_payment -> post-refund guards -> selective item reversal -> resale` lifecycle untested.** | Rewrote `Test 20` on a 2-item converted enquiry order with pre-dispatch delivery: tests pre-refund block (`P0001`), `reverse_payment()` order/agreement/delivery cancellation + untouched inventory/items + post-refund claim/verify/delivery blocks, selective `[R9C]` reversal of `P1` only (preserving `P2` untouched, keeping order `'cancelled'`, audit logs, and clean resale of `P1`), and `[R9C]` reversal of `P2` with `p_restock => false`. Added `Test 22` covering all invalid & 6 valid `[R8B]` inputs. | **Section 10.1 (`Tests 20 & 22`), 10.3** |
| **5** | **Section 11 classified initial category lists & category-level workflow rules alongside pre-bucket schema migration blockers and included example category names.** | Reclassified `B1` (`pattern-deliverables` max bytes) alone in Section **11.1** (required before creating the bucket in Migration `07`), moved catalog categories & optional category workflow overrides to **11.2** as non-blocking seed/catalog decisions defaulting to `'whatsapp_enquiry'` without inventing category names or policies, and kept Phase 3+ app/launch decisions in **11.3**. | **Sections 8 (Items 7, 9), 11 (11.1–11.3)** |
| **6** | **Step 4B.2 SQL Migration Correction Pass: `pg_catalog.greatest(...)` is invalid in PostgreSQL (syntactic `GREATEST(...)` keyword, not a catalog function), and Storage `ON CONFLICT DO NOTHING` could silently preserve weaker pre-existing bucket settings.** | Replaced all 7 `pg_catalog.greatest(...)` calls with standard PostgreSQL `GREATEST(...)` across `[R3]`, `_create_whatsapp_enquiry_core()`, `[R8A]`, `[R8B]`, `[R13]`, `[R17]`, and `[R19]`; updated Section 7 / Migration `07` to resolve `B1` (`52428800` bytes / 50 MiB private), use `ON CONFLICT (id) DO UPDATE`, repeatable `DROP POLICY IF EXISTS` + `CREATE POLICY`, and an explicit post-upsert `DO $$` verification block asserting bucket settings, duplicate-name checks, and zero direct private-bucket policies; added `Test 23` (`get_public_product_availability()`) and `Test 24` (Storage conflict remediation & incompatible check) to Section 10.1 (`Tests 1–24`). | **Sections 1, 4.3 (`[R3]`, `[R6-CORE]`, `[R8A]`, `[R8B]`), 4.4 (`[R13]`, `[R17]`, `[R19]`), 7, 8, 10.1 (`Tests 23–24`), 10.3, 11.1, 12.1** |
| **7** | **Final Admin Bootstrap Security Correction (Owner-Approved Option A): Hardened `bootstrap_initial_admin()` (`[R4]`) against normalization edge cases, banned-account promotion, silent `LIMIT 1` ambiguity, JWT claim-format drift, and PII exposure while enforcing database-level one-time guarantees.** | Preserved the owner-approved verified-email bootstrap design without externalizing or changing the designated owner email; checked both `request.jwt.claim.role` and JSON `request.jwt.claims`; replaced `LIMIT 1` with deterministic `ORDER BY u.id ASC` + ambiguity guard (`P0001`), normalized `lower(btrim(email))`, excluded banned accounts (`banned_until`), enforced `role = 'customer'` eligibility on both check and `UPDATE`, added partial unique index `uq_admin_audit_logs_single_bootstrap`, stripped personal email PII from `'admin.bootstrapped'` `admin_audit_logs.changes`, and added isolated `Test 25` + concurrent Scenario 6 (`Tests 1–25`). | **Sections 4.3 (`[R4]`), 8, 10.1 (`Test 25`), 10.2 (`Scenario 6`), 10.3, 12.1–12.2** |
| **8** | **Test 24 Storage Migration Verification Correction (Step 4B.2): Inline `DO $$` verification in Migration `07` could not be directly invoked by `Test 24`, causing `Test 24` to duplicate a partial check instead of testing Migration `07`'s real verification logic.** | Extracted Migration `07`'s verification logic into reusable, `service_role`-secured `public.verify_storage_buckets_and_policies()` (verifying RLS on `storage.objects`, all 5 bucket settings including `52428800` bytes / private `pattern-deliverables`, `id`/`name` identity, zero private-bucket `storage.objects` policies, and exact `product-media` admin/public policy integrity); invoked it at the end of Migration `07`; and updated `Test 24` to call `verify_storage_buckets_and_policies()` directly across valid state, conflict remediation, and 6 isolated sub-block drift failures (`public`, `file_size_limit`, MIME types, `id/name`, leaked private policy, missing admin policy). | **Sections 7, 8, 10.1 (`Test 24`), 10.3, 12.1–12.2** |

### 12.2 V7.1 Regression Verification Summary *(Static Audit Only — Not Executed)*

All SQL blocks and tests in V7.1 remain **static, unexecuted specifications** pending Step 4B execution against an isolated PostgreSQL/Supabase instance:

- **Static Consistency Check Completed (Document Review Only)**:
  - Confirmed **V6 Blockers 1–3** remain intact (`uq_one_confirmed_sale_per_one_of_one` partial index + `idx_products_confirmed_sale_*` non-unique FK indexes for multi-item enquiries/orders and resale after reversal; `[T13]` + `chk_returns_24h_eligibility` 24-hour DB delivery/collection deadline enforcement; `[T11]`/`[R17]` active confirmed-agreement & cumulative zero-overpayment integrity).
  - Confirmed **V7 Tests 1–19 & 21** remain untouched and consistent with `[1]`–`[25]` DDL, `[T1]`–`[T17]` triggers, and `[R3]`–`[R23B]` RPCs (including `resolve_product_sales_workflow()`, `record_enquiry_item_outcomes()`, `record_agreement_version()` + `[T17]` schedule checks, and `admin_update_product_availability()`).
  - Confirmed **Payment Verification Blocks** on non-claimable states: `[R17] verify_payment()` strictly allows `'claimed'`/`'proof_submitted'`, rejecting `'refunded'`, `'rejected'`, and stale/superseded agreement claims (`P0001` / `23514`).
  - Confirmed **Multi-Item Isolation & Clean Resale**: Reversing one item via `[R9C]`/`[R9-INTERNAL]` marks only that item's `order_items.item_status = 'reversed'` and `enquiry_items.item_outcome = 'reversed'`, clears `confirmed_sale_*` only on that product, and leaves unaffected items `'active'`/`'confirmed_sold'`/`'sold'`.
  - Confirmed **PostgreSQL `GREATEST(...)`, Storage Verification Extraction & Bootstrap Security (Step 4B.2)**: Zero remaining `pg_catalog.greatest` references anywhere in `V7.1` or Migrations `01`–`08`; Migration `07` applies `52428800` bytes (50 MiB, private) via `ON CONFLICT (id) DO UPDATE` and executes `public.verify_storage_buckets_and_policies()` directly; `[R4] bootstrap_initial_admin()` matches `Migration 08` verbatim with `uq_admin_audit_logs_single_bootstrap`; and `supabase/tests/v7_1_verification_suite.sql` covers `Tests 1–25` (with `Test 24` directly exercising `verify_storage_buckets_and_policies()`).
- **Database Execution Status**: **NOT EXECUTED**. Executing `Tests 1–25` in Section 10.1 (`BEGIN; ... ROLLBACK;`) and Section 10.2 multi-session concurrency specs remains scheduled for **Phase 2 Step 4B** once migrations `01`–`08` are approved and applied to a provisioned PostgreSQL/Supabase database.
