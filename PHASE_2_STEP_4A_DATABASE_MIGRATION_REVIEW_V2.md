# TIANAH EMPIRE — Phase 2, Step 4A: Database Migration Review & Implementation Plan (Version 2 — Corrected & Hardened)

> **Document Status**: Phase 2, Step 4A Revised Database Migration Review (Supersedes `PHASE_2_STEP_4A_DATABASE_MIGRATION_REVIEW.md` for owner review)  
> **Execution Status**: **PLANNING & DOCUMENTATION ONLY — ZERO SQL EXECUTED, ZERO MIGRATION FILES CREATED, ZERO SUPABASE OBJECTS MODIFIED**  
> **Source of Truth**: `TIANAH_EMPIRE_ARCHITECTURE.md`, `docs/architecture.md`, `docs/database-schema.md`, `docs/security-and-rls.md`, `docs/workflows-and-migrations.md`, and `docs/ai-coding-rules.md`  
> **Workspace Foundation Verified**: Next.js `16.5.1`, React `19.3.1`, TypeScript `5.8.3` (`strict: true`, `noUncheckedIndexedAccess: true`), Tailwind CSS `4.3.5`, Zod `4.6.7`, `@supabase/ssr` `0.12.7`, `@supabase/supabase-js` `2.120.0`, `server-only` `0.0.1`  
> **Current Supabase State**: Independently owned Supabase project verified read-only (`GET /auth/v1/settings` → `200 OK`). No `supabase/config.toml`, `supabase/migrations/`, `supabase/seed.sql`, `src/types/database.ts`, tables, RLS policies, functions, triggers, or Storage buckets exist yet.

---

## Notice on SQL Statements in This Document

Every SQL block in this document is **PROPOSED SQL — NOT EXECUTED**. Nothing in this document has been executed against PostgreSQL or Supabase, and no `supabase/migrations/*.sql` files exist yet. Execution begins only after formal owner review and explicit approval in **Phase 2, Step 4B**.

---

## 0. Correction Register (V1 → V2)

| # | Original Issue in `V1` | Correction Applied in `V2` | Verification Criteria |
| :--- | :--- | :--- | :--- |
| **1** | **Potential Recursive RLS in `profiles`**: `profiles_update_self_role_locked` used an inline `WITH CHECK` subquery `(SELECT p.role FROM public.profiles p WHERE p.id = auth.uid())`, which self-references `profiles` under RLS and risks PostgreSQL error `42P17` (infinite recursion). | Added non-recursive helper `public.get_my_profile_role()` (`SECURITY DEFINER`, `STABLE`, `SET search_path = pg_catalog, public`, owned by `postgres` with no `FORCE ROW LEVEL SECURITY` on `profiles`), used it in `profiles_update_self_role_locked`, and paired it with `BEFORE UPDATE` trigger `prevent_role_escalation()` comparing `NEW.role IS DISTINCT FROM OLD.role`. | An authenticated customer updating `full_name` or `whatsapp_number` succeeds without recursion; attempting `SET role = 'admin'` fails both RLS `WITH CHECK` and `prevent_role_escalation()`. |
| **2** | **`thrift_return_requests` & `thrift_return_evidence` Insert Order / `evidence_count` Conflict**: Immediate `CHECK (... OR evidence_count >= 1)` conflicted with inserting `thrift_return_requests` (`DEFAULT 0`) prior to child `thrift_return_evidence` rows, while naive `+1` triggers risked double-counting. | Inside atomic `submit_thrift_return_request(...)`: (a) validate `jsonb_array_length(p_evidence_items) >= 1` for exchanges and misdescribed items, (b) insert `thrift_return_requests` with `evidence_count = v_expected_count`, (c) insert `thrift_return_evidence` rows, (d) change `sync_thrift_return_evidence_count()` to recompute exact `COUNT(*)`, and (e) add `DEFERRABLE INITIALLY DEFERRED` constraint trigger `verify_return_evidence_on_commit()` ensuring `evidence_count = COUNT(*)` at transaction commit. | Exchange and misdescribed submissions succeed atomically with `>= 1` real evidence rows; zero-photo submissions fail at DB layer; spoofing `evidence_count` without child rows fails at commit; deleting the sole evidence photo is blocked. |
| **3** | **Initial Admin Bootstrap Hardening**: `V1` checked only `NOT EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin')`, did not verify `u.deleted_at IS NULL` / `u.is_anonymous IS NOT TRUE`, and lacked defensive caller-role verification inside the function body. | Hardened `bootstrap_initial_admin()` to: (a) verify `current_user IN ('postgres', 'service_role') OR pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'`, (b) lock `auth.users` & `profiles` under `pg_advisory_xact_lock`, (c) require `NOT EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin')` **AND** `NOT EXISTS (SELECT 1 FROM public.admin_audit_logs WHERE action = 'admin.bootstrapped')` (truly one-time forever), (d) require `email_confirmed_at IS NOT NULL`, `deleted_at IS NULL`, `is_anonymous IS NOT TRUE`, and (e) lock `REVOKE ALL ... FROM PUBLIC, anon, authenticated; GRANT EXECUTE TO service_role;`. | `anon` and `authenticated` calls receive `42501 permission denied`; repeat calls fail permanently even if roles change later; unconfirmed or deleted auth users cannot be promoted. |
| **4** | **Anonymous Catalog Access & `is_admin()` Permission Conflict**: `V1` revoked `EXECUTE` on `public.is_admin()` from `anon`, yet used `OR public.is_admin()` inside `categories`, `products`, and `product_images` `SELECT` policies exposed to `anon`—causing `42501 permission denied for function is_admin` during anonymous storefront browsing. | Split catalog `SELECT` policies cleanly into dedicated `TO anon` policies (`is_active = true`, `status IN ('active', 'reserved')` with **zero** call to `is_admin()`) and dedicated `TO authenticated` policies (`... OR public.is_admin()`). Kept `is_admin()` revoked from `PUBLIC` and `anon`, granted only to `authenticated` and `service_role`, and added `IF auth.uid() IS NULL THEN RETURN false; END IF;`. | `anon` browses active/reserved catalog without invoking `is_admin()`; `authenticated` customers see active/reserved only; `authenticated` admins see drafts/archived/inactive rows. |
| **5** | **Payment Integrity & Transactional Validation Gaps**: `V1` allowed `authenticated` direct `INSERT` on `payments` without blocking claims on unconfirmed/expired orders, missing `agreement_version` ownership checks, duplicate verified thrift payments, or double-decrement races in `verify_payment()`. | Tightened `payments` `INSERT` RLS to `public.is_admin()` only (customer/guest claims routed through validated server route `/api/payments/claim` or `submit_payment_claim()` RPC via `service_role`); expanded `validate_payment_integrity()` to validate confirmed `agreement_version_id` parent match, active non-expired thrift hold, exact `amount_minor = agreed_total_minor` on thrift, and immutable verified payment fields; hardened `verify_payment()` lock order (`orders`/`custom_requests` → `products` → `inventory_reservations` → `payments`) and idempotent `'claimed'`/`'proof_submitted'` status guard. | Customer claims before `agreement_confirmed` or after 24h expiry fail; partial thrift claims fail; duplicate `verify_payment()` calls cannot double-decrement `products.stock_quantity`; claims cannot self-verify. |
| **6** | **Private Storage Signed-Upload & Signed-Read Verification**: Needed explicit object-path enforcement, upload prerequisites, and DB path-binding checks between `POST /api/uploads/sign` and PostgreSQL records. | Documented complete `POST /api/uploads/sign` server authorization matrix for all 4 private buckets, server-generated UUID path rules, pre-delivery `pattern-deliverables` 100%-paid gate, `ORDER/CUSTOM` path-prefix verification in RPCs (`storage_path LIKE 'orders/' || p_order_id || '/returns/%'`), and zero `anon`/`authenticated` `storage.objects` policies on private buckets. | Unauthenticated callers, non-owners, mismatched MIME/sizes, unpaid custom pattern downloads, and cross-order path substitutions are rejected at both API and DB layers. |
| **7** | **Incomplete Executable RLS SQL Coverage in `V1`**: `V1` only showed example SQL for 5 of the 22 tables. | Added **complete, executable proposed RLS SQL definitions for all 22 tables** in Section 2, including schema/table `REVOKE ALL` default-deny statements, exact `GRANT`s for `anon`/`authenticated`/`service_role`, `ENABLE ROW LEVEL SECURITY`, and every `CREATE POLICY`. | All 22 tables have explicit `ENABLE ROW LEVEL SECURITY`, explicit role grants, and verified `SELECT`/`INSERT`/`UPDATE`/`DELETE` coverage. |
| **8** | **Function `search_path` & `EXECUTE` Permission Audit**: `V1` left several trigger functions as `SECURITY INVOKER` without pinned `SET search_path` and did not show explicit `REVOKE`/`GRANT` for every trigger and RPC. | Pinned `SET search_path = pg_catalog, public` (`pg_catalog, public, auth` for bootstrap only) on **every single function** in `public` (all 11 trigger functions + 12 RPC/helper functions), schema-qualified all identifiers, and added explicit `REVOKE ALL ON FUNCTION ... FROM PUBLIC` + minimal `GRANT EXECUTE` statements for every function. | Zero functions with mutable `search_path`; zero unintended PostgREST `/rest/v1/rpc/*` exposure to `PUBLIC`, `anon`, or `authenticated`. |
| **9** | **Reservation Expiry & Concurrent Inventory Locking Edge Cases**: `create_order_with_reservation()` needed just-in-time expired-hold cleanup *before* checking `products.status = 'active'` on one-of-one items, and storefront `anon` reads needed `remaining_stock` without exposing `inventory_reservations`. | Updated `create_order_with_reservation()` lock sequence to lock `products` `FOR UPDATE`, sweep overdue `'held'` rows (`expires_at <= now()`) and restore one-of-one `status = 'active'` *before* checking eligibility, and compute `remaining_stock`; added read-only `get_public_product_availability(uuid[])` (`SECURITY DEFINER`, `STABLE`) returning `(product_id, remaining_stock, effective_status)` without leaking order PII. | Two concurrent requests for final stock serialize cleanly; an expired one-of-one hold becomes immediately reservable by a new shopper even before the Cron tick; no double-counting on expiry or verification. |
| **10** | **Preservation of Approved Requirements & Owner Decisions**: Needed clean confirmation that all Phase 1 business rules remain intact alongside open decisions. | Preserved every approved business rule verbatim (NGN kobo, inches only, 100% 24h thrift gate banning pay-on-pickup/delivery/partials, 100% custom production gate, post-confirm bank details, no-default notifications, 24h return window, separate misdescribed-item policy, manual post-return stock inspection) and updated Section 8–9 owner decisions. | 100% alignment with `TIANAH_EMPIRE_ARCHITECTURE.md` and all 5 `docs/*.md` specifications. |

---

## 1. Complete Proposed Database Schema (`public` Schema — 22 Tables)

### 1.1 Global Conventions
- **Database**: Independently owned Supabase PostgreSQL (`public` schema).
- **Primary Keys**: `uuid DEFAULT gen_random_uuid()`.
- **Currency (NGN Only)**: Integer kobo (`*_minor integer`) + `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`.
- **Measurements (Inches Only)**: `measurement_unit text NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in')`.
- **Regex Formats**:
  - E.164 WhatsApp: `^\+[1-9][0-9]{7,14}$`
  - Email: `^[^@\s]+@[^@\s]+\.[^@\s]+$`

### 1.2 Table-by-Table Complete Specifications

#### 1. `profiles`
- **Purpose**: 1:1 extension of `auth.users` storing contact channels, active notification preference, and role (`customer` | `admin`).
- **Columns**:
  - `id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE`
  - `full_name text NOT NULL`
  - `email text NULL CHECK (email IS NULL OR email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$')`
  - `phone text NULL`
  - `whatsapp_number text NULL CHECK (whatsapp_number IS NULL OR whatsapp_number ~ '^\+[1-9][0-9]{7,14}$')`
  - `notification_preference text NULL CHECK (notification_preference IS NULL OR notification_preference IN ('whatsapp_only', 'email_only', 'both'))` *(no SQL default)*
  - `role text NOT NULL DEFAULT 'customer' CHECK (role IN ('customer', 'admin'))`
  - `created_at timestamptz NOT NULL DEFAULT now()`
  - `updated_at timestamptz NOT NULL DEFAULT now()`
