-- =============================================================================
-- TIANAH EMPIRE — Migration 03: Orders, Reservations & Guest Access Tables
-- Authoritative Spec: PHASE_2_STEP_4A_DATABASE_MIGRATION_REVIEW_V7_1.md
-- Depends On: Migrations 01, 02
-- Status: Authored SQL — NOT EXECUTED
-- =============================================================================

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

REVOKE ALL ON public.orders FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.orders TO service_role;
GRANT SELECT ON public.orders TO authenticated;
GRANT UPDATE (requested_fulfilment_preference, delivery_address, admin_notes, customer_notes) ON public.orders TO authenticated;
ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;

CREATE POLICY orders_select_owner_or_admin ON public.orders FOR SELECT TO authenticated
  USING (customer_id = auth.uid() OR public.is_admin());
CREATE POLICY orders_admin_update ON public.orders FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

CREATE TRIGGER trg_orders_updated_at
  BEFORE UPDATE ON public.orders
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- Deferred cross-table foreign keys to public.orders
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

REVOKE ALL ON public.order_items FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.order_items TO service_role;
GRANT SELECT ON public.order_items TO authenticated;
ALTER TABLE public.order_items ENABLE ROW LEVEL SECURITY;

CREATE POLICY order_items_select_owner_or_admin ON public.order_items FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = order_items.order_id AND o.customer_id = auth.uid()));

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

REVOKE ALL ON public.inventory_reservations FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.inventory_reservations TO service_role;
GRANT SELECT ON public.inventory_reservations TO authenticated;
ALTER TABLE public.inventory_reservations ENABLE ROW LEVEL SECURITY;

CREATE POLICY inventory_reservations_select_admin ON public.inventory_reservations FOR SELECT TO authenticated
  USING (public.is_admin());

-- [T8] lock_inventory_reservation_lifecycle()
CREATE OR REPLACE FUNCTION public.lock_inventory_reservation_lifecycle()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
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
  BEFORE UPDATE ON public.inventory_reservations
  FOR EACH ROW EXECUTE FUNCTION public.lock_inventory_reservation_lifecycle();

-- [R3] get_public_product_availability(uuid[]) — placed here after inventory_reservations exists
CREATE OR REPLACE FUNCTION public.get_public_product_availability(p_product_ids uuid[])
RETURNS TABLE (
  product_id uuid,
  effective_workflow text,
  remaining_stock integer,
  effective_status text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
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

-- [11] public.order_access_tokens (zero client privileges — DEFAULT DENY)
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

REVOKE ALL ON public.order_access_tokens FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.order_access_tokens TO service_role;
ALTER TABLE public.order_access_tokens ENABLE ROW LEVEL SECURITY;

-- [12] public.order_recovery_challenges (zero client privileges — DEFAULT DENY)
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

REVOKE ALL ON public.order_recovery_challenges FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.order_recovery_challenges TO service_role;
ALTER TABLE public.order_recovery_challenges ENABLE ROW LEVEL SECURITY;
