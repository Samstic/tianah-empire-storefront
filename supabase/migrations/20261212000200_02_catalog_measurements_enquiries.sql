-- =============================================================================
-- TIANAH EMPIRE — Migration 02: Measurements, Categories, Catalog & Enquiries
-- Authoritative Spec: PHASE_2_STEP_4A_DATABASE_MIGRATION_REVIEW_V7_1.md
-- Depends On: Migration 01
-- Status: Authored SQL — NOT EXECUTED
-- =============================================================================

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

REVOKE ALL ON public.customer_measurements FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.customer_measurements TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.customer_measurements TO authenticated;
ALTER TABLE public.customer_measurements ENABLE ROW LEVEL SECURITY;

CREATE POLICY measurements_select_owner_or_admin ON public.customer_measurements FOR SELECT TO authenticated
  USING (customer_id = auth.uid() OR public.is_admin());
CREATE POLICY measurements_insert_owner ON public.customer_measurements FOR INSERT TO authenticated
  WITH CHECK (customer_id = auth.uid());
CREATE POLICY measurements_update_owner ON public.customer_measurements FOR UPDATE TO authenticated
  USING (customer_id = auth.uid()) WITH CHECK (customer_id = auth.uid());
CREATE POLICY measurements_delete_owner ON public.customer_measurements FOR DELETE TO authenticated
  USING (customer_id = auth.uid());

CREATE TRIGGER trg_measurements_updated_at
  BEFORE UPDATE ON public.customer_measurements
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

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

REVOKE ALL ON public.categories FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.categories TO service_role;
GRANT SELECT ON public.categories TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.categories TO authenticated;
ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;

CREATE POLICY categories_select_anon ON public.categories FOR SELECT TO anon USING (is_active = true);
CREATE POLICY categories_select_authenticated ON public.categories FOR SELECT TO authenticated
  USING (is_active = true OR public.is_admin());
CREATE POLICY categories_admin_all ON public.categories FOR ALL TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

-- Workflow resolution helper (explicit product override beats category default even when category_id IS NULL)
CREATE OR REPLACE FUNCTION public.resolve_product_sales_workflow(
  p_sales_workflow_override text,
  p_category_id uuid
)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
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

REVOKE ALL ON public.products FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.products TO service_role;
GRANT SELECT ON public.products TO anon;
GRANT SELECT, INSERT, DELETE ON public.products TO authenticated;
GRANT UPDATE (
  category_id, title, slug, description, product_type, condition_grade,
  size_label, garment_measurements_in, listed_price_minor, is_price_indicative,
  sales_workflow_override, published_at
) ON public.products TO authenticated;
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;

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

CREATE TRIGGER trg_products_updated_at
  BEFORE UPDATE ON public.products
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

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

REVOKE ALL ON public.product_images FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.product_images TO service_role;
GRANT SELECT ON public.product_images TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.product_images TO authenticated;
ALTER TABLE public.product_images ENABLE ROW LEVEL SECURITY;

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

REVOKE ALL ON public.enquiries FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.enquiries TO service_role;
GRANT SELECT ON public.enquiries TO authenticated;
ALTER TABLE public.enquiries ENABLE ROW LEVEL SECURITY;

CREATE POLICY enquiries_select_owner_or_admin ON public.enquiries FOR SELECT TO authenticated
  USING (customer_id = auth.uid() OR public.is_admin());

CREATE TRIGGER trg_enquiries_updated_at
  BEFORE UPDATE ON public.enquiries
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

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

REVOKE ALL ON public.enquiry_items FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.enquiry_items TO service_role;
GRANT SELECT ON public.enquiry_items TO authenticated;
ALTER TABLE public.enquiry_items ENABLE ROW LEVEL SECURITY;

CREATE POLICY enquiry_items_select_owner_or_admin ON public.enquiry_items FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.enquiries e WHERE e.id = enquiry_items.enquiry_id AND e.customer_id = auth.uid()));

-- Note: [R3] get_public_product_availability() (LANGUAGE sql) queries public.inventory_reservations
-- and is created in Migration 03 right after public.inventory_reservations exists.