- **Indexes & Triggers**: `idx_profiles_role ON public.profiles (role)`; `set_updated_at()`, `prevent_role_escalation()`, `validate_profile_contact_guard()`. *(Do NOT apply `FORCE ROW LEVEL SECURITY` on `profiles` so `postgres`-owned `is_admin()` and `get_my_profile_role()` evaluate without recursion.)*

#### 2. `customer_measurements`
- **Purpose**: Saved inches-only body measurement profiles for registered customers.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `customer_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE`
  - `label text NOT NULL DEFAULT 'Primary'`
  - `measurement_unit text NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in')`
  - `measurements_in jsonb NOT NULL CHECK (jsonb_typeof(measurements_in) = 'object' AND measurements_in <> '{}'::jsonb)`
  - `created_at timestamptz NOT NULL DEFAULT now()`
  - `updated_at timestamptz NOT NULL DEFAULT now()`
- **Indexes**: `idx_customer_measurements_customer ON public.customer_measurements (customer_id)`

#### 3. `categories`
- **Purpose**: Storefront taxonomy for thrift and ready-to-wear catalog listings.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `name text NOT NULL`
  - `slug text NOT NULL UNIQUE`
  - `description text NULL`
  - `sort_order integer NOT NULL DEFAULT 0`
  - `is_active boolean NOT NULL DEFAULT true`
  - `created_at timestamptz NOT NULL DEFAULT now()`
- **Indexes**: `UNIQUE (slug)`, `idx_categories_active_sort ON public.categories (is_active, sort_order)`

#### 4. `products`
- **Purpose**: Curated one-of-one thrift and ready-to-wear items tracking physical on-hand sellable stock (`stock_quantity`).
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `category_id uuid NULL REFERENCES public.categories(id) ON DELETE SET NULL`
  - `title text NOT NULL`
  - `slug text NOT NULL UNIQUE`
  - `description text NOT NULL`
  - `product_type text NOT NULL CHECK (product_type IN ('thrift', 'ready_to_wear'))`
  - `condition_grade text NULL CHECK (condition_grade IS NULL OR condition_grade IN ('new_with_tags', 'mint', 'gently_used', 'vintage_fair'))`
  - `size_label text NOT NULL`
  - `garment_measurements_in jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(garment_measurements_in) = 'object')`
  - `listed_price_minor integer NOT NULL CHECK (listed_price_minor > 0)`
  - `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`
  - `is_one_of_one boolean NOT NULL DEFAULT true`
  - `stock_quantity integer NOT NULL DEFAULT 1 CHECK (stock_quantity >= 0)` *(physical on-hand sellable stock; never decremented on `'held'`)*
  - `status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'active', 'reserved', 'sold', 'archived'))`
  - `published_at timestamptz NULL`
  - `created_at timestamptz NOT NULL DEFAULT now()`
  - `updated_at timestamptz NOT NULL DEFAULT now()`
- **Table Constraints & Indexes**:
  - `CHECK (product_type <> 'thrift' OR condition_grade IS NOT NULL)`
  - `CHECK (NOT is_one_of_one OR stock_quantity <= 1)`
  - `UNIQUE (slug)`, `idx_products_active_catalog ON public.products (category_id, created_at DESC) WHERE status = 'active'`, `idx_products_status ON public.products (status, updated_at DESC)`

#### 5. `product_images`
- **Purpose**: Ordered catalog photos in public `product-media` bucket.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE CASCADE`
  - `storage_path text NOT NULL`
  - `alt_text text NULL`
  - `sort_order integer NOT NULL DEFAULT 0`
  - `is_primary boolean NOT NULL DEFAULT false`
  - `created_at timestamptz NOT NULL DEFAULT now()`
- **Indexes**: `uq_product_primary_image ON public.product_images (product_id) WHERE is_primary = true`, `idx_product_images_product ON public.product_images (product_id, sort_order)`

#### 6. `orders`
- **Purpose**: Guest-capable thrift order requests with fixed 24-hour reservation deadlines.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `order_number text NOT NULL UNIQUE` (`TE-ORD-YYYYMMDD-XXXX`)
  - `customer_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`
  - `customer_name text NOT NULL`
  - `customer_email text NULL CHECK (customer_email IS NULL OR customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$')`
  - `customer_whatsapp text NOT NULL CHECK (customer_whatsapp ~ '^\+[1-9][0-9]{7,14}$')`
  - `notification_preference text NOT NULL CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both'))` *(no SQL default)*
  - `requested_fulfilment_preference text NOT NULL DEFAULT 'delivery' CHECK (requested_fulfilment_preference IN ('delivery', 'pickup'))`
  - `delivery_address jsonb NULL CHECK (delivery_address IS NULL OR jsonb_typeof(delivery_address) = 'object')`
  - `listed_subtotal_minor integer NOT NULL CHECK (listed_subtotal_minor > 0)`
  - `agreed_total_minor integer NULL CHECK (agreed_total_minor IS NULL OR agreed_total_minor >= 0)`
  - `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`
  - `reservation_expires_at timestamptz NOT NULL`
  - `expired_at timestamptz NULL`
  - `status text NOT NULL DEFAULT 'pending_whatsapp' CHECK (status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending', 'payment_verified', 'in_fulfilment', 'dispatched', 'ready_for_pickup', 'completed', 'expired', 'cancelled'))`
  - `whatsapp_handoff_at timestamptz NULL`
  - `returns_policy_acknowledged_at timestamptz NOT NULL`
  - `customer_notes text NULL`
  - `admin_notes text NULL`
  - `created_at timestamptz NOT NULL DEFAULT now()`
  - `updated_at timestamptz NOT NULL DEFAULT now()`
- **Table Constraints & Indexes**:
  - `CHECK (reservation_expires_at = created_at + interval '24 hours')`
  - `CHECK (status <> 'expired' OR expired_at IS NOT NULL)`
  - `CHECK (notification_preference NOT IN ('email_only', 'both') OR (customer_email IS NOT NULL AND customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'))`
  - `UNIQUE (order_number)`, `idx_orders_customer ON public.orders (customer_id, created_at DESC)`, `idx_orders_status ON public.orders (status, reservation_expires_at)`

#### 7. `order_items`
- **Purpose**: Order line items preserving immutable advertised listing snapshots for dispute review.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE`
  - `product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT`
  - `product_slug_snapshot text NOT NULL`
  - `product_title_snapshot text NOT NULL`
  - `description_snapshot text NOT NULL`
  - `condition_grade_snapshot text NULL`
  - `size_label_snapshot text NOT NULL`
  - `garment_measurements_in_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(garment_measurements_in_snapshot) = 'object')`
  - `primary_image_path_snapshot text NULL`
  - `listed_unit_price_minor_snapshot integer NOT NULL CHECK (listed_unit_price_minor_snapshot > 0)`
  - `quantity integer NOT NULL CHECK (quantity > 0)`
  - `listed_line_total_minor integer NOT NULL CHECK (listed_line_total_minor = listed_unit_price_minor_snapshot * quantity)`
- **Unique Constraints**: `UNIQUE (order_id, product_id)`, `UNIQUE (id, order_id)` *(composite FK target)*

#### 8. `inventory_reservations`
- **Purpose**: Strict 24-hour holds protecting both one-of-one and multi-stock availability.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE`
  - `product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE CASCADE`
  - `is_one_of_one boolean NOT NULL`
  - `quantity integer NOT NULL CHECK (quantity > 0)`
  - `status text NOT NULL DEFAULT 'held' CHECK (status IN ('held', 'converted', 'released', 'expired'))`
  - `expires_at timestamptz NOT NULL`
  - `expired_at timestamptz NULL`
  - `expiry_notified_at timestamptz NULL`
  - `resolved_at timestamptz NULL`
  - `created_at timestamptz NOT NULL DEFAULT now()`
- **Table Constraints & Indexes**:
  - `UNIQUE (order_id, product_id)`
  - `CHECK (expires_at = created_at + interval '24 hours')`
  - `CHECK (NOT is_one_of_one OR quantity = 1)`
  - `CHECK (status <> 'expired' OR (expired_at IS NOT NULL AND resolved_at IS NOT NULL))`
  - `uq_one_active_hold_per_one_of_one ON public.inventory_reservations (product_id) WHERE status = 'held' AND is_one_of_one = true`
  - `idx_reservations_product_held_active ON public.inventory_reservations (product_id, expires_at) INCLUDE (quantity) WHERE status = 'held'`
  - `idx_reservations_held_expiry ON public.inventory_reservations (expires_at) WHERE status = 'held'`

#### 9. `order_access_tokens`
- **Purpose**: SHA-256 hashes of 256-bit CSPRNG guest portal/agreement review tokens.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE`
  - `token_hash text NOT NULL UNIQUE`
  - `scope text NOT NULL DEFAULT 'order_portal' CHECK (scope IN ('order_portal', 'agreement_review'))`
  - `expires_at timestamptz NOT NULL`
  - `revoked_at timestamptz NULL`
  - `last_used_at timestamptz NULL`
  - `created_at timestamptz NOT NULL DEFAULT now()`
- **Indexes**: `UNIQUE (token_hash)`, `idx_order_access_tokens_order ON public.order_access_tokens (order_id, scope)`

#### 10. `order_recovery_challenges`
- **Purpose**: Single-use, attempt-capped WhatsApp OTP challenges for guest lost-link recovery.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE`
  - `whatsapp_number_hash text NOT NULL`
  - `otp_hash text NOT NULL`
  - `attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0 AND attempt_count <= 5)`
  - `expires_at timestamptz NOT NULL`
  - `consumed_at timestamptz NULL`
  - `created_at timestamptz NOT NULL DEFAULT now()`
- **Indexes**: `idx_order_recovery_order ON public.order_recovery_challenges (order_id, created_at DESC)`

#### 11. `custom_requests`
- **Purpose**: Mandatory-registration dressmaking & pattern drafting requests with inches measurements and 100% pre-production verified-payment gate.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `request_number text NOT NULL UNIQUE` (`TE-CUS-YYYYMMDD-XXXX`)
  - `customer_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT`
  - `saved_measurement_id uuid NULL REFERENCES public.customer_measurements(id) ON DELETE SET NULL`
  - `notification_preference text NOT NULL CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both'))` *(no SQL default)*
  - `service_type text NOT NULL CHECK (service_type IN ('custom_dressmaking', 'pattern_drafting'))`
  - `deliverable_type text NOT NULL CHECK (deliverable_type IN ('physical_garment', 'digital_pattern', 'physical_pattern', 'digital_and_physical_pattern'))`
  - `garment_type text NOT NULL`
  - `style_notes text NOT NULL`
  - `fabric_notes text NULL`
  - `measurement_unit text NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in')`
  - `measurements_in jsonb NOT NULL CHECK (jsonb_typeof(measurements_in) = 'object' AND measurements_in <> '{}'::jsonb)`
  - `desired_date date NULL`
  - `agreed_total_minor integer NULL CHECK (agreed_total_minor IS NULL OR agreed_total_minor >= 0)`
  - `amount_verified_minor integer NOT NULL DEFAULT 0 CHECK (amount_verified_minor >= 0)`
  - `outstanding_balance_minor integer NOT NULL DEFAULT 0 CHECK (outstanding_balance_minor >= 0)`
  - `payment_verification_status text NOT NULL DEFAULT 'unpaid' CHECK (payment_verification_status IN ('unpaid', 'partially_verified', 'fully_verified'))`
  - `next_payment_deadline date NULL`
  - `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`
  - `status text NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending', 'in_production', 'fitting_ready', 'ready_for_delivery', 'completed', 'declined', 'cancelled'))`
  - `admin_notes text NULL`
  - `created_at timestamptz NOT NULL DEFAULT now()`
  - `updated_at timestamptz NOT NULL DEFAULT now()`
- **Table Constraints & Indexes**:
  - `CHECK (service_type <> 'custom_dressmaking' OR deliverable_type = 'physical_garment')`
  - `CHECK (service_type <> 'pattern_drafting' OR deliverable_type IN ('digital_pattern', 'physical_pattern', 'digital_and_physical_pattern'))`
  - `CHECK (status NOT IN ('in_production', 'fitting_ready', 'ready_for_delivery', 'completed') OR (agreed_total_minor IS NOT NULL AND amount_verified_minor >= agreed_total_minor AND outstanding_balance_minor = 0 AND payment_verification_status = 'fully_verified'))`
  - `UNIQUE (request_number)`, `idx_custom_requests_customer ON public.custom_requests (customer_id, created_at DESC)`, `idx_custom_requests_status ON public.custom_requests (status, created_at DESC)`

#### 12. `custom_request_attachments`
- **Purpose**: References to private `custom-references` inspiration photos.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `custom_request_id uuid NOT NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE`
  - `storage_path text NOT NULL`
  - `file_type text NOT NULL CHECK (file_type IN ('image/jpeg', 'image/png', 'image/webp'))`
  - `file_size_bytes integer NOT NULL CHECK (file_size_bytes > 0)`
  - `uploaded_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT`
  - `created_at timestamptz NOT NULL DEFAULT now()`
- **Indexes**: `idx_custom_request_attachments_req ON public.custom_request_attachments (custom_request_id)`

#### 13. `agreements`
- **Purpose**: 1:0..1 parent agreement container (`order_id` XOR `custom_request_id`).
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `order_id uuid NULL UNIQUE REFERENCES public.orders(id) ON DELETE CASCADE`
  - `custom_request_id uuid NULL UNIQUE REFERENCES public.custom_requests(id) ON DELETE CASCADE`
  - `current_version_id uuid NULL` *(deferred FK `fk_agreements_current_version` → `public.agreement_versions(id)` `DEFERRABLE INITIALLY DEFERRED`)*
  - `status text NOT NULL DEFAULT 'pending_customer_confirmation' CHECK (status IN ('pending_customer_confirmation', 'confirmed', 'declined', 'superseded', 'expired', 'cancelled'))`
  - `created_at timestamptz NOT NULL DEFAULT now()`
  - `updated_at timestamptz NOT NULL DEFAULT now()`
- **Constraint**: `CHECK ((order_id IS NOT NULL AND custom_request_id IS NULL) OR (order_id IS NULL AND custom_request_id IS NOT NULL))`

#### 14. `agreement_versions`
- **Purpose**: Append-only immutable history of negotiated terms, NGN pricing, delivery fees, payment terms, and customer decisions.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `agreement_id uuid NOT NULL REFERENCES public.agreements(id) ON DELETE CASCADE`
  - `version_number integer NOT NULL CHECK (version_number >= 1)`
  - `quote_kind text NOT NULL CHECK (quote_kind IN ('original', 'revised', 'amendment'))`
  - `base_price_minor integer NOT NULL CHECK (base_price_minor >= 0)`
  - `additional_charges_minor integer NOT NULL DEFAULT 0 CHECK (additional_charges_minor >= 0)`
  - `amendment_fee_minor integer NOT NULL DEFAULT 0 CHECK (amendment_fee_minor >= 0)`
  - `delivery_fee_minor integer NOT NULL DEFAULT 0 CHECK (delivery_fee_minor >= 0)`
  - `total_agreed_minor integer NOT NULL CHECK (total_agreed_minor = base_price_minor + additional_charges_minor + amendment_fee_minor + delivery_fee_minor)`
  - `payment_arrangement text NOT NULL DEFAULT 'full_upfront' CHECK (payment_arrangement IN ('full_upfront', 'deposit_and_balance', 'instalments'))`
  - `payment_deadline date NULL`
  - `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`
  - `fulfilment_method text NOT NULL CHECK (fulfilment_method IN ('delivery', 'pickup', 'digital_delivery', 'digital_and_physical'))`
  - `expected_fulfilment_date date NOT NULL`
  - `agreed_terms_summary text NOT NULL`
  - `revision_reason text NULL`
  - `charge_breakdown jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(charge_breakdown) = 'array')`
  - `created_by_admin_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT`
  - `created_at timestamptz NOT NULL DEFAULT now()`
  - `customer_decision text NOT NULL DEFAULT 'pending' CHECK (customer_decision IN ('pending', 'confirmed', 'declined', 'superseded'))`
  - `confirmed_by_customer_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`
  - `confirmed_via text NULL CHECK (confirmed_via IS NULL OR confirmed_via IN ('authenticated_portal', 'secure_guest_link'))`
  - `customer_decided_at timestamptz NULL`
  - `customer_decision_note text NULL`
- **Table Constraints**: `UNIQUE (agreement_id, version_number)`, `CHECK (version_number = 1 OR revision_reason IS NOT NULL)`

#### 15. `payment_schedule_items`
- **Purpose**: Immutable payment milestones bound to a specific `agreement_versions` row.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `agreement_version_id uuid NOT NULL REFERENCES public.agreement_versions(id) ON DELETE CASCADE`
  - `installment_number integer NOT NULL CHECK (installment_number >= 1)`
  - `label text NOT NULL`
  - `amount_minor integer NOT NULL CHECK (amount_minor > 0)`
  - `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`
  - `due_date date NOT NULL`
  - `created_at timestamptz NOT NULL DEFAULT now()`
- **Unique Constraints & Indexes**: `UNIQUE (agreement_version_id, installment_number)`, `UNIQUE (id, agreement_version_id)`, `idx_payment_schedule_version ON public.payment_schedule_items (agreement_version_id, due_date)`

#### 16. `payments`
- **Purpose**: Customer payment claims/receipts (`claimed`/`proof_submitted`) and admin-verified NGN payments (`verified`).
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `order_id uuid NULL REFERENCES public.orders(id) ON DELETE CASCADE`
  - `custom_request_id uuid NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE`
  - `agreement_version_id uuid NOT NULL REFERENCES public.agreement_versions(id) ON DELETE RESTRICT`
  - `payment_schedule_item_id uuid NULL`
  - `payment_type text NOT NULL CHECK (payment_type IN ('full', 'deposit', 'instalment', 'balance', 'amendment_extra'))`
  - `method text NOT NULL DEFAULT 'bank_transfer' CHECK (method IN ('bank_transfer', 'manual_studio_prepayment'))`
  - `amount_minor integer NOT NULL CHECK (amount_minor > 0)`
  - `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`
  - `status text NOT NULL DEFAULT 'claimed' CHECK (status IN ('claimed', 'proof_submitted', 'verified', 'rejected', 'refunded'))`
  - `customer_claim_reference text NULL`
  - `proof_storage_path text NULL`
  - `recorded_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`
  - `verified_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`
  - `verified_at timestamptz NULL`
  - `verification_note text NULL`
  - `created_at timestamptz NOT NULL DEFAULT now()`
  - `updated_at timestamptz NOT NULL DEFAULT now()`
- **Table Constraints & Indexes**:
  - `CHECK ((order_id IS NOT NULL AND custom_request_id IS NULL) OR (order_id IS NULL AND custom_request_id IS NOT NULL))`
  - `CHECK (order_id IS NULL OR payment_type = 'full')`
  - `CHECK (status <> 'verified' OR (verified_by_admin_id IS NOT NULL AND verified_at IS NOT NULL))`
  - Composite FK: `FOREIGN KEY (payment_schedule_item_id, agreement_version_id) REFERENCES public.payment_schedule_items(id, agreement_version_id)`
  - Partial unique index *(V2 hardening)*: `uq_payments_verified_schedule_item ON public.payments (payment_schedule_item_id) WHERE status = 'verified' AND payment_schedule_item_id IS NOT NULL` *(prevents double-verifying the same milestone item)*
  - `idx_payments_order ON public.payments (order_id, created_at DESC)`, `idx_payments_custom ON public.payments (custom_request_id, created_at DESC)`

#### 17. `deliveries`
- **Purpose**: Physical courier dispatch, studio pickup readiness, digital deliverables, and `delivered_at` / `collected_at` receipt stamps.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `order_id uuid NULL REFERENCES public.orders(id) ON DELETE CASCADE`
  - `custom_request_id uuid NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE`
  - `agreement_version_id uuid NOT NULL REFERENCES public.agreement_versions(id) ON DELETE RESTRICT`
  - `fulfilment_method text NOT NULL CHECK (fulfilment_method IN ('delivery', 'pickup', 'digital_delivery', 'digital_and_physical'))`
  - `status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'preparing', 'ready_for_pickup', 'dispatched', 'digital_delivered', 'delivered', 'collected', 'failed'))`
  - `courier_name text NULL`
  - `tracking_reference text NULL`
  - `digital_asset_storage_path text NULL`
  - `dispatched_at timestamptz NULL`
  - `delivered_at timestamptz NULL`
  - `collected_at timestamptz NULL`
  - `updated_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`
  - `created_at timestamptz NOT NULL DEFAULT now()`
  - `updated_at timestamptz NOT NULL DEFAULT now()`
- **Table Constraints & Indexes**:
  - `CHECK ((order_id IS NOT NULL AND custom_request_id IS NULL) OR (order_id IS NULL AND custom_request_id IS NOT NULL))`
  - `CHECK (status <> 'delivered' OR delivered_at IS NOT NULL)`
  - `CHECK (status <> 'collected' OR collected_at IS NOT NULL)`
  - `idx_deliveries_order ON public.deliveries (order_id)`, `idx_deliveries_custom ON public.deliveries (custom_request_id)`

#### 18. `thrift_return_requests`
- **Purpose**: Item-level return, discretionary exchange, voluntary refund-exception, and misdescribed-item records.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `request_number text NOT NULL UNIQUE` (`TE-RET-YYYYMMDD-XXXX`)
  - `order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE RESTRICT`
  - `order_item_id uuid NULL`
  - `original_product_id uuid NULL REFERENCES public.products(id) ON DELETE RESTRICT`
  - `original_listing_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(original_listing_snapshot) = 'object')`
  - `customer_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`
  - `customer_name text NOT NULL`
  - `customer_whatsapp text NOT NULL CHECK (customer_whatsapp ~ '^\+[1-9][0-9]{7,14}$')`
  - `claim_category text NOT NULL CHECK (claim_category IN ('change_of_mind', 'general_exchange', 'significantly_different_from_description'))`
  - `request_type text NOT NULL CHECK (request_type IN ('return', 'exchange', 'refund_exception', 'misdescribed_item'))`
  - `requested_resolution text NULL CHECK (requested_resolution IS NULL OR requested_resolution IN ('exchange', 'refund', 'owner_determination'))`
  - `customer_reason text NOT NULL`
  - `delivered_or_collected_at timestamptz NOT NULL`
  - `exchange_deadline_at timestamptz NOT NULL`
  - `submitted_within_24h boolean NOT NULL`
  - `is_late_submission boolean NOT NULL DEFAULT false`
  - `evidence_count integer NOT NULL DEFAULT 0 CHECK (evidence_count >= 0)`
  - `status text NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted', 'under_review', 'approved_exchange', 'approved_refund_exception', 'approved_misdescribed_exchange', 'approved_misdescribed_refund', 'declined', 'completed_externally', 'cancelled'))`
  - `returned_item_condition_notes text NULL`
  - `exchange_replacement_product_id uuid NULL REFERENCES public.products(id) ON DELETE SET NULL`
  - `decision_reason text NULL`
  - `approved_amount_minor integer NULL CHECK (approved_amount_minor IS NULL OR approved_amount_minor > 0)`
  - `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`
  - `decided_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`
  - `decided_at timestamptz NULL`
  - `completed_externally_at timestamptz NULL`
  - `external_handling_note text NULL`
  - `created_at timestamptz NOT NULL DEFAULT now()`
  - `updated_at timestamptz NOT NULL DEFAULT now()`
- **Table Constraints & Indexes**:
  - Composite FK: `FOREIGN KEY (order_item_id, order_id) REFERENCES public.order_items(id, order_id)`
  - `CHECK (claim_category NOT IN ('general_exchange', 'significantly_different_from_description') AND request_type NOT IN ('exchange', 'misdescribed_item') OR order_item_id IS NOT NULL)`
  - `CHECK (exchange_deadline_at = delivered_or_collected_at + interval '24 hours')`
  - `CHECK (is_late_submission = NOT submitted_within_24h)`
  - `CHECK (claim_category <> 'significantly_different_from_description' OR (request_type = 'misdescribed_item' AND order_item_id IS NOT NULL AND original_product_id IS NOT NULL))`
  - `CHECK ((request_type NOT IN ('exchange', 'misdescribed_item') AND claim_category <> 'significantly_different_from_description') OR evidence_count >= 1)` *(satisfied at insert inside atomic `submit_thrift_return_request(...)` AND verified against real child rows at commit by deferred constraint trigger `verify_return_evidence_on_commit()`)*
  - `CHECK (status NOT IN ('approved_exchange', 'approved_refund_exception', 'approved_misdescribed_exchange', 'approved_misdescribed_refund', 'declined', 'completed_externally') OR (decided_by_admin_id IS NOT NULL AND decided_at IS NOT NULL AND decision_reason IS NOT NULL))`
  - `CHECK (status NOT IN ('approved_refund_exception', 'approved_misdescribed_refund') OR approved_amount_minor IS NOT NULL)`
  - `CHECK (status NOT IN ('submitted', 'under_review', 'approved_exchange', 'approved_misdescribed_exchange', 'declined', 'cancelled') OR approved_amount_minor IS NULL)`
  - `UNIQUE (request_number)`, `idx_thrift_returns_order ON public.thrift_return_requests (order_id, created_at DESC)`, `idx_thrift_returns_status ON public.thrift_return_requests (claim_category, status, is_late_submission, created_at DESC)`

#### 19. `thrift_return_evidence`
- **Purpose**: Mandatory photographic defect/discrepancy evidence in private `return-evidence`.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `return_request_id uuid NOT NULL REFERENCES public.thrift_return_requests(id) ON DELETE CASCADE`
  - `order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE RESTRICT`
  - `storage_path text NOT NULL UNIQUE`
  - `mime_type text NOT NULL CHECK (mime_type IN ('image/jpeg', 'image/png', 'image/webp'))`
  - `file_size_bytes integer NOT NULL CHECK (file_size_bytes > 0)`
  - `uploaded_by_profile_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`
  - `created_at timestamptz NOT NULL DEFAULT now()`
- **Indexes**: `UNIQUE (storage_path)`, `idx_return_evidence_request ON public.thrift_return_evidence (return_request_id)`, `idx_return_evidence_order ON public.thrift_return_evidence (order_id)`

#### 20. `communication_logs`
- **Purpose**: Append-only communication history across WhatsApp handoffs, portal actions, expiry notices, and internal notes.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `order_id uuid NULL REFERENCES public.orders(id) ON DELETE CASCADE`
  - `custom_request_id uuid NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE`
  - `channel text NOT NULL CHECK (channel IN ('whatsapp', 'website_portal', 'internal_note'))`
  - `event_type text NOT NULL`
  - `summary text NOT NULL`
  - `actor_profile_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`
  - `created_at timestamptz NOT NULL DEFAULT now()`
- **Constraint & Indexes**: `CHECK ((order_id IS NOT NULL AND custom_request_id IS NULL) OR (order_id IS NULL AND custom_request_id IS NOT NULL))`, `idx_comm_logs_order ON public.communication_logs (order_id, created_at DESC)`, `idx_comm_logs_custom ON public.communication_logs (custom_request_id, created_at DESC)`

#### 21. `notification_logs`
- **Purpose**: Outbound notification attempt ledger (`queued` | `sent_to_provider` | `failed` | `skipped_no_provider`).
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `order_id uuid NULL REFERENCES public.orders(id) ON DELETE CASCADE`
  - `custom_request_id uuid NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE`
  - `profile_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`
  - `channel text NOT NULL CHECK (channel IN ('whatsapp', 'email'))`
  - `event_type text NOT NULL`
  - `attempt_status text NOT NULL CHECK (attempt_status IN ('queued', 'sent_to_provider', 'failed', 'skipped_no_provider'))`
  - `provider_name text NULL`
  - `provider_message_id text NULL`
  - `error_message text NULL`
  - `attempted_at timestamptz NOT NULL DEFAULT now()`
- **Constraint & Indexes**: `CHECK (num_nonnulls(order_id, custom_request_id) <= 1 AND num_nonnulls(order_id, custom_request_id, profile_id) >= 1)`, `idx_notification_logs_order ON public.notification_logs (order_id, attempted_at DESC)`, `idx_notification_logs_custom ON public.notification_logs (custom_request_id, attempted_at DESC)`, `idx_notification_logs_profile ON public.notification_logs (profile_id, attempted_at DESC)`

#### 22. `admin_audit_logs`
- **Purpose**: Append-only immutable administrative audit log.
- **Columns**:
  - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`
  - `actor_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT`
  - `action text NOT NULL`
  - `entity_type text NOT NULL`
  - `entity_id uuid NOT NULL`
  - `changes jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(changes) = 'object')`
  - `created_at timestamptz NOT NULL DEFAULT now()`
- **Indexes**: `idx_admin_audit_entity ON public.admin_audit_logs (entity_type, entity_id, created_at DESC)`, `idx_admin_audit_actor ON public.admin_audit_logs (actor_id, created_at DESC)`

---

## 2. Complete Executable RLS Policies for All 22 Tables

### 2.1 Default-Deny Privilege Baseline & Non-Recursive Role Helpers

- **Default-Deny Layer 1 (SQL Privileges)**: `REVOKE ALL` on `SCHEMA public`, tables, sequences, and functions from `PUBLIC`, `anon`, and `authenticated` before granting strictly minimal privileges.
- **Default-Deny Layer 2 (PostgreSQL RLS)**: `ALTER TABLE ... ENABLE ROW LEVEL SECURITY` on all 22 tables. Any operation without an explicitly matching permissive policy is denied.
- **Non-Recursive `profiles` Helpers**: `public.is_admin()` and `public.get_my_profile_role()` are owned by `postgres` (`SECURITY DEFINER`, `STABLE`, `SET search_path = pg_catalog, public`), and `profiles` intentionally omits `FORCE ROW LEVEL SECURITY` so internal helper lookups do not loop back through `profiles` RLS.
- **Anonymous Catalog Separation**: Catalog `SELECT` policies split `TO anon` (no `is_admin()` call) from `TO authenticated` (allows `is_admin()`).

```sql
-- PROPOSED SQL — NOT EXECUTED
-- 1. Schema & Default-Deny Privilege Baseline
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON SEQUENCES FROM PUBLIC, anon, authenticated;

-- 2. Non-Recursive Role Helper Functions (Owned by postgres; RLS bypassed inside helper)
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
    SELECT 1
    FROM public.profiles p
    WHERE p.id = v_uid
      AND p.role = 'admin'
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

  SELECT p.role INTO v_role
  FROM public.profiles p
  WHERE p.id = v_uid;

  RETURN v_role;
END;
$$;

REVOKE ALL ON FUNCTION public.is_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_admin() TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_my_profile_role() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_profile_role() TO authenticated, service_role;
```

### 2.2 Complete Table Grants & RLS Definitions (All 22 Tables)

```sql
-- PROPOSED SQL — NOT EXECUTED
-- Complete Grants, Revocations, RLS Enablement & Policies for All 22 Public Tables

-- Revoke all default table rights first
REVOKE ALL ON
  public.profiles,
  public.customer_measurements,
  public.categories,
  public.products,
  public.product_images,
  public.orders,
  public.order_items,
  public.inventory_reservations,
  public.order_access_tokens,
  public.order_recovery_challenges,
  public.custom_requests,
  public.custom_request_attachments,
  public.agreements,
  public.agreement_versions,
  public.payment_schedule_items,
  public.payments,
  public.deliveries,
  public.thrift_return_requests,
  public.thrift_return_evidence,
  public.communication_logs,
  public.notification_logs,
  public.admin_audit_logs
FROM PUBLIC, anon, authenticated;

-- Full service_role access (used exclusively via import "server-only" Supabase secret client)
GRANT ALL ON ALL TABLES IN SCHEMA public TO service_role;

-- Minimal anon grants (public catalog read only)
GRANT SELECT ON public.categories, public.products, public.product_images TO anon;

-- Minimal authenticated grants (enforced further by RLS policies below)
GRANT SELECT, INSERT, UPDATE ON public.profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.customer_measurements TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.categories, public.products, public.product_images TO authenticated;
GRANT SELECT, UPDATE ON public.orders TO authenticated;
GRANT SELECT ON public.order_items, public.inventory_reservations TO authenticated;
-- ZERO grants on order_access_tokens & order_recovery_challenges for anon/authenticated
GRANT SELECT, INSERT, UPDATE ON public.custom_requests TO authenticated;
GRANT SELECT, INSERT, DELETE ON public.custom_request_attachments TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.agreements TO authenticated;
GRANT SELECT, INSERT ON public.agreement_versions, public.payment_schedule_items TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.payments TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.deliveries TO authenticated;
GRANT SELECT, UPDATE ON public.thrift_return_requests TO authenticated;
GRANT SELECT, DELETE ON public.thrift_return_evidence TO authenticated;
GRANT SELECT, INSERT ON public.communication_logs TO authenticated;
GRANT SELECT ON public.notification_logs, public.admin_audit_logs TO authenticated;

-- Enable RLS across all 22 tables
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_measurements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_images ENABLE ROW LEVEL SECURITY;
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
ALTER TABLE public.admin_audit_logs ENABLE ROW LEVEL SECURITY;

-- ============================================================================
-- 1. profiles (non-recursive via get_my_profile_role() & is_admin())
-- ============================================================================
CREATE POLICY profiles_select_self_or_admin
  ON public.profiles FOR SELECT TO authenticated
  USING (id = auth.uid() OR public.is_admin());

CREATE POLICY profiles_insert_self_customer
  ON public.profiles FOR INSERT TO authenticated
  WITH CHECK (id = auth.uid() AND role = 'customer');

CREATE POLICY profiles_update_self_role_locked
  ON public.profiles FOR UPDATE TO authenticated
  USING (id = auth.uid() OR public.is_admin())
  WITH CHECK (
    public.is_admin()
    OR (id = auth.uid() AND role = public.get_my_profile_role())
  );
-- DELETE denied to anon/authenticated (service_role only)

-- ============================================================================
-- 2. customer_measurements
-- ============================================================================
CREATE POLICY measurements_select_owner_or_admin
  ON public.customer_measurements FOR SELECT TO authenticated
  USING (customer_id = auth.uid() OR public.is_admin());

CREATE POLICY measurements_insert_owner
  ON public.customer_measurements FOR INSERT TO authenticated
  WITH CHECK (customer_id = auth.uid());

CREATE POLICY measurements_update_owner
  ON public.customer_measurements FOR UPDATE TO authenticated
  USING (customer_id = auth.uid())
  WITH CHECK (customer_id = auth.uid());

CREATE POLICY measurements_delete_owner
  ON public.customer_measurements FOR DELETE TO authenticated
  USING (customer_id = auth.uid());

-- ============================================================================
-- 3. categories (separate anon policy avoids calling is_admin())
-- ============================================================================
CREATE POLICY categories_select_anon
  ON public.categories FOR SELECT TO anon
  USING (is_active = true);

CREATE POLICY categories_select_authenticated
  ON public.categories FOR SELECT TO authenticated
  USING (is_active = true OR public.is_admin());

CREATE POLICY categories_admin_insert
  ON public.categories FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());

CREATE POLICY categories_admin_update
  ON public.categories FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

CREATE POLICY categories_admin_delete
  ON public.categories FOR DELETE TO authenticated
  USING (public.is_admin());

-- ============================================================================
-- 4. products (separate anon policy avoids calling is_admin())
-- ============================================================================
CREATE POLICY products_select_anon
  ON public.products FOR SELECT TO anon
  USING (status IN ('active', 'reserved'));

CREATE POLICY products_select_authenticated
  ON public.products FOR SELECT TO authenticated
  USING (status IN ('active', 'reserved') OR public.is_admin());

CREATE POLICY products_admin_insert
  ON public.products FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());

CREATE POLICY products_admin_update
  ON public.products FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

CREATE POLICY products_admin_delete
  ON public.products FOR DELETE TO authenticated
  USING (public.is_admin());

-- ============================================================================
-- 5. product_images (separate anon policy avoids calling is_admin())
-- ============================================================================
CREATE POLICY product_images_select_anon
  ON public.product_images FOR SELECT TO anon
  USING (
    EXISTS (
      SELECT 1 FROM public.products p
      WHERE p.id = product_images.product_id
        AND p.status IN ('active', 'reserved')
    )
  );

CREATE POLICY product_images_select_authenticated
  ON public.product_images FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.products p
      WHERE p.id = product_images.product_id
        AND p.status IN ('active', 'reserved')
    )
  );

CREATE POLICY product_images_admin_insert
  ON public.product_images FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());

CREATE POLICY product_images_admin_update
  ON public.product_images FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

CREATE POLICY product_images_admin_delete
  ON public.product_images FOR DELETE TO authenticated
  USING (public.is_admin());

-- ============================================================================
-- 6. orders (guest access via service_role; customer pref via server route/RPC)
-- ============================================================================
CREATE POLICY orders_select_owner_or_admin
  ON public.orders FOR SELECT TO authenticated
  USING (customer_id = auth.uid() OR public.is_admin());

CREATE POLICY orders_admin_update
  ON public.orders FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());
-- INSERT & DELETE denied to anon/authenticated (create_order_with_reservation via service_role)

-- ============================================================================
-- 7. order_items
-- ============================================================================
CREATE POLICY order_items_select_owner_or_admin
  ON public.order_items FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = order_items.order_id AND o.customer_id = auth.uid()
    )
  );
-- INSERT/UPDATE/DELETE denied to anon/authenticated

-- ============================================================================
-- 8. inventory_reservations
-- ============================================================================
CREATE POLICY inventory_reservations_select_admin
  ON public.inventory_reservations FOR SELECT TO authenticated
  USING (public.is_admin());
-- INSERT/UPDATE/DELETE denied to direct browser clients (managed via atomic RPCs)

-- ============================================================================
-- 9. order_access_tokens (DEFAULT-DENY: 0 policies + table privileges revoked)
-- ============================================================================
-- Intentionally zero policies for anon/authenticated. service_role only.

-- ============================================================================
-- 10. order_recovery_challenges (DEFAULT-DENY: 0 policies + privileges revoked)
-- ============================================================================
-- Intentionally zero policies for anon/authenticated. service_role only.

-- ============================================================================
-- 11. custom_requests (insert via create_custom_request or server-validated route)
-- ============================================================================
CREATE POLICY custom_requests_select_owner_or_admin
  ON public.custom_requests FOR SELECT TO authenticated
  USING (customer_id = auth.uid() OR public.is_admin());

CREATE POLICY custom_requests_insert_owner
  ON public.custom_requests FOR INSERT TO authenticated
  WITH CHECK (
    customer_id = auth.uid()
    AND agreed_total_minor IS NULL
    AND amount_verified_minor = 0
    AND outstanding_balance_minor = 0
    AND payment_verification_status = 'unpaid'
    AND status = 'submitted'
  );

CREATE POLICY custom_requests_admin_update
  ON public.custom_requests FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());
-- Customer notification_preference updates route via /api/notifications/preference (service_role)
-- DELETE denied to anon/authenticated

-- ============================================================================
-- 12. custom_request_attachments
-- ============================================================================
CREATE POLICY custom_attachments_select_owner_or_admin
  ON public.custom_request_attachments FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.custom_requests cr
      WHERE cr.id = custom_request_attachments.custom_request_id
        AND cr.customer_id = auth.uid()
    )
  );

CREATE POLICY custom_attachments_insert_owner
  ON public.custom_request_attachments FOR INSERT TO authenticated
  WITH CHECK (
    uploaded_by = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.custom_requests cr
      WHERE cr.id = custom_request_attachments.custom_request_id
        AND cr.customer_id = auth.uid()
    )
  );

CREATE POLICY custom_attachments_admin_delete
  ON public.custom_request_attachments FOR DELETE TO authenticated
  USING (public.is_admin());

-- ============================================================================
-- 13. agreements
-- ============================================================================
CREATE POLICY agreements_select_owner_or_admin
  ON public.agreements FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = agreements.order_id AND o.customer_id = auth.uid()
    )
    OR EXISTS (
      SELECT 1 FROM public.custom_requests cr
      WHERE cr.id = agreements.custom_request_id AND cr.customer_id = auth.uid()
    )
  );

CREATE POLICY agreements_admin_insert
  ON public.agreements FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());

CREATE POLICY agreements_admin_update
  ON public.agreements FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());
-- Customer confirmations route via confirm_agreement_version() RPC only

-- ============================================================================
-- 14. agreement_versions (append-only; terms frozen by trigger)
-- ============================================================================
CREATE POLICY agreement_versions_select_owner_or_admin
  ON public.agreement_versions FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1
      FROM public.agreements a
      LEFT JOIN public.orders o ON o.id = a.order_id
      LEFT JOIN public.custom_requests cr ON cr.id = a.custom_request_id
      WHERE a.id = agreement_versions.agreement_id
        AND (o.customer_id = auth.uid() OR cr.customer_id = auth.uid())
    )
  );

CREATE POLICY agreement_versions_admin_insert
  ON public.agreement_versions FOR INSERT TO authenticated
  WITH CHECK (public.is_admin() AND created_by_admin_id = auth.uid());
-- Direct UPDATE/DELETE denied to anon/authenticated (confirm_agreement_version() RPC only)

-- ============================================================================
-- 15. payment_schedule_items (immutable)
-- ============================================================================
CREATE POLICY schedule_items_select_owner_or_admin
  ON public.payment_schedule_items FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1
      FROM public.agreement_versions av
      JOIN public.agreements a ON a.id = av.agreement_id
      LEFT JOIN public.orders o ON o.id = a.order_id
      LEFT JOIN public.custom_requests cr ON cr.id = a.custom_request_id
      WHERE av.id = payment_schedule_items.agreement_version_id
        AND (o.customer_id = auth.uid() OR cr.customer_id = auth.uid())
    )
  );

CREATE POLICY schedule_items_admin_insert
  ON public.payment_schedule_items FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());
-- UPDATE/DELETE denied

-- ============================================================================
-- 16. payments (claims via server route/admin; verification strictly admin)
-- ============================================================================
CREATE POLICY payments_select_owner_or_admin
  ON public.payments FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = payments.order_id AND o.customer_id = auth.uid()
    )
    OR EXISTS (
      SELECT 1 FROM public.custom_requests cr
      WHERE cr.id = payments.custom_request_id AND cr.customer_id = auth.uid()
    )
  );

-- Route guest & customer payment claims through validated /api/payments/claim (service_role)
-- while allowing verified admins to record WhatsApp payment evidence directly.
CREATE POLICY payments_admin_insert
  ON public.payments FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());

CREATE POLICY payments_admin_update
  ON public.payments FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());
-- DELETE denied

-- ============================================================================
-- 17. deliveries
-- ============================================================================
CREATE POLICY deliveries_select_owner_or_admin
  ON public.deliveries FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = deliveries.order_id AND o.customer_id = auth.uid()
    )
    OR EXISTS (
      SELECT 1 FROM public.custom_requests cr
      WHERE cr.id = deliveries.custom_request_id AND cr.customer_id = auth.uid()
    )
  );

CREATE POLICY deliveries_admin_insert
  ON public.deliveries FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());

CREATE POLICY deliveries_admin_update
  ON public.deliveries FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());
-- DELETE denied

-- ============================================================================
-- 18. thrift_return_requests
-- ============================================================================
CREATE POLICY returns_select_owner_or_admin
  ON public.thrift_return_requests FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = thrift_return_requests.order_id AND o.customer_id = auth.uid()
    )
  );

CREATE POLICY returns_admin_update
  ON public.thrift_return_requests FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());
-- Direct INSERT denied to anon/authenticated (submit_thrift_return_request() RPC only)
-- DELETE denied

-- ============================================================================
-- 19. thrift_return_evidence
-- ============================================================================
CREATE POLICY return_evidence_select_owner_or_admin
  ON public.thrift_return_evidence FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = thrift_return_evidence.order_id AND o.customer_id = auth.uid()
    )
  );

CREATE POLICY return_evidence_admin_delete
  ON public.thrift_return_evidence FOR DELETE TO authenticated
  USING (public.is_admin());
-- Direct INSERT denied (submit_thrift_return_request() RPC only); UPDATE denied

-- ============================================================================
-- 20. communication_logs (append-only; internal notes hidden from customers)
-- ============================================================================
CREATE POLICY comm_logs_select_owner_or_admin
  ON public.communication_logs FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR (
      channel <> 'internal_note'
      AND (
        EXISTS (
          SELECT 1 FROM public.orders o
          WHERE o.id = communication_logs.order_id AND o.customer_id = auth.uid()
        )
        OR EXISTS (
          SELECT 1 FROM public.custom_requests cr
          WHERE cr.id = communication_logs.custom_request_id AND cr.customer_id = auth.uid()
        )
      )
    )
  );

CREATE POLICY comm_logs_admin_insert
  ON public.communication_logs FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());
-- UPDATE & DELETE denied

-- ============================================================================
-- 21. notification_logs
-- ============================================================================
CREATE POLICY notification_logs_select_owner_or_admin
  ON public.notification_logs FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR profile_id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = notification_logs.order_id AND o.customer_id = auth.uid()
    )
    OR EXISTS (
      SELECT 1 FROM public.custom_requests cr
      WHERE cr.id = notification_logs.custom_request_id AND cr.customer_id = auth.uid()
    )
  );
-- INSERT/UPDATE/DELETE denied to anon/authenticated (service_role server/cron only)

-- ============================================================================
-- 22. admin_audit_logs (append-only; admin read only)
-- ============================================================================
CREATE POLICY admin_audit_logs_select_admin
  ON public.admin_audit_logs FOR SELECT TO authenticated
  USING (public.is_admin());
-- Direct INSERT/UPDATE/DELETE denied to anon/authenticated (written by service_role / SECURITY DEFINER RPCs)
```

---

## 3. Storage Security & Signed-URL Verification

### 3.1 Bucket Configuration & Access Boundaries

| Bucket | Public? | Max Size | Allowed MIME Types | Canonical Object Path | Policy Model |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`product-media`** | `true` | 5 MB | `image/jpeg`, `image/png`, `image/webp` | `products/<product_id>/<uuid>.<ext>` | `SELECT` public; `INSERT`/`UPDATE`/`DELETE` `public.is_admin()` only |
| **`custom-references`** | `false` | 5 MB | `image/jpeg`, `image/png`, `image/webp` | `custom-requests/<customer_id>/<custom_request_id>/<uuid>.<ext>` | **Zero `anon`/`authenticated` `storage.objects` policies**; `POST /api/uploads/sign` (`service_role`) only |
| **`payment-proofs`** | `false` | 5 MB | `image/jpeg`, `image/png`, `image/webp`, `application/pdf` | `orders/<order_id>/payments/<uuid>.<ext>` or `custom-requests/<custom_request_id>/payments/<uuid>.<ext>` | **Zero `anon`/`authenticated` `storage.objects` policies**; `POST /api/uploads/sign` (`service_role`) only |
| **`return-evidence`** | `false` | 5 MB | `image/jpeg`, `image/png`, `image/webp` | `orders/<order_id>/returns/<uuid>.<ext>` | **Zero `anon`/`authenticated` `storage.objects` policies**; `POST /api/uploads/sign` (`service_role`) only |
| **`pattern-deliverables`** | `false` | 25 MB *(pending cap sign-off)* | `application/pdf`, `image/png`, `image/jpeg`, `application/zip` | `custom-requests/<customer_id>/<custom_request_id>/deliverables/<uuid>.<ext>` | **Zero `anon`/`authenticated` `storage.objects` policies**; `POST /api/uploads/sign` (`service_role`) only |

### 3.2 `POST /api/uploads/sign` Authorization Matrix & Path-Binding Enforcement
1. **Identity Check**: Every call authenticates either an authenticated Supabase user (`supabase.auth.getUser()`) or a guest session (`GUEST_SESSION_SECRET` HMAC cookie verified with `crypto.timingSafeEqual` + DB check `order_access_tokens.revoked_at IS NULL AND expires_at > now()`).
2. **Server-Generated Object Keys**: Upload signing **always** generates `<uuid>.<ext>` server-side from validated MIME type; client-supplied arbitrary paths are ignored for uploads and strictly prefix-checked for reads.
3. **Upload Eligibility**:
   - `custom-references`: Caller is `custom_requests.customer_id` (non-terminal) or verified admin (`profiles.role === 'admin'`).
   - `payment-proofs`: Caller owns the order/request (or verified guest session) AND (for thrift) `orders.status IN ('agreement_confirmed', 'payment_pending') AND reservation_expires_at > now()`, OR (for custom) `agreed_total_minor IS NOT NULL` and non-terminal, OR verified admin attaching WhatsApp proof.
   - `return-evidence`: Caller owns the thrift `order_id` (or verified guest session) AND `deliveries` has `delivered_at IS NOT NULL OR collected_at IS NOT NULL`.
   - `pattern-deliverables`: Upload restricted strictly to verified admins (`profiles.role === 'admin'`).
4. **Signed Read Eligibility (`ttl = 300–900s`)**:
   - Admins may read any private object.
   - Owners/verified guests may read only paths prefixed by their verified `order_id` or `custom_request_id` AND referenced in `custom_request_attachments`, `payments.proof_storage_path`, `thrift_return_evidence`, or `deliveries.digital_asset_storage_path`.
   - For `pattern-deliverables`, customer read additionally requires `custom_requests.payment_verification_status = 'fully_verified' AND outstanding_balance_minor = 0 AND deliveries.status IN ('digital_delivered', 'delivered', 'collected')`.
5. **Database Path-Prefix Validation**: RPCs (`submit_thrift_return_request`, `create_custom_request`, payment claim) enforce `storage_path LIKE 'orders/' || p_order_id || '/returns/%'` (etc.) and reject `..` traversal sequences so an attacker cannot bind another order's storage object key.

```sql
-- PROPOSED SQL — NOT EXECUTED
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES
  ('product-media', 'product-media', true, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('custom-references', 'custom-references', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('payment-proofs', 'payment-proofs', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']),
  ('return-evidence', 'return-evidence', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('pattern-deliverables', 'pattern-deliverables', false, 26214400, ARRAY['application/pdf', 'image/png', 'image/jpeg', 'application/zip'])
ON CONFLICT (id) DO NOTHING;

-- Public read / admin write strictly on product-media.
-- Private buckets retain zero anon/authenticated storage.objects policies.
CREATE POLICY product_media_public_read
  ON storage.objects FOR SELECT TO public
  USING (bucket_id = 'product-media');

CREATE POLICY product_media_admin_insert
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'product-media' AND public.is_admin());

CREATE POLICY product_media_admin_update
  ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'product-media' AND public.is_admin())
  WITH CHECK (bucket_id = 'product-media' AND public.is_admin());

CREATE POLICY product_media_admin_delete
  ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'product-media' AND public.is_admin());
```

---

## 4. Database Functions, Triggers & Atomic RPCs

### 4.1 Complete Function `search_path` & `EXECUTE` Security Audit

Every PostgreSQL function in `public` (both `SECURITY DEFINER` and `SECURITY INVOKER`) explicitly pins `SET search_path = pg_catalog, public` (`pg_catalog, public, auth` for `bootstrap_initial_admin` only), schema-qualifies all object references, and revokes default `PUBLIC` `EXECUTE` privileges.

| Function | Kind | `SECURITY` | `search_path` | Explicit `EXECUTE` Grants |
| :--- | :--- | :--- | :--- | :--- |
| `public.is_admin()` | Helper | `DEFINER` | `pg_catalog, public` | `authenticated`, `service_role` *(revoked from `PUBLIC`, `anon`)* |
| `public.get_my_profile_role()` | Helper | `DEFINER` | `pg_catalog, public` | `authenticated`, `service_role` *(revoked from `PUBLIC`, `anon`)* |
| `public.get_public_product_availability(uuid[])` | Storefront Read | `DEFINER` | `pg_catalog, public` | `anon`, `authenticated`, `service_role` |
| `public.set_updated_at()` | Trigger | `INVOKER` | `pg_catalog, public` | Revoked from `PUBLIC`, `anon`, `authenticated` *(runs via trigger)* |
| `public.handle_new_user()` | Auth Trigger | `DEFINER` | `pg_catalog, public` | Revoked from `PUBLIC`, `anon`, `authenticated` |
| `public.prevent_role_escalation()` | Trigger | `DEFINER` | `pg_catalog, public` | Revoked from `PUBLIC`, `anon`, `authenticated` |
| `public.validate_profile_contact_guard()` | Trigger | `INVOKER` | `pg_catalog, public` | Revoked from `PUBLIC`, `anon`, `authenticated` |
| `public.validate_custom_request_notification_contact()` | Trigger | `INVOKER` | `pg_catalog, public` | Revoked from `PUBLIC`, `anon`, `authenticated` |
| `public.lock_inventory_reservation_lifecycle()` | Trigger | `INVOKER` | `pg_catalog, public` | Revoked from `PUBLIC`, `anon`, `authenticated` |
| `public.enforce_agreement_version_immutability()` | Trigger | `INVOKER` | `pg_catalog, public` | Revoked from `PUBLIC`, `anon`, `authenticated` |
| `public.enforce_payment_schedule_immutability()` | Trigger | `INVOKER` | `pg_catalog, public` | Revoked from `PUBLIC`, `anon`, `authenticated` |
| `public.validate_payment_integrity()` | Trigger | `DEFINER` | `pg_catalog, public` | Revoked from `PUBLIC`, `anon`, `authenticated` |
| `public.validate_delivery_payment_gate()` | Trigger | `DEFINER` | `pg_catalog, public` | Revoked from `PUBLIC`, `anon`, `authenticated` |
| `public.sync_thrift_return_evidence_count()` | Trigger | `DEFINER` | `pg_catalog, public` | Revoked from `PUBLIC`, `anon`, `authenticated` |
| `public.verify_return_evidence_on_commit()` | Constraint Trigger | `DEFINER` | `pg_catalog, public` | Revoked from `PUBLIC`, `anon`, `authenticated` |
| `public.bootstrap_initial_admin()` | Admin RPC | `DEFINER` | `pg_catalog, public, auth` | **`service_role` ONLY** |
| `public.grant_admin_role(uuid, text)` | Admin RPC | `DEFINER` | `pg_catalog, public` | `authenticated` *(checked internally via `is_admin()`)*, `service_role` |
| `public.create_order_with_reservation(...)` | Order RPC | `DEFINER` | `pg_catalog, public` | **`service_role` ONLY** |
| `public.create_custom_request(...)` | Custom RPC | `DEFINER` | `pg_catalog, public` | `authenticated`, `service_role` |
| `public.update_product_stock(...)` | Admin RPC | `DEFINER` | `pg_catalog, public` | `authenticated` *(checked via `is_admin()`)*, `service_role` |
| `public.record_agreement_version(...)` | Admin RPC | `DEFINER` | `pg_catalog, public` | `authenticated` *(checked via `is_admin()`)*, `service_role` |
| `public.confirm_agreement_version(...)` | Agreement RPC | `DEFINER` | `pg_catalog, public` | **`service_role` ONLY** |
| `public.verify_payment(...)` | Admin RPC | `DEFINER` | `pg_catalog, public` | `authenticated` *(checked via `is_admin()`)*, `service_role` |
| `public.release_expired_reservations()` | Cron RPC | `DEFINER` | `pg_catalog, public` | **`service_role` ONLY** |
| `public.submit_thrift_return_request(...)` | Return RPC | `DEFINER` | `pg_catalog, public` | **`service_role` ONLY** |
| `public.decide_thrift_return_request(...)` | Admin RPC | `DEFINER` | `pg_catalog, public` | `authenticated` *(checked via `is_admin()`)*, `service_role` |

---

### 4.2 Hardened Proposed Trigger & RPC SQL Definitions

```sql
-- PROPOSED SQL — NOT EXECUTED

-- ============================================================================
-- 1. Auth Signup Trigger & Role Escalation Protection
-- ============================================================================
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

CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION public.handle_new_user();

CREATE OR REPLACE FUNCTION public.prevent_role_escalation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NEW.role IS DISTINCT FROM OLD.role THEN
    IF current_user NOT IN ('postgres', 'service_role')
       AND COALESCE(pg_catalog.current_setting('request.jwt.claim.role', true), '') <> 'service_role'
       AND NOT public.is_admin() THEN
      RAISE EXCEPTION 'Unauthorized modification of profiles.role.' USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.prevent_role_escalation() FROM PUBLIC, anon, authenticated;

-- ============================================================================
-- 2. Hardened Initial Admin Bootstrap (service_role ONLY, one-time forever)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.bootstrap_initial_admin()
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth
AS $$
DECLARE
  v_target_id uuid;
  v_email text;
BEGIN
  -- Defense-in-depth caller check alongside PostgreSQL REVOKE/GRANT
  IF current_user NOT IN ('postgres', 'service_role')
     AND COALESCE(pg_catalog.current_setting('request.jwt.claim.role', true), '') <> 'service_role' THEN
    RAISE EXCEPTION 'bootstrap_initial_admin() requires service_role execution.'
      USING ERRCODE = '42501';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('tianah_empire_bootstrap_initial_admin'));

  -- Permanent one-time guard: fails if any admin exists OR if bootstrap was ever logged previously
  IF EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin')
     OR EXISTS (SELECT 1 FROM public.admin_audit_logs WHERE action = 'admin.bootstrapped') THEN
    RAISE EXCEPTION 'Initial administrator bootstrap has already completed.'
      USING ERRCODE = '42501';
  END IF;

  SELECT u.id, pg_catalog.lower(u.email)
  INTO v_target_id, v_email
  FROM auth.users u
  JOIN public.profiles p ON p.id = u.id
  WHERE pg_catalog.lower(u.email) = 'seyontovisode2@gmail.com'
    AND u.email_confirmed_at IS NOT NULL
    AND u.deleted_at IS NULL
    AND COALESCE(u.is_anonymous, false) = false
  FOR UPDATE OF p
  LIMIT 1;

  IF v_target_id IS NULL THEN
    RAISE EXCEPTION 'Verified initial admin account not found or email unconfirmed.'
      USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.profiles
  SET role = 'admin',
      email = v_email,
      updated_at = pg_catalog.now()
  WHERE id = v_target_id;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (
    v_target_id,
    'admin.bootstrapped',
    'profiles',
    v_target_id,
    pg_catalog.jsonb_build_object('role', 'admin', 'email', v_email)
  );

  RETURN v_target_id;
END;
$$;

REVOKE ALL ON FUNCTION public.bootstrap_initial_admin() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bootstrap_initial_admin() TO service_role;

-- ============================================================================
-- 3. Strengthened Payment Integrity Trigger & Delivery Gate
-- ============================================================================
CREATE OR REPLACE FUNCTION public.validate_payment_integrity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_agreement public.agreements%ROWTYPE;
  v_version public.agreement_versions%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_verifier_role text;
BEGIN
  SELECT * INTO v_version
  FROM public.agreement_versions
  WHERE id = NEW.agreement_version_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Referenced agreement_version does not exist.' USING ERRCODE = '23503';
  END IF;

  IF v_version.customer_decision <> 'confirmed' THEN
    RAISE EXCEPTION 'Payments can only reference a customer-confirmed agreement version.' USING ERRCODE = '23514';
  END IF;

  SELECT * INTO v_agreement
  FROM public.agreements
  WHERE id = v_version.agreement_id;

  IF NEW.order_id IS NOT NULL THEN
    IF v_agreement.order_id IS DISTINCT FROM NEW.order_id THEN
      RAISE EXCEPTION 'agreement_version_id does not belong to order_id.' USING ERRCODE = '23514';
    END IF;

    SELECT * INTO v_order FROM public.orders WHERE id = NEW.order_id;

    IF v_order.status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'expired', 'cancelled')
       OR v_order.reservation_expires_at <= pg_catalog.now() THEN
      RAISE EXCEPTION 'Thrift order is not eligible for payment claims or verification (unconfirmed or expired).'
        USING ERRCODE = 'P0001';
    END IF;

    IF NEW.payment_type <> 'full' OR NEW.amount_minor <> v_version.total_agreed_minor THEN
      RAISE EXCEPTION 'Thrift orders require 100%% full agreed payment with no partial-payment exceptions.'
        USING ERRCODE = '23514';
    END IF;
  ELSE
    IF v_agreement.custom_request_id IS DISTINCT FROM NEW.custom_request_id THEN
      RAISE EXCEPTION 'agreement_version_id does not belong to custom_request_id.' USING ERRCODE = '23514';
    END IF;

    SELECT * INTO v_custom FROM public.custom_requests WHERE id = NEW.custom_request_id;
    IF v_custom.status IN ('submitted', 'negotiating', 'agreement_pending', 'declined', 'cancelled') THEN
      RAISE EXCEPTION 'Custom request has no confirmed agreement.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF NEW.proof_storage_path IS NOT NULL AND NEW.proof_storage_path ~ '\.\.' THEN
    RAISE EXCEPTION 'Invalid payment proof storage path.' USING ERRCODE = '22023';
  END IF;

  IF NEW.status = 'verified' THEN
    SELECT p.role INTO v_verifier_role
    FROM public.profiles p
    WHERE p.id = NEW.verified_by_admin_id;

    IF v_verifier_role IS DISTINCT FROM 'admin' THEN
      RAISE EXCEPTION 'Only an authorized administrator may verify payments.' USING ERRCODE = '42501';
    END IF;
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.status = 'verified' THEN
    IF NEW.order_id IS DISTINCT FROM OLD.order_id
       OR NEW.custom_request_id IS DISTINCT FROM OLD.custom_request_id
       OR NEW.agreement_version_id IS DISTINCT FROM OLD.agreement_version_id
       OR NEW.amount_minor IS DISTINCT FROM OLD.amount_minor
       OR NEW.payment_type IS DISTINCT FROM OLD.payment_type
       OR NEW.verified_by_admin_id IS DISTINCT FROM OLD.verified_by_admin_id THEN
      RAISE EXCEPTION 'Verified payment ledger amounts and parent bindings are immutable.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.validate_payment_integrity() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.validate_delivery_payment_gate()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
BEGIN
  IF NEW.order_id IS NOT NULL THEN
    IF NEW.status IN ('ready_for_pickup', 'dispatched', 'delivered', 'collected') THEN
      SELECT * INTO v_order FROM public.orders WHERE id = NEW.order_id;
      IF NOT EXISTS (
        SELECT 1 FROM public.payments pay
        WHERE pay.order_id = NEW.order_id
          AND pay.status = 'verified'
          AND pay.amount_minor >= v_order.agreed_total_minor
      ) THEN
        RAISE EXCEPTION 'Thrift pickup/dispatch blocked until 100%% of agreed total is verified.'
          USING ERRCODE = 'P0001';
      END IF;
    END IF;
  ELSE
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = NEW.custom_request_id;
    IF NEW.status IN ('preparing', 'ready_for_pickup', 'dispatched', 'digital_delivered', 'delivered', 'collected') THEN
      IF v_custom.payment_verification_status <> 'fully_verified'
         OR v_custom.outstanding_balance_minor <> 0 THEN
        RAISE EXCEPTION 'Custom request fulfilment blocked until 100%% of agreed total is verified.'
          USING ERRCODE = 'P0001';
      END IF;
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.validate_delivery_payment_gate() FROM PUBLIC, anon, authenticated;

-- ============================================================================
-- 4. Return Evidence Insert/Count Resolution (Zero Conflict, Zero Spoofing)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.sync_thrift_return_evidence_count()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_req_id uuid := COALESCE(NEW.return_request_id, OLD.return_request_id);
BEGIN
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
  v_actual_count integer;
BEGIN
  SELECT pg_catalog.count(*)::integer INTO v_actual_count
  FROM public.thrift_return_evidence e
  WHERE e.return_request_id = NEW.id;

  IF NEW.evidence_count IS DISTINCT FROM v_actual_count THEN
    RAISE EXCEPTION 'Return evidence_count (%) does not match actual stored evidence rows (%).',
      NEW.evidence_count, v_actual_count
      USING ERRCODE = '23514';
  END IF;

  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.sync_thrift_return_evidence_count() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.verify_return_evidence_on_commit() FROM PUBLIC, anon, authenticated;

-- Deferred constraint trigger enforces exact evidence_count match at COMMIT:
-- CREATE CONSTRAINT TRIGGER trg_verify_return_evidence_commit
--   AFTER INSERT OR UPDATE ON public.thrift_return_requests
--   DEFERRABLE INITIALLY DEFERRED
--   FOR EACH ROW EXECUTE FUNCTION public.verify_return_evidence_on_commit();

-- ============================================================================
-- 5. Storefront Availability Read Helper (Safe for anon without leaking orders)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.get_public_product_availability(p_product_ids uuid[])
RETURNS TABLE (
  product_id uuid,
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
    pg_catalog.greatest(
      p.stock_quantity - COALESCE((
        SELECT pg_catalog.sum(r.quantity)::integer
        FROM public.inventory_reservations r
        WHERE r.product_id = p.id
          AND r.status = 'held'
          AND r.expires_at > pg_catalog.now()
      ), 0),
      0
    ) AS remaining_stock,
    CASE
      WHEN p.status = 'reserved' AND p.is_one_of_one = true AND p.stock_quantity > 0
           AND NOT EXISTS (
             SELECT 1 FROM public.inventory_reservations r
             WHERE r.product_id = p.id
               AND r.status = 'held'
               AND r.expires_at > pg_catalog.now()
           )
      THEN 'active'
      ELSE p.status
    END AS effective_status
  FROM public.products p
  WHERE p.id = ANY(p_product_ids)
    AND p.status IN ('active', 'reserved');
$$;

REVOKE ALL ON FUNCTION public.get_public_product_availability(uuid[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_product_availability(uuid[]) TO anon, authenticated, service_role;

-- ============================================================================
-- 6. Atomic Thrift Reservation Creation (With Just-In-Time Expired Sweep)
-- ============================================================================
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
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_order_id uuid := gen_random_uuid();
  v_now timestamptz := pg_catalog.now();
  v_expires_at timestamptz := v_now + interval '24 hours';
  v_item record;
  v_product public.products%ROWTYPE;
  v_primary_image text;
  v_held_qty integer;
  v_remaining integer;
  v_listed_subtotal integer := 0;
  v_expired_res record;
BEGIN
  IF current_user NOT IN ('postgres', 'service_role')
     AND COALESCE(pg_catalog.current_setting('request.jwt.claim.role', true), '') <> 'service_role' THEN
    RAISE EXCEPTION 'create_order_with_reservation requires service_role.' USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.orders (
    id, order_number, customer_id, customer_name, customer_email, customer_whatsapp,
    notification_preference, requested_fulfilment_preference, delivery_address,
    listed_subtotal_minor, reservation_expires_at, status,
    returns_policy_acknowledged_at, customer_notes, created_at, updated_at
  ) VALUES (
    v_order_id, p_order_number, p_customer_id, p_customer_name, p_customer_email, p_customer_whatsapp,
    p_notification_preference, p_requested_fulfilment_preference, p_delivery_address,
    1, v_expires_at, 'pending_whatsapp',
    p_returns_policy_acknowledged_at, p_customer_notes, v_now, v_now
  );

  -- Canonical product_id sort prevents multi-item deadlocks
  FOR v_item IN
    SELECT
      (elem ->> 'product_id')::uuid AS product_id,
      (elem ->> 'quantity')::integer AS quantity
    FROM pg_catalog.jsonb_array_elements(p_items) AS elem
    ORDER BY (elem ->> 'product_id')::uuid ASC
  LOOP
    SELECT * INTO v_product
    FROM public.products p
    WHERE p.id = v_item.product_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Product not found.' USING ERRCODE = 'P0002';
    END IF;

    -- Just-in-time sweep of any expired holds on this product BEFORE checking eligibility
    FOR v_expired_res IN
      SELECT r.id, r.order_id
      FROM public.inventory_reservations r
      WHERE r.product_id = v_product.id
        AND r.status = 'held'
        AND r.expires_at <= v_now
      FOR UPDATE
    LOOP
      UPDATE public.inventory_reservations
      SET status = 'expired', expired_at = v_now, resolved_at = v_now
      WHERE id = v_expired_res.id;

      UPDATE public.orders
      SET status = 'expired', expired_at = v_now, updated_at = v_now
      WHERE id = v_expired_res.order_id
        AND status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending');

      UPDATE public.agreements
      SET status = 'expired', updated_at = v_now
      WHERE order_id = v_expired_res.order_id
        AND status = 'pending_customer_confirmation';
    END LOOP;

    IF v_product.is_one_of_one AND v_product.status = 'reserved' AND v_product.stock_quantity > 0
       AND NOT EXISTS (
         SELECT 1 FROM public.inventory_reservations r
         WHERE r.product_id = v_product.id AND r.status = 'held' AND r.expires_at > v_now
       ) THEN
      UPDATE public.products
      SET status = 'active', updated_at = v_now
      WHERE id = v_product.id
      RETURNING * INTO v_product;
    END IF;

    IF v_product.status <> 'active' OR v_product.stock_quantity <= 0 THEN
      RAISE EXCEPTION 'Product % is unavailable.', v_product.id USING ERRCODE = 'P0001';
    END IF;

    SELECT COALESCE(pg_catalog.sum(r.quantity), 0)::integer
    INTO v_held_qty
    FROM public.inventory_reservations r
    WHERE r.product_id = v_product.id
      AND r.status = 'held'
      AND r.expires_at > v_now;

    v_remaining := v_product.stock_quantity - v_held_qty;

    IF v_item.quantity <= 0 OR v_item.quantity > v_remaining THEN
      RAISE EXCEPTION 'Insufficient remaining stock for product %.', v_product.id USING ERRCODE = 'P0001';
    END IF;

    SELECT pi.storage_path INTO v_primary_image
    FROM public.product_images pi
    WHERE pi.product_id = v_product.id AND pi.is_primary = true
    LIMIT 1;

    INSERT INTO public.order_items (
      order_id, product_id, product_slug_snapshot, product_title_snapshot,
      description_snapshot, condition_grade_snapshot, size_label_snapshot,
      garment_measurements_in_snapshot, primary_image_path_snapshot,
      listed_unit_price_minor_snapshot, quantity, listed_line_total_minor
    ) VALUES (
      v_order_id, v_product.id, v_product.slug, v_product.title,
      v_product.description, v_product.condition_grade, v_product.size_label,
      v_product.garment_measurements_in, v_primary_image,
      v_product.listed_price_minor, v_item.quantity, v_product.listed_price_minor * v_item.quantity
    );

    INSERT INTO public.inventory_reservations (
      order_id, product_id, is_one_of_one, quantity, status, expires_at, created_at
    ) VALUES (
      v_order_id, v_product.id, v_product.is_one_of_one, v_item.quantity, 'held', v_expires_at, v_now
    );

    -- Physical stock_quantity is NOT decremented on 'held'
    IF v_product.is_one_of_one THEN
      UPDATE public.products
      SET status = 'reserved', updated_at = v_now
      WHERE id = v_product.id;
    END IF;

    v_listed_subtotal := v_listed_subtotal + (v_product.listed_price_minor * v_item.quantity);
  END LOOP;

  UPDATE public.orders
  SET listed_subtotal_minor = v_listed_subtotal
  WHERE id = v_order_id;

  INSERT INTO public.order_access_tokens (order_id, token_hash, scope, expires_at)
  VALUES (v_order_id, p_portal_token_hash, 'order_portal', v_now + interval '30 days');

  RETURN v_order_id;
END;
$$;

REVOKE ALL ON FUNCTION public.create_order_with_reservation(
  uuid, text, text, text, text, text, jsonb, text, timestamptz, text, text, jsonb
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_order_with_reservation(
  uuid, text, text, text, text, text, jsonb, text, timestamptz, text, text, jsonb
) TO service_role;
```

---

## 5. Migration Sequence & Type-Generation Checkpoints

All database work executes exclusively through sequential CLI files under `supabase/migrations/YYYYMMDDHHMMSS_<description>.sql`:

| Order | Proposed Filename Pattern | Contents | Dependencies |
| :--- | :--- | :--- | :--- |
| **1** | `YYYYMMDDHHMMSS_01_helpers_profiles_auth.sql` | Schema privilege baseline, `is_admin()`, `get_my_profile_role()`, `set_updated_at()`, `profiles` + RLS (`no FORCE RLS`), `handle_new_user()` on `auth.users`, `prevent_role_escalation()` | `auth.users` |
| **2** | `YYYYMMDDHHMMSS_02_catalog_and_measurements.sql` | `categories`, `products`, `product_images`, `customer_measurements`, split `anon`/`authenticated` catalog RLS, `get_public_product_availability()` | Group 1 |
| **3** | `YYYYMMDDHHMMSS_03_orders_reservations_guest_access.sql` | `orders`, `order_items`, `inventory_reservations` (`uq_one_active_hold_per_one_of_one`, `idx_reservations_product_held_active`, `idx_reservations_held_expiry`, `lock_inventory_reservation_lifecycle()`), `order_access_tokens`, `order_recovery_challenges`, default-deny RLS | Groups 1–2 |
| **4** | `YYYYMMDDHHMMSS_04_custom_requests_and_attachments.sql` | `custom_requests` (100% gate `CHECK`), `custom_request_attachments`, `validate_custom_request_notification_contact()`, `validate_profile_contact_guard()`, RLS | Groups 1–2 |
| **5** | `YYYYMMDDHHMMSS_05_agreements_and_schedules.sql` | `agreements`, `agreement_versions`, deferred `fk_agreements_current_version`, `payment_schedule_items`, immutability triggers, RLS | Groups 1, 3, 4 |
| **6** | `YYYYMMDDHHMMSS_06_payments_deliveries_returns_logs.sql` | `payments` (composite FK + `uq_payments_verified_schedule_item` + `validate_payment_integrity()`), `deliveries` (`validate_delivery_payment_gate()`), `thrift_return_requests` (composite FK + `verify_return_evidence_on_commit()` deferred constraint trigger), `thrift_return_evidence` (`sync_thrift_return_evidence_count()`), `communication_logs`, `notification_logs`, `admin_audit_logs`, RLS | Groups 1–5 |
| **7** | `YYYYMMDDHHMMSS_07_storage_buckets_and_policies.sql` | 5 `storage.buckets` entries + `product-media` `storage.objects` policies (zero client RLS on private buckets) | Group 1 |
| **8** | `YYYYMMDDHHMMSS_08_atomic_rpcs_and_admin_bootstrap.sql` | All 11 atomic RPCs (`bootstrap_initial_admin`, `grant_admin_role`, `create_order_with_reservation`, `create_custom_request`, `update_product_stock`, `record_agreement_version`, `confirm_agreement_version`, `verify_payment`, `release_expired_reservations`, `submit_thrift_return_request`, `decide_thrift_return_request`) with `SET search_path` and strict `REVOKE`/`GRANT` | Groups 1–7 |
| **Seed** | `supabase/seed.sql` | Structural `categories` only (zero fake products, zero orders, zero credentials) | Group 2 |

### 5.1 Type Checkpoints & Rollback Protocol
1. After Group 8 applies in Step 4B: run `supabase gen types typescript --linked > src/types/database.ts`.
2. Update `src/lib/supabase/client.ts`, `server.ts`, and `admin.ts` to type `SupabaseClient<Database>`.
3. Run `npm run typecheck`, `npm run lint`, and `npm run build`.
4. Production rollbacks use forward-compensating `YYYYMMDDHHMMSS_revert_<change>.sql` files (never editing applied migrations).

---

## 6. Business Logic Analysis

- **24h Reservations & Expiry**: `reservation_expires_at` and `expires_at` are locked to `created_at + 24 hours`. Active WhatsApp negotiations, unconfirmed quotes, and unverified payment claims never extend holds. `release_expired_reservations()` runs via Vercel Cron (`CRON_SECRET`) and just-in-time inside `create_order_with_reservation()`, restoring one-of-one availability across all pre-payment states without altering `stock_quantity`.
- **Inventory Concurrency**: `products.stock_quantity` tracks physical on-hand stock (decremented only upon `'converted'` verified payment). Every reservation/stock RPC acquires `SELECT ... FOR UPDATE` on `products` in sorted `product_id` order and checks `requested_quantity <= (stock_quantity - SUM(active unexpired held))`. Storefront reads query `get_public_product_availability()` without exposing order data.
- **Thrift vs. Custom Payment Policy**: Thrift orders enforce `payment_type = 'full'` and `method IN ('bank_transfer', 'manual_studio_prepayment')`, banning pay-on-pickup/delivery and partial payments, requiring 100% admin verification within 24h before dispatch or pickup handover. Custom fashion supports `full_upfront`, `deposit_and_balance`, or `instalments`, while blocking `in_production` until `outstanding_balance_minor = 0` and `payment_verification_status = 'fully_verified'`. Bank details remain hidden until `agreement_confirmed`.
- **Agreements & Amendments**: Append-only `agreement_versions` (`v1, v2, ...`) + `payment_schedule_items` preserve immutable history; price-increasing custom amendments transition `'in_production'` back to `'payment_pending'` until 100% of the updated balance is verified.
- **Measurements**: Strictly inches (`measurement_unit = 'in'`), stored as non-empty JSON objects and omitted from `wa.me` URLs.
- **Returns, Exchanges & Misdescribed Items**: Ordinary thrift purchases carry a strict no-refund default; `significantly_different_from_description` (`misdescribed_item`) is tracked separately. Both enforce item-level `order_item_id`, `>= 1` photo in `return-evidence`, 24h window against `COALESCE(delivered_at, collected_at)` (`is_late_submission`), immutable `original_listing_snapshot`, admin-only decisions, off-website settlement (`completed_externally`), and **no auto-reactivation** of returned one-of-one thrift garments.
- **Guest Sessions & Lost-Link Recovery**: SHA-256 `order_access_tokens` + HMAC-SHA256 `HttpOnly` cookies (`GUEST_SESSION_SECRET`) checked against `revoked_at`/`expires_at`; `/orders/recover` enforces WhatsApp OTP (`order_recovery_challenges`: 10m TTL, 5 attempts, single-use `consumed_at`).
- **Notification Preferences**: Uniform no-default active selection (`whatsapp_only` | `email_only` | `both`) validated on `orders`, `custom_requests`, and `profiles` (with channel-clearing protection on active custom requests).

---

## 7. Security & Risk Analysis

| Area | Vulnerability / Risk | Concrete Mitigation in `V2` |
| :--- | :--- | :--- |
| **RLS Recursion** | Inline `SELECT` on `profiles` inside `profiles` `UPDATE` policy (`V1`). | Replaced with `postgres`-owned `SECURITY DEFINER` `get_my_profile_role()` + `OLD` comparison in `prevent_role_escalation()`; no `FORCE RLS` on `profiles`. |
| **Anonymous Catalog Error** | `anon` catalog RLS calling `is_admin()` when `anon` lacked `EXECUTE` (`V1`). | Separate `TO anon` policies (`is_active = true` / `status IN ('active', 'reserved')`) with zero `is_admin()` calls. |
| **Evidence Insert / Spoofing** | Immediate `evidence_count >= 1` `CHECK` vs FK child insert order + risk of faked counts (`V1`). | Atomic `submit_thrift_return_request(...)` + `COUNT(*)` trigger + `DEFERRABLE` commit-time `verify_return_evidence_on_commit()` trigger. |
| **Admin Bootstrap Replay** | Zero-admin-only check could theoretically re-open if sole admin later changed role (`V1`). | Added permanent `NOT EXISTS (... action = 'admin.bootstrapped')` check, `deleted_at IS NULL`, `is_anonymous = false`, and explicit `service_role` guard. |
| **Client Mutation Bypass** | Allowing raw client `INSERT` on `payments` or broad `UPDATE` on `custom_requests` could bypass state gates. | Restricted `payments` `INSERT` and `orders`/`custom_requests`/`agreements` `UPDATE` to `public.is_admin()` / `service_role` routes & atomic RPCs. |
| **Privilege Escalation on RPCs** | PostgreSQL grants `EXECUTE` on new functions to `PUBLIC` by default. | Explicit `REVOKE ALL ON FUNCTION ... FROM PUBLIC, anon, authenticated` + minimal `GRANT EXECUTE` and pinned `SET search_path` on all 26 functions. |
| **Deadlocks & Double-Count** | Unordered multi-product locks or premature stock decrements on hold creation. | Canonical `product_id` lock ordering, `stock_quantity` decremented only once in `verify_payment()` under idempotent state guard, and just-in-time expired sweep inside `create_order_with_reservation()`. |
| **Stale Phase 1 Docs** | Existing Phase 1 docs still state Next.js/packages are unbuilt (`server.mjs` era). | Noted cleanly without modifying existing docs; sync docs only if approved separately. |

---

## 8. Outstanding Decisions & Deferred Dependencies

1. **Legal Compliance Review (Owner / Legal)**: Formal pre-launch review of the Thrift No-Refund Default, 24-Hour Discretionary Exchange, and 24-Hour Misdescribed-Item Policies against applicable consumer-protection laws.
2. **Transactional Email Provider Selection (Phase 4)**: Vendor selection before real email notifications/receipts dispatch (`notification_logs` logs `skipped_no_provider` meanwhile).
3. **WhatsApp Cloud API / OTP Provider Selection (Phase 4)**: Vendor selection before automated WhatsApp alerts and `/orders/recover` OTPs go live.
4. **Merchant Bank Account Configuration Store (Owner)**: Protected storage choice (server env vs. admin config table) for post-confirmation bank details display.
5. **`pattern-deliverables` Size Limit Sign-Off**: Confirm `25 MB` max upload size (`application/pdf`, `image/png`, `image/jpeg`, `application/zip`) before Migration 7.
6. **Remaining `.env.local` Variables (Phases 3–5)**: Populate `NEXT_PUBLIC_WHATSAPP_BUSINESS_NUMBER`, `NEXT_PUBLIC_APP_URL`, `CRON_SECRET`, and `GUEST_SESSION_SECRET` prior to activating runtime workflows.
7. **Deferred Artifacts**: `supabase/config.toml`, `supabase/migrations/*.sql`, `supabase/seed.sql`, `vercel.json`, `src/types/database.ts`, and Phase 3–6 application routes/tests.

---

## 9. Final Readiness Assessment

### 9.1 Remaining Items to Confirm Before Step 4B
1. Owner sign-off on all 10 corrections in the Section 0 Correction Register (particularly routing customer payment claims through `/api/payments/claim` `service_role`, locking `bootstrap_initial_admin()` via permanent audit-log check, and the `25 MB` `pattern-deliverables` bucket cap).
2. Confirmation to proceed to **Phase 2, Step 4B** (initializing `supabase/config.toml`, authoring the 8 migration files + `supabase/seed.sql`, applying migrations to the linked Supabase project, verifying `is_admin()`/`anon`/`bootstrap_initial_admin()` permissions, and generating `src/types/database.ts`).

### 9.2 Verdict
- **Readiness Status**: **READY FOR OWNER REVIEW** — All schema structures, RLS policies across all 22 tables, Storage rules, triggers, atomic RPC locks, and `search_path`/`EXECUTE` hardening are fully specified and internally consistent without altering approved business policies.
- **Compliance Check**: Zero migrations created, zero existing architecture/app files modified, zero SQL executed, zero Supabase modifications, zero credentials exposed. Stopping here for owner review and approval.
